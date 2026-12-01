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

# 콘솔에서 CloudFront에 이미 연결한 Web ACL을 같은 ID로 인수한다.
import {
  for_each = var.existing_waf_import_id == null ? toset([]) : toset([var.existing_waf_import_id])
  to       = module.cloudfront.aws_wafv2_web_acl.edge
  id       = each.key
}

# Adopt only the Lambda's exact log group. In an empty account Terraform creates it.
import {
  for_each = module.audit.existing_log_split_group_names
  to       = module.audit.aws_cloudwatch_log_group.log_split
  id       = each.value
}
