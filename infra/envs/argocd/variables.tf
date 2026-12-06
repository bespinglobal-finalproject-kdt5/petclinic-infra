variable "argocd_chart_version" {
  description = "기존 설치와 동일하게 유지할 Argo CD Helm 차트 버전"
  type        = string
  default     = "10.20.4"
  nullable    = false
}

variable "aws_account_id" {
  description = "Argo CD를 관리할 기존 EKS의 AWS 계정"
  type        = string
  default     = "723926525504"
  nullable    = false
}

variable "aws_region" {
  description = "기존 EKS의 AWS 리전"
  type        = string
  default     = "ap-northeast-2"
  nullable    = false
}

variable "cluster_name" {
  description = "새로 생성하지 않고 조회할 기존 EKS 이름"
  type        = string
  default     = "petclinic-prod-eks"
  nullable    = false
}
