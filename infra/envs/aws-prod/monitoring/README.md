# PetClinic 운영 알림 구축 순서

SNS 주제는 CloudWatch가 경보 메시지를 게시하고 Slack 연결이 구독하는 곳이다. 예를 들어 서울의 Grafana EC2가 멈추면 EC2 상태 경보는 서울 SNS로, CloudFront 오류는 버지니아 SNS로 보낸다. 둘 다 Grafana 서버를 거치지 않도록 구성한다.

## 이번 변경에서 만드는 것

| 주제 | 발신자 | 다음 단계에서 사용할 출력 |
| --- | --- | --- |
| `petclinic-prod-alerts-seoul` | 서울 CloudWatch | `seoul_topic_arn` |
| `petclinic-prod-alerts-use1` | 버지니아 북부 CloudWatch | `edge_topic_arn` |

환경 이름은 기존 `environment` 입력에서 읽는다. 같은 계정·리전에서 `petclinic-<환경>-`으로 시작하는 CloudWatch 경보에만 게시 권한을 준다. 환경별 SNS·KMS 정책도 같은 경보 이름 범위를 사용한다. 경보 메시지에는 실제 진료 데이터, 인증 정보, Webhook 주소를 넣지 않는다.

- **적용 전**  bootstrap에서 만든 `petclinic-team-terraform-plan` 역할이 있어야 한다. 이 역할은 새 키의 설정과 정책을 조회한다. 이 모듈은 팀원에게 경보 본문 복호화 권한을 주지 않는다.
- **적용 후**  리전마다 주제 하나, 게시 정책 하나, 저장된 메시지를 암호화하는 KMS 키 하나가 생긴다. 아직 구독자가 없어 Slack 메시지가 오지 않는다. 서비스 전체 plan에 함께 표시되는 다른 변경은 별도로 확인한다.
- **암호화와 비용**  CloudWatch가 암호화된 주제에 경보를 보낼 수 있도록 해당 계정과 리전의 경보에 데이터 키 생성과 복호화를 허용한다. [SNS 키 권한](https://docs.aws.amazon.com/sns/latest/dg/sns-key-management.html)과 [AWS KMS 요금](https://aws.amazon.com/kms/pricing/) 기준으로 키 두 개의 초기 보관료는 월 약 2달러다. 요청량과 키 교체에 따른 요금은 별도다.
- **삭제와 재구축**  서비스 state가 관리하는 주제와 정책은 서비스와 함께 삭제된다. KMS 키는 7일 뒤 삭제되도록 예약되며 예약 중에는 사용할 수 없다. 다시 만든 뒤 두 주제의 구독과 실제 수신을 확인한다. Slack 워크스페이스 승인과 채널 멤버십은 이 모듈의 관리 범위 밖이다.
- **검토 순서**  SNS 적용 → Amazon Q 채널에 양쪽 출력 연결 → 훈련 채널 수신 확인 → 경보 추가. RDS 전환 이벤트를 추가하는 변경에서 EventBridge의 SNS 게시 권한, KMS 사용 권한과 대상도 함께 설정한다. 경보가 DR을 직접 실행하지 않는다.

## 이후 Terraform으로 관리할 16종

아래는 구현 순서 제안이다. 한 항목에 여러 경보가 필요할 수 있다. 번호는 팀 관제 가이드 기준이다.

| 번호 | 감시할 항목 | 구축 전에 확인할 내용 |
| --- | --- | --- |
| 1 | CloudFront 5xx | 버지니아에서 배포 ID 출력과 Global 차원을 사용한다. |
| 2 | CloudFront Function 실행 오류 | 화면 경로 처리 함수 이름과 오류 지표를 확인한다. |
| 3 | 내부 ALB 정상 대상과 5xx | HTTPRoute와 ALB 규칙에서 실제 트래픽을 받는 그룹을 확인한다. 배포 전환 후에도 추적한다. |
| 4 | RDS Multi-AZ 전환과 Azure 복제 경로 | EventBridge에서 전환 시작·완료를 전달한다. VPN 1번과 Azure 구독의 데이터 반영은 따로 확인한다. |
| 5 | EKS WAS 가용 수와 재시작 | Grafana에서 활성 배포를 선택한다. 기존 중지한 was 배포는 제외한다. |
| 6 | Grafana EC2 상태 | 서울 CloudWatch가 인스턴스 ID 출력으로 감시한다. EC2 상태와 앱 응답은 따로 본다. |
| 7 | CloudFront 4xx와 캐시 적중률 | 추가 지표 활성화와 실제 요청량을 확인한다. |
| 8 | ALB와 WAS 응답 지연 | 활성 대상 그룹의 p95와 앱 응답 시간 분포를 비교한다. |
| 9 | RDS 자원과 WAS 연결 풀 | RDS 식별자 출력과 Prometheus 연결 풀 지표가 필요하다. |
| 10 | EKS 노드와 HPA | 활성 배포의 최대 파드 수와 노드 지표를 확인한다. |
| 11 | Grafana 서버 디스크 | 호스트 파일시스템 지표 수집부터 확인한다. |
| 12 | NAT Gateway 오류 | 서비스와 관리 게이트웨이를 구분한다. |
| 13 | WAF 규칙 일치 | Count 모드에서는 탐지 수를 보고 차단 수와 구분한다. |
| 14 | Lambda와 Firehose 전달 실패 | 실제 로그 유입과 S3 전달 결과를 함께 확인한다. |
| 15 | ACM 만료 | 서울·버지니아 인증서를 각 리전에서 확인한다. Azure 인증서는 따로 관리한다. |
| 16 | 외부 화면과 진료 API | 화면과 DB 연결 확인 경로를 분리한다. HTML 200을 API 정상으로 판단하지 않는다. |

Grafana 규칙과 수신처는 Grafana API에 연결할 수 있는 환경에서 별도 Terraform 실행 단위로 관리하는 방안을 검토한다. 관제 서버 장애로 AWS 인프라 전체 plan이 중단되지 않도록 분리한다.

[다섯 PR의 장애 사례와 구현·검증 순서](구축-순서.md)

[2026-12-10 재검토와 적용 조건](재검토.md)
