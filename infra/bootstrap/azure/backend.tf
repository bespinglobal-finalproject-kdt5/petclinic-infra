# state Blob은 기존 tfstate 컨테이너에 둔다. 입력 파일 컨테이너와 키를 나눈다.
terraform {
  backend "azurerm" {
    storage_account_name = "stpetclinicdrtfstate"
    container_name       = "tfstate"
    key                  = "petclinic/azure-bootstrap/terraform.tfstate"
    use_azuread_auth     = true
  }
}
