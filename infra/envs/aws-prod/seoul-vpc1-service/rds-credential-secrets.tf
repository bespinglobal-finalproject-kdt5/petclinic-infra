# 실제 비밀번호는 DB 담당자가 별도로 콘솔로 등록 예정. Terraform은 보관 항목만 생성
# 기존 리소스 이름을 유지해 파일 분리로 app Secret이 재생성되지 않도록 한다.
resource "aws_secretsmanager_secret" "was_proxy_app" {
  name = var.was_proxy_secret_name
  tags = local.tags
}

# 관리자 인증정보를 WAS용 app Secret과 분리한다. RDS 관리형 마스터 Secret은 켜지 않는다.
resource "aws_secretsmanager_secret" "db_admin" {
  name                    = "petclinic/prod/db/admin"
  description             = "RDS 관리자 petclinic 인증정보"
  recovery_window_in_days = 30
  tags                    = local.tags

  lifecycle {
    prevent_destroy = true
  }
}

# 보관 항목 생성만으로 Azure 복제 구독의 인증정보가 갱신되지는 않는다.
resource "aws_secretsmanager_secret" "azure_replication" {
  name                    = "petclinic/prod/db/azure-replication"
  description             = "RDS 복제 사용자 petclinic_azure 인증정보"
  recovery_window_in_days = 30
  tags                    = local.tags

  lifecycle {
    prevent_destroy = true
  }
}
