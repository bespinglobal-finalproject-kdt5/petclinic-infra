# Argo CD도 기존 서비스 backend와 state에서 관리한다.
# 폴더 위치와 무관하게 이 루트에서만 init·plan·apply를 실행한다.
module "argocd" {
  source = "../argocd"

  argocd_chart_version = var.argocd_chart_version

  providers = {
    helm = helm
  }

  depends_on = [module.eks]
}
