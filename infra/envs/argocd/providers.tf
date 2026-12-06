terraform {
  required_version = "= 1.12.2"

  # 접속 설정은 부모 aws-prod에서 전달받는다.
  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
  }
}
