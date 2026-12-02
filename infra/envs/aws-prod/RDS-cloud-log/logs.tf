locals {
  # RDS 내보내기 이름이 고정하는 로그 그룹. S3 구독은 이 모듈 밖에 둔다.
  postgresql_log_group_name = "/aws/rds/instance/${var.db_instance_identifier}/postgresql"
  upgrade_log_group_name    = "/aws/rds/instance/${var.db_instance_identifier}/upgrade"
}

# 같은 접두사의 다른 그룹이 있어도 정확한 이름만 인수한다.
data "aws_cloudwatch_log_groups" "postgresql" {
  log_group_name_prefix = local.postgresql_log_group_name
}

data "aws_cloudwatch_log_groups" "upgrade" {
  log_group_name_prefix = local.upgrade_log_group_name
}

resource "aws_cloudwatch_log_group" "postgresql" {
  name              = local.postgresql_log_group_name # 오류·데드락·슬로우가 들어오는 그룹.
  retention_in_days = 7                               # CloudWatch에는 7일만 둔다.
}

resource "aws_cloudwatch_log_group" "upgrade" {
  name              = local.upgrade_log_group_name # 엔진 업그레이드 로그가 들어오는 그룹.
  retention_in_days = 7                            # postgresql 그룹과 같은 보관이다.
}
