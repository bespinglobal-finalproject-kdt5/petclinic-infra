# 그림 2번 아래칸. 에러·슬로우 로그가 모이는 Log Analytics 작업 영역이다.
# Grafana 의 Log Analytics DS 가 이 워크스페이스를 조회한다.

resource "azurerm_log_analytics_workspace" "pg" { # PG 로그 전용. 서울 Grafana Loki 와 섞지 않음
  name                = "law-petclinic-dr-pg"     # 전역 유일 이름은 아님. RG 안에서 구분
  location            = var.location              # DB 와 같은 Korea Central
  resource_group_name = var.resource_group_name   # FINAL. 새 RG 를 만들지 않음
  sku                 = "PerGB2018"               # 현재 기본 과금 모델. ingest GB 과금
  retention_in_days   = 30                        # 연습용 최소 보존. 표의 90일과 맞추려면 나중에 올림

  # TAGS.md 공통 세 칸. PetClinic Azure DR 관측 자원으로 목록에서 구분한다.
  tags = {
    project     = "petclinic"
    environment = "azure_dr"
    component   = "monitoring"
  }
}
