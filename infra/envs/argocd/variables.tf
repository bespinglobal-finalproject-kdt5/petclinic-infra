variable "aws_account_id" {
  description = "Argo CD를 설치할 기존 EKS의 운영 계정"
  type        = string
  default     = "723926525504"
  nullable    = false
}

variable "aws_region" {
  description = "기존 EKS가 위치한 리전"
  type        = string
  default     = "ap-northeast-2"
  nullable    = false
}

variable "cluster_name" {
  description = "조회할 기존 EKS 클러스터 이름"
  type        = string
  default     = "petclinic-prod-eks"
  nullable    = false
}

variable "argocd_chart_version" {
  description = "재실행 시 동일하게 사용할 Argo CD Helm 차트 버전"
  type        = string
  default     = "10.20.4"
  nullable    = false
}
