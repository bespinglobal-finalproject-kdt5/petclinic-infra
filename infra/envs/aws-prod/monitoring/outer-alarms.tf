variable "external_checks" {
  description = "외부에서 개인정보 없이 확인할 공개 경로와 정상 문구. API는 DB가 실패하면 비정상 응답을 주는 경로만 추가한다."
  type        = map(object({ path = string, marker = string }))
  default     = {}
  validation {
    condition     = alltrue([for k, v in var.external_checks : contains(["web", "api"], k) && startswith(v.path, "/") && length(trimspace(v.marker)) > 0 && length(v.marker) <= 255])
    error_message = "web 또는 api 키, 슬래시로 시작하는 경로, 1~255자의 고유 문구가 필요합니다."
  }
}
variable "domain" { type = string }
variable "nat_ids" { type = map(string) }
variable "cert_arns" { type = map(string) }
variable "log_function" { type = string }
variable "streams" { type = map(string) }
variable "waf_name" { type = string }
variable "waf_rules" { type = map(string) }

resource "aws_route53_health_check" "external" {
  for_each          = var.external_checks
  fqdn              = var.domain
  type              = "HTTPS_STR_MATCH"
  port              = 443
  resource_path     = each.value.path
  search_string     = each.value.marker
  enable_sni        = true
  failure_threshold = 3
  request_interval  = 30
  tags              = { Name = "petclinic-${var.environment}-${each.key}" }
}

locals {
  frontend_rules = {
    edge-4xx   = { region = "use1", namespace = "AWS/CloudFront", metric = "4xxErrorRate", dims = local.edge_dims, stat = "Average", op = "GreaterThanThreshold", threshold = 5, period = 60, periods = 2, missing = "missing", description = "웹 파일 경로·S3 권한·정상적인 API 인증 거부를 나눠 확인하세요." }
    edge-cache = { region = "use1", namespace = "AWS/CloudFront", metric = "CacheHitRate", dims = local.edge_dims, stat = "Average", op = "LessThanThreshold", threshold = 85, period = 60, periods = 10, missing = "missing", description = "캐시 적중률 저하. 배포 직후와 캐시 키 변경을 확인하세요." }
  }
  delivery_rules = {
    nat-service-ports    = { region = "seoul", namespace = "AWS/NATGateway", metric = "ErrorPortAllocation", dims = { NatGatewayId = var.nat_ids.service }, stat = "Sum", op = "GreaterThanThreshold", threshold = 0, period = 60, periods = 5, missing = "notBreaching", description = "해당 NAT의 외부 통신과 재시도를 확인하세요." }
    nat-service-drops    = { region = "seoul", namespace = "AWS/NATGateway", metric = "PacketsDropCount", dims = { NatGatewayId = var.nat_ids.service }, stat = "Sum", op = "GreaterThanThreshold", threshold = 0, period = 60, periods = 5, missing = "notBreaching", description = "해당 NAT의 외부 통신과 재시도를 확인하세요." }
    nat-management-ports = { region = "seoul", namespace = "AWS/NATGateway", metric = "ErrorPortAllocation", dims = { NatGatewayId = var.nat_ids.management }, stat = "Sum", op = "GreaterThanThreshold", threshold = 0, period = 60, periods = 5, missing = "notBreaching", description = "해당 NAT의 외부 통신과 재시도를 확인하세요." }
    nat-management-drops = { region = "seoul", namespace = "AWS/NATGateway", metric = "PacketsDropCount", dims = { NatGatewayId = var.nat_ids.management }, stat = "Sum", op = "GreaterThanThreshold", threshold = 0, period = 60, periods = 5, missing = "notBreaching", description = "해당 NAT의 외부 통신과 재시도를 확인하세요." }
    log-lambda-errors    = { region = "seoul", namespace = "AWS/Lambda", metric = "Errors", dims = { FunctionName = var.log_function }, stat = "Sum", op = "GreaterThanThreshold", threshold = 0, period = 60, periods = 1, missing = "notBreaching", description = "로그 분리 Lambda 처리 실패 또는 제한. 함수 로그와 실제 S3 도착을 확인하세요." }
    log-lambda-throttles = { region = "seoul", namespace = "AWS/Lambda", metric = "Throttles", dims = { FunctionName = var.log_function }, stat = "Sum", op = "GreaterThanThreshold", threshold = 0, period = 60, periods = 1, missing = "notBreaching", description = "로그 분리 Lambda 처리 실패 또는 제한. 함수 로그와 실제 S3 도착을 확인하세요." }
    cert-use1            = { region = "use1", namespace = "AWS/CertificateManager", metric = "DaysToExpiry", dims = { CertificateArn = var.cert_arns.use1 }, stat = "Minimum", op = "LessThanThreshold", threshold = 30, period = 86400, periods = 1, missing = "missing", description = "HTTPS 인증서 만료까지 30일 미만입니다. 갱신과 DNS 검증 기록을 확인하세요." }
    cert-seoul           = { region = "seoul", namespace = "AWS/CertificateManager", metric = "DaysToExpiry", dims = { CertificateArn = var.cert_arns.seoul }, stat = "Minimum", op = "LessThanThreshold", threshold = 30, period = 86400, periods = 1, missing = "missing", description = "HTTPS 인증서 만료까지 30일 미만입니다. 갱신과 DNS 검증 기록을 확인하세요." }
  }
  waf_count_rules = { for k, metric in var.waf_rules : "waf-${k}" => {
    region = "use1", namespace = "AWS/WAFV2", metric = "CountedRequests", dims = { WebACL = var.waf_name, Rule = metric }, stat = "Sum", op = "GreaterThanThreshold", threshold = 500, period = 300, periods = 1, missing = "notBreaching", description = "WAF 탐지 급증. 차단이나 침해로 단정하지 말고 요청 규칙과 부하 시험 이력을 확인하세요."
  } }
  outside_rules = { for k, check in aws_route53_health_check.external : "public-${k}" => {
    region = "use1", namespace = "AWS/Route53", metric = "HealthCheckStatus", dims = { HealthCheckId = check.id }, stat = "Minimum", op = "LessThanThreshold", threshold = 1, period = 60, periods = 2, missing = "missing", description = k == "api" ? "외부 API의 DB 조회 검사 실패. 화면이 열려도 보호자 조회가 안 될 수 있습니다. CloudFront·ALB·활성 WAS·DB 경로를 확인하세요. 이 경보만으로 DB 자체 장애를 단정하지 않습니다." : "외부 HTTPS 상태 또는 기대 문구가 다릅니다. 화면과 API 결과를 구분하세요."
  } }
}

# 정상 버퍼 대기를 바로 장애로 판단하지 않는다. 입력이 이어지는 두 번의 15분 구간에서 저장 성공이 없으면 확인한다.
resource "aws_cloudwatch_metric_alarm" "firehose" {
  for_each            = var.streams
  alarm_name          = "petclinic-${var.environment}-firehose-${each.key}"
  alarm_description   = "로그 유입이 있는 15분 구간 두 번 연속 S3 저장 성공이 없습니다. 버퍼·권한·마지막 S3 객체와 DataFreshness를 확인하세요."
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  threshold           = 0
  treat_missing_data  = "missing"
  alarm_actions       = [aws_sns_topic.alerts["seoul"].arn]
  ok_actions          = [aws_sns_topic.alerts["seoul"].arn]
  metric_query {
    id          = "stalled"
    expression  = "IF(incoming>0,IF(FILL(success,0)<1,1,0),0)"
    return_data = true
  }
  dynamic "metric_query" {
    for_each = { incoming = "IncomingRecords", success = "DeliveryToS3.Success" }
    content {
      id          = metric_query.key
      return_data = false
      metric {
        namespace   = "AWS/Firehose"
        metric_name = metric_query.value
        stat        = "Sum"
        period      = 900
        dimensions  = { DeliveryStreamName = each.value }
      }
    }
  }
}

# 입력량이 줄어도 대기 중인 레코드가 오래 남는 상황을 성공 건수 검사와 함께 본다.
# 지표 자체가 없으면 무조건 정상/장애로 단정하지 않고 수집·입력 상태를 확인한다.
resource "aws_cloudwatch_metric_alarm" "firehose_freshness" {
  for_each            = var.streams
  alarm_name          = "petclinic-${var.environment}-firehose-${each.key}-freshness"
  alarm_description   = "가장 오래 대기한 로그가 15분을 넘는 상태가 3분 지속됩니다. Firehose 오류와 S3 마지막 도착 시각을 확인하세요."
  namespace           = "AWS/Firehose"
  metric_name         = "DeliveryToS3.DataFreshness"
  dimensions          = { DeliveryStreamName = each.value }
  statistic           = "Maximum"
  comparison_operator = "GreaterThanThreshold"
  threshold           = 900
  period              = 60
  evaluation_periods  = 3
  treat_missing_data  = "missing"
  alarm_actions       = [aws_sns_topic.alerts["seoul"].arn]
  ok_actions          = [aws_sns_topic.alerts["seoul"].arn]
}
