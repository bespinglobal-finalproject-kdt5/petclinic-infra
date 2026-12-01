config {
  call_module_type = "local"
  force            = false
}

# 추후에 azure도 할 예정
plugin "aws" {
  enabled = true

  # 실제 승인 버전으로 고정
  version = "0.41.0"
  source  = "github.com/terraform-linters/tflint-ruleset-aws"
}

rule "terraform_required_version" {
  enabled = true
}

rule "terraform_required_providers" {
  enabled = true
}

rule "terraform_deprecated_index" {
  enabled = true
}

rule "terraform_unused_declarations" {
  enabled = true
}
