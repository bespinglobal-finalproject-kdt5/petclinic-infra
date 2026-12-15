# [유지] 1차 적용 동안 기존 Amazon Linux Launch Template과 app 그룹을 함께 둔다.
resource "aws_launch_template" "node" {
  name_prefix = "${var.cluster_name}-node-"

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 30
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }
}

resource "aws_eks_node_group" "app_m7i_al2023" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "app-m7i-al2023"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = local.app_subnet_ids

  # 기존 app과 같은 EKS 관리형 Amazon Linux 2023 사용
  version         = var.kubernetes_version
  ami_type        = "AL2023_x86_64_STANDARD"
  release_version = var.node_release_version

  # Ubuntu 그룹과 동일한 EC2 사양
  instance_types = ["m7i.large"]
  capacity_type  = "ON_DEMAND"
  labels         = { workload = "petclinic" }

  launch_template {
    id      = aws_launch_template.node.id
    version = aws_launch_template.node.latest_version
  }

  scaling_config {
    min_size     = var.node_scaling.min
    desired_size = var.node_scaling.desired
    max_size     = var.node_scaling.max
  }

  update_config {
    max_unavailable = 1
  }

  lifecycle {
    # 실행 중인 노드 수는 Cluster Autoscaler가 조정
    ignore_changes = [scaling_config[0].desired_size]
  }

  depends_on = [aws_iam_role_policy_attachment.node, aws_eks_addon.cni]
}