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

resource "aws_eks_node_group" "app" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "app"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = local.app_subnet_ids
  version         = var.kubernetes_version
  ami_type        = "AL2023_x86_64_STANDARD"
  release_version = var.node_release_version
  instance_types  = [var.node_instance_type]
  capacity_type   = "ON_DEMAND"
  labels          = { workload = "petclinic" }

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
    ignore_changes = [scaling_config[0].desired_size]
  }
  depends_on = [aws_iam_role_policy_attachment.node, aws_eks_addon.cni]
}

# [추가] 기존 app 그룹 블록 뒤에 Canonical Ubuntu EKS AMI 조회를 추가한다.
data "aws_ami" "ubuntu_eks_2404" {
  owners = ["099720109477"]

  filter {
    name   = "image-id"
    values = [var.ubuntu_eks_ami_id]
  }

  filter {
    name   = "name"
    values = ["ubuntu-eks/k8s_${var.kubernetes_version}/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
}

locals {
  ubuntu_node_bootstrap = <<-BOOTSTRAP
    #!/bin/bash
    /etc/eks/bootstrap.sh '${aws_eks_cluster.this.name}' \
      --kubelet-extra-args '--node-labels=eks.amazonaws.com/nodegroup=app-m7i-ubuntu,eks.amazonaws.com/capacityType=ON_DEMAND'
  BOOTSTRAP
}

# [추가] Ubuntu 전용 Launch Template. 기존 IMDSv2와 암호화 gp3 설정을 유지한다.
resource "aws_launch_template" "node_ubuntu" {
  name_prefix = "${var.cluster_name}-ubuntu-node-"
  image_id    = data.aws_ami.ubuntu_eks_2404.id

  # 기존 PROD는 CRLF 줄바꿈을 사용한다. 같은 명령의 줄바꿈 차이로 새 템플릿과 노드 갱신이 생기지 않게 맞춘다.
  # 먼저 LF로 통일한 뒤 CRLF로 바꿔, 편집기의 줄바꿈 방식이 달라도 같은 값을 만든다.
  # 명령 자체를 수정하면 차이는 계속 plan에 나타난다. user_data 변경을 무시하거나 템플릿 버전을 고정하지 않는다.
  user_data = base64encode(replace(replace(local.ubuntu_node_bootstrap, "\r\n", "\n"), "\n", "\r\n"))

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = data.aws_ami.ubuntu_eks_2404.root_device_name
    ebs {
      volume_size           = 30
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }
}

# [추가] m7i.large + Ubuntu 24.04 그룹. 기존 노드 역할·서브넷·CA 범위를 재사용한다.
resource "aws_eks_node_group" "app_m7i_ubuntu" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "app-m7i-ubuntu"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = local.app_subnet_ids
  instance_types  = ["m7i.large"]
  capacity_type   = "ON_DEMAND"
  labels          = { workload = "petclinic" }

  launch_template {
    id      = aws_launch_template.node_ubuntu.id
    version = aws_launch_template.node_ubuntu.latest_version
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
    ignore_changes = [scaling_config[0].desired_size]
  }

  depends_on = [aws_iam_role_policy_attachment.node, aws_eks_addon.cni]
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