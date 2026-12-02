resource "aws_security_group" "azure_dr_nlb" {
  name        = "petclinic-nlb-pg-sg"
  description = "AWS, Azure"
  vpc_id      = aws_vpc.service.id
}

resource "aws_vpc_security_group_ingress_rule" "nlb_from_azure" {
  security_group_id = aws_security_group.azure_dr_nlb.id
  cidr_ipv4         = "${var.azure_dr_nat_public_ip}/32"
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432
}

resource "aws_vpc_security_group_egress_rule" "azure_dr_nlb" {
  security_group_id = aws_security_group.azure_dr_nlb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_vpc_security_group_ingress_rule" "rds_from_nlb" {
  security_group_id            = aws_security_group.rds.id
  referenced_security_group_id = aws_security_group.azure_dr_nlb.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_eip" "azure_dr_nlb" {
  count  = 2     # 퍼블릭 서브넷 두 개에 하나씩 붙일 고정 공인 IP
  domain = "vpc" # VPC에 두는 Elastic IP. EC2-Classic용 주소가 아님
}

resource "aws_lb" "azure_dr" {
  name                             = "AWS-Azure"                          # 로드밸런서 이름. DNS 이름과는 별개
  load_balancer_type               = "network"                            # TCP를 넘기는 NLB
  internal                         = false                                # 인터넷에서 Azure가 접속하는 공개 NLB
  enable_cross_zone_load_balancing = true                                 # 한쪽 IP로 들어와도 다른 가용영역의 RDS로 전달
  security_groups                  = [aws_security_group.azure_dr_nlb.id] # Azure NAT만 5432를 여는 보안 그룹
  depends_on                       = [aws_internet_gateway.service]       # 인터넷 게이트웨이가 생긴 뒤에 생성

  subnet_mapping {
    subnet_id     = local.public_subnet_ids[0] # public_1, 10.10.2.0/27
    allocation_id = aws_eip.azure_dr_nlb[0].id # 이 서브넷에 고정할 첫 번째 Elastic IP
  }

  subnet_mapping {
    subnet_id     = local.public_subnet_ids[1] # public_2, 10.10.2.32/27
    allocation_id = aws_eip.azure_dr_nlb[1].id # 이 서브넷에 고정할 두 번째 Elastic IP
  }
}

resource "aws_lb_target_group" "azure_dr" {
  name        = "AWS-Azure"
  vpc_id      = aws_vpc.service.id
  target_type = "ip"
  port        = 5432
  protocol    = "TCP"

  health_check {
    protocol            = "TCP"
    port                = "traffic-port"
    interval            = 30
    timeout             = 10
    healthy_threshold   = 5
    unhealthy_threshold = 2
  }
}

resource "aws_lb_listener" "azure_dr" {
  load_balancer_arn = aws_lb.azure_dr.arn
  port              = 5432
  protocol          = "TCP"

  default_action {
    # ELB returns both forms for this single weighted target group.
    type             = "forward"
    target_group_arn = aws_lb_target_group.azure_dr.arn
    forward {
      target_group {
        arn    = aws_lb_target_group.azure_dr.arn
        weight = 1
      }
    }
  }
}

locals {
  # A backup or monitoring update can keep the existing writer location.
  rds_writer_az = aws_db_instance.petclinic.availability_zone
}

# The NLB registers a private IP. Select the DB interface in the current writer's AZ.
data "aws_network_interface" "rds_writer" {
  filter {
    name   = "description"
    values = ["RDSNetworkInterface"]
  }
  filter {
    name   = "group-id"
    values = [aws_security_group.rds.id]
  }
  filter {
    name   = "subnet-id"
    values = local.db_subnet_ids
  }
  filter {
    name   = "availability-zone"
    values = [local.rds_writer_az]
  }
}

resource "aws_lb_target_group_attachment" "rds_writer" {
  target_group_arn  = aws_lb_target_group.azure_dr.arn
  target_id         = data.aws_network_interface.rds_writer.private_ip
  port              = 5432
  availability_zone = data.aws_network_interface.rds_writer.availability_zone

  lifecycle { create_before_destroy = true }
}
