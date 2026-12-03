output "build_security_group_id" { value = module.server.build_security_group_id }
output "build_instance_profile" { value = module.server.build_instance_profile }
output "build_ami" { value = data.aws_ami.ubuntu.id }
