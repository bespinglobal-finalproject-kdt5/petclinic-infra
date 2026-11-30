locals {
  alb_origin_id = "internal-alb"
  edge_tags     = { project = "petclinic", environment = "prod", component = "network" }
}

resource "aws_cloudfront_distribution" "edge" {
  web_acl_id      = aws_wafv2_web_acl.edge.arn
  enabled         = var.cloudfront_enabled
  is_ipv6_enabled = true
  aliases         = [var.domain]
  tags            = merge(local.edge_tags, { Name = "petclinic-prod-edge-distribution" })

  origin {
    # CloudFront requires one origin even while disabled. No DNS record is created for this name.
    domain_name = var.cloudfront_enabled ? local.alb_dns_name : "origin-pending.${var.domain}"
    origin_id   = local.alb_origin_id

    dynamic "vpc_origin_config" {
      for_each = var.cloudfront_enabled ? aws_cloudfront_vpc_origin.eks : []
      content {
        vpc_origin_id = vpc_origin_config.value.id
      }
    }

    dynamic "custom_origin_config" {
      for_each = var.cloudfront_enabled ? [] : [1]
      content {
        http_port              = 80
        https_port             = 443
        origin_protocol_policy = "https-only"
        origin_ssl_protocols   = ["TLSv1.2"]
      }
    }
  }

  dynamic "origin" {
    for_each = var.serve_static_from_s3 ? [1] : []
    content {
      domain_name              = aws_s3_bucket.static.bucket_regional_domain_name
      origin_id                = "s3-static"
      origin_access_control_id = aws_cloudfront_origin_access_control.static.id
    }
  }

  default_cache_behavior {
    origin_request_policy_id = var.cloudfront_enabled ? data.aws_cloudfront_origin_request_policy.api.id : null
    target_origin_id         = local.alb_origin_id
    allowed_methods          = ["GET", "HEAD"]
    cached_methods           = ["GET", "HEAD"]
    cache_policy_id          = data.aws_cloudfront_cache_policy.disabled.id
    viewer_protocol_policy   = "redirect-to-https"
  }

  ordered_cache_behavior {
    path_pattern             = "/petclinic/api/*"
    target_origin_id         = local.alb_origin_id
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    cache_policy_id          = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id = var.cloudfront_enabled ? data.aws_cloudfront_origin_request_policy.api.id : data.aws_cloudfront_origin_request_policy.except_host.id
    viewer_protocol_policy   = "https-only"
  }

  dynamic "ordered_cache_behavior" {
    for_each = var.serve_static_from_s3 ? ["/assets/*", "/media/*", "/*.js", "/*.css", "/favicon.ico"] : []
    content {
      path_pattern           = ordered_cache_behavior.value
      target_origin_id       = "s3-static"
      viewer_protocol_policy = "redirect-to-https"
      allowed_methods        = ["GET", "HEAD", "OPTIONS"]
      cached_methods         = ["GET", "HEAD"]
      cache_policy_id        = data.aws_cloudfront_cache_policy.optimized.id
      compress               = true
    }
  }

  custom_error_response {
    error_code            = 404
    error_caching_min_ttl = 0
  }

  restrictions {
    geo_restriction { restriction_type = "none" }
  }

  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate_validation.viewer.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }
}
