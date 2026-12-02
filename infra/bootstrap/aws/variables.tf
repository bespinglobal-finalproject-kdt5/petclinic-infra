variable "aws_account_id" {
  type        = string
  description = "Deployment account ID. The AWS provider rejects credentials from any other account."
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Supply a 12-digit AWS account ID."
  }
}

variable "state_bucket_name" {
  type        = string
  description = "Globally unique name of the S3 backend bucket for this account."
}

variable "aws_region" {
  type    = string
  default = "ap-northeast-2"
}

variable "environment" {
  type    = string
  default = "prod"
}

variable "static_bucket_name" {
  type        = string
  description = "S3 static bucket that Terraform Plan may inspect."
  default     = "petclinic-prod-static"
}

variable "web_acl_name" {
  type        = string
  description = "Name of the CloudFront web ACL managed by the workload."
  default     = "CreatedByCloudFront-39992858"
}

variable "distribution_id" {
  type        = string
  description = "Set the CloudFront ID after creating the distribution to grant GetDistribution only on that distribution."
  default     = null
  validation {
    condition     = var.distribution_id == null || can(regex("^[A-Z0-9]+$", var.distribution_id))
    error_message = "Use a CloudFront distribution ID."
  }
}

variable "web_deploy_role_arn" {
  description = "Optional exact role ARN for reading the APP deployment role's inline policy during PR plans."
  type        = string
  default     = null
  validation {
    condition     = var.web_deploy_role_arn == null ? true : startswith(var.web_deploy_role_arn, "arn:aws:iam::${var.aws_account_id}:role/")
    error_message = "Supply an IAM role ARN from this deployment account."
  }
}
