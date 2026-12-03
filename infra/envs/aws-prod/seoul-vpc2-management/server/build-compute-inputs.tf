locals {
  build_ami              = var.ubuntu_ami_id
  build_subnet           = var.build_subnet_id
  build_sg               = aws_security_group.build.id
  build_instance_profile = aws_iam_instance_profile.build.name
  build_tags             = local.tags
}
