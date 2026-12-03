variables {
  azure_dr_static_eip_allocations = {
    public_1 = "eipalloc-00000000000000001"
    public_2 = "eipalloc-00000000000000002"
  }
}

mock_provider "aws" {
  source = "./tests/mocks"
}

run "service_network" {
  command = plan
  module {
    source = "./seoul-vpc1-service"
  }
  variables {
    availability_zones     = ["ap-northeast-2a", "ap-northeast-2c"]
    environment            = "prod"
    azure_dr_nat_public_ip = "192.0.2.17"
    management_peer_id     = "pcx-00000000000000002"
    # 예전 고정 IP와 다른 주소를 줘서 RDS 수신 규칙이 현재 빌드 IP를 사용하는지 확인한다.
    build_host_cidr           = "10.20.0.61/32"
    final_snapshot_identifier = "petclinic-final-test"
    rds_deletion_protection   = false
    management_host_cidr      = "10.20.0.19/32"
    postgresql_log_group_name = "/aws/rds/instance/petclinic-db/postgresql"
    upgrade_log_group_name    = "/aws/rds/instance/petclinic-db/upgrade"
  }

  assert {
    condition = (
      !aws_db_instance.petclinic.deletion_protection && !aws_db_instance.petclinic.skip_final_snapshot &&
      aws_db_instance.petclinic.final_snapshot_identifier == var.final_snapshot_identifier
    )
    error_message = "Disabling deletion protection must retain the named final snapshot."
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.rds.cidr_ipv4 == var.build_host_cidr
    error_message = "The existing RDS ingress rule must use the current build host address."
  }

  assert {
    condition     = toset(aws_db_instance.petclinic.enabled_cloudwatch_logs_exports) == toset(["postgresql", "upgrade"])
    error_message = "RDS must export PostgreSQL and upgrade logs to CloudWatch."
  }

  assert {
    condition     = aws_vpc.service.cidr_block == "10.10.0.0/22" && aws_vpc.service.enable_dns_support && aws_vpc.service.enable_dns_hostnames
    error_message = "Unexpected Seoul service VPC CIDR or DNS configuration."
  }
  assert {
    condition = { for k, s in aws_subnet.service : k => [s.cidr_block, s.availability_zone, s.tags.component] } == {
      app_1    = ["10.10.0.0/24", var.availability_zones[0], "app"]
      app_2    = ["10.10.1.0/24", var.availability_zones[1], "app"]
      public_1 = ["10.10.2.0/27", var.availability_zones[0], "network"]
      public_2 = ["10.10.2.32/27", var.availability_zones[1], "network"]
      db_1     = ["10.10.2.64/27", var.availability_zones[0], "database"]
      db_2     = ["10.10.2.96/27", var.availability_zones[1], "database"]
    }
    error_message = "Unexpected service subnet CIDR, AZ, or component."
  }
  assert {
    condition = alltrue([for k, s in aws_subnet.service : (
      s.vpc_id == aws_vpc.service.id && !s.map_public_ip_on_launch &&
      aws_route_table_association.service[k].subnet_id == s.id &&
      aws_route_table_association.service[k].route_table_id == {
        app    = aws_route_table.service_app.id
        public = aws_route_table.service_public.id
        db     = aws_route_table.service_private.id
      }[split("_", k)[0]]
    )])
    error_message = "Public, app, and DB subnets must each use their own tier's route table."
  }
  assert {
    condition = (
      aws_eip.app_nat.domain == "vpc" && aws_nat_gateway.public_1.allocation_id == aws_eip.app_nat.id &&
      aws_nat_gateway.public_1.subnet_id == aws_subnet.service["public_1"].id &&
      aws_nat_gateway.public_1.connectivity_type == "public" && aws_nat_gateway.public_1.availability_mode == "zonal"
    )
    error_message = "App egress requires a public zonal NAT in public_1 with its VPC EIP."
  }
  assert {
    condition = (
      aws_internet_gateway.service.vpc_id == aws_vpc.service.id && aws_route_table.service_public.vpc_id == aws_vpc.service.id &&
      one(aws_route_table.service_public.route).cidr_block == "0.0.0.0/0" &&
      one(aws_route_table.service_public.route).gateway_id == aws_internet_gateway.service.id &&
      aws_route_table.service_app.vpc_id == aws_vpc.service.id && length(aws_route_table.service_app.route) == 2 &&
      one([for route in aws_route_table.service_app.route : route.nat_gateway_id if route.cidr_block == "0.0.0.0/0"]) == aws_nat_gateway.public_1.id &&
      one([for route in aws_route_table.service_app.route : route.vpc_peering_connection_id if route.cidr_block == "10.20.0.0/24"]) == var.management_peer_id &&
      aws_route_table.service_private.vpc_id == aws_vpc.service.id &&
      one(aws_route_table.service_private.route).cidr_block == var.management_host_cidr &&
      one(aws_route_table.service_private.route).vpc_peering_connection_id == var.management_peer_id
    )
    error_message = "Check the public IGW, app NAT, management peer route, and DB return route to the management host."
  }
  assert {
    condition = alltrue([for tags in concat(
      [for s in aws_subnet.service : s.tags],
      [aws_vpc.service.tags, aws_internet_gateway.service.tags,
        aws_eip.app_nat.tags, aws_nat_gateway.public_1.tags, aws_route_table.service_app.tags,
      aws_route_table.service_public.tags, aws_route_table.service_private.tags]
    ) : tags.project == "petclinic" && tags.environment == "prod" && startswith(tags.Name, "petclinic-prod-") && contains(["app", "database", "network", "management"], tags.component)])
    error_message = "All taggable resources need the common tags and a production Name."
  }
  assert {
    condition = (
      output.service_vpc_id == aws_vpc.service.id &&
      output.app_subnet_ids_by_name.app_1 == aws_subnet.service["app_1"].id &&
      output.app_subnet_ids_by_name.app_2 == aws_subnet.service["app_2"].id &&
      output.app_subnet_ids == [aws_subnet.service["app_1"].id, aws_subnet.service["app_2"].id] &&
      output.db_subnet_ids == [aws_subnet.service["db_1"].id, aws_subnet.service["db_2"].id] &&
      output.public_subnet_ids == [aws_subnet.service["public_1"].id, aws_subnet.service["public_2"].id]
    )
    error_message = "Output IDs must select the correct resources in operator AZ order."
  }

  assert {
    condition = (
      aws_db_instance.petclinic.parameter_group_name == aws_db_parameter_group.petclinic.name &&
      one([for p in aws_db_parameter_group.petclinic.parameter : p.value if p.name == "rds.logical_replication"]) == "1" &&
      toset(split(",", one([for p in aws_db_parameter_group.petclinic.parameter : p.value if p.name == "shared_preload_libraries"]))) == toset(["pg_stat_statements", "pg_tle", "pgaudit"])
    )
    error_message = "The audit parameter group must preserve logical replication and the production preload libraries."
  }

  assert {
    condition     = aws_db_instance.petclinic.backup_retention_period == 7
    error_message = "The production PostgreSQL instance must retain automated backups for 7 days."
  }

  assert {
    condition = (
      aws_lb.azure_dr_static[0].name != aws_lb.azure_dr.name &&
      toset([for m in aws_lb.azure_dr_static[0].subnet_mapping : m.allocation_id]) == toset(values(var.azure_dr_static_eip_allocations)) &&
      aws_lb_listener.azure_dr_static[0].port == 5432 &&
      aws_lb_target_group_attachment.static_rds_writer[0].port == 5432
    )
    error_message = "Reserved addresses must serve PostgreSQL on a distinct load balancer."
  }

  assert {
    condition = (
      !aws_lb.azure_dr.internal && aws_lb.azure_dr.enable_cross_zone_load_balancing &&
      aws_lb_listener.azure_dr.port == 5432 && aws_lb_listener.azure_dr.protocol == "TCP" &&
      aws_lb_target_group.azure_dr.target_type == "ip" && aws_lb_target_group.azure_dr.port == 5432 &&
      aws_vpc_security_group_ingress_rule.nlb_from_azure.cidr_ipv4 == "${var.azure_dr_nat_public_ip}/32" &&
      aws_vpc_security_group_ingress_rule.nlb_from_azure.from_port == 5432 &&
      aws_vpc_security_group_ingress_rule.nlb_from_azure.to_port == 5432 &&
      aws_vpc_security_group_ingress_rule.rds_from_nlb.from_port == 5432 &&
      aws_vpc_security_group_ingress_rule.rds_from_nlb.to_port == 5432
    )
    error_message = "The Azure DR NLB must forward TCP 5432 from the Azure NAT address to a PostgreSQL IP target across both zones."
  }
}

run "create_missing_database_from_checkpoint" {
  command = plan
  module { source = "./seoul-vpc1-service" }
  variables {
    availability_zones     = ["ap-northeast-2a", "ap-northeast-2c"]
    environment            = "prod"
    azure_dr_nat_public_ip = "192.0.2.17"
    management_peer_id     = "pcx-00000000000000002"
    # 복원 테스트에도 모듈의 필수 입력을 준다. final은 다음 삭제 때 만들 백업이고 restore는 지금 복원할 백업이다.
    build_host_cidr             = "10.20.0.61/32"
    final_snapshot_identifier   = "petclinic-final-test"
    management_host_cidr        = "10.20.0.19/32"
    postgresql_log_group_name   = "/aws/rds/instance/petclinic-db/postgresql"
    upgrade_log_group_name      = "/aws/rds/instance/petclinic-db/upgrade"
    restore_snapshot_identifier = "arn:aws:rds:ap-northeast-2:123456789012:snapshot:pc-example"
  }
  assert {
    condition     = aws_db_instance.petclinic.snapshot_identifier == var.restore_snapshot_identifier && aws_db_instance.petclinic.deletion_protection
    error_message = "A restored database must use its checkpoint and preserve deletion protection."
  }
}
