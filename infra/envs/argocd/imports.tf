# 기존 운영 state에서 관리 해제를 완료한 뒤 기존 릴리스를 가져온다.
# 이전 plan은 import 1건 외 생성·변경·삭제가 없어야 한다.
import {
  to = helm_release.argocd
  id = "argocd/argocd"
}
