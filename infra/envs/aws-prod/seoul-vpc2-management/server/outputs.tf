output "build_instance_id" {
  value = aws_instance.build.id
}

output "build_role_name" {
  value = aws_iam_role.build.name
}

output "management_instance_id" {
  value = aws_instance.management.id
}

output "management_role_name" {
  value = aws_iam_role.management.name
}

output "management_role_arn" {
  value = aws_iam_role.management.arn
}

output "management_security_group_id" {
  value = aws_security_group.management.id
}

output "management_private_ip" {
  value = aws_instance.management.private_ip
}

output "grafana_instance_id" {
  value = aws_instance.grafana.id
}

output "grafana_role_name" {
  value = aws_iam_role.grafana.name
}

output "build_private_ip" { value = aws_instance.build.private_ip }

output "grafana_private_ip" { value = aws_instance.grafana.private_ip }
