# 기존 설치는 보존하고 운영 state의 Argo CD 관리 기록만 해제한다.
# 동시 적용을 중단하고 백업·계획을 검토한 이전 작업에서만 적용한다.
removed {
  from = module.argocd

  lifecycle {
    destroy = false
  }
}
