resource "aws_db_parameter_group" "petclinic" {
  name        = "petclinic-prod-postgres16" # PostgreSQL 16 인스턴스에 붙일 파라미터 그룹 이름.
  family      = "postgres16"                # 엔진 16용 파라미터 패밀리.
  description = "Log slow queries over one second and audit DDL and role changes."

  parameter {
    name  = "log_min_duration_statement" # 이 시간 이상 걸린 쿼리를 duration 줄로 남긴다.
    value = "1000"                       # 기준은 1000밀리초, 1초다.
  }

  # 기존 운영 그룹에서 사용하던 논리 복제와 확장을 새 그룹에서도 유지한다.
  parameter {
    name         = "rds.logical_replication"
    value        = "1"
    apply_method = "pending-reboot"
  }

  parameter {
    name         = "shared_preload_libraries"
    value        = "pg_stat_statements,pg_tle,pgaudit"
    apply_method = "pending-reboot"
  }

  parameter {
    name         = "pgaudit.log" # pgaudit가 남길 작업 종류.
    value        = "ddl,role"    # DDL과 권한 변경만. 조회·DML 전체는 남기지 않는다.
    apply_method = "immediate"   # 재시작 없이 적용할 수 있는 파라미터다.
  }
}

locals {
  postgresql_log_group_name = "/aws/rds/instance/petclinic-db/postgresql"
}

# RDS 로그 내보내기가 이미 만든 그룹도 첫 Terraform 배포에서 인계받는다.
data "aws_cloudwatch_log_groups" "postgresql" {
  log_group_name_prefix = local.postgresql_log_group_name
}

resource "aws_cloudwatch_log_group" "postgresql" {
  name              = local.postgresql_log_group_name # RDS postgresql 내보내기 로그 그룹 이름.
  retention_in_days = 7                               # CloudWatch에는 7일만 둔다. S3 복사는 바로 올라가고 90일 보관한다.
}

resource "aws_db_instance" "petclinic" {
  # AWS 인스턴스 이름, DB 엔진, 인스턴스 크기
  snapshot_identifier = var.restore_snapshot_identifier
  lifecycle {
    # The snapshot identifies the initial restore point, not desired ongoing data.
    ignore_changes = [snapshot_identifier]
  }
  identifier     = "petclinic-db"
  engine         = "postgres"
  engine_version = "16"
  instance_class = "db.t4g.small"

  # 최초 데이터베이스와 관리자 계정
  db_name             = "petclinic"
  username            = "petclinic"
  password_wo         = var.db_master_password
  password_wo_version = 1

  # 서울 서비스 VPC의 프라이빗 DB 서브넷에 배치
  port                   = 5432
  db_subnet_group_name   = aws_db_subnet_group.petclinic.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = true # azure 접근을 위하여
  multi_az               = true

  # gp3 스토리지와 저장 암호화
  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  backup_retention_period = 7    # 자동 백업 7일간 보관
  deletion_protection     = true # 운영 RDS 인스턴스 실수로 인한 삭제 방지

  # DB 삭제 시 최종 스냅샷을 생성
  skip_final_snapshot       = false
  final_snapshot_identifier = var.final_snapshot_identifier

  parameter_group_name = aws_db_parameter_group.petclinic.name # 슬로우 쿼리 1초 설정을 이 인스턴스에 붙인다.

  # RDS가 PostgreSQL 서버 로그와 엔진 업그레이드 로그를 CloudWatch Logs로 전송
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"] # postgresql에 오류·데드락·슬로우가 함께 남는다.

  depends_on = [aws_cloudwatch_log_group.postgresql] # 보관 7일 로그 그룹을 먼저 만든 뒤 내보내기를 켠다.

  # CloudWatch Database Insights에서 DB 부하와 SQL별 성능을 확인
  database_insights_mode                = "standard"
  performance_insights_enabled          = true
  performance_insights_retention_period = 7

  tags = {
    project     = "petclinic"
    environment = "prod"
    component   = "database"
    Name        = "petclinic-prod-postgresql-rds"
  }
}
