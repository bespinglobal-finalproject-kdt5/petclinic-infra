mock_provider "aws" {}

run "cloudtrail_trails_write_only_to_lock_bucket" {
  command = plan

  module {
    source = "./S3"
  }

  variables {
    log_buckets_force_destroy = true
    eks_log_group_name        = "/aws/eks/petclinic-test/cluster"
    grafana_role_name         = "petclinic-test-grafana"
  }

  override_data {
    target = data.aws_cloudwatch_log_groups.log_split
    values = {
      log_group_names = ["/aws/lambda/petclinic-prod-eks-log-split", "/aws/lambda/petclinic-prod-eks-log-split-old"]
    }
  }

  assert {
    condition = (
      output.existing_log_split_group_names == toset(["/aws/lambda/petclinic-prod-eks-log-split"]) &&
      aws_cloudwatch_log_group.log_split.retention_in_days == 7
    )
    error_message = "Adopt only the current Lambda's log group and retain seven days."
  }

  override_data {
    target = data.aws_caller_identity.current
    values = { account_id = "123456789012" }
  }

  override_data {
    target = data.aws_partition.current
    values = { partition = "aws" }
  }

  override_data {
    target = data.aws_region.current
    values = { region = "ap-northeast-2" }
  }

  override_data {
    target = data.aws_iam_policy_document.firehose_assume
    values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  override_data {
    target = data.aws_iam_policy_document.firehose_s3
    values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  override_data {
    target = data.aws_iam_policy_document.logs_assume
    values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  override_data {
    target = data.aws_iam_policy_document.logs_to_firehose
    values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  override_data {
    target = data.aws_iam_policy_document.grafana_logs
    values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  override_data {
    target = data.aws_iam_policy_document.firehose_sql_audit
    values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  override_data {
    target = data.aws_iam_policy_document.eks_split_assume
    values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  override_data {
    target = data.aws_iam_policy_document.eks_split_firehose
    values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  override_data {
    target = data.aws_iam_policy_document.audit_lock
    values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  override_data {
    target = data.aws_iam_policy_document.access
    values = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  assert {
    condition = (
      aws_cloudtrail.management.name == "petclinic-prod-management-events" &&
      aws_cloudtrail.management.s3_key_prefix == "cloudtrail-mgmt" &&
      aws_cloudtrail.management.enable_logging &&
      aws_cloudtrail.management.enable_log_file_validation &&
      aws_cloudtrail.management.include_global_service_events &&
      aws_cloudtrail.management.is_multi_region_trail &&
      !aws_cloudtrail.management.is_organization_trail &&
      aws_cloudtrail.management.cloud_watch_logs_group_arn == null &&
      aws_cloudtrail.management.cloud_watch_logs_role_arn == null
    )
    error_message = "Management events must go to the lock bucket prefix, not CloudWatch Logs."
  }

  assert {
    condition = (
      aws_cloudtrail.s3_write.name == "petclinic-prod-s3-write-events" &&
      aws_cloudtrail.s3_write.s3_key_prefix == "cloudtrail-data" &&
      aws_cloudtrail.s3_write.enable_log_file_validation &&
      aws_cloudtrail.s3_write.is_multi_region_trail &&
      aws_cloudtrail.s3_write.include_global_service_events &&
      anytrue([for f in one(aws_cloudtrail.s3_write.advanced_event_selector).field_selector :
        f.field == "eventCategory" && contains(coalesce(f.equals, toset([])), "Data")
      ])
    )
    error_message = "S3 object writes must use a separate trail and the cloudtrail-data prefix."
  }

  assert {
    condition     = aws_s3_bucket.audit_lock.object_lock_enabled == false && aws_s3_bucket.sql_audit.object_lock_enabled == false
    error_message = "Do not enable Object Lock in code. Compliance retention is documented only."
  }

  assert {
    condition     = startswith(aws_s3_bucket.access.bucket, "petclinic-prod-access-logs-")
    error_message = "Keep CloudFront and ALB access logs in a dedicated bucket."
  }

  assert {
    condition     = aws_cloudwatch_log_subscription_filter.rds.filter_pattern == "?ERROR ?FATAL ?duration"
    error_message = "Send only PostgreSQL errors, fatal lines, and slow-query duration lines to the archive bucket."
  }

  assert {
    condition     = aws_lambda_function.eks_split.handler == "eks_log_split.handler"
    error_message = "Split EKS control-plane streams in Lambda before they reach S3."
  }

  assert {
    condition = (
      aws_s3_bucket.audit_lock.force_destroy && aws_s3_bucket.sql_audit.force_destroy &&
      aws_s3_bucket.archive.force_destroy && aws_s3_bucket.access.force_destroy
    )
    error_message = "Teardown must remove all versions from the four service log buckets."
  }
}
