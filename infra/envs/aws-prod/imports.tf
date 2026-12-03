# 기존 그룹은 보존하고, 빈 계정에서는 평소처럼 resource가 새 그룹을 만든다.
import {
  for_each = module.rds_cloud_log.existing_postgresql_log_group_names
  to       = module.rds_cloud_log.aws_cloudwatch_log_group.postgresql
  id       = each.value
}

import {
  for_each = module.rds_cloud_log.existing_upgrade_log_group_names
  to       = module.rds_cloud_log.aws_cloudwatch_log_group.upgrade
  id       = each.value
}

# 로그 그룹 소유만 RDS-cloud-log로 옮긴다. CloudWatch에 이미 있는 그룹을 다시 만들지 않는다.
moved {
  from = module.seoul_vpc1.aws_cloudwatch_log_group.postgresql
  to   = module.rds_cloud_log.aws_cloudwatch_log_group.postgresql
}

# 이미 존재하지만 state에 없는 DNS 영역만 명시한 ID로 인수한다.
import {
  for_each = var.existing_zone_id == null ? toset([]) : toset([var.existing_zone_id])
  to       = module.cloudfront.aws_route53_zone.delegated
  id       = each.key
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
