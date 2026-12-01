terraform {
  required_version = ">= 1.10, < 2.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.aws_account_id]
}

resource "aws_s3_bucket" "state" {
  bucket = var.state_bucket_name
  tags = {
    project     = "petclinic"
    environment = var.environment
    component   = "management"
  }
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

resource "aws_iam_role" "plan" {
  name = "petclinic-github-terraform-plan"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = "repo:bespinglobal-finalproject-kdt5@358798226/petclinic-infra@1464342666:environment:terraform-plan"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "view_only" {
  role       = aws_iam_role.plan.name
  policy_arn = "arn:aws:iam::aws:policy/job-function/ViewOnlyAccess"
}

locals {
  # Keep existing IAM policy names so production can adopt each policy in place.
  plan_policies = toset([
    for filename in fileset("${path.module}/policies", "*.json.tftpl") :
    trimsuffix(filename, ".json.tftpl")
    if filename != "PetClinicPlanReadDistribution.json.tftpl" || var.distribution_id != null
  ])
}

resource "aws_iam_role_policy" "plan" {
  for_each = local.plan_policies
  name     = each.key
  role     = aws_iam_role.plan.name
  policy = templatefile("${path.module}/policies/${each.key}.json.tftpl", {
    account_id      = var.aws_account_id
    region          = var.aws_region
    state_bucket    = aws_s3_bucket.state.id
    state_key       = "petclinic/aws-prod/terraform.tfstate"
    distribution_id = var.distribution_id
    static_bucket   = var.static_bucket_name
    web_acl_name    = var.web_acl_name
  })
}

output "aws_role_to_assume" {
  value = aws_iam_role.plan.arn
}

output "aws_tf_state_bucket" {
  value = aws_s3_bucket.state.id
}
