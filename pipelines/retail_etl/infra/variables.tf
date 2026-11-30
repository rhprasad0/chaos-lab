variable "region" {
  type    = string
  default = "us-east-1"
}

variable "name" {
  type    = string
  default = "chaos-lab-retail-etl"
}

variable "bucket" {
  type    = string
  default = "chaos-lab-903859731897"
}

variable "input_key" {
  type    = string
  default = "online-retail-ii/online_retail_II.xlsx"
}

variable "output_key" {
  type    = string
  default = "online-retail-ii/clean/online_retail_ii.parquet"
}

variable "artifact_bucket" {
  type        = string
  description = "Bucket that holds the ETL package the Spark host downloads on every run."
}

variable "package_path" {
  type        = string
  description = "Zip built by package.sh."
  default     = "../build/etl.zip"
}

variable "spark_tarball_path" {
  type        = string
  description = "Spark release downloaded by fetch-spark.sh; mirrored to the artifact bucket so host bootstrap does not depend on archive.apache.org."
  default     = "../.cache/spark.tgz"
}

variable "instance_type" {
  type        = string
  default     = "t3a.large"
  description = "x86_64 only: package.sh builds x86_64 wheels."
}

variable "spark_worker_memory" {
  type    = string
  default = "2g"
}

variable "subnet_ids" {
  type        = list(string)
  description = "Private subnets with a route to RDS and HTTPS egress (NAT); the Spark host goes in the first."
}

variable "vpc_id" {
  type = string
}

variable "db_security_group_id" {
  type        = string
  description = "The RDS instance's security group; the ETL's group gets an ingress rule on it."
}

variable "db_host" {
  type = string
}

variable "db_port" {
  type    = number
  default = 5432
}

variable "db_name" {
  type    = string
  default = "chaos_lab"
}

variable "db_user" {
  type    = string
  default = "chaos_lab"
}

variable "db_resource_id" {
  type        = string
  description = "The RDS instance's DbiResourceId, which scopes rds-db:connect."
}

variable "schedule" {
  type    = string
  default = "cron(0 6 * * ? *)"
}

variable "github_dispatch_token" {
  type        = string
  sensitive   = true
  description = "Fine-grained GitHub token with Contents read/write on rhprasad0/chaos-lab; EventBridge sends it as the Authorization header of the repository_dispatch call."
}

variable "alarm_email" {
  type        = string
  default     = null
  description = "Address to subscribe to the alarm topic; no subscription when null."
}
