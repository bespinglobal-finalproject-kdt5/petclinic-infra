variable "eks_log_group_name" {
  type        = string                                                                   # 문자열로 받는다.
  description = "EKS 컨트롤 플레인 CloudWatch Logs 그룹 이름. api·audit·authenticator가 이 그룹에 쌓인다." # 루트 main.tf가 cluster.tf 로그 그룹 이름을 넘긴다.
}

variable "rds_log_group_name" {
  type        = string                                                        # 문자열로 받는다.
  description = "RDS PostgreSQL CloudWatch Logs 그룹 이름. RDS 로그 내보내기가 만든 그룹이다." # 구독 필터가 이 그룹을 Firehose에 연결한다.
  default     = "/aws/rds/instance/petclinic-db/postgresql"                   # 인스턴스 이름이 petclinic-db일 때의 그룹 이름.
}

variable "db_secret_name" {
  type        = string
  description = "값 조회를 CloudTrail 데이터 이벤트로 남길 Secrets Manager 이름. seoul-vpc1-service의 was_proxy_app과 같아야 한다."
  nullable    = false
}

variable "grafana_role_name" {
  type        = string                                                                                     # 문자열로 받는다.
  description = "관리 VPC Grafana EC2(petclinic-prod-grafana) 인스턴스 역할 이름. CloudWatch Logs 조회 권한을 이 역할에 붙인다." # 루트가 seoul-vpc2 역할 이름을 넘긴다.
}
