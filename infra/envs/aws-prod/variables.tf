variable "aws_account_id" {
  description = "Actual 12-digit target AWS account ID, confirmed by the operator."
  type        = string
  nullable    = false
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Supply the target AWS account ID as a 12-digit string."
  }
}

variable "aws_region" {
  description = "Target AWS region confirmed by the operator."
  type        = string
  nullable    = false
  validation {
    condition     = var.aws_region == "ap-northeast-2"
    error_message = "The production origin must be in Seoul (ap-northeast-2)."
  }
}

variable "availability_zones" {
  description = "Two distinct standard AZ names confirmed for the target account and region. Order determines subnet placement; management uses the first."
  type        = list(string)
  nullable    = false
  validation {
    condition = (
      length(var.availability_zones) == 2 && length(distinct(var.availability_zones)) == 2 &&
      alltrue([for az in var.availability_zones : try(startswith(az, var.aws_region) && can(regex("^[a-z]$", trimprefix(az, var.aws_region))), false)])
    )
    error_message = "Supply exactly two distinct AZ names consisting of aws_region and one lowercase letter."
  }
}

variable "cloudfront_enabled" {
  description = "Serve production traffic through the existing internal ALB. Set false to bootstrap before the ALB is ready."
  type        = bool
  default     = true
  nullable    = false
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

# 부모와 하위 모듈의 variables.tf에 각각 선언
variable "db_master_password" {
  type      = string
  sensitive = true
  default   = "123456789"
}

variable "grafana_private_ip" {
  description = "Primary private IPv4 address for Grafana in the management subnet."
  type        = string
  default     = null
}

variable "grafana_admin_password" {
  type      = string
  sensitive = true
}

variable "cluster_name" {
  type    = string
  default = "petclinic-prod-eks"
}

variable "kubernetes_version" {
  type    = string
  default = "1.36"
  validation {
    condition     = var.kubernetes_version == "1.36"
    error_message = "Review all component versions together before changing the baseline."
  }
}

variable "admin_principal_arns" {
  description = "IAM principal ARNs for additional EKS administrators. The management EC2 role is added by the root."
  type        = set(string)
  nullable    = false
}

variable "node_instance_type" {
  type    = string
  default = "t3.medium"
}

variable "node_scaling" {
  type    = object({ min = number, desired = number, max = number })
  default = { min = 2, desired = 2, max = 4 }
  validation {
    condition     = var.node_scaling.min >= 1 && var.node_scaling.min <= var.node_scaling.desired && var.node_scaling.desired <= var.node_scaling.max && alltrue([for n in [var.node_scaling.min, var.node_scaling.desired, var.node_scaling.max] : floor(n) == n])
    error_message = "Use integers satisfying 1 <= min <= desired <= max."
  }
}

variable "node_release_version" {
  type = string
}

variable "addon_versions" {
  type = map(string)
  validation {
    condition     = alltrue([for name in ["vpc-cni", "coredns", "kube-proxy", "metrics-server"] : contains(keys(var.addon_versions), name)])
    error_message = "Supply all four compatible addon versions."
  }
}

variable "restore_snapshot_identifier" {
  description = "Manual RDS snapshot ARN used only when creating a missing DB during recovery."
  type        = string
  default     = null
}

variable "existing_waf_import_id" {
  description = "Existing production ACL to adopt. Use null when the recovery account has lost the ACL."
  type        = string
  default     = "6585351e-6d4d-43a8-9191-ea132bbbcbbb/CreatedByCloudFront-39992858/CLOUDFRONT@us-east-1"
}

variable "domain" {
  type        = string
  nullable    = false
  description = "Pre-delegated public DNS name for this installation."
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

variable "final_snapshot_identifier" {
  description = "Unused final RDS snapshot name reserved for this rebuild generation."
  type        = string
  nullable    = false
  validation {
    # 백업 이름은 영문 소문자로 시작하고 연속 하이픈으로 구분하지 않는다.
    condition     = can(regex("^[a-z][a-z0-9-]{0,253}[a-z0-9]$", var.final_snapshot_identifier)) && !strcontains(var.final_snapshot_identifier, "--")
    error_message = "Use 2 to 255 lowercase letters, digits and single internal hyphens; start with a letter."
  }
}

variable "azure_dr_nat_public_ip" {
  description = "Public IPv4 address of the approved Azure DR peer for both existing ingress rules."
  type        = string
  nullable    = false
  validation {
    condition     = can(cidrnetmask("${var.azure_dr_nat_public_ip}/32"))
    error_message = "Supply the Azure DR NAT IPv4 address."
  }
}

variable "web_deploy_role_name" {
  description = "Existing GitHub OIDC role name. Set to grant APP its upload and configuration-read permissions."
  type        = string
  default     = null
}
