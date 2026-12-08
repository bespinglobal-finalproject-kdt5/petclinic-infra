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

# 포털에 경로가 보이게 빈 JSON을 먼저 둔다. 비밀번호가 든 본문은 Terraform에 넣지 않는다.
# 배포 담당자가 나중에 같은 Blob 이름으로 실제 terraform.tfvars.json을 올리면 본문은 유지된다.
resource "azurerm_storage_blob" "azure_dr_tfvars" {
  name                 = "petclinic/azure-dr/config/terraform.tfvars.json"
  storage_container_id = azurerm_storage_container.inputs.id
  type                 = "Block"
  source_content       = "{}\n"

  lifecycle {
    ignore_changes = [source_content, content_md5]
  }
}

# AWS plan 역할의 s3:GetObject와 같다. 이 역할로는 파일을 올리거나 지우지 못한다.
resource "azurerm_role_assignment" "inputs_reader" {
  scope                = azurerm_storage_container.inputs.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = var.team_group_object_id
  principal_type       = "Group"
}
