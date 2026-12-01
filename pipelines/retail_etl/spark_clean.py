import logging
import os
import sys

from pyspark.sql import SparkSession
from pyspark.sql import functions as F

KEY = ("invoice", "stock_code", "description", "quantity", "invoice_date", "price", "customer_id", "country")
OUTPUT = ("raw_id", "invoice", "stock_code", "description", "quantity", "line_time as invoice_date", "price",
          "customer_id", "country", "is_cancel as is_cancellation")
RESEND_SHIFT = "interval 1 minute"
log = logging.getLogger("retail_etl")
ANALYSIS = ("sale", "return", "unmatched_return", "guest_return")


class CleanError(RuntimeError):
    pass


def session():
    return (
        SparkSession.builder.appName("retail_etl")
        .config("spark.pyspark.python", sys.executable)
        .config("spark.executorEnv.PYTHONPATH", os.pathsep.join(p for p in sys.path if p))
        .config("spark.sql.session.timeZone", "UTC")
        .getOrCreate()
    )


def one(spark, sql):
    return spark.sql(sql).first()


def raw_contracts(spark):
    fractional, precision, missing = one(spark, """
        select
            count_if(quantity <> round(quantity)),
            count_if(price <> round(price, 3)),
            count_if(invoice_date is null or invoice is null or stock_code is null)
        from raw
    """)
    problems = []
    if fractional:
        problems.append(f"{fractional} rows have fractional quantities")
    if precision:
        problems.append(f"{precision} rows have prices with more than 3 decimals")
    if missing:
        problems.append(f"{missing} rows miss an invoice, stock code or date")
    if problems:
        raise CleanError("raw data breaks a hard rule: " + "; ".join(problems))


def code_types(spark, cfg):
    from retail.clean import classify

    codes = [row[0] for row in spark.sql("select distinct upper(trim(stock_code)) from raw where stock_code is not null").collect()]
    frame = spark.createDataFrame([(code, classify(code, cfg)) for code in codes], "code string, line_type string")
    frame.createOrReplaceTempView("code_types")


def flags(spark):
    same = " and ".join(f"earlier.{c} <=> later.{c}" for c in KEY)
    same_but_time = " and ".join(f"earlier.{c} <=> later.{c}" for c in KEY if c != "invoice_date")
    key = ", ".join(KEY)
    spark.sql(f"""
        with numbered as (
            select raw_id, sheet, to_date(invoice_date) as day, {key},
                   row_number() over (partition by sheet, {key} order by raw_id) as copy_number
            from raw
        ),
        overlap as (
            select distinct later.raw_id
            from numbered as later
            join numbered as earlier
                on earlier.sheet < later.sheet and earlier.copy_number = later.copy_number and {same}
        ),
        resent_copies as (
            select later.raw_id, later.sheet, later.day
            from numbered as later
            join numbered as earlier
                on earlier.sheet = later.sheet and earlier.copy_number = later.copy_number
                and earlier.invoice_date = later.invoice_date - {RESEND_SHIFT} and {same_but_time}
        ),
        day_rows as (
            select sheet, day, count(*) as total from numbered group by sheet, day
        ),
        resent_days as (
            select c.sheet, c.day
            from resent_copies as c
            join day_rows as d on d.sheet = c.sheet and d.day = c.day
            group by c.sheet, c.day, d.total
            having count(*) * 2 >= d.total
        ),
        resent as (
            select c.raw_id from resent_copies as c join resent_days as d on d.sheet = c.sheet and d.day = c.day
        ),
        remaining as (
            select r.raw_id, row_number() over (partition by {", ".join(f"r.{c}" for c in KEY)} order by r.raw_id) as copy_number
            from raw as r left anti join overlap as o on o.raw_id = r.raw_id
        )
        select r.raw_id, o.raw_id is not null as is_overlap, x.raw_id is not null as is_resent,
               coalesce(m.copy_number > 1, false) or x.raw_id is not null as is_duplicate
        from raw as r
        left join overlap as o on o.raw_id = r.raw_id
        left join resent as x on x.raw_id = r.raw_id
        left join remaining as m on m.raw_id = r.raw_id
    """).createOrReplaceTempView("flags")
    for day, dropped in spark.sql(
        "select cast(to_date(r.invoice_date) as string), count(*) from raw as r join flags as f on f.raw_id = r.raw_id "
        "where f.is_resent group by 1 order by 1"
    ).collect():
        log.warning("dropped %s rows re-sent from %s", dropped, day)


def classified(spark, cfg):
    cancel, adjust = cfg.rules.cancel_prefix, cfg.rules.adjustment_prefix
    return spark.sql(f"""
        select
            r.raw_id,
            r.invoice,
            startswith(r.invoice, '{cancel}') as is_cancel,
            upper(trim(r.stock_code)) as stock_code,
            nullif(regexp_replace(trim(r.description), '\\\\s+', ' '), '') as description,
            cast(r.quantity as int) as quantity,
            cast(r.price as decimal(12, 3)) as price,
            cast(r.quantity as int) * cast(r.price as decimal(12, 3)) as value,
            r.invoice_date as line_time,
            cast(r.customer_id as int) as customer_id,
            r.country,
            case
                when f.is_overlap then 'sheet_overlap'
                when f.is_duplicate then 'duplicate'
                when t.line_type = 'test' then 'test'
                when startswith(r.invoice, '{adjust}') or t.line_type = 'bad_debt' then 'bad_debt'
                when t.line_type is null then 'unclassified'
                when r.price = 0 and r.customer_id is null then 'stock_adjustment'
                when r.price = 0 then 'free_item'
                when t.line_type <> 'product' then 'non_merchandise'
                when startswith(r.invoice, '{cancel}') and r.quantity < 0 and r.price > 0 then 'cancellation'
                when not startswith(r.invoice, '{cancel}') and r.quantity > 0 and r.price > 0 then 'sale'
                else 'unclassified'
            end as outcome
        from raw as r
        join flags as f on f.raw_id = r.raw_id
        left join code_types as t on t.code = upper(trim(r.stock_code))
    """)


def match_returns(spark, lines, cfg):
    from retail.returns import match_group

    policy, window = cfg.returns.policy, cfg.returns.correction_minutes
    lines.createOrReplaceTempView("classified")
    candidates = spark.sql("""
        with pairs as (
            select distinct customer_id, stock_code from classified
            where outcome = 'cancellation' and customer_id is not null
        )
        select l.raw_id, l.customer_id, l.stock_code, l.line_time, l.quantity, l.price, l.outcome = 'sale' as is_sale
        from classified as l
        join pairs as p on p.customer_id = l.customer_id and p.stock_code = l.stock_code
        where l.outcome in ('sale', 'cancellation')
    """)

    def match(group):
        rows = sorted(group[1], key=lambda r: (r[3], not r[6], r[0]))
        return match_group(rows, policy, window)[1].items()

    pairs = candidates.rdd.map(lambda r: ((r[1], r[2]), tuple(r))).groupByKey().flatMap(match)
    spark.createDataFrame(pairs, "raw_id bigint, outcome string").createOrReplaceTempView("matched")
    resolved = spark.sql("""
        select l.* except (outcome),
               case
                   when coalesce(m.outcome, l.outcome) = 'cancellation' and l.customer_id is null then 'guest_return'
                   else coalesce(m.outcome, l.outcome)
               end as outcome
        from classified as l left join matched as m on m.raw_id = l.raw_id
    """).cache()
    resolved.createOrReplaceTempView("lines")
    left = one(spark, "select count(*) from lines where outcome = 'cancellation'")[0]
    if left:
        raise RuntimeError(f"{left} cancellations were not given a return outcome")
    return resolved


def reconcile(spark, cfg):
    raw_rows, raw_value = one(spark, "select count(*), sum(cast(quantity as int) * cast(price as decimal(12, 3))) from raw")
    rows, value = one(spark, "select count(*), sum(value) from lines")
    if rows != raw_rows:
        raise CleanError(f"outcomes cover {rows} rows but raw has {raw_rows}")
    if value != raw_value:
        raise CleanError(f"outcome values add to {value} but raw adds to {raw_value}")
    unclassified = one(spark, "select count(*) from lines where outcome = 'unclassified'")[0]
    if unclassified > cfg.rules.max_unclassified:
        examples = [tuple(r) for r in spark.sql(
            "select raw_id, invoice, stock_code, quantity, price, customer_id from lines where outcome = 'unclassified' order by raw_id limit 5"
        ).collect()]
        raise CleanError(f"{unclassified} rows are unclassified, more than max_unclassified = {cfg.rules.max_unclassified}: {examples}")


def contract_checks(spark):
    columns = "invoice, stock_code, description, quantity, line_time, price, customer_id, country"
    checks = [
        ("stock code belongs to a known class", "codes", "select count_if(line_type is null) from code_types"),
        ("no exact duplicate rows left", "rows",
         f"select count(*) - count(distinct struct({columns})) from lines where outcome not in ('sheet_overlap', 'duplicate')"),
        ("every raw row has exactly one outcome", "rows",
         "select (select count(*) from raw left anti join lines using (raw_id)) + (select count(*) - count(distinct raw_id) from lines)"),
    ]
    failed = [(name, unit, n) for name, unit, sql in checks if (n := one(spark, sql)[0])]
    if failed:
        raise CleanError("data contract broken: " + "; ".join(f"{name} ({n} {unit})" for name, unit, n in failed))


def run(raw_path, cfg, out_dir):
    spark = session()
    spark.read.parquet(str(raw_path)).withColumn("invoice_date", F.col("invoice_date").cast("timestamp_ntz")).createOrReplaceTempView("raw")
    raw_contracts(spark)
    code_types(spark, cfg)
    flags(spark)
    lines = match_returns(spark, classified(spark, cfg), cfg)
    try:
        reconcile(spark, cfg)
        contract_checks(spark)
        output = lines.where(lines.outcome.isin(*ANALYSIS)).selectExpr(*OUTPUT)
        output.write.mode("overwrite").parquet(str(out_dir))
        return spark.read.parquet(str(out_dir)).count()
    finally:
        lines.unpersist()

