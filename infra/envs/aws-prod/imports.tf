# 기존 그룹은 보존하고, 빈 계정에서는 평소처럼 resource가 새 그룹을 만든다.
import {
  for_each = module.seoul_vpc1.existing_postgresql_log_group_names
  to       = module.seoul_vpc1.aws_cloudwatch_log_group.postgresql
  id       = each.value
}

# Adopt the previously delegated zone, never create a second set of name servers.
import {
  to = module.cloudfront.aws_route53_zone.delegated
  id = data.aws_route53_zone.public.zone_id
}
