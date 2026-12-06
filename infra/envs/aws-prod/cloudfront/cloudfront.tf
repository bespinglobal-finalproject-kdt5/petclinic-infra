locals {
  alb_origin_id    = "internal-alb"
  s3_origin_id     = "s3-static"
  enable_s3_origin = var.serve_static_from_s3 || var.serve_spa_from_s3
  edge_tags        = { project = "petclinic", environment = "prod", component = "network" }
}

resource "aws_cloudfront_distribution" "edge" {
  # [유지] 기존 WAFv2 전역 ACL 연결 유지
  web_acl_id      = aws_wafv2_web_acl.edge.arn
  enabled         = var.cloudfront_enabled
  is_ipv6_enabled = true
  aliases         = [var.domain]
  # [추가] 서버리스 SPA 전환 시 루트 기본 문서로 index.html 지정
  default_root_object = var.serve_spa_from_s3 ? "index.html" : null
  tags                = merge(local.edge_tags, { Name = "petclinic-prod-edge-distribution" })

  origin {
    # [유지] 백엔드 API(/petclinic/api/*)용 Internal ALB VPC Origin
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

  # [변경] 정적 캐싱 또는 서버리스 SPA 모드에서 Private S3 + OAC 오리진 연결
  dynamic "origin" {
    for_each = local.enable_s3_origin ? [1] : []
    content {
      domain_name              = aws_s3_bucket.static.bucket_regional_domain_name
      origin_id                = local.s3_origin_id
      origin_access_control_id = aws_cloudfront_origin_access_control.static.id
    }
  }

  # [변경] 기본 동작(*): serve_spa_from_s3 = true이면 EKS web 파드 대신 S3에서 직접 서빙
  default_cache_behavior {
    target_origin_id       = var.serve_spa_from_s3 ? local.s3_origin_id : local.alb_origin_id
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = var.serve_spa_from_s3 ? ["GET", "HEAD", "OPTIONS"] : ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    cache_policy_id        = var.serve_spa_from_s3 ? data.aws_cloudfront_cache_policy.optimized.id : data.aws_cloudfront_cache_policy.disabled.id
    compress               = var.serve_spa_from_s3

    # [중요] S3 오리진 사용 시 origin_request_policy_id(Managed-AllViewer)는 반드시 null!
    # Host 헤더(mission-critical.site)가 S3로 전달되면 OAC 서명 오류(SignatureDoesNotMatch)가 발생함
    origin_request_policy_id = var.serve_spa_from_s3 ? null : (var.cloudfront_enabled ? data.aws_cloudfront_origin_request_policy.api.id : null)

    # [추가] 기존 Nginx의 'try_files $uri $uri/ /index.html;' 역할을 엣지에서 수행
    dynamic "function_association" {
      for_each = var.serve_spa_from_s3 ? [1] : []
      content {
        event_type   = "viewer-request"
        function_arn = aws_cloudfront_function.spa_rewrite.arn
      }
    }
  }

  # [수정] 백엔드 API 경로(/petclinic/api/* 및 끝 슬래시 없는 /petclinic/api 정확 일치)를 모두 Internal ALB -> EKS was 파드(9966)로 전달
  # 주의: /petclinic/api/* 만 두면 /petclinic/api 가 default_cache_behavior(S3 + spa_rewrite)로 빠져 index.html을 반환하는 버그 발생
  dynamic "ordered_cache_behavior" {
    for_each = ["/petclinic/api/*", "/petclinic/api"]
    content {
      path_pattern             = ordered_cache_behavior.value
      target_origin_id         = local.alb_origin_id
      allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
      cached_methods           = ["GET", "HEAD"]
      cache_policy_id          = data.aws_cloudfront_cache_policy.disabled.id
      origin_request_policy_id = var.cloudfront_enabled ? data.aws_cloudfront_origin_request_policy.api.id : data.aws_cloudfront_origin_request_policy.except_host.id
      viewer_protocol_policy   = "https-only"
    }
  }

  # [변경] 서버리스 SPA 모드(serve_spa_from_s3 = true)에서는 default_cache_behavior가 이미 S3 + CachingOptimized이므로
  # 중복된 5개 정적 경로 규칙을 제거 (롤백용으로 serve_spa_from_s3 = false일 때만 유지)
  dynamic "ordered_cache_behavior" {
    for_each = !var.serve_spa_from_s3 && var.serve_static_from_s3 ? ["/assets/*", "/media/*", "/*.js", "/*.css", "/favicon.ico"] : []
    content {
      path_pattern           = ordered_cache_behavior.value
      target_origin_id       = local.s3_origin_id
      viewer_protocol_policy = "redirect-to-https"
      allowed_methods        = ["GET", "HEAD", "OPTIONS"]
      cached_methods         = ["GET", "HEAD"]
      cache_policy_id        = data.aws_cloudfront_cache_policy.optimized.id
      compress               = true
    }
  }

  # [유지] 404 오캐싱 방지 (주의: 여기서 404 -> /index.html 변환 금지! API 404 응답이 깨짐)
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

# [추가] CloudFront 추가 지표(Additional Metrics) 활성화
# - 기본 무료 지표(Requests, 4xxErrorRate, 5xxErrorRate 등)에는 엣지 캐시 적중률과 오리진 지연이 포함되지 않는다.
# - 이 리소스를 켜면 us-east-1 CloudWatch(AWS/CloudFront)에 CacheHitRate(엣지 적중률), OriginLatency 등이 실시간 집계된다.
# - 운영 관제 목적: CacheHitRate 하락 + 4xx 급증 동시 발생 시 S3 정적 파일 누락/OAC 오류를 조기 감지하고,
#   정상 배포 후 캐시 무효화(적중률만 일시 하락) 구간과 구분한다.
# - 주의: Grafana CloudWatch DataSource에서 반드시 리전을 us-east-1로 지정해야 조회된다.
# - 과금: 웹사이트 트래픽(접속 수)과 무관하게 CloudWatch 추가 메트릭 월 정액(최대 8개 × $0.30/월 ≈ 최대 $2.40/월)이 부과되며,
#   Grafana가 CloudWatch API(GetMetricData)로 메트릭을 조회할 때 별도로 CloudWatch API 조회 요금(1,000 메트릭 요청당 $0.01)이 적용된다.
resource "aws_cloudfront_monitoring_subscription" "edge" {
  distribution_id = aws_cloudfront_distribution.edge.id

  monitoring_subscription {
    realtime_metrics_subscription_config {
      # Enabled 설정 시 1분 단위 추가 메트릭(CacheHitRate, OriginLatency 등)을 CloudWatch(us-east-1)로 발행
      realtime_metrics_subscription_status = "Enabled"
    }
  }
}
