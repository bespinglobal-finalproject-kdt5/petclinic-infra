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

variable "static_bucket_name" {
  type        = string
  nullable    = false
  description = "Globally unique static asset bucket. Preserve the current bucket on adoption."
}

variable "web_acl_name" {
  type        = string
  nullable    = false
  description = "Physical name and metric name of the CloudFront web ACL."
}
