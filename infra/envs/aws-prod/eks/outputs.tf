output "cluster_name" {
  value = aws_eks_cluster.this.name
}

output "cluster_log_group_name" {
  value = aws_cloudwatch_log_group.cluster.name
}

output "cluster_security_group_id" {
  value = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
}

output "lbc_role_arn" {
  value = aws_iam_role.controller["lbc"].arn
}

output "ca_role_arn" {
  value = aws_iam_role.controller["ca"].arn
}

output "cluster_endpoint" {
  description = "Helm provider가 연결할 EKS API 주소"
  value       = aws_eks_cluster.this.endpoint
}

output "cluster_certificate_authority_data" {
  description = "EKS API 서버 인증서 검증용 Base64 CA 데이터"
  value       = aws_eks_cluster.this.certificate_authority[0].data
}
