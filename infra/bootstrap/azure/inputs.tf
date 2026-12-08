# 이미 있는 state 계정만 읽는다. 계정을 이 루트에서 만들거나 지우지 않는다.
data "azurerm_storage_account" "state" {
  name                = "stpetclinicdrtfstate"
  resource_group_name = var.resource_group_name
}

# tfstate와 컨테이너를 나눈다. state를 쓸 수 있는 Contributor가 입력 파일을 덮어쓰지 않게 한다.
resource "azurerm_storage_container" "inputs" {
  name                  = "tfinputs"
  storage_account_id    = data.azurerm_storage_account.state.id
  container_access_type = "private"
}

# 공동 작업용 입력은 로컬에 있는 Azure DR terraform.tfvars 그대로다. Git에는 올리지 않는다.
locals {
  azure_dr_tfvars_file = "${path.module}/../../envs/azure-dr/terraform.tfvars"
}

resource "azurerm_storage_blob" "azure_dr_tfvars" {
  name                 = "petclinic/azure-dr/config/terraform.tfvars"
  storage_container_id = azurerm_storage_container.inputs.id
  type                 = "Block"
  source               = local.azure_dr_tfvars_file
  content_md5          = filemd5(local.azure_dr_tfvars_file)
}

# AWS plan 역할의 s3:GetObject와 같다. 이 역할로는 파일을 올리거나 지우지 못한다.
resource "azurerm_role_assignment" "inputs_reader" {
  scope                = azurerm_storage_container.inputs.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = var.team_group_object_id
  principal_type       = "Group"
}
