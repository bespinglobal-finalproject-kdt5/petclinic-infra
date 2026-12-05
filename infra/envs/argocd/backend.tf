terraform {
  # 팀이 승인한 전용 key를 init 때 명시한다. 기존 서비스 state는 사용하지 않는다.
  backend "s3" {}
}
