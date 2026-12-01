# Turns every entry in catalog/databases.yaml into an RDS PostgreSQL database.
# Product teams choose a tier and a size; the platform decides what that means.

locals {
  catalog = yamldecode(file("${path.module}/../../../catalog/databases.yaml"))

  tiers = {
    critical = { multi_az = true, backup_retention_days = 14, deletion_protection = true }
    standard = { multi_az = false, backup_retention_days = 7, deletion_protection = false }
  }

  sizes = {
    small  = { instance_class = "db.t4g.medium", allocated_storage = 20, max_allocated_storage = 100 }
    medium = { instance_class = "db.m7g.large", allocated_storage = 100, max_allocated_storage = 500 }
    large  = { instance_class = "db.r7g.xlarge", allocated_storage = 500, max_allocated_storage = 2000 }
  }

  databases = { for db in local.catalog.databases : db.name => db }
}

resource "aws_sns_topic" "db_alerts" {
  name              = "${var.environment}-database-alerts"
  kms_master_key_id = "alias/aws/sns"
}

module "database" {
  source   = "../../modules/rds-postgres"
  for_each = local.databases

  name                = each.key
  owner_team          = each.value.owner_team
  environment         = var.environment
  engine_version      = tostring(each.value.engine_version)
  data_classification = each.value.data_classification

  instance_class        = local.sizes[each.value.size].instance_class
  allocated_storage     = local.sizes[each.value.size].allocated_storage
  max_allocated_storage = local.sizes[each.value.size].max_allocated_storage

  multi_az              = local.tiers[each.value.tier].multi_az
  backup_retention_days = local.tiers[each.value.tier].backup_retention_days
  deletion_protection   = local.tiers[each.value.tier].deletion_protection

  vpc_id               = var.vpc_id
  subnet_ids           = var.subnet_ids
  allowed_cidr_blocks  = each.value.allowed_cidrs
  kms_key_arn          = var.kms_key_arn
  alarm_sns_topic_arns = [aws_sns_topic.db_alerts.arn]
}
