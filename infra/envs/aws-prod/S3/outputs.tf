output "cloudtrail_arn" {
  description = "Management-event CloudTrail ARN. Logs go to the CloudTrail audit bucket. Object Lock is not enabled."
  value       = aws_cloudtrail.management.arn # 관리 이벤트 트레일 ARN을 루트에 넘긴다.
}

output "cloudtrail_bucket_id" {
  description = "Bucket for CloudTrail management events and S3 writes only. Object Lock is not enabled."
  value       = aws_s3_bucket.audit_lock.id # CloudTrail 버킷 이름을 루트에 넘긴다.
}

output "access_log_bucket_id" {
  description = "S3 bucket prepared for CloudFront and ALB access logs. Logging is not enabled on CF/ALB."
  value       = aws_s3_bucket.access.id
}

output "cw_archive_bucket_id" {
  description = "S3 bucket that stores exported EKS control-plane and RDS CloudWatch logs. Grafana does not read this bucket."
  value       = aws_s3_bucket.archive.id
}

output "existing_log_split_group_names" {
  value = setintersection(data.aws_cloudwatch_log_groups.log_split.log_group_names, [local.log_split_group_name])
}
