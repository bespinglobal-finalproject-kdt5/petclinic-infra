terraform {
  required_version = "= 1.12.2"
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
    # 기존 state의 Argo CD 관리 해제가 끝날 때까지 의존성을 유지한다.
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
