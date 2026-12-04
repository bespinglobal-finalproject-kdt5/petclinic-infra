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
  type     = string
  default  = "prod"
  nullable = false
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,39}$", var.environment))
    error_message = "Use a single environment name of up to 40 lowercase letters, digits or hyphens."
  }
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

variable "team_plan_user_arns" {
  description = "이 계정에서 PROD 서비스 state를 읽고 plan을 실행할 팀원의 IAM 사용자 ARN 목록."
  type        = set(string)
  nullable    = false
  validation {
    condition = length(var.team_plan_user_arns) > 0 && alltrue([
      for arn in var.team_plan_user_arns : can(regex("^arn:aws:iam::${var.aws_account_id}:user/[A-Za-z0-9+=,.@_/-]+$", arn))
    ])
    error_message = "대상 AWS 계정에 존재하는 IAM 사용자의 전체 ARN을 한 개 이상 지정하세요."
  }
}

variable "web_deploy_identity" {
  description = "Optional web deployment role to create in a new account. Leave null for an externally managed existing role."
  type = object({
    name         = string
    oidc_subject = string
  })
  default = null
}
