resource "helm_release" "argocd" {
  # EKS에 설치할 Helm 릴리스 이름
  name = "argocd"

  # Argo CD 차트 저장소와 차트 이름
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"

  # existing-prod.auto.tfvars에 작성한 차트 버전 사용
  version = var.argocd_chart_version

  # 설치할 namespace가 없으면 함께 생성
  namespace        = "argocd"
  create_namespace = true

  # 기존에 준비한 설치 옵션 파일 읽기
  values = [file("${path.module}/argocd-values.yaml")]

  # 릴리스 리소스가 준비될 때까지 대기
  wait = true

  # EKS 모듈의 리소스가 준비된 뒤 설치
  depends_on = [module.eks]
}
