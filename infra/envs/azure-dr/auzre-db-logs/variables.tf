variable "resource_group_name" { # FINAL 처럼 이미 있는 RG. 이 모듈이 RG 를 만들지 않음
  type = string                  # 이름은 문자 그대로. Azure ID 가 아님
}                                # resource_group_name 끝

variable "location" { # RG 지역. 워크스페이스도 같은 지역에 둔다
  type = string       # 보통 Korea Central
}                     # location 끝

variable "postgres_server_id" { # Flexible Server 의 Azure 리소스 ID. database.tf 출력
  type        = string          # /subscriptions/.../flexibleServers/sample-kc-dev-db-1
  description = "진단 설정이 붙는 PostgreSQL Flexible Server ID."
} # postgres_server_id 끝
