# DR Failover 구성

```text
dr-failover/
├── azure-preparation/  # 통합 시작·승인·그래프 및 기존 Azure VM·Gateway 연결
├── route53-backup/     # DNS A·AAAA 실제 백업 코드
├── traffic-switch/     # 앱 완료 후 Backend/HTTPS 검증·DNS 승인·전환·외부 확인
└── db/                 # 기존 DB·앱 전환 Lambda·SQL·원본 DB 실행 정의
```

- [azure-preparation/](./azure-preparation/): 운영자용 `petclinic-dr-failover-start` Lambda와 통합 Step Functions. [콘솔 사용 안내](./azure-preparation/ROUTE53-BACKUP.md).
- [route53-backup/](./route53-backup/): DNS 조회·백업 구현. 새 Lambda를 만들지 않고 시작 Lambda ZIP에 포함한다.
- [traffic-switch/](./traffic-switch/): 팀원 PDF Step 4~7의 서비스 검증·DNS 전환을 같은 그래프에 연결한다. [추가 절차](./traffic-switch/README.md).
- [db/](./db/): 기존 DB 업무 처리 코드를 유지하며 통합 그래프가 기존 DB Lambda를 호출한다.

Terraform은 기존 aws-prod 루트에서 실행한다. module.dr_activation과 module.db_dr_failover 이름을 유지하고 source 경로만 바꿨으므로 폴더 이동 자체로 리소스 주소를 변경하거나 state를 이동하지 않는다. DNS IAM·공개 존·패키지 검증은 기존 리소스 주소를 보존하기 위해 azure-preparation/main.tf에 유지한다.

저장소 루트에서 배포 패키지 빌드:

```bash
python3 infra/envs/aws-prod/dr-failover/db/tools/build.py
python3 infra/envs/aws-prod/dr-failover/azure-preparation/tools/build_activation_entry.py
```

경로 이동 후 Terraform init으로 로컬 모듈 경로를 갱신하고 validate·plan을 확인한다. apply는 별도 작업이다. 기존 테스트 폴더도 각 담당 폴더 안에 유지한다.

독립 DB 승인 Lambda와 전용 IAM 역할·정책·로그는 제거 대상이다. 운영자가 사용할 Lambda는 petclinic-dr-failover-start, 내부 작업용은 petclinic-db-failover 두 개다. 기존 독립 DB 상태 머신은 이번 삭제 범위에 포함하지 않지만 직접 시작하지 않는다.
