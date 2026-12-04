terraform {
  required_version = ">= 1.10, < 2.0" # 이 폴더를 돌릴 Terraform CLI 범위
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm" # 레지스트리 주소
      version = "~> 5.15"           # 상위 azure-dr lock과 맞춤. 6은 아직 안 탐
    }
  }
}
