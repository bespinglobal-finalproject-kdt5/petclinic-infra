output "cloudtrail_arn" {
  description = "Management-event CloudTrail ARN. Logs go to the CloudTrail audit bucket. Object Lock is not enabled."
  value       = aws_cloudtrail.management.arn # 관리 이벤트 트레일 ARN을 루트에 넘긴다.
}

output "cloudtrail_bucket_id" {
  description = "Bucket for CloudTrail management events and S3 writes only. Object Lock is not enabled."
  value       = aws_s3_bucket.audit_lock.id # CloudTrail 버킷 이름을 루트에 넘긴다.
}

output "access_log_bucket_id" {
  description = "S3 bucket for CloudFront Standard Logs, WAF Firehose (waf/), and prepared ALB access logs. Grafana does not read this bucket."
  value       = aws_s3_bucket.access.id
}

# CloudFront 모듈이 액세스 로그 버킷 ARN을 참조할 수 있도록 출력 추가 (배달 버킷 정책 적용 이후 생성 보장)
output "access_log_bucket_arn" {
  description = "ARN of the S3 bucket for CloudFront and ALB access logs."
  value       = aws_s3_bucket.access.arn
  depends_on  = [aws_s3_bucket_policy.access]
}

output "cw_archive_bucket_id" {
  description = "S3 bucket that stores exported EKS control-plane and RDS CloudWatch logs. Grafana does not read this bucket."
  value       = aws_s3_bucket.archive.id
}

output "existing_log_split_group_names" {
  value = setintersection(data.aws_cloudwatch_log_groups.log_split.log_group_names, [local.log_split_group_name])
}

output "split_function_name" {
  value = aws_lambda_function.eks_split.function_name
}
output "firehose_names" {
  value = { eks = aws_kinesis_firehose_delivery_stream.eks.name, rds = aws_kinesis_firehose_delivery_stream.rds.name, eks_audit = aws_kinesis_firehose_delivery_stream.eks_audit.name, pgaudit = aws_kinesis_firehose_delivery_stream.pgaudit.name }
}
