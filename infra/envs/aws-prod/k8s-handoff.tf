# [신규] infra/envs/aws-prod/k8s-handoff.tf
# Terraform 레포와 분리된 Kubernetes 레포(관리 서버)가 참조할 인프라 출력값 계약(Contract)
locals {
  k8s_handoff_params = {
    cluster_name              = module.eks.cluster_name
    service_vpc_id            = module.seoul_vpc1.service_vpc_id
    app_subnet_2a             = module.seoul_vpc1.app_subnet_ids[0]
    app_subnet_2c             = module.seoul_vpc1.app_subnet_ids[1]
    seoul_alb_certificate_arn = module.cloudfront.alb_certificate_arn
    lbc_role_arn              = module.eks.lbc_role_arn
    ca_role_arn               = module.eks.ca_role_arn
    rds_endpoint              = module.seoul_vpc1.rds_endpoint
    # GitHub Actions(CD)가 관리 EC2 재생성 시에도 하드코딩 없이 원격 실행할 수 있도록 함께 저장
    management_instance_id    = module.seoul_vpc2.management_instance_id
  }
}

# Standard String 파라미터는 무료이며, overwrite = true 로 재구축 시 자동 덮어쓰기 지원
resource "aws_ssm_parameter" "k8s_handoff" {
  for_each  = local.k8s_handoff_params
  name      = "/petclinic/prod/k8s/${each.key}"
  type      = "String"
  value     = each.value
  overwrite = true

  tags = {
    project     = "petclinic"
    environment = "prod"
    component   = "eks"
    Name        = "petclinic-prod-k8s-${each.key}"
  }
}