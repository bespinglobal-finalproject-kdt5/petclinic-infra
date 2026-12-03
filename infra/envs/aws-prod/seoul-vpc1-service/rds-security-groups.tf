# 운영 PostgreSQL RDS에 붙는 보안 그룹
resource "aws_security_group" "rds" {
  name        = "petclinic-prod-postgresql-rds-sg"
  description = "Security group for PetClinic PostgreSQL RDS"
  vpc_id      = aws_vpc.service.id

  # The old group must stay attached until RDS switches to the replacement.
  lifecycle { create_before_destroy = true }

  tags = {
    project     = "petclinic"
    environment = "prod"
    component   = "database"
    Name        = "petclinic-prod-postgresql-rds-sg"
  }
}
