# 루트 모듈의 모의 Plan에서도 AWS 공급자가 해석할 수 있는 IAM 정책 문서를 반환한다.
mock_data "aws_iam_policy_document" {
  defaults = {
    json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
  }
}

mock_data "aws_partition" {
  defaults = { partition = "aws" }
}

mock_data "aws_region" {
  defaults = { region = "ap-northeast-2" }
}

mock_data "aws_caller_identity" {
  defaults = { account_id = "123456789012" }
}
