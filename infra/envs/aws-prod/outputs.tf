output "service_vpc_id" {
  value = module.seoul_vpc1.service_vpc_id
}

output "management_vpc_id" {
  description = "Seoul management VPC 2."
  value       = module.seoul_vpc2.management_vpc_id
}

output "app_subnet_ids" {
  value = module.seoul_vpc1.app_subnet_ids
}

output "db_subnet_ids" {
  value = module.seoul_vpc1.db_subnet_ids
}

output "public_subnet_ids" {
  value = module.seoul_vpc1.public_subnet_ids
}

# Azure Local Network Gateway에 적는 1번 터널 바깥 주소. VPN을 만들기 전에는 null이다.
output "azure_dr_tunnel1_address" {
  value = module.seoul_vpc1.azure_dr_tunnel1_address
}

output "management_subnet_id" {
  description = "Private subnet for the Seoul management host and SSM endpoints."
  value       = module.seoul_vpc2.management_subnet_id
}

output "public_url" {
  value = module.cloudfront.public_url
}

output "cloudfront_distribution_id" {
  value = module.cloudfront.cloudfront_distribution_id
}

output "cloudfront_domain_name" {
  value = module.cloudfront.cloudfront_domain_name
}

output "cloudfront_origin_prefix_list_id" {
  value = module.cloudfront.cloudfront_origin_prefix_list_id
}

output "static_bucket_name" {
  value = module.cloudfront.static_bucket_name
}

output "internal_alb_dns_name" {
  description = "Private ALB selected as the CloudFront origin when eks_alb_arn is set."
  value       = module.cloudfront.internal_alb_dns_name
}

output "seoul_alb_certificate_arn" {
  description = "Validated Seoul ACM certificate for the EKS-managed ALB HTTPS listener."
  value       = module.cloudfront.alb_certificate_arn
}

output "management_public_subnet_id" {
  value = module.seoul_vpc2.management_public_subnet_id
}

output "build_instance_id" {
  description = "Seoul build EC2 target for Systems Manager Session Manager."
  value       = module.seoul_vpc2.build_instance_id
}

output "management_instance_id" {
  description = "Private Seoul management EC2 target for Session Manager."
  value       = module.seoul_vpc2.management_instance_id
}

output "cloudtrail_arn" {
  description = "Account management-event trail. Delivery is S3; CloudWatch Logs is unused."
  value       = module.audit.cloudtrail_arn
}

output "cloudtrail_bucket_id" {
  description = "S3 bucket for CloudTrail console and API audit logs."
  value       = module.audit.cloudtrail_bucket_id
}

output "access_log_bucket_id" {
  description = "S3 bucket for CloudFront and ALB access logs. Delivery is not enabled yet."
  value       = module.audit.access_log_bucket_id
}

output "cw_archive_bucket_id" {
  description = "S3 archive for EKS control-plane and RDS logs exported from CloudWatch Logs."
  value       = module.audit.cw_archive_bucket_id
}

output "grafana_instance_id" {
  description = "Private Seoul Grafana EC2 target for Session Manager."
  value       = module.seoul_vpc2.grafana_instance_id
}

output "eks_manual_values" {
  value = {
    cluster_name             = module.eks.cluster_name
    service_vpc              = module.seoul_vpc1.service_vpc_id
    app_subnets              = module.seoul_vpc1.app_subnet_ids
    public_subnets           = module.seoul_vpc1.public_subnet_ids
    management_nat_public_ip = module.seoul_vpc2.management_nat_public_ip
    management_instance      = module.seoul_vpc2.management_instance_id
    management_ip            = module.seoul_vpc2.management_private_ip
    management_role          = module.seoul_vpc2.management_role_arn
    lbc_role                 = module.eks.lbc_role_arn
    ca_role                  = module.eks.ca_role_arn
  }
}

locals {
  kubernetes_deploy = {
    account_id      = var.aws_account_id
    region          = var.aws_region
    cluster_name    = module.eks.cluster_name
    vpc_id          = module.seoul_vpc1.service_vpc_id
    subnet_ids      = module.seoul_vpc1.app_subnet_ids
    lbc_role        = module.eks.lbc_role_arn
    ca_role         = module.eks.ca_role_arn
    prefix_list     = module.cloudfront.cloudfront_origin_prefix_list_id
    certificate_arn = module.cloudfront.alb_certificate_arn
    db              = module.seoul_vpc1.db_connection
  }
}
output "kubernetes_deploy" {
  value = local.kubernetes_deploy
}

locals {
  # 운영자가 재구축 후 웹 파일을 올릴 버킷과 캐시를 갱신할 CloudFront ID를 한 번에 확인한다.
  web_deploy = {
    account_id      = var.aws_account_id
    region          = var.aws_region
    bucket          = module.cloudfront.static_bucket_name
    distribution_id = module.cloudfront.cloudfront_distribution_id
    domain          = var.domain
    cluster_name    = var.cluster_name
  }
}

output "web_deploy" { value = local.web_deploy }

# 주소를 자동 할당한 환경에서도 EC2에 실제로 붙은 Grafana 접속 주소를 확인할 수 있다.
output "grafana_private_ip" { value = module.seoul_vpc2.grafana_private_ip }
# RDS를 복원한 뒤 접속에 쓸 호스트·포트·DB 이름을 함께 확인한다. 비밀번호는 이 출력에 포함하지 않는다.
output "db_connection" { value = module.seoul_vpc1.db_connection }

output "dr_activation_state_machine_arn" {
  description = "DR 선언 후 담당자가 시작할 버지니아 Step Functions ARN"
  value       = module.dr_activation.state_machine_arn
}