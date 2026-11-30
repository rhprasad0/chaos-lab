data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

locals {
  partition        = data.aws_partition.current.partition
  account_id       = data.aws_caller_identity.current.account_id
  bucket_arn       = "arn:${local.partition}:s3:::${var.bucket}"
  default_bus_arn  = "arn:${local.partition}:events:${var.region}:${local.account_id}:event-bus/default"
  event_source     = "chaos-lab.${var.name}"
  metric_namespace = "ChaosLab/${var.name}"
  run_timeout      = 1800
}

resource "aws_security_group" "etl" {
  name        = var.name
  description = "Retail ETL Lambda ENIs"
  vpc_id      = var.vpc_id
}

resource "aws_vpc_security_group_egress_rule" "database" {
  security_group_id            = aws_security_group.etl.id
  referenced_security_group_id = var.db_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = var.db_port
  to_port                      = var.db_port
}

resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.etl.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "S3, SSM, EventBridge, CloudWatch and package mirrors"
}

resource "aws_vpc_security_group_ingress_rule" "database_from_etl" {
  security_group_id            = var.db_security_group_id
  referenced_security_group_id = aws_security_group.etl.id
  ip_protocol                  = "tcp"
  from_port                    = var.db_port
  to_port                      = var.db_port
  description                  = "chaos-lab retail ETL"
}

resource "aws_s3_object" "package" {
  bucket      = var.artifact_bucket
  key         = "chaos-lab/${var.name}/etl.zip"
  source      = var.package_path
  source_hash = filemd5(var.package_path)
}

resource "aws_s3_object" "spark" {
  bucket = var.artifact_bucket
  key    = "chaos-lab/${var.name}/spark-4.2.1-bin-hadoop3.tgz"
  source = var.spark_tarball_path
}

removed {
  from = aws_cloudwatch_log_group.etl
  lifecycle {
    destroy = false
  }
}

resource "aws_cloudwatch_log_group" "run" {
  name              = "/chaos-lab/${var.name}"
  retention_in_days = 30
}

data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "etl" {
  name               = var.name
  assume_role_policy = data.aws_iam_policy_document.assume.json
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.etl.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "etl" {
  statement {
    sid       = "ReadPackage"
    actions   = ["s3:GetObject"]
    resources = [for o in [aws_s3_object.package, aws_s3_object.spark] : "arn:${local.partition}:s3:::${o.bucket}/${o.key}"]
  }
  dynamic "statement" {
    for_each = compact([aws_s3_object.package.kms_key_id])
    content {
      sid       = "DecryptPackage"
      actions   = ["kms:Decrypt"]
      resources = [statement.value]
      condition {
        test     = "StringEquals"
        variable = "kms:ViaService"
        values   = ["s3.${var.region}.amazonaws.com"]
      }
    }
  }
  statement {
    sid       = "ReadWorkbook"
    actions   = ["s3:GetObject"]
    resources = ["${local.bucket_arn}/${var.input_key}"]
  }
  statement {
    sid       = "ListWorkbook"
    actions   = ["s3:ListBucket"]
    resources = [local.bucket_arn]
  }
  statement {
    sid       = "WriteParquet"
    actions   = ["s3:PutObject"]
    resources = ["${local.bucket_arn}/${var.output_key}"]
  }
  statement {
    sid       = "StageParquet"
    actions   = ["s3:PutObject", "s3:GetObject"]
    resources = ["${local.bucket_arn}/${var.output_key}.staging"]
  }
  statement {
    sid       = "ConnectDatabase"
    actions   = ["rds-db:connect"]
    resources = ["arn:${local.partition}:rds-db:${var.region}:${local.account_id}:dbuser:${var.db_resource_id}/${var.db_user}"]
  }
  statement {
    sid       = "ReportFailures"
    actions   = ["events:PutEvents"]
    resources = [local.default_bus_arn]
  }
  statement {
    sid       = "ReportOutcome"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = [local.metric_namespace]
    }
  }
  statement {
    sid       = "WriteLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = ["${aws_cloudwatch_log_group.run.arn}:*"]
  }
  statement {
    sid       = "FindLogGroup"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "etl" {
  name   = var.name
  role   = aws_iam_role.etl.id
  policy = data.aws_iam_policy_document.etl.json
}

resource "aws_iam_instance_profile" "etl" {
  name = var.name
  role = aws_iam_role.etl.name
}

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_instance" "spark" {
  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_ids[0]
  vpc_security_group_ids      = [aws_security_group.etl.id]
  iam_instance_profile        = aws_iam_instance_profile.etl.name
  user_data_replace_on_change = true
  user_data = templatefile("${path.module}/spark-host.sh.tftpl", {
    uv_version    = "0.12.5"
    uv_sha256     = "68a509da24b06b4223a1c0175fb5eb5bc79342b76cbeff0cfe51ac3f5b17b6b2"
    region        = var.region
    spark_uri     = "s3://${aws_s3_object.spark.bucket}/${aws_s3_object.spark.key}"
    spark_sha512  = "2f76b113ebb2f3677766e38b6dc78f27756c5ae5a7c103f1a76dac523dba8e5f82077b7f480360391c0cceee79ad712d7843f23389fbfeb18bc018fb85e27866"
    worker_memory = var.spark_worker_memory
  })

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 30
    encrypted   = true
  }

  tags = {
    Name = var.name
  }

  lifecycle {
    ignore_changes = [ami]
  }

  depends_on = [aws_iam_role_policy.etl, aws_iam_role_policy_attachment.ssm]
}

resource "aws_ssm_document" "run" {
  name          = var.name
  document_type = "Command"
  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Run the retail ETL once on the Spark host"
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "run"
      inputs = {
        timeoutSeconds = local.run_timeout + 600
        runCommand = [join("\n", concat(
          [for key, value in {
            HOME               = "/root"
            PATH               = "/opt/spark/bin:/usr/local/bin:/usr/bin:/bin"
            AWS_DEFAULT_REGION = var.region
            TMPDIR             = "/var/tmp"
            PACKAGE_URI        = "s3://${aws_s3_object.package.bucket}/${aws_s3_object.package.key}"
            RUN_TIMEOUT        = tostring(local.run_timeout)
            METRIC_NAMESPACE   = local.metric_namespace
            EVENT_SOURCE       = local.event_source
            LOG_GROUP          = aws_cloudwatch_log_group.run.name
            BUCKET             = var.bucket
            INPUT_KEY          = var.input_key
            OUTPUT_KEY         = var.output_key
            DB_HOST            = var.db_host
            DB_PORT            = tostring(var.db_port)
            DB_NAME            = var.db_name
            DB_USER            = var.db_user
          } : "export ${key}='${value}'"],
          [file("${path.module}/../run.sh")]
        ))]
      }
    }]
  })
}

locals {
  send_command = {
    DocumentName = aws_ssm_document.run.name
    InstanceIds  = [aws_instance.spark.id]
    CloudWatchOutputConfig = {
      CloudWatchOutputEnabled = true
      CloudWatchLogGroupName  = aws_cloudwatch_log_group.run.name
    }
  }
}

data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "schedule" {
  name               = "${var.name}-schedule"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
}

resource "aws_iam_role_policy" "schedule" {
  name = "send-run-command"
  role = aws_iam_role.schedule.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = "ssm:SendCommand"
      Resource = [
        aws_ssm_document.run.arn,
        "arn:${local.partition}:ec2:${var.region}:${local.account_id}:instance/${aws_instance.spark.id}",
      ]
    }]
  })
}

resource "aws_scheduler_schedule" "daily" {
  name                         = var.name
  schedule_expression          = var.schedule
  schedule_expression_timezone = "UTC"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:${local.partition}:scheduler:::aws-sdk:ssm:sendCommand"
    role_arn = aws_iam_role.schedule.arn
    input    = jsonencode(local.send_command)

    retry_policy {
      maximum_retry_attempts = 0
    }
  }
}
