# PetClinic 운영 토폴로지 해설

[도면 크게 보기](current-topology.drawio.png) · [draw.io 편집 원본](current-topology.drawio) · [저장소 안내](../../README.md)

2026년 12월 9일 기준 Terraform 코드에서 웹 요청, DB 연결, Azure DR 경로를 따라간 도면이다. 실선은 코드가 지정하는 경로이고, 점선은 EKS의 WAS가 RDS Proxy로 전환할 때 사용하는 경로다. 하단 VPN 화살표는 Azure PostgreSQL이 서울 RDS에 연결을 시작하는 방향을 표시한다.

1. **웹 화면** — 브라우저가 Route 53에서 서비스 주소를 조회하면 CloudFront가 HTTPS 요청을 받는다. 화면 경로는 CloudFront Function이 처리하고, 웹 파일은 CloudFront가 OAC로 서명해 비공개 S3 버킷에서 읽는다. [경로별 원본](../../infra/envs/aws-prod/cloudfront/cloudfront.tf) · [화면 경로 처리](../../infra/envs/aws-prod/cloudfront/spa-rewrite.tf)
2. **진료 API** — CloudFront는 API 요청을 내부 ALB로 보내고 EKS의 WAS가 처리한다. Kubernetes 배포용 SSM 항목인 `db/host`에는 RDS 인스턴스 주소가 기록된다. Proxy로 전환하려면 WAS가 Proxy 주소에 IAM 토큰과 TLS로 접속해야 하고, Proxy가 DB에 로그인할 수 있도록 DB 담당자가 Secret에 실제 계정 정보를 등록해야 한다. [DB 주소 출력](../../infra/envs/aws-prod/outputs.tf) · [배포용 SSM](../../infra/envs/aws-prod/kubernetes-parameters.tf) · [Proxy 인증](../../infra/envs/aws-prod/seoul-vpc1-service/rds-proxy.tf)
3. **운영 접속** — 관리 VPC에 빌드·관리·Grafana EC2를 둔다. 관리 EC2에서 서비스 VPC의 사설 EKS API와 DB에 접근할 때는 피어링 경로와 보안 그룹 규칙을 함께 사용한다. [두 VPC 연결](../../infra/envs/aws-prod/connectivity/)
4. **DR 연결** — Azure DB 서브넷에서 서울 서비스망으로 향하는 트래픽은 Azure VPN Gateway를 거친다. AWS 측에서는 Azure 게이트웨이의 공인 IP를 입력하면 사이트 간 VPN을 구성한다. 복구를 검증하려면 담당자가 터널 연결, DB 복제 진행, Azure에서 읽을 수 있는 최근 진료 기록을 차례로 확인해야 한다. [Azure DB 라우팅](../../infra/envs/azure-dr/db-route.tf) · [Azure VPN 연결](../../infra/envs/azure-dr/vpn.tf) · [AWS VPN 연결](../../infra/envs/aws-prod/seoul-vpc1-service/azure-dr-vpn.tf)
5. **Terraform 관리 기록** — 서울 서비스는 S3에, Azure DR은 Azure Blob에 각자의 state를 저장한다. 서울 S3에 접근하기 어려운 상황에도 Azure 담당자가 DR 구성의 관리 기록을 읽을 수 있게 한 구조다. [AWS backend](../../infra/envs/aws-prod/backend.tf) · [Azure backend](../../infra/envs/azure-dr/backend.tf)
