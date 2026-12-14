variable "environment" {
  description = "Environment segment of the Kubernetes SSM path. Match the bootstrap environment."
  type        = string
  default     = "prod"
  nullable    = false
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,39}$", var.environment))
    error_message = "Use a single environment name of up to 40 lowercase letters, digits or hyphens."
  }
}

variable "kubernetes_deploy_reader_role_name" {
  description = "Existing IAM role used by the Kubernetes deployment job to read this environment's SSM settings."
  type        = string
  default     = null
}

locals {
  kubernetes_parameter_path = "/petclinic/${var.environment}/kubernetes"
  kubernetes_parameters = {
    "aws/account-id"            = local.kubernetes_deploy.account_id
    "aws/region"                = local.kubernetes_deploy.region
    "eks/cluster-name"          = local.kubernetes_deploy.cluster_name
    "network/vpc-id"            = local.kubernetes_deploy.vpc_id
    "gateway/subnet-ids"        = join(",", local.kubernetes_deploy.subnet_ids)
    "gateway/prefix-list-id"    = local.kubernetes_deploy.prefix_list
    "gateway/certificate-arn"   = local.kubernetes_deploy.certificate_arn
    "gateway/access-log-bucket" = module.audit.access_log_bucket_id
    "controllers/lbc-role-arn"  = local.kubernetes_deploy.lbc_role
    "controllers/ca-role-arn"   = local.kubernetes_deploy.ca_role
    "management/instance-id"    = module.seoul_vpc2.management_instance_id
    "db/host"                   = local.kubernetes_deploy.db.host
    "db/port"                   = tostring(local.kubernetes_deploy.db.port)
    "db/name"                   = local.kubernetes_deploy.db.name
    "db/proxy-host"             = module.seoul_vpc1.db_proxy_endpoint
    "db/proxy-user"             = module.seoul_vpc1.db_proxy_username
    "workloads/was-role-arn"    = module.eks.was_proxy_role_arn
  }
}

# 이름은 고정하고 값은 현재 AWS 자원에서 읽어 재구축 후에도 같은 경로를 사용한다.
resource "aws_ssm_parameter" "kubernetes" {
  for_each = local.kubernetes_parameters
  name     = "${local.kubernetes_parameter_path}/${each.key}"
  type     = each.key == "gateway/subnet-ids" ? "StringList" : "String"
  value    = each.value
}

resource "aws_iam_role_policy" "kubernetes_parameters" {
  count = var.kubernetes_deploy_reader_role_name == null ? 0 : 1
  name  = "petclinic-${var.environment}-kubernetes-parameters"
  role  = var.kubernetes_deploy_reader_role_name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
      Resource = [
        "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${local.kubernetes_parameter_path}",
        "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${local.kubernetes_parameter_path}/*"
      ]
    }]
  })
}
