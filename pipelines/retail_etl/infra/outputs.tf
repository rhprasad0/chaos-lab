output "instance_id" {
  value = aws_instance.spark.id
}

output "run_now" {
  value = "aws ssm send-command --region ${var.region} --cli-input-json '${jsonencode(local.send_command)}'"
}

output "alarm_topic_arn" {
  value = aws_sns_topic.alarms.arn
}

output "alarm_names" {
  value = [
    aws_cloudwatch_metric_alarm.errors.alarm_name,
    aws_cloudwatch_metric_alarm.no_success.alarm_name,
    aws_cloudwatch_metric_alarm.dispatch_failed.alarm_name,
    aws_cloudwatch_metric_alarm.dispatch_dead_letters.alarm_name,
  ]
}
