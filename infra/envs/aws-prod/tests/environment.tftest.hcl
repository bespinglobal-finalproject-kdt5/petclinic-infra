mock_provider "aws" {
  source = "./tests/mocks"
}

mock_provider "tls" {}

override_resource {
  target          = module.seoul_vpc1.aws_vpc.service
  override_during = plan
  values          = { id = "vpc-00000000000000001" }
}

override_data {
  target = module.eks.data.aws_vpc.service
  values = { enable_dns_support = true, enable_dns_hostnames = true }
}

override_data {
  target = module.eks.data.aws_subnet.private["app_1"]
  values = { vpc_id = "vpc-00000000000000001", availability_zone = "ap-northeast-2a" }
}

override_data {
  target = module.eks.data.aws_subnet.private["app_2"]
  values = { vpc_id = "vpc-00000000000000001", availability_zone = "ap-northeast-2c" }
}

mock_provider "aws" {
  alias  = "us_east_1"
  source = "./tests/mocks"
}

# Terraform mock providers cannot import an existing zone. Live plans verify its ID.
override_resource {
  target = module.cloudfront.aws_route53_zone.delegated
  values = { zone_id = "ZMOCKPUBLIC" }
}

# The console ACL is imported in production. The mock provider cannot import it.
override_resource {
  target = module.cloudfront.aws_wafv2_web_acl.edge
}

# Synthetic account and Seoul AZs for mock plans only.
variables {
  # 운영 설정이 바뀌어도 같은 조건을 검증할 수 있도록 테스트용 사이트 값을 여기서 정한다.
  domain                    = "mission-critical.site"
  azure_dr_nat_public_ip    = "192.0.2.17"
  web_acl_name              = "test-edge"
  static_bucket_name        = "petclinic-prod-static"
  final_snapshot_identifier = "petclinic-final-test"
  grafana_admin_password    = "mock-only-grafana-password"
  aws_account_id            = "123456789012"
  eks_alb_arn               = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:loadbalancer/app/example/0123456789abcdef"
  aws_region                = "ap-northeast-2"
  availability_zones        = ["ap-northeast-2a", "ap-northeast-2c"]
  # Test fixtures only. Deployment versions are operator inputs.
  node_release_version = "1.36.0-20260101"
  admin_principal_arns = ["arn:aws:iam::123456789012:role/mock-eks-admin"]
  addon_versions = {
    vpc-cni        = "v1.0.0-eksbuild.1"
    coredns        = "v1.0.0-eksbuild.1"
    kube-proxy     = "v1.36.0-eksbuild.1"
    metrics-server = "v0.1.0-eksbuild.1"
  }
}

run "seoul_management_outputs" {
  command = plan

  assert {
    condition     = output.azure_dr_static_nlb_dns == null
    error_message = "The parallel Azure DR endpoint must be opt-in."
  }

  override_resource {
    target          = module.seoul_vpc2.module.server.aws_instance.management
    override_during = plan
    values          = { private_ip = "10.20.0.19" }
  }

  assert {
    condition     = local.management_host_cidr == "10.20.0.19/32"
    error_message = "Scope the management network rules and DB return route to the management EC2 address."
  }

  assert {
    condition = (
      output.service_vpc_id == module.seoul_vpc1.service_vpc_id && output.management_vpc_id == module.seoul_vpc2.management_vpc_id &&
      output.management_subnet_id == module.seoul_vpc2.management_subnet_id &&
      output.app_subnet_ids == module.seoul_vpc1.app_subnet_ids && output.db_subnet_ids == module.seoul_vpc1.db_subnet_ids &&
      output.public_subnet_ids == module.seoul_vpc1.public_subnet_ids &&
      output.management_public_subnet_id == module.seoul_vpc2.management_public_subnet_id
    )
    error_message = "The production root must expose the service and management network outputs without reordering."
  }
}

run "plan_eks_before_subnet_ids_and_role_arn_are_assigned" {
  command = plan

  override_resource {
    target          = module.seoul_vpc1.aws_subnet.service
    override_during = apply
  }

  assert {
    condition = (
      module.eks.cluster_name == var.cluster_name &&
      toset(keys(local.cluster_admins)) == setunion(var.admin_principal_arns, ["arn:aws:iam::123456789012:role/petclinic-prod-management-ssm"])
    )
    error_message = "A new environment must plan both app subnet lookups and the intended private-cluster access entries."
  }
}

run "reject_bad_account" {
  command = plan
  variables { aws_account_id = "12345678901x" }
  expect_failures = [var.aws_account_id]
}

run "reject_bad_region" {
  command = plan
  variables { aws_region = "Seoul" }
  expect_failures = [var.aws_region]
}

run "reject_duplicate_zones" {
  command = plan
  variables { availability_zones = ["ap-northeast-2a", "ap-northeast-2a"] }
  expect_failures = [var.availability_zones]
}

run "reject_single_zone" {
  command = plan
  variables { availability_zones = ["ap-northeast-2a"] }
  expect_failures = [var.availability_zones]
}

run "reject_wrong_region_zone" {
  command = plan
  variables { availability_zones = ["ap-northeast-2a", "ap-northeast-99c"] }
  expect_failures = [var.availability_zones]
}

run "public_edge" {
  command = plan
  assert {
    condition = (
      var.cloudfront_enabled && !var.serve_static_from_s3 &&
      var.existing_zone_id == null && var.existing_waf_import_id == null &&
      output.cloudfront_origin_prefix_list_id == module.cloudfront.cloudfront_origin_prefix_list_id &&
      output.public_url == module.cloudfront.public_url && output.cloudfront_domain_name == module.cloudfront.cloudfront_domain_name &&
      output.cloudfront_distribution_id == module.cloudfront.cloudfront_distribution_id &&
      output.static_bucket_name == module.cloudfront.static_bucket_name
    )
    error_message = "Production must enable CloudFront by default and expose the distribution endpoints for the existing public zone."
  }
}

run "seoul_certificate_before_eks_origin" {
  command = plan

  variables {
    cloudfront_enabled = false
    eks_alb_arn        = null
  }

  override_resource {
    target          = module.cloudfront.aws_acm_certificate.alb
    override_during = plan
    values          = { arn = "arn:aws:acm:ap-northeast-2:123456789012:certificate/00000000-0000-4000-8000-000000000003" }
  }

  assert {
    condition = (
      output.seoul_alb_certificate_arn == "arn:aws:acm:ap-northeast-2:123456789012:certificate/00000000-0000-4000-8000-000000000003" &&
      output.internal_alb_dns_name == null
    )
    error_message = "Expose the validated Seoul certificate before an EKS-managed ALB is configured as the origin."
  }
}

run "kubernetes_ssm_contract" {
  command = plan
  variables {
    environment                        = "customer"
    kubernetes_deploy_reader_role_name = "kubernetes-deployer"
  }
  override_resource {
    target          = module.seoul_vpc2.module.server.aws_instance.management
    override_during = plan
    values = {
      id         = "i-0123456789abcdef0"
      private_ip = "10.20.0.19"
    }
  }

  assert {
    condition = (
      length(aws_ssm_parameter.kubernetes) == 13 &&
      aws_ssm_parameter.kubernetes["management/instance-id"].name == "/petclinic/customer/kubernetes/management/instance-id" &&
      aws_ssm_parameter.kubernetes["management/instance-id"].value == "i-0123456789abcdef0" &&
      jsondecode(aws_iam_role_policy.management_k8s_handoff_read.policy).Statement[0].Resource[0] ==
      "arn:aws:ssm:ap-northeast-2:123456789012:parameter/petclinic/customer/kubernetes" &&
      aws_ssm_parameter.kubernetes["gateway/subnet-ids"].type == "StringList" &&
      aws_ssm_parameter.kubernetes["db/host"].name == "/petclinic/customer/kubernetes/db/host" &&
      aws_iam_role_policy.kubernetes_parameters[0].role == "kubernetes-deployer" &&
      jsondecode(aws_iam_role_policy.kubernetes_parameters[0].policy).Statement[0].Resource[1] ==
      "arn:aws:ssm:ap-northeast-2:123456789012:parameter/petclinic/customer/kubernetes/*"
    )
    error_message = "The deployment role and the parameters must use the same environment-specific SSM path."
  }
}
