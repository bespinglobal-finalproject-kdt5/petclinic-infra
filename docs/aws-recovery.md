# 같은 AWS 계정에서 운영 PetClinic 복구

[Actions → AWS production recovery](https://github.com/bespinglobal-finalproject-kdt5/petclinic-infra/actions/workflows/aws-recovery.yml)에서 `Run workflow`를 누르고 `main`을 선택한다. 대상은 서울의 운영 계정 `723926525504`다. 복구점은 장애 전에 `checkpoint`가 성공한 시점에 생긴다.

| 실행 모드 | 할 일과 결과 |
|---|---|
| `checkpoint` | 운영 쓰기와 배포를 잠시 멈출 수 있는 시간에 실행한다. 실제 보호자 ID 하나를 입력한다. RDS 수동 스냅샷, 정적 웹 객체, Helm 차트, Kubernetes Git 커밋과 실행 이미지 digest를 묶는다. 백업 전후 DB 지문·보호자 레코드·웹 릴리스를 대조한 후에만 완료 목록에 등록한다. |
| `preview` | `latest` 또는 실행 요약의 복구점 ID를 선택한다. 스냅샷, 웹 파일과 차트 해시, GHCR 이미지 접근, Git 커밋, 기반 인프라의 실제 plan을 검증한다. 복구된 클러스터 안에서만 할 수 있는 배포·접속 검증은 `restore`에서 수행한다. |
| `restore` | 지정한 복구점으로 운영 인프라·앱·데이터를 복구하고 운영 도메인의 화면과 실제 보호자 데이터를 검사한다. 장애 중 운영자용 실행이며, 기존 사용자의 쓰기 및 다른 Terraform apply·앱 배포를 중지한 창에서 진행한다. |

### 최초 1회 준비

1. 운영 워크로드와 별도로 서울에 전용 S3 복구 버킷을 준비한다. 버전 관리, 암호화, 퍼블릭 접근 차단을 적용한다. 이전 버전과 수동 RDS 스냅샷을 보존할 기간을 정한다. 워크플로는 해당 버킷에 `petclinic/recovery/v1/` 접두사를 사용하며 완료되지 않은 실행은 `latest` 선택에서 제외한다.
2. GitHub에 **aws-recovery** Environment를 만들고 배포 브랜치를 `main`으로 제한한다. 동일한 AWS 계정에서 이 Environment 전용 OIDC 역할을 준비한다. 이 저장소의 GitHub OIDC 공급자, audience `sts.amazonaws.com`, 정확한 subject `repo:bespinglobal-finalproject-kdt5@358798226/petclinic-infra@1464342666:environment:aws-recovery`를 신뢰한다. 역할의 최대 세션 기간을 5시간 이상으로 설정한다. 기존 `terraform-plan` 역할은 조회용이다.
3. 복구 역할 ARN을 운영 Terraform의 `admin_principal_arns`에 추가하고 클러스터에 반영한다. `aws-recovery`와 `terraform-plan`의 AWS 운영 변수, 운영자 로컬 입력에 같은 목록을 유지한다. 이 역할은 프라이빗 EKS API에 접속해 지정된 매니페스트와 Helm 릴리스를 복구한다.
4. 다음 값을 **aws-recovery Environment**에 등록한다. GitHub는 다른 Environment의 Secret을 자동으로 공유하지 않는다.

| 종류 | 이름 | 값 |
|---|---|---|
| Variable | `AWS_RECOVERY_ROLE_ARN` | 전용 복구 역할의 ARN |
| Variable | `AWS_RECOVERY_BUCKET` | 보존할 전용 S3 버킷 이름 |
| Variable · 선택 | `AWS_TF_STATE_BUCKET` | 운영 backend 버킷. 기본값은 `petclinic-prod-tfstate-seoul` |
| Secret | `AWS_TF_VARS` | 현재 운영 HCL tfvars 전체. 계정·클러스터·IAM 접근 주체와 Grafana 설정 포함 |
| Secret | `RDS_MASTER_PASSWORD` | 스냅샷으로 DB를 생성할 때 적용할 운영 마스터 암호 |
| Secret | `WAS_DB_USERNAME`, `WAS_DB_PASSWORD` | 스냅샷 속 PetClinic 계정의 실제 자격 증명. 복구 앱 접속과 애플리케이션 테이블 전체 SELECT에 사용 |
| Secret | `GHCR_PULL_CONFIG` | GHCR 패키지를 읽을 수 있는 Docker config JSON 원문. `auths["ghcr.io"]` 포함 |

복구 역할에는 해당 **운영 워크로드**를 재생성할 Terraform 권한과 다음 작업이 필요하다. 범위를 운영 리소스와 지정한 복구 버킷으로 한정한다.

- 운영 S3 state 읽기·쓰기 및 잠금 파일 생성·해제, S3 버킷 소유자·버전 확인, 정적 버킷 객체 버전 조회·쓰기, 복구 버킷 접두사의 객체 쓰기·목록·버전 읽기. 고객 관리 KMS 키를 사용하면 해당 키의 복호화·데이터 키 권한도 필요하다.
- 서울 RDS 인스턴스·스냅샷 조회, 수동 스냅샷 생성·태그, 스냅샷 복원. EKS·IAM 역할 및 접근 항목, EC2/VPC, ELB, DNS·인증서·CloudFront·WAF와 로그 인프라 등 기존 운영 Terraform이 관리하는 범위. CloudFront 배포 조회와 캐시 무효화도 사용한다.
- 관리 EC2의 SSM 상태 조회 및 `AWS-StartPortForwardingSessionToRemoteHost` 세션 시작·종료. 터널은 EKS HTTPS와 RDS PostgreSQL에만 사용한다. 클러스터 접근 정책은 IAM API 권한과 별도로 확인한다.

### 복구 순서와 중단 조건

1. 선택된 스냅샷의 계정·리전·DB 식별자·원본 리소스 ID·암호화·완료 상태를 확인한다. 복구 버킷의 객체 버전과 해시를 검사하고 GHCR digest와 Kubernetes 커밋을 확인한다.
2. 기존 RDS가 있으면 관리 EC2와 네트워크 접속 경로를 먼저 확보하고 운영 DB의 데이터 지문을 확인한다. 이 단계에서 DB 변경이 포함된 plan은 중단한다. 지문이 일치하거나 RDS가 소실된 경우 서울 서비스·관리 VPC, EKS, RDS, 서울 인증서와 정적 버킷을 복원한다. DB 생성 plan은 지정된 스냅샷을 사용할 때만 허용한다. 기존 DB 교체·삭제와 예상 밖의 리소스 삭제가 포함되면 중단한다.
3. 관리 EC2를 통한 SSM 터널로 RDS에 TLS 접속한다. PostgreSQL 읽기 전용 일관 스냅샷 안에서 사용자 테이블의 모든 행을 해시한다. 데이터가 백업과 다르면 **기존 DB를 보존하고 앱 배포와 CloudFront 전환 전에 중단한다.** 정상 쓰기도 지문을 바꾸므로 실패 사유를 확인하고 적절한 복구점을 선택한다.
4. Kubernetes 저장소의 고정 커밋, 백업한 차트, 실행 이미지 digest로 컨트롤러·앱·HPA·내부 Gateway를 배포한다. 복구한 서브넷·IAM 역할·DB 주소·인증서 값을 주입한다. 앱의 샘플 SQL 초기화를 끄고 Hibernate 스키마 검증을 사용한다. 내부 API에서 보호자 기록을 확인한다.
5. S3 정적 파일을 복원하고 `index.html`을 마지막에 게시한다. Gateway가 만든 내부 ALB와 타깃 상태를 확인한다. 기존 VPC origin의 ALB가 바뀌었다면 CloudFront를 잠시 비활성화하고 기존 연결을 해제한 뒤 새 origin으로 배포한다. 이 단계에서 서비스 중단이 생길 수 있다.
6. 배포 및 캐시 무효화 완료 후 공개 `/petclinic/`의 HTML 해시와 보호자 API 응답 지문을 확인한다. 실패 후에는 같은 복구점 ID로 다시 실행한다. Terraform은 각 단계에서 state를 잠그고 저장된 plan을 적용한다.

### 복구 범위와 보존할 항목

- 백업 대상 데이터는 `petclinic` PostgreSQL DB 스냅샷과 운영 정적 웹 릴리스다. 테이블 검증은 행의 순서에 영향을 받지 않으며 원문을 GitHub 로그에 기록하지 않는다. 마지막 완료 백업 이후 쓰기는 해당 스냅샷에 포함되지 않는다.
- 운영 state와 버킷, 위임된 Route 53 영역, 복구 버킷·스냅샷·KMS 키, OIDC 역할, Git 커밋과 GHCR 이미지가 살아 있어야 한다. state 객체가 손실되면 버전 관리된 state를 먼저 확인·복구한다. 기존 hosted zone과 리소스를 빈 state로 다시 생성하는 동작은 차단한다.
- 기존 CloudWatch·S3 감사 기록, 빌드·관측 EC2의 로컬 디스크 데이터, 별도 네임스페이스의 임의 워크로드, Azure 데이터는 이 복구점의 대상에 포함되지 않는다. 지문은 애플리케이션 테이블 행을 검증하며 PostgreSQL 역할·시퀀스 등은 RDS 스냅샷에 의존한다.
- 실행 도중 생성된 수동 스냅샷과 파일 복사본에는 비용이 발생한다. 만료할 때는 해당 완료 마커, 스냅샷, 복구 파일의 **객체 버전**을 함께 관리한다. 운영에 의존하기 전에 실제 백업 및 승인된 장애 훈련에서 복구 시간을 측정한다.
