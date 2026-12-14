resource "aws_iam_openid_connect_provider" "cluster" {
  url             = aws_eks_cluster.this.identity[0].oidc[0].issuer
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [data.tls_certificate.oidc.certificates[length(data.tls_certificate.oidc.certificates) - 1].sha1_fingerprint]
}

locals {
  oidc_issuer = replace(aws_eks_cluster.this.identity[0].oidc[0].issuer, "https://", "")
  service_accounts = {
    lbc = "aws-load-balancer-controller"
    ca  = "cluster-autoscaler"
  }
  asg_name = aws_eks_node_group.app.resources[0].autoscaling_groups[0].name
  # [추가] 기존 app ASG와 함께 신규 Ubuntu ASG 이름도 참조한다.
  ubuntu_asg_name = aws_eks_node_group.app_m7i_ubuntu.resources[0].autoscaling_groups[0].name

  al2023_asg_name = aws_eks_node_group.app_m7i_al2023.resources[0].autoscaling_groups[0].name

  discovery_tags = {
    "k8s.io/cluster-autoscaler/enabled"             = "true"
    "k8s.io/cluster-autoscaler/${var.cluster_name}" = "owned"
  }
}

resource "aws_iam_role" "controller" {
  for_each = local.service_accounts
  name     = "${var.cluster_name}-${each.key}-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.cluster.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = { StringEquals = {
        "${local.oidc_issuer}:aud" = "sts.amazonaws.com"
        "${local.oidc_issuer}:sub" = "system:serviceaccount:kube-system:${each.value}"
      } }
    }]
  })
}

resource "aws_iam_policy" "lbc" {
  name   = "${var.cluster_name}-lbc-policy"
  policy = file("${path.module}/policies/lbc-iam-policy-v3.6.3.json")
}

resource "aws_iam_role_policy_attachment" "lbc" {
  role       = aws_iam_role.controller["lbc"].name
  policy_arn = aws_iam_policy.lbc.arn
}

resource "aws_autoscaling_group_tag" "discovery" {
  for_each               = local.discovery_tags
  autoscaling_group_name = local.asg_name
  tag {
    key                 = each.key
    value               = each.value
    propagate_at_launch = true
  }
}

# [추가] 기존 discovery 블록 아래에서 신규 ASG에도 같은 CA 탐색 태그를 붙인다.
resource "aws_autoscaling_group_tag" "discovery_ubuntu" {
  for_each               = local.discovery_tags
  autoscaling_group_name = local.ubuntu_asg_name
  tag {
    key                 = each.key
    value               = each.value
    propagate_at_launch = true
  }
}

resource "aws_autoscaling_group_tag" "discovery_al2023" {
  for_each               = local.discovery_tags
  autoscaling_group_name = local.al2023_asg_name
  tag {
    key                 = each.key
    value               = each.value
    propagate_at_launch = true
  }
}

resource "aws_iam_role_policy" "ca" {
  name = "cluster-autoscaler"
  role = aws_iam_role.controller["ca"].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "autoscaling:DescribeAutoScalingGroups", "autoscaling:DescribeAutoScalingInstances",
          "autoscaling:DescribeLaunchConfigurations", "autoscaling:DescribeScalingActivities",
          "autoscaling:DescribeTags", "ec2:DescribeImages", "ec2:DescribeInstanceTypes",
          "ec2:DescribeLaunchTemplateVersions", "ec2:GetInstanceTypesFromInstanceRequirements",
          "eks:DescribeNodegroup"
        ]
        Resource = "*"
      },
      {
        Effect = "Allow"
        Action = ["autoscaling:SetDesiredCapacity", "autoscaling:TerminateInstanceInAutoScalingGroup"]
        # [교체] CA가 이전 기간에 기존·신규 ASG를 모두 조절하게 한다.
        Resource = [
          "arn:aws:autoscaling:${var.aws_region}:${var.aws_account_id}:autoScalingGroup:*:autoScalingGroupName/${local.asg_name}",
          "arn:aws:autoscaling:${var.aws_region}:${var.aws_account_id}:autoScalingGroup:*:autoScalingGroupName/${local.ubuntu_asg_name}",
          "arn:aws:autoscaling:${var.aws_region}:${var.aws_account_id}:autoScalingGroup:*:autoScalingGroupName/${local.al2023_asg_name}",

        ]
        Condition = { StringEquals = {
          "aws:ResourceTag/k8s.io/cluster-autoscaler/enabled"             = "true"
          "aws:ResourceTag/k8s.io/cluster-autoscaler/${var.cluster_name}" = "owned"
        } }
      }
    ]
  })
}
