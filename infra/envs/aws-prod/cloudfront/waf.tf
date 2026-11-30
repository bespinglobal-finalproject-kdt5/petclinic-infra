# CloudFront 전역 ACL은 us-east-1에서 관리한다. 콘솔에서 만든 이름과 지표를 유지한다.
resource "aws_wafv2_web_acl" "edge" {
  region = "us-east-1"
  name   = "CreatedByCloudFront-39992858"
  scope  = "CLOUDFRONT"

  default_action {
    allow {}
  }

  # 우선순위가 낮은 숫자부터 평가한다. 세 그룹 모두 탐지 결과만 집계한다.
  dynamic "rule" {
    for_each = {
      AWSManagedRulesAmazonIpReputationList = 0
      AWSManagedRulesCommonRuleSet          = 1
      AWSManagedRulesKnownBadInputsRuleSet  = 2
    }
    content {
      name     = "AWS-${rule.key}"
      priority = rule.value

      override_action {
        count {}
      }

      statement {
        managed_rule_group_statement {
          name        = rule.key
          vendor_name = "AWS"
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = true
        metric_name                = "AWS-${rule.key}"
        sampled_requests_enabled   = true
      }
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "CreatedByCloudFront-39992858"
    sampled_requests_enabled   = true
  }
}
