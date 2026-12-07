variable "aws_region" {
  type = string
}

variable "aws_account_id" {
  type = string
}

variable "service_vpc_id" {
  type = string
}

variable "app_subnet_ids_by_name" {
  description = "Service VPC subnet IDs keyed by app_1 and app_2."
  type        = object({ app_1 = string, app_2 = string })
}

variable "cluster_admins" {
  description = "Principal ARNs keyed by stable ARNs known before IAM role creation."
  type        = map(string)
}

variable "cluster_name" {
  type = string
}

variable "kubernetes_version" {
  type = string
}

variable "node_instance_type" {
  type = string
}

variable "node_scaling" {
  type = object({ min = number, desired = number, max = number })
}

variable "node_release_version" {
  type = string
}

variable "addon_versions" {
  type = map(string)
}

# [추가] 운영 tfvars.json에서 승인한 Ubuntu EKS AMI ID를 받는다.
variable "ubuntu_eks_ami_id" {
  description = "Reviewed Canonical Ubuntu 24.04 EKS AMD64 AMI ID."
  type        = string
}