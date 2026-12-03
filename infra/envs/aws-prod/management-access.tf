locals {
  # The role name is set by the module and is known before AWS creates the role.
  management_role_key = "arn:aws:iam::${var.aws_account_id}:role/${module.seoul_vpc2.management_role_name}"
  cluster_admins = merge(
    { for arn in var.admin_principal_arns : arn => arn },
    { (local.management_role_key) = module.seoul_vpc2.management_role_arn },
  )
}

resource "aws_iam_role_policy" "management_eks" {
  name = "petclinic-prod-eks-describe"
  role = module.seoul_vpc2.management_role_name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["eks:DescribeCluster"]
      Resource = "arn:aws:eks:${var.aws_region}:${var.aws_account_id}:cluster/${var.cluster_name}"
    }]
  })
}

# [추가] infra/envs/aws-prod/management-access.tf 하단
# 쿠버네티스 관리 서버가 액세스 키 없이 인스턴스 역할로만 /petclinic/prod/k8s/* 파라미터를 읽도록 허용
resource "aws_iam_role_policy" "management_k8s_handoff_read" {
  name = "petclinic-prod-k8s-handoff-read"
  role = module.seoul_vpc2.management_role_name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "ssm:GetParameter",
        "ssm:GetParameters",
        "ssm:GetParametersByPath"
      ]
      Resource = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/petclinic/prod/k8s/*"
    }]
  })
}