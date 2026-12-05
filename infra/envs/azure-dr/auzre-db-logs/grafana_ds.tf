# 2단계 Grafana provisioning YAML. 1단계는 창고·진단만. DS 파일은 여기서 만들고 Grafana VM 이 읽는다.
# GUID 문자열을 HCL 에 박지 않는다. apply 결과 workspace_id 를 템플릿에 넣는다.

data "azurerm_client_config" "current" {} # 현재 로그인 구독·테넌트. Grafana MSI 가 같은 구독을 본다

locals {
  grafana_datasources_yaml = templatefile("${path.module}/grafana_datasources.yaml.tftpl", {
    tenant_id       = data.azurerm_client_config.current.tenant_id       # Entra 테넌트
    subscription_id = data.azurerm_client_config.current.subscription_id # Azure Monitor 기본 구독
    workspace_id    = azurerm_log_analytics_workspace.pg.workspace_id    # LAW 고객 ID (GUID) GUID를 직접 안 적고, apply 결과를 읽음
  })
}
