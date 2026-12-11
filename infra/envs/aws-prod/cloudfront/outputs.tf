output "public_url" {
  value = "https://${aws_route53_record.viewer["A"].fqdn}"
}

output "cloudfront_distribution_id" {
  value = aws_cloudfront_distribution.edge.id
}

output "cloudfront_domain_name" {
  value = aws_cloudfront_distribution.edge.domain_name
}

output "static_bucket_name" {
  value = aws_s3_bucket.static.bucket
}

output "internal_alb_dns_name" {
  description = "DNS name of the configured EKS-managed ALB."
  value       = local.alb_dns_name
}

output "alb_certificate_arn" {
  description = "Validated regional certificate for the internal HTTPS listener."
  value       = aws_acm_certificate_validation.alb.certificate_arn
}

output "cloudfront_origin_prefix_list_id" {
  value = data.aws_ec2_managed_prefix_list.cloudfront_origin.id
}

output "spa_function_name" {
  value = aws_cloudfront_function.spa_rewrite.name
}
output "alb_suffix" {
  value = try(data.aws_lb.eks[0].arn_suffix, null)
}

output "viewer_certificate_arn" {
  value = aws_acm_certificate_validation.viewer.certificate_arn
}
output "waf_rule_metrics" {
  value = { for name in keys(local.monitored_waf_groups) : "AWS-${name}" => "AWS-${name}" }
}

# [변경] : 운영에서 실제 관리하는 공개 존을 DR 자동화에 전달해 같은 이름의 다른 존을 선택하지 않는다.
output "public_zone_id" {
  value = aws_route53_zone.delegated.zone_id
}
