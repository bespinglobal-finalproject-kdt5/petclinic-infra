output "build_instance_id" {
  value = aws_instance.build.id
}

# AWS가 빌드 EC2에 할당한 주소를 읽는다. 서버가 바뀌면 DB 접근 규칙도 새 주소를 받을 수 있다.
output "build_private_ip" { value = aws_instance.build.private_ip }
