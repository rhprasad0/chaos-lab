locals {
  diagnosis = "Instance ${aws_instance.spark.id} runs SSM document ${aws_ssm_document.run.name}; output is in log group ${aws_cloudwatch_log_group.run.name}, one stream per command (the failing step logs 'step=<name> failed'), and every run is a row in ${var.db_name}.retail.etl_runs. Input s3://${var.bucket}/${var.input_key}, output s3://${var.bucket}/${var.output_key}, table ${var.db_name}.retail.transactions."
}

resource "aws_sns_topic" "alarms" {
  name = "${var.name}-alarms"
}

resource "aws_cloudwatch_metric_alarm" "errors" {
  alarm_name          = "${var.name}-errors"
  alarm_description   = "The daily retail ETL failed. ${local.diagnosis}"
  namespace           = local.metric_namespace
  metric_name         = "Failed"
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alarms.arn]
  ok_actions          = [aws_sns_topic.alarms.arn]
}

resource "aws_cloudwatch_metric_alarm" "no_success" {
  alarm_name          = "${var.name}-no-success"
  alarm_description   = "The daily retail ETL has not succeeded in 26 hours: the schedule, the Spark host, SSM or the job is broken. ${local.diagnosis}"
  evaluation_periods  = 26
  datapoints_to_alarm = 26
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alarms.arn]
  ok_actions          = [aws_sns_topic.alarms.arn]

  metric_query {
    id          = "successes"
    expression  = "FILL(succeeded, 0)"
    return_data = true
  }

  metric_query {
    id = "succeeded"
    metric {
      namespace   = local.metric_namespace
      metric_name = "Succeeded"
      stat        = "Sum"
      period      = 3600
    }
  }
}
