# Azure DR 워크로드와 다른 state다. 이 루트를 destroy해도 VM·DB는 지워지지 않고,
# azure-dr를 destroy해도 여기의 입력 Blob은 지워지지 않는다.

terraform {
  required_version = "= 1.12.2"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.15"
    }
  }
}

provider "azurerm" {
  features {}
  subscription_id = var.azure_subscription_id
}
