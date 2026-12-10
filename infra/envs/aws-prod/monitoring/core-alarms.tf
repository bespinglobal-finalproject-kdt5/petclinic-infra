variable "alarm_active_target_tag" {
  description = "실제 트래픽을 받는 대상 그룹의 Gateway API resource 태그. Blue/Green 전환 때 함께 변경한다."
  type        = string
  default     = null
}
variable "distribution_id" { type = string }
variable "spa_function_name" { type = string }
variable "grafana_id" { type = string }
variable "db_id" { type = string }
variable "alb_suffix" { type = string }
variable "cluster_name" { type = string }
variable "tunnel1_ip" { type = string }
variable "vpn_enabled" { type = bool }
variable "edge_enabled" { type = bool }

data "aws_lb_target_group" "active" {
  count = var.alarm_active_target_tag == null ? 0 : 1
  tags = {
    "gateway.k8s.aws.alb/resource" = var.alarm_active_target_tag
    "elbv2.k8s.aws/cluster"        = var.cluster_name
  }
}

locals {
  edge_dims   = { DistributionId = var.distribution_id, Region = "Global" }
  target_dims = { LoadBalancer = var.alb_suffix, TargetGroup = try(data.aws_lb_target_group.active[0].arn_suffix, null) }
  core_rules = {
    edge-5xx             = { region = "use1", namespace = "AWS/CloudFront", metric = "5xxErrorRate", dims = local.edge_dims, stat = "Average", op = "GreaterThanThreshold", threshold = 3, period = 60, periods = 2, missing = "missing", description = "웹 또는 API 서버 오류 증가. CloudFront 요청량과 경로별 상태를 확인하세요." }
    edge-function-errors = { region = "use1", namespace = "AWS/CloudFront", metric = "FunctionExecutionErrors", dims = { DistributionId = var.distribution_id, FunctionName = var.spa_function_name, Region = "Global" }, stat = "Sum", op = "GreaterThanThreshold", threshold = 0, period = 60, periods = 1, missing = "notBreaching", description = "화면 경로 처리 함수 실행 실패. 하위 주소 직접 접속과 함수 배포 이력을 확인하세요." }
    grafana-ec2          = { region = "seoul", namespace = "AWS/EC2", metric = "StatusCheckFailed", dims = { InstanceId = var.grafana_id }, stat = "Maximum", op = "GreaterThanOrEqualToThreshold", threshold = 1, period = 60, periods = 2, missing = "missing", description = "관제 서버 EC2 검사 실패. AWS에서 상태를 확인하고 진료 웹도 별도로 확인하세요." }
  }
  alb_rules = {
    alb-healthy-warning  = { region = "seoul", namespace = "AWS/ApplicationELB", metric = "HealthyHostCount", dims = local.target_dims, stat = "Minimum", op = "LessThanThreshold", threshold = var.alarm_min_healthy_targets, period = 60, periods = 2, missing = "missing", description = "현재 요청을 받는 WAS 대상이 ${var.alarm_min_healthy_targets}개 미만입니다. 파드 준비 상태와 활성 HTTPRoute를 확인하세요." }
    alb-healthy-critical = { region = "seoul", namespace = "AWS/ApplicationELB", metric = "HealthyHostCount", dims = local.target_dims, stat = "Minimum", op = "LessThanThreshold", threshold = 1, period = 60, periods = 1, missing = "missing", description = "활성 그룹 정상 대상 없음. 외부 API와 HTTPRoute 가중치를 확인하세요." }
    alb-5xx              = { region = "seoul", namespace = "AWS/ApplicationELB", metric = "HTTPCode_ELB_5XX_Count", dims = { LoadBalancer = var.alb_suffix }, stat = "Sum", op = "GreaterThanThreshold", threshold = 0, period = 60, periods = 1, missing = "notBreaching", description = "ALB 자체 응답 오류. WAS가 반환한 오류와 구분하세요." }
  }
  vpn_rules = {
    vpn-tunnel1 = { region = "seoul", namespace = "AWS/VPN", metric = "TunnelState", dims = { TunnelIpAddress = var.tunnel1_ip }, stat = "Minimum", op = "LessThanThreshold", threshold = 1, period = 60, periods = 2, missing = "missing", description = "Azure와 연결한 1번 터널 중단. Azure 구독 수신도 따로 확인하세요." }
  }
  rules = merge(
    local.delivery_rules, local.outside_rules, local.waf_count_rules,
    { for k, v in local.frontend_rules : k => v if var.edge_enabled },
    local.db_rules,
    { for k, v in local.latency_rules : k => v if var.alarm_active_target_tag != null },
    { for k, v in local.core_rules : k => v if v.region != "use1" || var.edge_enabled },
    { for k, v in local.alb_rules : k => v if var.alarm_active_target_tag != null },
    { for k, v in local.vpn_rules : k => v if var.vpn_enabled },
  )
}

resource "aws_cloudwatch_metric_alarm" "service" {
  for_each            = local.rules
  region              = var.regions[each.value.region]
  alarm_name          = "petclinic-${var.environment}-${each.key}"
  alarm_description   = each.value.description
  namespace           = each.value.namespace
  metric_name         = each.value.metric
  dimensions          = each.value.dims
  statistic           = startswith(each.value.stat, "p") ? null : each.value.stat
  extended_statistic  = startswith(each.value.stat, "p") ? each.value.stat : null
  comparison_operator = each.value.op
  threshold           = each.value.threshold
  period              = each.value.period
  evaluation_periods  = each.value.periods
  treat_missing_data  = each.value.missing
  alarm_actions       = [aws_sns_topic.alerts[each.value.region].arn]
  ok_actions          = [aws_sns_topic.alerts[each.value.region].arn]
}

variable "alarm_min_healthy_targets" {
  description = "활성 ALB 대상 그룹에서 유지해야 할 최소 정상 대상 수. PROD는 HPA 최소 파드 수와 맞춘다."
  type        = number
  default     = 1
  validation {
    condition     = var.alarm_min_healthy_targets >= 1 && floor(var.alarm_min_healthy_targets) == var.alarm_min_healthy_targets
    error_message = "정상 대상 최소 개수는 1 이상의 정수여야 합니다."
  }
}
