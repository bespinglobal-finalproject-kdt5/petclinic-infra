# PetClinic 운영 토폴로지 해설

[한 장 PNG](current-topology.drawio.png) · [편집용 draw.io](current-topology.drawio) · [README의 경로별 요청 표](../../README.md#사용자가-사이트를-열면)

2026년 12월 1일 기준 `main`의 인프라 코드와 AWS 운영 배포를 대조했다. Azure 영역은 저장소가 정의하는 DR 실습 구성이다.

1. **화면 요청**은 CloudFront 기본 동작을 따른다. 확장자가 없는 화면 경로는 Function이 `/index.html`로 바꾼다. S3 버킷은 비공개이고 CloudFront가 OAC로 요청에 서명한다. [기본 동작과 원본](../../infra/envs/aws-prod/cloudfront/cloudfront.tf) · [Function](../../infra/envs/aws-prod/cloudfront/spa-rewrite.tf)
2. **API 요청**은 정확히 `/petclinic/api`이거나 그 하위 경로일 때 서울 VPC Origin을 사용한다. 내부 ALB는 Kubernetes Gateway가 소유한다. ALB가 바뀌면 다음 Terraform 실행에서 Gateway 태그로 새 ARN을 찾는다. 복구 시 CloudFront 연결도 갱신해야 한다. [내부 ALB 조회 조건](../../infra/envs/aws-prod/cloudfront/data.tf) · [교체 절차](../../infra/envs/aws-prod/README.md#새-계정-준비와-내부-alb-교체)
3. **운영자 접근**에는 관리 VPC와 서비스 VPC 사이의 피어링을 사용한다. 관리 EC2가 EKS 관리 API와 RDS에 접근하는 규칙과 애플리케이션이 RDS에 접근하는 규칙을 별도로 정의한다. [접근 규칙](../../infra/envs/aws-prod/connectivity/security-groups.tf)
4. **Azure에서 서울 DB로 여는 연결**은 Azure NAT의 고정 송신 주소에서 AWS 공개 NLB로 들어간다. NLB의 TCP 5432 대상은 RDS 주 인스턴스의 사설 IP다. 선의 방향은 접속을 시작하는 쪽을 나타낸다. 복제 진행과 DR 전환 성공 여부는 별도 확인이 필요하다. [Azure 서브넷·NAT](../../infra/envs/azure-dr/network.tf) · [NLB 대상 등록](../../infra/envs/aws-prod/seoul-vpc1-service/azure-dr-nlb.tf)
5. **인프라 변경**은 GitHub Actions의 PR Plan에서 확인한다. 계정 초기 설정 코드가 AWS state 버킷과 GitHub Plan 역할을 정의한다. 운영 워크로드와 계정 초기 설정은 별도 state 키를 사용한다. [계정 초기 설정](../../infra/bootstrap/aws/README.md) · [Plan 워크플로](../../.github/workflows/terraform-plan.yml)
