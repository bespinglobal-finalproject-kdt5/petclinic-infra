resource "aws_db_subnet_group" "petclinic" {
  name        = "db-subnet-group"
  description = "db-subnet-group"

  subnet_ids = local.db_subnet_ids

  tags = {
    project     = "petclinic"
    environment = "prod"
    component   = "database"
    Name        = "petclinic-prod-db-subnet-group"
  }
}
