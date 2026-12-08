# PetClinic 운영 토폴로지 해설

[한 장 PNG](current-topology.drawio.png) · [편집용 draw.io](current-topology.drawio) · [README의 경로별 요청 표](../../README.md#사용자가-사이트를-열면)

2026년 12월 1일 기준 `main`의 인프라 코드와 AWS 운영 배포를 대조했다. Azure 영역은 저장소가 정의하는 DR 실습 구성이다.

1. **화면 요청**은 CloudFront 기본 동작을 따른다. 확장자가 없는 화면 경로는 Function이 `/index.html`로 바꾼다. S3 버킷은 비공개이고 CloudFront가 OAC로 요청에 서명한다. [기본 동작과 원본](../../infra/envs/aws-prod/cloudfront/cloudfront.tf) · [Function](../../infra/envs/aws-prod/cloudfront/spa-rewrite.tf)
2. **API 요청**은 정확히 `/petclinic/api`이거나 그 하위 경로일 때 서울 VPC Origin을 사용한다. 내부 ALB는 Kubernetes Gateway가 소유한다. ALB가 바뀌면 다음 Terraform 실행에서 Gateway 태그로 새 ARN을 찾는다. 복구 시 CloudFront 연결도 갱신해야 한다. [내부 ALB 조회 조건](../../infra/envs/aws-prod/cloudfront/data.tf) · [교체 절차](../../infra/envs/aws-prod/README.md#새-계정-준비와-내부-alb-교체)
3. **운영자 접근**에는 관리 VPC와 서비스 VPC 사이의 피어링을 사용한다. 관리 EC2가 EKS 관리 API와 RDS에 접근하는 규칙과 애플리케이션이 RDS에 접근하는 규칙을 별도로 정의한다. [접근 규칙](../../infra/envs/aws-prod/connectivity/security-groups.tf)
4. **Azure에서 서울 DB로 여는 연결**은 12월 1일 기록에서 Azure NAT의 고정 송신 주소가 AWS 공개 NLB로 들어가고, NLB의 TCP 5432 대상이 RDS 주 인스턴스의 사설 IP였다. 7번 코드는 그 NLB 파일을 뺐다. apply 전에는 AWS에 NLB가 남아 있다. 구독 host는 이미 writer 사설 IP다. [Azure 서브넷·NAT](../../infra/envs/azure-dr/network.tf) · [RDS 5432 규칙](../../infra/envs/aws-prod/seoul-vpc1-service/azure-dr-vpn-sg.tf)
5. **인프라 변경**은 배포 담당자가 대상 환경에서 직접 plan을 실행해 확인한다. 운영 워크로드와 계정 초기 설정은 별도 state 키를 사용한다. [계정 초기 설정](../../infra/bootstrap/aws/README.md) · [state 운영 절차](../../infra/STATE.md)
