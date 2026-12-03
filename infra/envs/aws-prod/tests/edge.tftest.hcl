mock_provider "aws" {
  source = "./tests/mocks"
}

variables {
  # CloudFront 모듈을 단독으로 테스트할 때는 루트가 값을 전달하지 않는다. 테스트가 쓸 버킷명과 방화벽 이름을 직접 준다.
  static_bucket_name = "petclinic-prod-static"
  web_acl_name       = "test-edge"
  certificate_region = "us-east-1"
  domain             = "mission-critical.site"
  vpc_id             = "vpc-00000000000000001"
}

run "waiting_for_eks_origin" {
  command = plan
  module { source = "./cloudfront" }

  override_resource {
    target          = aws_route53_zone.delegated
    override_during = plan
    values          = { zone_id = "ZMOCKDELEGATED" }
  }

  assert {
    condition = (
      !aws_cloudfront_distribution.edge.enabled && length(aws_cloudfront_vpc_origin.eks) == 0 &&
      one(aws_cloudfront_distribution.edge.origin).domain_name == "origin-pending.mission-critical.site" &&
      length(one(aws_cloudfront_distribution.edge.origin).vpc_origin_config) == 0 &&
      one(one(aws_cloudfront_distribution.edge.origin).custom_origin_config).origin_protocol_policy == "https-only" &&
      output.internal_alb_dns_name == null
    )
    error_message = "Keep the distribution disabled with an unserved origin until the EKS ALB exists."
  }
  assert {
    condition = (
      aws_cloudfront_distribution.edge.is_ipv6_enabled &&
      one(aws_cloudfront_distribution.edge.aliases) == "mission-critical.site" &&
      aws_cloudfront_distribution.edge.default_cache_behavior[0].viewer_protocol_policy == "redirect-to-https" &&
      aws_cloudfront_distribution.edge.viewer_certificate[0].minimum_protocol_version == "TLSv1.2_2021" &&
      aws_cloudfront_distribution.edge.viewer_certificate[0].acm_certificate_arn == aws_acm_certificate_validation.viewer.certificate_arn &&
      aws_acm_certificate_validation.viewer.certificate_arn == aws_acm_certificate.viewer.arn &&
      aws_acm_certificate.viewer.region == "us-east-1" && aws_acm_certificate_validation.viewer.region == "us-east-1" &&
      aws_acm_certificate.viewer.domain_name == "mission-critical.site" && aws_acm_certificate.viewer.validation_method == "DNS" &&
      one(aws_acm_certificate_validation.viewer.validation_record_fqdns) == aws_route53_record.validation.fqdn &&
      aws_route53_record.validation.zone_id == aws_route53_zone.delegated.zone_id && aws_route53_record.validation.type == "CNAME" &&
      aws_route53_record.validation.name == one(aws_acm_certificate.viewer.domain_validation_options).resource_record_name &&
      one(aws_route53_record.validation.records) == one(aws_acm_certificate.viewer.domain_validation_options).resource_record_value
    )
    error_message = "HTTPS viewers require the DNS-validated apex certificate."
  }
  assert {
    condition = (
      aws_route53_zone.delegated.name == var.domain &&
      toset(keys(aws_route53_record.viewer)) == toset(["A", "AAAA"]) &&
      alltrue([for t, r in aws_route53_record.viewer : r.type == t && r.name == "mission-critical.site" &&
        r.zone_id == aws_route53_zone.delegated.zone_id && one(r.alias).name == aws_cloudfront_distribution.edge.domain_name &&
        one(r.alias).zone_id == aws_cloudfront_distribution.edge.hosted_zone_id && !one(r.alias).evaluate_target_health
      ])
    )
    error_message = "Both public apex aliases must point to the distribution, not the ALB."
  }
  assert {
    condition = (
      length(aws_cloudfront_distribution.edge.default_cache_behavior[0].function_association) == 0 &&
      length(aws_cloudfront_distribution.edge.ordered_cache_behavior[0].function_association) == 0 &&
      aws_cloudfront_distribution.edge.ordered_cache_behavior[0].viewer_protocol_policy == "https-only" &&
      aws_cloudfront_distribution.edge.ordered_cache_behavior[0].path_pattern == "/petclinic/api/*" &&
      contains(aws_cloudfront_distribution.edge.ordered_cache_behavior[0].allowed_methods, "POST") &&
      !contains(aws_cloudfront_distribution.edge.default_cache_behavior[0].allowed_methods, "POST")
    )
    error_message = "The demo UI and API must not have a viewer gate; writes remain API-only."
  }
}

run "prepared_eks_origin" {
  command = plan
  module { source = "./cloudfront" }

  variables {
    eks_alb_arn = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:loadbalancer/app/eks/0123456789abcdef"
  }

  assert {
    condition = (
      !aws_cloudfront_distribution.edge.enabled &&
      length(aws_cloudfront_vpc_origin.eks) == 1 &&
      output.internal_alb_dns_name == data.aws_lb.eks[0].dns_name &&
      one(aws_cloudfront_distribution.edge.origin).domain_name == "origin-pending.mission-critical.site" &&
      length(one(aws_cloudfront_distribution.edge.origin).vpc_origin_config) == 0 &&
      one(one(aws_cloudfront_distribution.edge.origin).custom_origin_config).origin_protocol_policy == "https-only" &&
      aws_cloudfront_distribution.edge.default_cache_behavior[0].origin_request_policy_id == null &&
      data.aws_cloudfront_origin_request_policy.except_host.name == "Managed-AllViewerExceptHostHeader" &&
      aws_cloudfront_distribution.edge.ordered_cache_behavior[0].origin_request_policy_id == data.aws_cloudfront_origin_request_policy.except_host.id
    )
    error_message = "An internal ALB alone must leave the distribution on its disabled configuration."
  }
}

run "reject_enabled_without_origin" {
  command = plan
  module { source = "./cloudfront" }
  variables { cloudfront_enabled = true }
  expect_failures = [var.cloudfront_enabled]
}

run "external_eks_origin" {
  command = plan
  module { source = "./cloudfront" }
  variables {
    cloudfront_enabled = true
    eks_alb_arn        = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:loadbalancer/app/eks/0123456789abcdef"
  }
  assert {
    condition = (
      output.static_bucket_name == "petclinic-prod-static" &&
      one(aws_cloudfront_distribution.edge.origin).origin_id == "internal-alb" &&
      aws_cloudfront_distribution.edge.default_cache_behavior[0].target_origin_id == "internal-alb" &&
      [for b in aws_cloudfront_distribution.edge.ordered_cache_behavior : b.path_pattern] == ["/petclinic/api/*", "/petclinic/api"] &&
      alltrue([for b in aws_cloudfront_distribution.edge.ordered_cache_behavior : b.target_origin_id == "internal-alb"])
    )
    error_message = "Provision the static bucket first and keep all traffic on the ALB until cutover."
  }

  assert {
    condition = (
      aws_cloudfront_distribution.edge.web_acl_id == aws_wafv2_web_acl.edge.arn &&
      aws_wafv2_web_acl.edge.scope == "CLOUDFRONT" &&
      length(aws_wafv2_web_acl.edge.default_action[0].allow) == 1 &&
      length(aws_wafv2_web_acl.edge.rule) == 3 &&
      alltrue([for rule in aws_wafv2_web_acl.edge.rule : length(one(rule.override_action).count) == 1])
    )
    error_message = "The public distribution must use the console ACL with all three managed rule groups in Count mode."
  }

  assert {
    condition = (
      aws_cloudfront_distribution.edge.enabled && length(aws_cloudfront_vpc_origin.eks) == 1 &&
      one(aws_cloudfront_vpc_origin.eks[0].vpc_origin_endpoint_config).arn == var.eks_alb_arn &&
      one(aws_cloudfront_vpc_origin.eks[0].vpc_origin_endpoint_config).origin_protocol_policy == "https-only" &&
      one(aws_cloudfront_vpc_origin.eks[0].vpc_origin_endpoint_config).https_port == 443 &&
      data.aws_cloudfront_origin_request_policy.api.name == "Managed-AllViewer" &&
      aws_cloudfront_distribution.edge.default_cache_behavior[0].origin_request_policy_id == data.aws_cloudfront_origin_request_policy.api.id &&
      aws_cloudfront_distribution.edge.ordered_cache_behavior[0].origin_request_policy_id == data.aws_cloudfront_origin_request_policy.api.id &&
      one(aws_cloudfront_distribution.edge.origin).domain_name == data.aws_lb.eks[0].dns_name &&
      length(one(aws_cloudfront_distribution.edge.origin).custom_origin_config) == 0 &&
      one(one(aws_cloudfront_distribution.edge.origin).vpc_origin_config).vpc_origin_id == aws_cloudfront_vpc_origin.eks[0].id
    )
    error_message = "Web and API requests must forward the viewer Host and reach the supplied private EKS ALB over HTTPS on port 443."
  }
}

run "reject_public_eks_origin" {
  command = plan
  module { source = "./cloudfront" }
  variables {
    eks_alb_arn = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:loadbalancer/app/public/0123456789abcdef"
  }
  override_data {
    target = data.aws_lb.eks[0]
    values = { internal = false }
  }
  expect_failures = [data.aws_lb.eks[0]]
}

run "serve_uploaded_static_assets" {
  command = plan
  module { source = "./cloudfront" }

  variables {
    cloudfront_enabled   = true
    eks_alb_arn          = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:loadbalancer/app/eks/0123456789abcdef"
    serve_static_from_s3 = true
  }

  assert {
    condition = (
      aws_cloudfront_distribution.edge.default_cache_behavior[0].target_origin_id == "internal-alb" &&
      [for b in slice(aws_cloudfront_distribution.edge.ordered_cache_behavior, 0, 2) : b.path_pattern] == ["/petclinic/api/*", "/petclinic/api"] &&
      alltrue([for b in slice(aws_cloudfront_distribution.edge.ordered_cache_behavior, 0, 2) : b.target_origin_id == "internal-alb"]) &&
      length(aws_cloudfront_distribution.edge.origin) == 2 &&
      one([for o in aws_cloudfront_distribution.edge.origin : o if o.origin_id == "s3-static"]).domain_name == aws_s3_bucket.static.bucket_regional_domain_name &&
      one([for o in aws_cloudfront_distribution.edge.origin : o if o.origin_id == "s3-static"]).origin_access_control_id == aws_cloudfront_origin_access_control.static.id &&
      aws_cloudfront_origin_access_control.static.origin_access_control_origin_type == "s3" &&
      aws_cloudfront_origin_access_control.static.signing_behavior == "always" &&
      aws_cloudfront_origin_access_control.static.signing_protocol == "sigv4" &&
      aws_s3_bucket_public_access_block.static.block_public_acls &&
      aws_s3_bucket_public_access_block.static.block_public_policy &&
      aws_s3_bucket_public_access_block.static.ignore_public_acls &&
      aws_s3_bucket_public_access_block.static.restrict_public_buckets &&
      aws_s3_bucket_versioning.static.versioning_configuration[0].status == "Enabled" &&
      output.static_bucket_name == "petclinic-prod-static" &&
      length(aws_cloudfront_distribution.edge.ordered_cache_behavior) == 7 &&
      [for b in slice(aws_cloudfront_distribution.edge.ordered_cache_behavior, 2, 7) : b.path_pattern] == ["/assets/*", "/media/*", "/*.js", "/*.css", "/favicon.ico"] &&
      data.aws_cloudfront_cache_policy.optimized.name == "Managed-CachingOptimized" &&
      alltrue([for b in slice(aws_cloudfront_distribution.edge.ordered_cache_behavior, 2, 7) :
        b.target_origin_id == "s3-static" &&
        b.viewer_protocol_policy == "redirect-to-https" &&
        b.cache_policy_id == data.aws_cloudfront_cache_policy.optimized.id &&
        b.origin_request_policy_id == null &&
        b.compress &&
        !contains(b.allowed_methods, "POST")
      ])
    )
    error_message = "Static asset paths must route after the API rules to the private S3 OAC origin with CachingOptimized and without forwarding the viewer Host header."
  }
}

run "serve_serverless_spa_from_s3" {
  command = plan
  module { source = "./cloudfront" }

  variables {
    cloudfront_enabled   = true
    eks_alb_arn          = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:loadbalancer/app/eks/0123456789abcdef"
    serve_static_from_s3 = true
    serve_spa_from_s3    = true
  }

  assert {
    condition = (
      aws_cloudfront_distribution.edge.default_root_object == "index.html" &&
      aws_cloudfront_distribution.edge.default_cache_behavior[0].target_origin_id == "s3-static" &&
      aws_cloudfront_distribution.edge.default_cache_behavior[0].origin_request_policy_id == null &&
      aws_cloudfront_distribution.edge.default_cache_behavior[0].cache_policy_id == data.aws_cloudfront_cache_policy.optimized.id &&
      aws_cloudfront_distribution.edge.default_cache_behavior[0].compress &&
      length(aws_cloudfront_distribution.edge.default_cache_behavior[0].function_association) == 1 &&
      one(aws_cloudfront_distribution.edge.default_cache_behavior[0].function_association).event_type == "viewer-request" &&
      length(aws_cloudfront_distribution.edge.ordered_cache_behavior) == 2 &&
      [for b in aws_cloudfront_distribution.edge.ordered_cache_behavior : b.path_pattern] == ["/petclinic/api/*", "/petclinic/api"] &&
      alltrue([for b in aws_cloudfront_distribution.edge.ordered_cache_behavior :
        b.target_origin_id == "internal-alb" &&
        b.viewer_protocol_policy == "https-only" &&
        b.cache_policy_id == data.aws_cloudfront_cache_policy.disabled.id &&
        b.origin_request_policy_id == data.aws_cloudfront_origin_request_policy.api.id &&
        contains(b.allowed_methods, "POST")
      ])
    )
    error_message = "Serverless SPA mode must serve default routes from private S3 via CloudFront Function while keeping both /petclinic/api/* and /petclinic/api on the internal ALB."
  }
}

run "recover_changed_gateway_arn" {
  command = plan
  module { source = "./cloudfront" }
  variables {
    cloudfront_enabled   = true
    gateway_cluster_name = "petclinic-prod-eks"
    eks_alb_arn          = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:loadbalancer/app/old/0000000000000001"
  }
  override_data {
    target          = data.aws_lb.eks[0]
    override_during = plan
    values = {
      arn                = "arn:aws:elasticloadbalancing:ap-northeast-2:123456789012:loadbalancer/app/new/0000000000000002"
      dns_name           = "internal-new.example.invalid"
      internal           = true
      load_balancer_type = "application"
      vpc_id             = "vpc-00000000000000001"
    }
  }
  assert {
    condition     = one(aws_cloudfront_vpc_origin.eks[0].vpc_origin_endpoint_config).arn == data.aws_lb.eks[0].arn && data.aws_lb.eks[0].arn != var.eks_alb_arn
    error_message = "Active traffic must use the live internal Gateway after its ARN changes."
  }
}

run "empty_web_bucket_during_teardown" {
  command = plan
  module { source = "./cloudfront" }
  variables { web_bucket_force_destroy = true }
  assert {
    condition     = aws_s3_bucket.static.force_destroy
    error_message = "The web bucket must remove all versions when teardown is enabled."
  }
}
