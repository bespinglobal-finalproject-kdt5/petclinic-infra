data "aws_cloudfront_origin_request_policy" "api" {
  name = "Managed-AllViewer"
}

data "aws_cloudfront_origin_request_policy" "except_host" {
  name = "Managed-AllViewerExceptHostHeader"
}

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

data "aws_lb" "eks" {
  count = var.cloudfront_enabled || var.eks_alb_arn != null ? 1 : 0
  arn   = var.cloudfront_enabled && var.gateway_cluster_name != null ? null : var.eks_alb_arn
  tags = var.cloudfront_enabled && var.gateway_cluster_name != null ? {
    "elbv2.k8s.aws/cluster"     = var.gateway_cluster_name
    "gateway.k8s.aws.alb/stack" = "petclinic/petclinic-internal"
  } : null

  lifecycle {
    postcondition {
      condition     = self.internal && self.load_balancer_type == "application" && self.vpc_id == var.vpc_id
      error_message = "The EKS origin must be an internal Application Load Balancer in the Seoul service VPC."
    }
  }
}

data "aws_ec2_managed_prefix_list" "cloudfront_origin" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}
