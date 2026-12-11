# PostgreSQL DB DR 자동화

기존 AWS RDS PostgreSQL → Azure PostgreSQL 전환용이다. DynamoDB·새 업무 테이블은 만들지 않는다. 루트 `../db-dr-failover.tf`가 버지니아 provider를 연결하며 기본 활성화 값은 true다. 배포와 DR 실행은 별개다.

## 남긴 파일

- `main.tf`, `variables.tf`, `outputs.tf`, `versions.tf`: Lambda·IAM·상태 머신·로그 관리
- `workflow.json.tftpl`: DB 완료 증거를 컨테이너 담당 단계로 전달
- `src/`: 실제 Lambda·DB·컨테이너·기동 패치 코드
- `tools/build.py`: 기존 DR SDK와 소스를 ZIP으로 패키징
- `tools/operator.py`: 사고번호별 실행·수동 승인 입력 생성
- `tools/configure_run_command_access.py`: Azure 앱에 VM 한정 Run Command 역할 설정·조회
- `dist/db-failover.zip`, `dist/build-manifest.json`: 배포 산출물, Git 제외
- [COMMANDS.md](COMMANDS.md): 운영 실행·승인·장애 조사 명령

테스트 폴더·캐시·전달용 ZIP은 제거했다. 배포·운영에 필요한 도구는 유지한다.

## 배포 준비

인프라 저장소 루트에서 빌드한다.

```bash
python3 infra/envs/aws-prod/db-dr-failover/tools/build.py
terraform fmt -check -recursive infra
terraform -chdir=infra/envs/aws-prod validate
```

소스와 ZIP의 해시가 다르면 Terraform precondition이 배포를 막는다. 같은 소스·SDK로 빌드하면 같은 ZIP을 만든다. 추가 IAM 정책은 모듈이 직접 정의하므로 별도 정책 JSON 입력은 필요 없다. 기존 DR 역할의 STS/OIDC 정책은 보존하고, 새 함수 로그·서울 RDS SG의 ingress 제거 권한만 추가한다. 기본 조회 권한의 Resource=*는 EC2 API 특성상 필요하며 서울 리전으로 제한했다.

권한 정의 근거: [EC2 서비스 권한](https://docs.aws.amazon.com/service-authorization/latest/reference/list_amazonec2.html), [CloudWatch Logs 서비스 권한](https://docs.aws.amazon.com/service-authorization/latest/reference/list_logs.html). 자동 정책 분석 도구는 이 환경의 pip·venv 부재로 설치할 수 없어 공식 서비스 권한 JSON과 IAM Access Analyzer로 검증했다.

RDS 주소·RDS/EKS/Proxy SG는 실제 Terraform 출력에서 전달한다. 기존 VM·Gateway Lambda는 변경하지 않는다. `prepare`를 명시 실행했을 때만 Azure VM 잠금을 획득하고 app-start 패치를 자동 설치·검사한 뒤 후보 컨테이너를 중단한다. 패치가 실패하면 AWS 차단 전 중단한다. Terraform apply 자체는 이 작업을 시작하지 않는다.

## 검증 결과와 남은 조건

- 정리 전 기존 테스트 15개 통과 후 요청대로 테스트 코드를 제거했다.
- Python/ZIP 런타임 import, 실제 Azure 기동 스크립트의 로컬 패치·bash 구문 검사 통과.
- 추가 IAM 정책 Access Analyzer findings 없음. 역할·자원 이름 충돌 조회 이상 없음.
- PROD plan: DB DR 자원 6개 추가, 기존 자원 변경·삭제 없음. 실제 역할·DB·SG 연결 확인.
- **apply·DB 차단·구독 중단·컨테이너 기동은 실행하지 않았다.** 저장된 계획은 검증용이며 다음 배포 때 다시 검토한다.
- **AWS 배포 준비와 DR 실행 준비는 다르다.** Azure DR 앱에는 PetClinic-DR-VM-RunCommand 사용자 지정 역할을 Pet-DR-vm 범위에 할당·재조회했다. VM 조회·Managed Run Command 조회/쓰기만 허용하며 전원·삭제 권한은 추가하지 않았다. VM Key Vault에 aws-pg-admin-user/password는 여전히 없다. AWS 관리자 비밀번호는 만들어 넣지 않았다. 없으면 원본 SQL 확인을 UNCONFIRMED로 보고하므로 성공으로 간주하면 안 된다.

`false`로 배포를 비활성화하면 이미 관리 중인 자동화 자원이 삭제될 수 있다. DB·구독·SG의 런타임 변경이나 VM 실행 잠금이 자동 복원되는 것은 아니다. 복귀는 별도 정합성 검토가 필요하다.

## Run Command 권한 확인

이 코드는 DB가 사설망에 있어 기존 Azure VM을 실행기로 유지한다. 로컬 Azure CLI 사용자의 권한과 DR 앱 권한은 다르다. 배포 후 실제 Lambda의 OIDC→Run Command 호출은 아직 통합 검증하지 않았다. 역할 전파 시간이 필요할 수 있다.

```bash
# 조회만 수행
python3 infra/envs/aws-prod/db-dr-failover/tools/configure_run_command_access.py
# 역할이 없는 재구축 환경에서만 권한 설정 권한을 가진 담당자가 사용
python3 infra/envs/aws-prod/db-dr-failover/tools/configure_run_command_access.py --configure
```

필요 작업: Microsoft.Compute/virtualMachines/read, Microsoft.Compute/virtualMachines/runCommands/read, Microsoft.Compute/virtualMachines/runCommands/write. 기존 VM의 전원 API·삭제·네트워크 변경 권한은 필요하지 않다. 이 권한은 Azure에 직접 설정했으며 AWS Terraform state가 관리하는 자원은 아니다. 재구축 시 위 도구로 확인·설정한다.
