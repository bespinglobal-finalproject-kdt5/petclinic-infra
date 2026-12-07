variable "domain" {
  type = string
}

variable "certificate_region" {
  description = "ACM region for the CloudFront viewer certificate."
  type        = string
}

variable "vpc_id" {
  type = string
}

variable "cloudfront_enabled" {
  description = "Serve traffic through the distribution using the configured internal ALB."
  type        = bool
  default     = false
  nullable    = false

  validation {
    condition     = !var.cloudfront_enabled || var.eks_alb_arn != null || var.gateway_cluster_name != null
    error_message = "Set eks_alb_arn before enabling the CloudFront distribution."
  }
}

variable "serve_static_from_s3" {
  description = "Route static asset paths to S3 after the deployed web release's assets have been uploaded and verified."
  type        = bool
  default     = false
  nullable    = false
}

variable "serve_spa_from_s3" {
  description = "Serve the Angular SPA entry (index.html and client routes) from S3 via CloudFront Function instead of the EKS web pods."
  type        = bool
  default     = false
  nullable    = false
}

variable "eks_alb_arn" {
  description = "ARN of the EKS-managed internal ALB used to provision the CloudFront VPC origin."
  type        = string
  default     = null
}

variable "gateway_cluster_name" {
  description = "Look up the active Gateway by controller tags when serving traffic; the ARN remains usable for offline staging."
  type        = string
  default     = null
}

# 기존 PROD는 현재 파일이 들어 있는 버킷 이름을 넘기고, 새 계정은 사용할 수 있는 이름을 고른다.
variable "static_bucket_name" {
  type        = string
  nullable    = false
  description = "Globally unique static asset bucket. Preserve the current bucket on adoption."
}

# 기존 방화벽에는 AWS 콘솔에서 붙인 이름이 있다. 그 이름을 입력으로 받으면 고객마다 모듈을 고칠 필요가 없다.
variable "web_acl_name" {
  type        = string
  nullable    = false
  description = "Physical name and metric name of the CloudFront web ACL."
}

# CloudFront Standard Logs v2와 WAF 원문(Firehose → waf/)을 적재할 S3 버킷 ARN (S3/access.tf 버킷)
variable "access_log_bucket_arn" {
  type        = string
  nullable    = false
  description = "ARN of the Seoul access-log bucket for CloudFront Standard Logs v2 and WAF Firehose."
}

