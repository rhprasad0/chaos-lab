# chaos-lab

Small data pipelines that clean and load the
[UCI Online Retail II](https://archive.ics.uci.edu/dataset/502/online+retail+ii) dataset into
PostgreSQL, built by an AI software factory and then broken on purpose to see whether it can
fix them.

The lab is being rebuilt on a real development PostgreSQL instance; the plan is
[rhprasad0/nova-toll-budget-agent#851](https://github.com/rhprasad0/nova-toll-budget-agent/issues/851).

## Checks

`./verify.sh` is what CI runs: the protected `tests/` and the pipelines' own `pipelines/tests/`.
The factory may not change `tests/`, `bin/`, `verify.sh` or `.github/`.

## Retail ETL

`pipelines/retail_etl/` is the daily ETL that runs live in the development account on a single-node
Spark standalone host (EC2 instance `chaos-lab-retail-etl`, set up by `infra/spark-host.sh.tftpl`). At
06:00 UTC an EventBridge schedule sends the SSM document `chaos-lab-retail-etl`, which runs `run.sh`: it
downloads the package and `spark-submit`s `job.py`, which reads `s3://chaos-lab-903859731897/online-retail-ii/online_retail_II.xlsx`,
writes `online-retail-ii/clean/online_retail_ii.parquet` and replaces
`chaos_lab.retail.transactions`. Two alarms (`-errors`, `-no-success`) publish to the
`chaos-lab-retail-etl-alarms` topic; their descriptions say where to start looking.

The cleaning rules come from
[adwitiyashukla/online-retail-data-profiling-and-analysis](https://github.com/adwitiyashukla/online-retail-data-profiling-and-analysis)
(MIT), fetched at a pinned commit by `package.sh`.

- Build: `pipelines/retail_etl/package.sh` (needs `uv`); before a real apply, `pipelines/retail_etl/fetch-spark.sh` downloads the Spark release that Terraform mirrors to the artifact bucket.
- Deploy (by hand, never by the factory): in `pipelines/retail_etl/infra`,
  `terraform init -backend-config=backend.development.hcl` then
  `terraform apply -var-file=development.tfvars`.
- Emulator: `pipelines/retail_etl/infra/emulator/apply.sh http://localhost:5000` applies the same
  stack to moto.

Every run is checked by the YAML data contracts in `pipelines/retail_etl/contracts/` (`input` on the parsed
workbook, `output` on the loaded table before it commits). The parquet is written to `<OUTPUT_KEY>.staging`
and copied to `OUTPUT_KEY` only after the commit, and each run, failed or not, is one row in
`retail.etl_runs`. `DB_SCHEMA` (default `retail`) moves the table and ledger to another schema. `run.sh`
reports every run as a `Succeeded` or `Failed` metric. A failed run also reaches GitHub as a
`repository_dispatch` `etl-failure` event, with its exit code and output tail as the payload, through
EventBridge. The `run_now` output starts a run by hand. Deploy with
`-var github_dispatch_token=...` (a token with Contents read/write) and optionally `-var alarm_email=...`.

Faults are applied by the host at run time and are never committed here.

## Journal

Experiment results, one entry per day, in [`journal/`](journal/).
