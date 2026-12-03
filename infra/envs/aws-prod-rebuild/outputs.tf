output "eks_manual_values" {
  value = {
    cluster_name             = module.eks.cluster_name
    service_vpc              = var.retained.service_vpc_id
    app_subnets              = [var.retained.app_subnets.app_1, var.retained.app_subnets.app_2]
    public_subnets           = var.retained.public_subnets
    management_nat_public_ip = var.retained.management_nat_public_ip
    management_instance      = var.retained.management_instance
    management_ip            = var.retained.management_ip
    management_role          = var.retained.management_role
    lbc_role                 = module.eks.lbc_role_arn
    ca_role                  = module.eks.ca_role_arn
  }
}

# 클러스터를 다시 만들면 서브넷 ID나 인증서 ARN이 달라질 수 있다. KUBER 배포 설정을 만들 때 이 출력에서 한 번에 읽는다.
output "kubernetes_deploy" {
  value = {
    account_id      = var.aws_account_id
    region          = var.aws_region
    cluster_name    = module.eks.cluster_name
    vpc_id          = var.retained.service_vpc_id
    subnet_ids      = [var.retained.app_subnets.app_1, var.retained.app_subnets.app_2]
    lbc_role        = module.eks.lbc_role_arn
    ca_role         = module.eks.ca_role_arn
    prefix_list     = var.retained.prefix_list
    certificate_arn = var.retained.certificate_arn
    db              = var.retained.db
  }
}

output "build_instance_id" { value = aws_instance.build.id }
