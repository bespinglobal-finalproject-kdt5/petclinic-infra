mock_provider "aws" {}

variables {
  aws_account_id    = "123456789012"
  state_bucket_name = "petclinic-test-state-123456789012"
}
override_resource {
  override_during = plan
  target          = aws_s3_bucket.state
  values          = { id = "petclinic-test-state-123456789012" }
}
run "before_distribution_exists" {
  command = plan
  assert {
    condition = (
      length(aws_iam_role_policy.plan) == 5 &&
      !contains(keys(aws_iam_role_policy.plan), "PetClinicPlanReadDistribution")
    )
    error_message = "A new account must be able to bootstrap before CloudFront exists."
  }
  assert {
    condition = alltrue([
      for statement in jsondecode(aws_iam_role_policy.plan["PetClinicTerraformPlanState"].policy).Statement :
      alltrue([for arn in statement.Resource : endswith(arn, ".tflock")]) if try(contains(tolist(statement.Action), "s3:PutObject"), statement.Action == "s3:PutObject")
    ])
    error_message = "The Plan role must only write workload lock files."
  }
}
run "existing_distribution" {
  command = plan
  variables {
    distribution_id = "ETEST123"
  }
  assert {
    condition     = jsondecode(aws_iam_role_policy.plan["PetClinicPlanReadDistribution"].policy).Statement[0].Resource == "arn:aws:cloudfront::123456789012:distribution/ETEST123"
    error_message = "Grant GetDistribution only for the configured distribution."
  }
}
