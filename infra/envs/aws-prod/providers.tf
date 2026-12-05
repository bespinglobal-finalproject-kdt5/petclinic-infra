terraform {
  required_version = ">= 1.10, < 2.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.1"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
  }
}

locals {
  cloudfront_certificate_region = "us-east-1"
}

provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.aws_account_id]
}

# Kept for states that still bind the original root ACM resources to this alias.
provider "aws" {
  alias               = "us_east_1"
  region              = local.cloudfront_certificate_region
  allowed_account_ids = [var.aws_account_id]
}

# Retain this alias until all resources formerly managed by module.osaka_observe
# have been destroyed and their provider binding has been cleared from state.
provider "aws" {
  alias               = "osaka"
  region              = "ap-northeast-3"
  allowed_account_ids = [var.aws_account_id]
  default_tags {
    tags = { project = "petclinic", environment = "prod", component = "management" }
  }
}

provider "helm" {
  kubernetes = {
    # 기존 EKS의 API 주소
    host = module.eks.cluster_endpoint

    # API 서버 인증서 검증
    cluster_ca_certificate = base64decode(
      module.eks.cluster_certificate_authority_data
    )

    # 실행 환경의 AWS 인증으로 EKS 임시 토큰 발급 => 추후에 임시 토큰이 아닌 iam
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args = [
        "eks", "get-token",
        "--cluster-name", module.eks.cluster_name,
        "--region", var.aws_region,
        "--output", "json",
      ]
    }
  }
}
