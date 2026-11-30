# Adopt the previously delegated zone, never create a second set of name servers.
import {
  to = module.cloudfront.aws_route53_zone.delegated
  id = data.aws_route53_zone.public.zone_id
}

# 콘솔에서 CloudFront에 이미 연결한 Web ACL을 같은 ID로 인수한다.
import {
  to = module.cloudfront.aws_wafv2_web_acl.edge
  id = "6585351e-6d4d-43a8-9191-ea132bbbcbbb/CreatedByCloudFront-39992858/CLOUDFRONT@us-east-1"
}
