# 서버가 어떤 줄을 postgresql.log 에 남길지. 진단 설정은 그 파일을 LAW 로 실어 나를 뿐이다.
# 초안: 에러·1초 슬로우·lock wait. deadlock 은 lock wait / ERROR 줄로 LAW 에서 거른다.

resource "azurerm_postgresql_flexible_server_configuration" "log_min_duration_statement" { # 표 슬로우 1초
  name      = "log_min_duration_statement"                                                 # PG GUC(PostgreSQL의 Grand Unified Configuration)서버가 읽는 설정 이름 묶음)
  server_id = var.postgres_server_id                                                       # 같은 Flexible Server
  value     = "1000"                                                                       # 밀리초. 1000 = 1초 이상만 기록
}                                                                                          # log_min_duration 끝

resource "azurerm_postgresql_flexible_server_configuration" "log_lock_waits" { # 표 deadlock / lock
  name      = "log_lock_waits"                                                 # lock 대기가 deadlock_timeout 넘으면 로그
  server_id = var.postgres_server_id                                           # 같은 서버
  value     = "on"                                                             # on/off 문자열. true 아님
}                                                                              # log_lock_waits 끝

resource "azurerm_postgresql_flexible_server_configuration" "log_min_error_statement" { # 표 에러 줄
  name      = "log_min_error_statement"                                                 # ERROR 이상 SQL 도 남김
  server_id = var.postgres_server_id                                                    # 같은 서버
  value     = "error"                                                                   # panic/error/warning 중 error
}                                                                                       # log_min_error_statement 끝
