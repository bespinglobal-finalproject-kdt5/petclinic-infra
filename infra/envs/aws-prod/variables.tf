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

# 기존 서버의 주소를 유지해야 하면 명시한다. 새 서버에서 null을 넘기면 AWS가 서브넷에서 빈 주소를 고른다.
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
  default     = null
}

variable "existing_zone_id" {
  description = "Set only to adopt an existing public hosted zone not yet tracked in this state."
  type        = string
  default     = null
}
variable "domain" {
  type        = string
  nullable    = false
  description = "Public DNS name for this installation."
}

# 정적 파일을 어디에 저장할지는 고객마다 다르므로 루트에서 이름을 한 번 정해 CloudFront 모듈에 넘긴다.
variable "static_bucket_name" {
  type        = string
  nullable    = false
  description = "Globally unique static asset bucket. Preserve the current bucket on adoption."
}

# 기존 방화벽을 관리할 때는 현재 이름을 입력한다. 모듈 안에 특정 고객의 방화벽 이름을 남길 필요가 없다.
variable "web_acl_name" {
  type        = string
  nullable    = false
  description = "Physical name and metric name of the CloudFront web ACL."
}

# RDS는 같은 이름으로 최종 백업을 두 번 만들 수 없다. 삭제할 때 아직 쓰지 않은 이름을 지정할 수 있게 한다.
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

# Azure DR의 출발지 주소 하나를 두 보안 규칙에 전달한다. 잘못된 IPv4 형식은 배포 전에 걸러낸다.
variable "azure_dr_nat_public_ip" {
  description = "Public IPv4 address of the approved Azure DR peer for both existing ingress rules."
  type        = string
  nullable    = false
  validation {
    condition     = can(cidrnetmask("${var.azure_dr_nat_public_ip}/32"))
    error_message = "Supply the Azure DR NAT IPv4 address."
  }
}

variable "ubuntu_eks_ami_id" {
  description = "Reviewed Canonical Ubuntu 24.04 EKS AMD64 AMI ID."
  type        = string
}

# Azure VPN Gateway 공인 IP. null이면 VGW와 VPN Connection을 만들지 않는다.
# NLB 구독이 쓰는 NAT 공인 IP와 다른 주소다.
variable "azure_vpn_gateway_public_ip" {
  type    = string
  default = null
  validation {
    condition     = var.azure_vpn_gateway_public_ip == null || can(cidrnetmask("${var.azure_vpn_gateway_public_ip}/32"))
    error_message = "Azure VPN Gateway 공인 IP는 IPv4 주소이거나 비운다."
  }
}

variable "alarm_slack_channel" {
  description = "워크스페이스를 승인한 환경만 Slack 채널을 연결한다."
  type        = object({ workspace_id = string, channel_id = string })
  default     = null
}

variable "alarm_active_target_tag" {
  description = "실제 트래픽을 받는 대상 그룹의 Gateway API resource 태그. Blue/Green 전환 때 함께 변경한다."
  type        = string
  default     = null
}

variable "external_checks" {
  description = "외부에서 개인정보 없이 확인할 공개 경로와 정상 문구. API는 DB가 실패하면 비정상 응답을 주는 경로만 추가한다."
  type        = map(object({ path = string, marker = string }))
  default     = {}
  validation {
    condition     = alltrue([for k, v in var.external_checks : contains(["web", "api"], k) && startswith(v.path, "/") && length(trimspace(v.marker)) > 0 && length(v.marker) <= 255])
    error_message = "web 또는 api 키, 슬래시로 시작하는 경로, 1~255자의 고유 문구가 필요합니다."
  }
}

variable "alarm_min_healthy_targets" {
  description = "활성 ALB 대상 그룹에서 유지해야 할 최소 정상 대상 수. PROD는 HPA 최소 파드 수와 맞춘다."
  type        = number
  default     = 1
  validation {
    condition     = var.alarm_min_healthy_targets >= 1 && floor(var.alarm_min_healthy_targets) == var.alarm_min_healthy_targets
    error_message = "정상 대상 최소 개수는 1 이상의 정수여야 합니다."
  }
}

variable "azure_tenant_id" {
  description = "Azure DR 실행용 Entra 앱의 Tenant ID"
  type        = string
}

variable "azure_client_id" {
  description = "Azure DR 실행용 Entra 앱의 Application (client) ID"
  type        = string
}