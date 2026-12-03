# The same EC2 and RDS rule definitions are used by both layouts.
locals {
  build_ami               = var.retained.build_ami
  build_subnet            = var.retained.build_subnet
  build_sg                = var.retained.build_sg
  build_instance_profile  = var.retained.build_instance_profile
  build_name              = "petclinic-prod-build"
  build_tags              = { project = "petclinic", environment = "prod", component = "management" }
  build_db_security_group = var.retained.rds_security_group_id
  build_host_cidr         = "${aws_instance.build.private_ip}/32"
}
