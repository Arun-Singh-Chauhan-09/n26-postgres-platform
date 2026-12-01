variable "name" {
  description = "Database name from the catalog, e.g. payments-ledger."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}[a-z0-9]$", var.name))
    error_message = "name must be 4-32 chars of lowercase letters, digits and hyphens."
  }
}

variable "owner_team" {
  description = "Team that owns and is paged for this database."
  type        = string
}

variable "environment" {
  description = "Environment name, used as identifier prefix (dev, staging, prod)."
  type        = string
}

variable "engine_version" {
  description = "PostgreSQL major version. Minor versions are upgraded automatically."
  type        = string
  default     = "16"
}

variable "instance_class" {
  description = "RDS instance class."
  type        = string
}

variable "allocated_storage" {
  description = "Initial storage in GiB."
  type        = number
}

variable "max_allocated_storage" {
  description = "Upper limit for storage autoscaling in GiB."
  type        = number
}

variable "multi_az" {
  description = "Run a synchronous standby in a second AZ with automatic failover."
  type        = bool
}

variable "backup_retention_days" {
  description = "Days of automated backups kept for point-in-time restore."
  type        = number

  validation {
    condition     = var.backup_retention_days >= 1 && var.backup_retention_days <= 35
    error_message = "backup_retention_days must be between 1 and 35."
  }
}

variable "deletion_protection" {
  description = "Block deletion of the instance."
  type        = bool
}

variable "data_classification" {
  description = "public, internal or confidential. Written to tags for audit."
  type        = string
}

variable "vpc_id" {
  description = "VPC the database runs in."
  type        = string
}

variable "subnet_ids" {
  description = "Private subnets (at least two AZs) for the DB subnet group."
  type        = list(string)
}

variable "allowed_cidr_blocks" {
  description = "Private CIDR ranges allowed to connect on port 5432."
  type        = list(string)
}

variable "kms_key_arn" {
  description = "Customer-managed KMS key for storage and Performance Insights. Null uses the AWS-managed key."
  type        = string
  default     = null
}

variable "alarm_sns_topic_arns" {
  description = "SNS topics notified by CloudWatch alarms."
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Extra tags."
  type        = map(string)
  default     = {}
}
