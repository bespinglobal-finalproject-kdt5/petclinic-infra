terraform {
  required_version = "= 1.12.2" # 팀이 검증한 Terraform CLI 버전
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm" # 레지스트리 주소
      version = "~> 5.15"           # 상위 azure-dr lock과 맞춤. 6은 아직 안 탐
    }
  }
}
