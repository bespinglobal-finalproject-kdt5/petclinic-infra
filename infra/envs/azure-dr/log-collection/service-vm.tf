# VM의 첫 부팅 입력을 바꾸지 않고 별도 확장으로 수집기를 설치한다. 기존 VM·디스크를 교체하지 않는다.
# 기존 시스템 할당 관리 ID로 인증하므로 저장소 키나 DB 비밀번호를 수집기에 넣지 않는다.
resource "azurerm_virtual_machine_extension" "monitor_agent" {
  name                       = "AzureMonitorLinuxAgent"
  virtual_machine_id         = var.service_vm_id
  publisher                  = "Microsoft.Azure.Monitor"
  type                       = "AzureMonitorLinuxAgent"
  type_handler_version       = "1.0"
  auto_upgrade_minor_version = true
  automatic_upgrade_enabled  = true
}

# DCR은 이 VM에서 어떤 기록을 골라 어느 Log Analytics로 보낼지 정하는 수집 규칙이다.
resource "azurerm_monitor_data_collection_rule" "service_vm" {
  name                = "petclinic-dr-service-syslog"
  resource_group_name = var.resource_group_name
  location            = var.location
  kind                = "Linux"

  destinations {
    log_analytics {
      name                  = "existing-dr-workspace"
      workspace_resource_id = var.log_analytics_workspace_id
    }
  }

  data_sources {
    syslog {
      name           = "os-warnings"
      facility_names = ["kern", "daemon", "syslog"]
      log_levels     = ["Warning", "Error", "Critical", "Alert", "Emergency"]
      streams        = ["Microsoft-Syslog"]
    }

    # 배포 담당자가 WEB stdout/stderr를 local0, WAS stdout/stderr를 local1으로 연결해야 들어온다.
    # Docker의 stdout은 Info로 전달될 수 있으므로 Error만 수집하면 WAS 오류 문장까지 빠질 수 있다.
    # 이 설정 자체가 실행 중인 컨테이너의 로그 드라이버를 바꾸거나 컨테이너를 재시작하지는 않는다.
    syslog {
      name           = "web-was"
      facility_names = ["local0", "local1"]
      log_levels     = ["Info", "Notice", "Warning", "Error", "Critical", "Alert", "Emergency"]
      streams        = ["Microsoft-Syslog"]
    }
  }

  data_flow {
    streams      = ["Microsoft-Syslog"]
    destinations = ["existing-dr-workspace"]
  }
}

# 수집 규칙을 만드는 것만으로 VM에 적용되지 않으므로 서비스 VM과 명시적으로 연결한다.
resource "azurerm_monitor_data_collection_rule_association" "service_vm" {
  name                    = "petclinic-dr-service-logs"
  target_resource_id      = var.service_vm_id
  data_collection_rule_id = azurerm_monitor_data_collection_rule.service_vm.id
}
