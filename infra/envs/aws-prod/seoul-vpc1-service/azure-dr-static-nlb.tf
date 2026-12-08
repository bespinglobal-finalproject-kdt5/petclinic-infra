variable "azure_dr_static_eip_allocations" {
  description = "Retained EIP allocation IDs for a parallel Azure DR NLB, keyed by public_1 and public_2. An empty map disables it."
  type        = map(string)
  default     = {}
  nullable    = false
  validation {
    condition = length(var.azure_dr_static_eip_allocations) == 0 || (
      toset(keys(var.azure_dr_static_eip_allocations)) == toset(["public_1", "public_2"]) &&
      length(distinct(values(var.azure_dr_static_eip_allocations))) == 2 &&
      alltrue([for id in values(var.azure_dr_static_eip_allocations) : can(regex("^eipalloc-([0-9a-f]{8}|[0-9a-f]{17})$", id))])
    )
    error_message = "Supply two distinct EIP allocation IDs for public_1 and public_2, or leave the map empty."
  }
}

# 주소 맵이 비어 있으면 만들지 않는다. 운영 NLB AWS-Azure와 그 보안 그룹은 코드에서 뺐다.
locals {
  enable_static_dr_nlb = length(var.azure_dr_static_eip_allocations) > 0
}

resource "aws_lb" "azure_dr_static" {
  count                            = local.enable_static_dr_nlb ? 1 : 0
  name                             = "AWS-Azure-static"
  load_balancer_type               = "network"
  internal                         = false
  enable_cross_zone_load_balancing = true
  depends_on                       = [aws_internet_gateway.service]

  dynamic "subnet_mapping" {
    for_each = var.azure_dr_static_eip_allocations
    content {
      subnet_id     = aws_subnet.service[subnet_mapping.key].id
      allocation_id = subnet_mapping.value
    }
  }
}

resource "aws_lb_target_group" "azure_dr_static" {
  count       = local.enable_static_dr_nlb ? 1 : 0
  name        = "AWS-Azure-static"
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

resource "aws_lb_listener" "azure_dr_static" {
  count             = local.enable_static_dr_nlb ? 1 : 0
  load_balancer_arn = aws_lb.azure_dr_static[0].arn
  port              = 5432
  protocol          = "TCP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.azure_dr_static[0].arn
  }
}

# 정적 NLB를 켤 때만 writer ENI를 조회한다. 맵이 비어 있으면 AWS를 읽지 않는다.
data "aws_network_interface" "rds_writer" {
  count = local.enable_static_dr_nlb ? 1 : 0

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
    values = [aws_db_instance.petclinic.availability_zone]
  }
}

resource "aws_lb_target_group_attachment" "static_rds_writer" {
  count             = local.enable_static_dr_nlb ? 1 : 0
  target_group_arn  = aws_lb_target_group.azure_dr_static[0].arn
  target_id         = data.aws_network_interface.rds_writer[0].private_ip
  port              = 5432
  availability_zone = data.aws_network_interface.rds_writer[0].availability_zone

  lifecycle { create_before_destroy = true }
}

output "azure_dr_static_nlb_dns" {
  value = one(aws_lb.azure_dr_static[*].dns_name)
}
