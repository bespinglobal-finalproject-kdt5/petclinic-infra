terraform {
  required_version = "= 1.12.2"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "environment" {
  description = "같은 계정의 다른 환경과 알림 주제 이름을 구분한다."
  type        = string
}

variable "account_id" {
  description = "CloudWatch가 이 계정의 경보만 게시하도록 제한한다."
  type        = string
}

variable "regions" {
  description = "서울 서비스 경보와 버지니아의 CloudFront 경보를 각각 발생한 리전에서 받는다."
  type = object({
    seoul = string
    use1  = string
  })
}
