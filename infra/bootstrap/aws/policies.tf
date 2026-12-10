# Keys match the existing inline policy names and their Terraform addresses.
locals {
  state_key       = "petclinic/aws-prod/terraform.tfstate"
  prod_inputs_key = "petclinic/aws-prod/config/terraform.tfvars.json"
  plan_policies = merge(
    {
      PetClinicPlanReadAuditResources = [
        {
          Sid    = "BucketMetadata"
          Effect = "Allow"
          Action = [
            "s3:GetAccelerateConfiguration",
            "s3:GetBucketAcl",
            "s3:GetBucketCORS",
            "s3:GetBucketLogging",
            "s3:GetBucketObjectLockConfiguration",
            "s3:GetBucketOwnershipControls",
            "s3:GetBucketPolicy",
            "s3:GetBucketPublicAccessBlock",
            "s3:GetBucketRequestPayment",
            "s3:GetBucketTagging",
            "s3:GetBucketVersioning",
            "s3:GetBucketWebsite",
            "s3:GetEncryptionConfiguration",
            "s3:GetLifecycleConfiguration",
            "s3:GetReplicationConfiguration",
          ]
          Resource = [
            "arn:aws:s3:::petclinic-prod-audit-${var.aws_account_id}",
            "arn:aws:s3:::petclinic-prod-audit-cloudtrail-${var.aws_account_id}",
            "arn:aws:s3:::petclinic-prod-cw-archive-${var.aws_account_id}",
            "arn:aws:s3:::petclinic-prod-access-logs-${var.aws_account_id}",
          ]
        },
        {
          Sid      = "DBParameterGroup"
          Effect   = "Allow"
          Action   = ["rds:ListTagsForResource"]
          Resource = ["arn:aws:rds:${var.aws_region}:${var.aws_account_id}:pg:petclinic-prod-postgres16"]
        },
        {
          Sid    = "TrailSettings"
          Effect = "Allow"
          Action = [
            "cloudtrail:GetEventSelectors",
            "cloudtrail:GetTrail",
            "cloudtrail:GetTrailStatus",
            "cloudtrail:ListTags",
          ]
          Resource = [
            "arn:aws:cloudtrail:${var.aws_region}:${var.aws_account_id}:trail/petclinic-prod-management-events",
            "arn:aws:cloudtrail:${var.aws_region}:${var.aws_account_id}:trail/petclinic-prod-s3-write-events",
          ]
        },
        {
          Sid    = "LogRouter"
          Effect = "Allow"
          Action = [
            "lambda:GetFunction",
            "lambda:GetFunctionCodeSigningConfig",
            "lambda:GetFunctionConcurrency",
            "lambda:GetRuntimeManagementConfig",
          ]
          Resource = ["arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:petclinic-prod-eks-log-split"]
        },
      ]
      PetClinicTerraformPlanReadExtras = [
        {
          Sid    = "ReadCloudFrontPoliciesAndOriginAccessControl"
          Effect = "Allow"
          Action = [
            "cloudfront:GetCachePolicy",
            "cloudfront:GetOriginAccessControl",
            "cloudfront:GetOriginRequestPolicy",
          ]
          Resource = "*"
        },
        {
          Sid    = "ReadSeoulLoadBalancerSettings"
          Effect = "Allow"
          Action = [
            "elasticloadbalancing:DescribeTags",
            "elasticloadbalancing:DescribeTargetGroupAttributes",
          ]
          Resource = "*"
          Condition = {
            StringEquals = {
              "aws:RequestedRegion" = var.aws_region
            }
          }
        },
        {
          Sid    = "ReadPetClinicRolesAndPolicies"
          Effect = "Allow"
          Action = [
            "iam:GetRole",
            "iam:GetPolicy",
          ]
          Resource = [
            "arn:aws:iam::${var.aws_account_id}:role/petclinic-*",
            "arn:aws:iam::${var.aws_account_id}:policy/petclinic-*",
          ]
        },
        {
          Sid    = "ReadPetClinicDatabaseTags"
          Effect = "Allow"
          Action = "rds:ListTagsForResource"
          Resource = [
            "arn:aws:rds:${var.aws_region}:${var.aws_account_id}:db:petclinic-db",
            "arn:aws:rds:${var.aws_region}:${var.aws_account_id}:subgrp:db-subnet-group",
          ]
        },
        {
          Sid      = "ReadStaticBucketPolicy"
          Effect   = "Allow"
          Action   = "s3:GetBucketPolicy"
          Resource = "arn:aws:s3:::${var.static_bucket_name}"
        },
        {
          Sid      = "ReadCloudFrontWebACL"
          Effect   = "Allow"
          Action   = "wafv2:GetWebACL"
          Resource = "arn:aws:wafv2:us-east-1:${var.aws_account_id}:global/webacl/${var.web_acl_name}/*"
        },
        {
          Sid    = "ReadPetClinicSpaFunction"
          Effect = "Allow"
          Action = [
            "cloudfront:DescribeFunction",
            "cloudfront:GetFunction",
          ]
          Resource = "arn:aws:cloudfront::${var.aws_account_id}:function/petclinic-prod-spa-rewrite"
        },
      ]
      PetClinicTerraformPlanReadExtras2 = [
        {
          Effect   = "Allow"
          Action   = "cloudfront:GetVpcOrigin"
          Resource = "arn:aws:cloudfront::${var.aws_account_id}:vpcorigin/*"
        },
        {
          Effect   = "Allow"
          Action   = "elasticloadbalancing:DescribeListenerAttributes"
          Resource = "*"
          Condition = {
            StringEquals = {
              "aws:RequestedRegion" = var.aws_region
            }
          }
        },
        {
          Effect   = "Allow"
          Action   = "iam:GetInstanceProfile"
          Resource = "arn:aws:iam::${var.aws_account_id}:instance-profile/petclinic-*"
        },
        {
          Effect   = "Allow"
          Action   = "iam:GetPolicyVersion"
          Resource = "arn:aws:iam::${var.aws_account_id}:policy/petclinic-*"
        },
        {
          Effect   = "Allow"
          Action   = "iam:GetRolePolicy"
          Resource = "arn:aws:iam::${var.aws_account_id}:role/petclinic-*"
        },
        {
          Effect   = "Allow"
          Action   = "s3:GetBucketAcl"
          Resource = "arn:aws:s3:::${var.static_bucket_name}"
        },
      ]
      PetClinicTerraformPlanReadExtras3 = [
        # Secret 생성 전에 메타데이터 조회를 허용한다. 비밀값 읽기는 허용하지 않는다.
        {
          Sid    = "ReadWasProxySecretMetadata"
          Effect = "Allow"
          Action = ["secretsmanager:DescribeSecret", "secretsmanager:GetResourcePolicy"]
          Resource = [
            "arn:aws:secretsmanager:${var.aws_region}:${var.aws_account_id}:secret:petclinic/${var.environment}/db/app-??????",
            "arn:aws:secretsmanager:${var.aws_region}:${var.aws_account_id}:secret:petclinic/${var.environment}/db/admin-??????",
            "arn:aws:secretsmanager:${var.aws_region}:${var.aws_account_id}:secret:petclinic/${var.environment}/db/azure-replication-??????",
          ]
        },
        # Terraform은 기존 SSM 항목을 읽을 때 메타데이터도 조회한다. 이 API는 경로별 ARN을 지원하지 않는다.
        {
          Sid      = "DescribeDeploymentParameterMetadata"
          Effect   = "Allow"
          Action   = "ssm:DescribeParameters"
          Resource = "*"
          Condition = {
            StringEquals = { "aws:RequestedRegion" = var.aws_region }
          }
        },
        {
          Sid      = "ReadKubernetesDeploymentParameters"
          Effect   = "Allow"
          Action   = ["ssm:GetParameter", "ssm:ListTagsForResource"]
          Resource = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/petclinic/${var.environment}/kubernetes/*"
        },
        {
          Effect   = "Allow"
          Action   = "iam:GetOpenIDConnectProvider"
          Resource = "arn:aws:iam::${var.aws_account_id}:oidc-provider/oidc.eks.${var.aws_region}.amazonaws.com/id/*"
        },
        {
          Effect = "Allow"
          Action = [
            "s3:GetBucketCORS",
            "s3:GetBucketTagging",
            "s3:GetBucketWebsite",
            "s3:GetBucketVersioning",
            "s3:GetAccelerateConfiguration",
            "s3:GetBucketRequestPayment",
            "s3:GetBucketLogging",
            "s3:GetLifecycleConfiguration",
            "s3:GetReplicationConfiguration",
            "s3:GetEncryptionConfiguration",
            "s3:GetBucketObjectLockConfiguration",
            "s3:GetBucketPublicAccessBlock",
          ]
          Resource = "arn:aws:s3:::${var.static_bucket_name}"
        },
      ]
      PetClinicTerraformPlanState = [
        {
          # 팀원은 배포 담당자가 올린 동일한 PROD 설정을 읽어 plan한다.
          Effect   = "Allow"
          Action   = "s3:GetObject"
          Resource = "arn:aws:s3:::${aws_s3_bucket.state.id}/${local.prod_inputs_key}"
        },
        {
          Effect   = "Allow"
          Action   = "s3:ListBucket"
          Resource = "arn:aws:s3:::${aws_s3_bucket.state.id}"
        },
        {
          Effect   = "Allow"
          Action   = "s3:GetObject"
          Resource = "arn:aws:s3:::${aws_s3_bucket.state.id}/${local.state_key}"
        },
        {
          Effect = "Allow"
          Action = [
            "s3:GetObject",
            "s3:PutObject",
            "s3:DeleteObject",
          ]
          Resource = "arn:aws:s3:::${aws_s3_bucket.state.id}/${local.state_key}.tflock"
        },
      ]
    },
    var.distribution_id == null ? {} : {
      PetClinicPlanReadDistribution = [
        {
          Effect   = "Allow"
          Action   = "cloudfront:GetDistribution"
          Resource = "arn:aws:cloudfront::${var.aws_account_id}:distribution/${var.distribution_id}"
        },
      ]
    }
  )
}

resource "aws_iam_role_policy" "plan" {
  for_each = local.plan_policies
  name     = each.key
  role     = aws_iam_role.plan.name
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = each.value
  })
}
