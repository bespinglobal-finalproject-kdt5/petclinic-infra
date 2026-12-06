terraform {
  required_version = "= 1.12.2"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
  }
}

provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.aws_account_id]
}

# EKS를 새로 만들거나 기존 운영 state를 읽지 않고 AWS API로 연결 정보를 조회한다.
data "aws_eks_cluster" "target" {
  name = var.cluster_name
}

provider "helm" {
  kubernetes = {
    host                   = data.aws_eks_cluster.target.endpoint # 기존 EKS 정보 조회
    cluster_ca_certificate = base64decode(data.aws_eks_cluster.target.certificate_authority[0].data)

    # 실행 주체의 AWS 인증으로 필요할 때 EKS 임시 토큰을 발급한다.
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args = [
        "eks", "get-token",
        "--cluster-name", data.aws_eks_cluster.target.name,
        "--region", var.aws_region,
        "--output", "json",
      ]
    }
  }
}
