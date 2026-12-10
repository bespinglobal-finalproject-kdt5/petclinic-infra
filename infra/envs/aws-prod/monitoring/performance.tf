locals {
  db_rules = {
    db-cpu     = { region = "seoul", namespace = "AWS/RDS", metric = "CPUUtilization", dims = { DBInstanceIdentifier = var.db_id }, stat = "Average", op = "GreaterThanThreshold", threshold = 80, period = 60, periods = 5, missing = "missing", description = "DB CPU가 5분간 높습니다. 같은 시각의 쿼리와 연결 수를 확인하세요." }
    db-memory  = { region = "seoul", namespace = "AWS/RDS", metric = "FreeableMemory", dims = { DBInstanceIdentifier = var.db_id }, stat = "Minimum", op = "LessThanThreshold", threshold = 268435456, period = 60, periods = 5, missing = "missing", description = "DB 가용 메모리가 256MiB 미만입니다." }
    db-storage = { region = "seoul", namespace = "AWS/RDS", metric = "FreeStorageSpace", dims = { DBInstanceIdentifier = var.db_id }, stat = "Minimum", op = "LessThanThreshold", threshold = 4294967296, period = 60, periods = 1, missing = "missing", description = "DB 여유 공간이 4GiB 미만입니다. 증가 속도를 확인하세요." }
  }
  latency_rules = {
    api-latency = { region = "seoul", namespace = "AWS/ApplicationELB", metric = "TargetResponseTime", dims = local.target_dims, stat = "p95", op = "GreaterThanThreshold", threshold = 2, period = 60, periods = 5, missing = "missing", description = "API 응답 p95가 2초를 초과했습니다. WAS 처리와 DB 대기를 확인하세요." }
  }
}
