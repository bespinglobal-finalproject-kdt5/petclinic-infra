resource "aws_db_proxy" "was" {
  name                   = "db-proxy"
  engine_family          = "POSTGRESQL"
  require_tls            = true
  debug_logging          = false
  idle_client_timeout    = 1800
  role_arn               = aws_iam_role.rds_proxy.arn
  vpc_security_group_ids = [aws_security_group.rds_proxy.id]
  vpc_subnet_ids         = local.db_subnet_ids

  auth {
    auth_scheme = "SECRETS"
    iam_auth    = "DISABLED"
    # RDS가 생성한 Secret의 ARN 사용
    secret_arn = aws_db_instance.petclinic.master_user_secret[0].secret_arn
  }

  depends_on = [aws_iam_role_policy.rds_proxy_secret]

  lifecycle {
    prevent_destroy = true
  }

  tags = local.tags
}

resource "aws_db_proxy_default_target_group" "was" {
  db_proxy_name = aws_db_proxy.was.name

  # 운영 부하로 검증하기 전의 시작 예시다.
  connection_pool_config {
    connection_borrow_timeout    = 30
    max_connections_percent      = 80
    max_idle_connections_percent = 40
  }

  lifecycle {
    replace_triggered_by = [aws_db_proxy.was.id]
  }
}

resource "aws_db_proxy_target" "was" {
  db_instance_identifier = aws_db_instance.petclinic.identifier
  db_proxy_name          = aws_db_proxy.was.name
  target_group_name      = aws_db_proxy_default_target_group.was.name

  depends_on = [
    aws_vpc_security_group_egress_rule.proxy_to_rds,
    aws_vpc_security_group_ingress_rule.rds_from_proxy
  ]

  lifecycle {
    replace_triggered_by = [aws_db_proxy.was.id]
  }
}
