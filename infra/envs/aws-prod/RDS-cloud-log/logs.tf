locals {
  # RDS 내보내기 이름이 고정하는 로그 그룹. S3 구독은 이 모듈 밖에 둔다.
  postgresql_log_group_name = "/aws/rds/instance/${var.db_instance_identifier}/postgresql" # rds-database.tf 내보내기 이름과 같아야 그룹이 둘로 갈라지지 않는다.
  upgrade_log_group_name    = "/aws/rds/instance/${var.db_instance_identifier}/upgrade"    # 엔진 업그레이드 로그는 postgresql 그룹에 섞이지 않는다.
}

# 같은 접두사의 다른 그룹이 있어도 정확한 이름만 인수한다.
data "aws_cloudwatch_log_groups" "postgresql" {
  log_group_name_prefix = local.postgresql_log_group_name # 접두사를 전체 이름과 같게 두어, 더 긴 다른 그룹은 출력에서 빠진다.
}

data "aws_cloudwatch_log_groups" "upgrade" {
  log_group_name_prefix = local.upgrade_log_group_name # postgresql 조회와 같이 정확한 upgrade 그룹만 남긴다.
}

resource "aws_cloudwatch_log_group" "postgresql" {
  name              = local.postgresql_log_group_name # 오류·데드락·슬로우가 들어오는 그룹.
  retention_in_days = 7                               # CloudWatch에는 7일만 둔다.
}

resource "aws_cloudwatch_log_group" "upgrade" {
  name              = local.upgrade_log_group_name # 엔진 업그레이드 로그가 들어오는 그룹.
  retention_in_days = 7                            # postgresql 그룹과 같은 보관이다.
}
