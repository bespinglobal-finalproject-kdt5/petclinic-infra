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

resource "aws_db_instance" "petclinic" {
  # AWS 인스턴스 이름, DB 엔진, 인스턴스 크기
  snapshot_identifier = var.restore_snapshot_identifier
  identifier          = "petclinic-db"
  engine              = "postgres"
  engine_version      = "16"
  instance_class      = "db.t4g.small"

  # 최초 데이터베이스와 관리자 계정
  db_name             = "petclinic"
  username            = "petclinic"
  password_wo         = var.db_master_password
  password_wo_version = 1

  # 서울 서비스 VPC의 프라이빗 DB 서브넷에 배치
  port                   = 5432
  db_subnet_group_name   = aws_db_subnet_group.petclinic.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false # 구독은 writer 사설 IP로 붙는다. 공인 IP는 두지 않는다.
  multi_az               = true

  # gp3 스토리지와 저장 암호화
  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  backup_retention_period = 7    # 자동 백업 7일간 보관
  deletion_protection     = true # 운영 RDS 인스턴스 실수로 인한 삭제 방지

  # DB 삭제 전에는 마지막 백업을 남긴다. 같은 이름의 백업이 있으면 삭제가 실패하므로 다음 삭제에는 아직 쓰지 않은 이름을 넘긴다.
  skip_final_snapshot       = false
  final_snapshot_identifier = var.final_snapshot_identifier

  parameter_group_name = aws_db_parameter_group.petclinic.name # 슬로우 쿼리 1초 설정을 이 인스턴스에 붙인다.

  # RDS가 PostgreSQL 서버 로그와 엔진 업그레이드 로그를 CloudWatch Logs로 전송한다.
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"] # postgresql에 오류·데드락·슬로우가 함께 남는다.

  lifecycle {
    # The snapshot identifies the initial restore point, not desired ongoing data.
    ignore_changes = [snapshot_identifier]
    precondition {
      condition = (
        var.postgresql_log_group_name == "/aws/rds/instance/petclinic-db/postgresql" &&
        var.upgrade_log_group_name == "/aws/rds/instance/petclinic-db/upgrade"
      )
      error_message = "Both RDS export log groups must belong to the PetClinic DB instance."
    }
  }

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
