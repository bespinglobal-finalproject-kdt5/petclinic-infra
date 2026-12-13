locals {
  management_host_cidr = "${module.seoul_vpc2.management_private_ip}/32"
}

module "rds_cloud_log" {
  source                 = "./RDS-cloud-log"
  db_instance_identifier = "petclinic-db"
  # Proxy 리소스 이름과 같은 문자열이다. 모듈 출력으로 받으면 로그 그룹 의존과 순환이 된다.
  db_proxy_name = "db-proxy"
}

module "seoul_vpc1" {
  was_proxy_secret_name = "petclinic/${var.environment}/db/app"
  source                = "./seoul-vpc1-service"
  availability_zones    = var.availability_zones
  environment           = "prod"
  management_peer_id    = module.connectivity.peering_connection_id
  management_host_cidr  = local.management_host_cidr

  # Azure에서 들어오는 DB 연결은 이 공인 IP를 사용한다. 아래 connectivity 모듈에도 같은 값을 전달한다.
  azure_dr_nat_public_ip      = var.azure_dr_nat_public_ip
  azure_vpn_gateway_public_ip = var.azure_vpn_gateway_public_ip
  # 빌드 서버를 다시 만들면 사설 IP가 바뀔 수 있다. EC2가 받은 주소에 /32를 붙여 DB 접근 범위를 한 대로 좁힌다.
  build_host_cidr = "${module.seoul_vpc2.build_private_ip}/32"
  # DB 삭제 전에 남길 백업 이름은 운영자가 정한다. 이전 백업과 이름이 겹치면 이 입력만 바꿀 수 있다.
  final_snapshot_identifier   = var.final_snapshot_identifier
  db_master_password          = var.db_master_password
  restore_snapshot_identifier = var.restore_snapshot_identifier
  postgresql_log_group_name   = module.rds_cloud_log.postgresql_log_group_name
  upgrade_log_group_name      = module.rds_cloud_log.upgrade_log_group_name
}

module "seoul_vpc2" {
  source            = "./seoul-vpc2-management"
  availability_zone = var.availability_zones[0]
  service_peer_id   = module.connectivity.peering_connection_id
  # 운영 설정에 적어 둔 현재 IP를 서버까지 전달해 Grafana 접속 주소를 유지한다.
  grafana_private_ip       = var.grafana_private_ip
  grafana_admin_password   = var.grafana_admin_password
  grafana_datasources_yaml = module.rds_cloud_log.grafana_datasources_yaml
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
  # [추가] 루트 변수의 Ubuntu AMI를 EKS 모듈에 전달한다.
  ubuntu_eks_ami_id = var.ubuntu_eks_ami_id
}

module "cloudfront" {
  source = "./cloudfront"
  # 기존 사이트의 버킷·방화벽·도메인을 한 세트로 넘긴다. 다른 사이트를 배포할 때 같은 모듈을 재사용할 수 있다.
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
  # [추가] CloudFront Standard Logs v2 적재용 서울 액세스 로그 버킷 ARN 전달
  access_log_bucket_arn = module.audit.access_log_bucket_arn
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

# 서울의 관제 서버가 멈춰도 CloudFront 경보를 별도 리전에서 전달할 수 있게 한다.
module "monitoring" {
  alarm_min_healthy_targets = var.alarm_min_healthy_targets
  alarm_slack_channel       = var.alarm_slack_channel
  alarm_active_target_tag   = var.alarm_active_target_tag
  distribution_id           = module.cloudfront.cloudfront_distribution_id
  edge_enabled              = var.cloudfront_enabled
  spa_function_name         = module.cloudfront.spa_function_name
  grafana_id                = module.seoul_vpc2.grafana_instance_id
  db_id                     = module.seoul_vpc1.db_identifier
  alb_suffix                = module.cloudfront.alb_suffix
  cluster_name              = module.eks.cluster_name
  tunnel1_ip                = module.seoul_vpc1.azure_dr_tunnel1_address
  vpn_enabled               = var.azure_vpn_gateway_public_ip != null
  external_checks           = var.external_checks
  domain                    = var.domain
  nat_ids                   = { service = module.seoul_vpc1.nat_gateway_id, management = module.seoul_vpc2.nat_gateway_id }
  cert_arns                 = { use1 = module.cloudfront.viewer_certificate_arn, seoul = module.cloudfront.alb_certificate_arn }
  log_function              = module.audit.split_function_name
  streams                   = module.audit.firehose_names
  waf_name                  = var.web_acl_name
  waf_rules                 = module.cloudfront.waf_rule_metrics
  source                    = "./monitoring"
  environment               = var.environment
  account_id                = var.aws_account_id
  regions = {
    seoul = var.aws_region
    use1  = local.cloudfront_certificate_region
  }
}

module "dr_activation" {
  source = "./dr-failover/azure-preparation"

  providers = {
    aws = aws.us_east_1
  }

  azure_tenant_id = var.azure_tenant_id
  azure_client_id = var.azure_client_id
  # IAM 실행 역할은 앞단에서 재사용하되, 실행 순서는 Gateway 준비 성공 이후로 연결한다.
  db_failover_state_machine_arn = var.enable_db_dr_failover ? module.db_dr_failover[0].state_machine_arn : null
  db_source_workload_user       = var.db_dr_source_workload_user
  # [변경]: 자식 실행 대신 같은 그래프에서 기존 DB Lambda·실행 정의를 재사용한다.
  db_function_arn        = var.enable_db_dr_failover ? module.db_dr_failover[0].function_arn : null
  db_workflow_definition = var.enable_db_dr_failover ? module.db_dr_failover[0].workflow_definition : null
}
