mock_provider "aws" {
  source = "./tests/mocks"
}

run "cloudwatch_landing" {
  command = plan
  module {
    source = "./RDS-cloud-log"
  }
  variables {
    db_instance_identifier = "petclinic-db"
  }

  override_data {
    target = data.aws_cloudwatch_log_groups.postgresql
    values = {
      log_group_names = ["/aws/rds/instance/petclinic-db/postgresql", "/aws/rds/instance/petclinic-db/postgresql-old"]
    }
  }

  override_data {
    target = data.aws_cloudwatch_log_groups.upgrade
    values = {
      log_group_names = ["/aws/rds/instance/petclinic-db/upgrade"]
    }
  }

  assert {
    condition = (
      output.postgresql_log_group_name == "/aws/rds/instance/petclinic-db/postgresql" &&
      output.upgrade_log_group_name == "/aws/rds/instance/petclinic-db/upgrade" &&
      aws_cloudwatch_log_group.postgresql.retention_in_days == 7 &&
      aws_cloudwatch_log_group.upgrade.retention_in_days == 7
    )
    error_message = "PostgreSQL and upgrade logs must land in the instance log groups and stay for 7 days."
  }

  assert {
    condition     = output.existing_postgresql_log_group_names == toset([output.postgresql_log_group_name])
    error_message = "Only import the exact PostgreSQL log group, even when a similarly named group exists."
  }

  assert {
    condition     = output.existing_upgrade_log_group_names == toset([output.upgrade_log_group_name])
    error_message = "Only import the exact upgrade log group."
  }

  assert {
    condition = (
      output.cloudwatch_namespace == "AWS/RDS" &&
      output.cloudwatch_dimension_name == "DBInstanceIdentifier" &&
      output.cloudwatch_metrics["ReadIOPS"].unit == "Count/Second" &&
      output.cloudwatch_metrics["WriteIOPS"].unit == "Count/Second" &&
      output.cloudwatch_metrics["FreeableMemory"].unit == "Bytes" &&
      output.cloudwatch_metrics["FreeStorageSpace"].unit == "Bytes" &&
      output.cloudwatch_metrics["OldestReplicationSlotLag"].statistic == "Maximum"
    )
    error_message = "The eight RDS metrics must keep the console statistic and unit."
  }
}
