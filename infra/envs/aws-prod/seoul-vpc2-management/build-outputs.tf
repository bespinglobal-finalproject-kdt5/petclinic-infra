output "build_instance_id" {
  value = module.server.build_instance_id
}

# 루트에서 DB 접근 규칙을 만들 수 있도록 하위 server 모듈이 알려 준 현재 빌드 IP를 전달한다.
output "build_private_ip" { value = module.server.build_private_ip }
