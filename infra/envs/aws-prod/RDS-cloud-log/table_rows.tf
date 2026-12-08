# 12월 7일 수동 표 8행. 메트릭은 AWS가 이미 쌓는다. 여기서는 Grafana가 읽을 이름만 고정한다.
# 대시보드 JSON은 Explore에서 값이 나온 뒤에 넣는다. WAF 원문은 S3만(Grafana 아님).
locals {
  grafana_cloudwatch_rows = {
    # 1행. Grafana가 CloudWatch를 읽게 하는 DS. 키는 YAML에 없고 EC2 IAM을 쓴다.
    cloudwatch_datasource = {
      grafana_uid    = "cloudwatch-prod"
      auth_type      = "default"
      default_region = "ap-northeast-2"
    }
    # 2행. 정적 사이트 캐시 적중. 네임스페이스 AWS/CloudFront, 리전 us-east-1. DistributionId는 배포 ID.
    cloudfront_cache_hit_rate = {
      namespace = "AWS/CloudFront"
      metric    = "CacheHitRate"
      region    = "us-east-1"
      statistic = "Average"
    }
    # 3행. 뷰어 5xx 비율. DR 조건 ②를 사람이 CloudWatch·Grafana에서 볼 때 이 이름을 쓴다.
    cloudfront_5xx_error_rate = {
      namespace = "AWS/CloudFront"
      metric    = "5xxErrorRate"
      region    = "us-east-1"
      statistic = "Average"
    }
    # 4행. Standard Logs v2는 cloudfront/logging.tf가 이미 서울 S3로 보낸다. Grafana 패널이 아니라 로그 창고다.
    cloudfront_standard_logs_v2 = {
      enabled_in = "infra/envs/aws-prod/cloudfront/logging.tf"
    }
    # 5행. 허용 요청 수. AWS/WAFV2, us-east-1, WebACL·Rule·Region 디멘션. 규칙별 Count는 waf.tf cloudwatch_metrics_enabled.
    waf_allowed_requests = {
      namespace = "AWS/WAFV2"
      metric    = "AllowedRequests"
      region    = "us-east-1"
      statistic = "Sum"
    }
    # 6행. 메트릭은 CountedRequests. 원문 로그는 cloudfront/waf-logging.tf → 서울 S3 waf/. Grafana는 안 읽는다.
    # 지금은 waf.tf 규칙이 Count라 BLOCK만 남기면 파일이 없다. Firehose 필터는 COUNT와 BLOCK을 남긴다.
    waf_counted_requests = {
      namespace = "AWS/WAFV2"
      metric    = "CountedRequests"
      region    = "us-east-1"
      statistic = "Sum"
    }
    # 7행. ALB가 타깃에 넘긴 5xx. AWS/ApplicationELB, ap-northeast-2, LoadBalancer 디멘션.
    alb_target_5xx = {
      namespace = "AWS/ApplicationELB"
      metric    = "HTTPCode_Target_5XX_Count"
      region    = "ap-northeast-2"
      statistic = "Sum"
    }
    # 8행. 타깃 응답 시간. 같은 ALB 디멘션. 단위는 초.
    alb_target_response_time = {
      namespace = "AWS/ApplicationELB"
      metric    = "TargetResponseTime"
      region    = "ap-northeast-2"
      statistic = "Average"
    }
  }

  # 12월 9일 Proxy 표. 위 8행 맵과 속성이 달라 같은 맵에 넣지 않는다.
  # ProxyName만 지정하면 엔드포인트·타깃별로 쪼개지지 않은 합계를 읽는다.
  rds_proxy_grafana_rows = {
    client_connections = {
      namespace  = "AWS/RDS"
      metric     = "ClientConnections"
      region     = "ap-northeast-2"
      statistic  = "Sum"
      dimensions = { ProxyName = var.db_proxy_name }
    }
    database_connections = {
      namespace  = "AWS/RDS"
      metric     = "DatabaseConnections"
      region     = "ap-northeast-2"
      statistic  = "Sum"
      dimensions = { ProxyName = var.db_proxy_name }
    }
    max_database_connections_allowed = {
      namespace  = "AWS/RDS"
      metric     = "MaxDatabaseConnectionsAllowed"
      region     = "ap-northeast-2"
      statistic  = "Sum"
      dimensions = { ProxyName = var.db_proxy_name }
    }
    borrow_latency = {
      namespace  = "AWS/RDS"
      metric     = "DatabaseConnectionsBorrowLatency"
      region     = "ap-northeast-2"
      statistic  = "Average"
      dimensions = { ProxyName = var.db_proxy_name }
    }
    connections_in_transaction = {
      namespace  = "AWS/RDS"
      metric     = "DatabaseConnectionsCurrentlyInTransaction"
      region     = "ap-northeast-2"
      statistic  = "Sum"
      dimensions = { ProxyName = var.db_proxy_name }
    }
  }
}
