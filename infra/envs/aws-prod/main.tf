locals {
  management_host_cidr = "${module.seoul_vpc2.management_private_ip}/32"
}

module "rds_cloud_log" {
  source                 = "./RDS-cloud-log"
  db_instance_identifier = "petclinic-db"
}

module "seoul_vpc1" {
  source                          = "./seoul-vpc1-service"
  availability_zones              = var.availability_zones
  environment                     = "prod"
  azure_dr_static_eip_allocations = var.azure_dr_static_eip_allocations
  management_peer_id              = module.connectivity.peering_connection_id
  management_host_cidr            = local.management_host_cidr

  azure_dr_nat_public_ip      = var.azure_dr_nat_public_ip
  build_host_cidr             = "${module.seoul_vpc2.build_private_ip}/32"
  final_snapshot_identifier   = var.final_snapshot_identifier
  db_master_password          = var.db_master_password
  restore_snapshot_identifier = var.restore_snapshot_identifier
  postgresql_log_group_name   = module.rds_cloud_log.postgresql_log_group_name
  upgrade_log_group_name      = module.rds_cloud_log.upgrade_log_group_name
}

module "seoul_vpc2" {
  source                 = "./seoul-vpc2-management"
  db_1_cidr              = module.seoul_vpc1.db_1_cidr
  db_2_cidr              = module.seoul_vpc1.db_2_cidr
  availability_zone      = var.availability_zones[0]
  service_peer_id        = module.connectivity.peering_connection_id
  grafana_private_ip     = var.grafana_private_ip
  grafana_admin_password = var.grafana_admin_password
}

module "eks" {
  source                 = "./eks"
  aws_region             = var.aws_region
  aws_account_id         = var.aws_account_id
  service_vpc_id         = module.seoul_vpc1.service_vpc_id
  app_subnet_ids_by_name = module.seoul_vpc1.app_subnet_ids_by_name
  cluster_admins         = local.cluster_admins
  cluster_name           = var.cluster_name
  kubernetes_version     = var.kubernetes_version
  node_instance_type     = var.node_instance_type
  node_scaling           = var.node_scaling
  node_release_version   = var.node_release_version
  addon_versions         = var.addon_versions
}

module "cloudfront" {
  source               = "./cloudfront"
  static_bucket_name   = var.static_bucket_name
  web_acl_name         = var.web_acl_name
  certificate_region   = local.cloudfront_certificate_region
  domain               = var.domain
  vpc_id               = module.seoul_vpc1.service_vpc_id
  eks_alb_arn          = var.eks_alb_arn
  gateway_cluster_name = var.cluster_name
  cloudfront_enabled   = var.cloudfront_enabled
  serve_static_from_s3 = var.serve_static_from_s3
  # [추가] Step 1 업로드 완료 후 true로 전환
  serve_spa_from_s3 = var.serve_spa_from_s3
}

module "audit" {
  source             = "./S3"                              # CloudTrail, 액세스 로그, CloudWatch 보관 버킷.
  eks_log_group_name = module.eks.cluster_log_group_name   # EKS api·audit·authenticator 로그 그룹.
  grafana_role_name  = module.seoul_vpc2.grafana_role_name # 관리 VPC Grafana EC2 역할.
  rds_log_group_name = module.rds_cloud_log.postgresql_log_group_name
}

module "connectivity" {
  source                       = "./connectivity"
  management_vpc_id            = module.seoul_vpc2.management_vpc_id
  service_vpc_id               = module.seoul_vpc1.service_vpc_id
  management_security_group_id = module.seoul_vpc2.management_security_group_id
  rds_security_group_id        = module.seoul_vpc1.rds_security_group_id
  eks_security_group_id        = module.eks.cluster_security_group_id
  management_host_cidr         = local.management_host_cidr
  azure_dr_nat_public_ip       = var.azure_dr_nat_public_ip
}
