locals {
  cluster_admins = merge({ for arn in var.admin_principal_arns : arn => arn }, { (var.retained.management_role) = var.retained.management_role })
}
module "eks" {
  source                 = "./eks"
  aws_region             = var.aws_region
  aws_account_id         = var.aws_account_id
  service_vpc_id         = var.retained.service_vpc_id
  app_subnet_ids_by_name = var.retained.app_subnets
  cluster_admins         = local.cluster_admins
  cluster_name           = var.cluster_name
  kubernetes_version     = var.kubernetes_version
  node_instance_type     = var.node_instance_type
  node_scaling           = var.node_scaling
  node_release_version   = var.node_release_version
  addon_versions         = var.addon_versions
}

module "connectivity" {
  source                = "./connectivity"
  rds_security_group_id = var.retained.rds_security_group_id
  eks_security_group_id = module.eks.cluster_security_group_id
  management_host_cidr  = "${var.retained.management_ip}/32"
}
