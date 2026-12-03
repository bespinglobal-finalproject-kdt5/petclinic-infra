# 서울 PROD에서 EKS와 빌드 서버 다시 만들기

서울 PROD의 S3 backend를 계속 사용한다. S3 버킷은 Terraform이 자원 관리 기록을 보관하는 곳이다. 같은 버킷에 **서로 다른 key 두 개**를 쓰면 재구축용 루트에서 `terraform plan -destroy`를 실행해도 보호 중인 운영 DB와 도메인이 그 계획에 들어가지 않는다. S3의 버전 관리·암호화, Terraform의 S3 잠금 파일을 사용한다.

| Terraform 실행 디렉터리 | `petclinic-prod-tfstate-seoul`에 저장하는 key | 역할 |
|---|---|---|
| `infra/envs/aws-prod` | `petclinic/aws-prod/terraform.tfstate` | 전환 전 단일 PROD. PR 병합만으로 관리 주체가 바뀌지 않는다. |
| `infra/envs/aws-prod-retained` | `petclinic/aws-prod/retained.tfstate` | 기존 운영 데이터, 네트워크, 도메인, 웹 배포 대상, 관리·관측 서버를 보존한다. |
| `infra/envs/aws-prod-rebuild` | `petclinic/aws-prod/rebuild.tfstate` | EKS·빌드 EC2와 이들에 종속된 규칙을 지우고 다시 만든다. |

두 새 루트는 기존 모듈을 재사용한다. 같은 모듈 안에 보존·재구축 자원이 섞인 경우 파일을 분리하고 상대 심볼릭 링크로 원본 Terraform 정의를 공유한다. Git 체크아웃에서 링크를 유지해야 한다. 보존 루트의 `rebuild_inputs` 출력에는 VPC·서브넷·보안 그룹·역할·인증서·DB 주소 등 재구축에 쓸 값만 들어간다.

## 삭제되는 것과 남는 것

2026-12-03 서울 PROD의 기존 state 사본에 기록된 Terraform 관리 항목은 169개였다. 다음 숫자는 관리 주소별 인스턴스 수다. 관리형 노드 그룹에 속한 EC2와 그 디스크처럼 AWS 서비스가 함께 관리하는 자원은 합계에 따로 잡히지 않는다.

| 재구축 루트에서 삭제 예정 | 수 | 실제 영향 |
|---|---:|---|
| EKS 관련 자원 | 25 | 클러스터, 관리형 노드 그룹과 시작 템플릿, 애드온 4개, 접근 권한, OIDC, 노드·컨트롤러 IAM 및 오토스케일링 태그를 다시 만든다. 클러스터의 Pod·배포 설정은 이후 별도 배포가 필요하다. |
| 빌드 EC2와 전용 Elastic IP | 2 | 빌드 서버와 루트 디스크가 삭제되고 EIP가 반환된다. 필요한 로컬 파일을 먼저 백업한다. 다시 받은 공인·사설 IP는 달라질 수 있다. |
| 보안 그룹 규칙 | 3 | 관리 서버 → EKS API, EKS → RDS, 빌드 서버 IP에 대한 기존 RDS 수신 규칙을 재생성한다. RDS 보안 그룹 자체와 관리 EC2의 DB 접속 경로는 보존한다. |
| **합계** | **30** | 검증한 삭제 목록에 보존 쪽 자원은 **0개**였다. |

| 보존 루트에 남는 것 | 보존 이유 |
|---|---|
| RDS, DB 서브넷·파라미터·보안 그룹, 기존 RDS 로그, Azure DR용 NLB | 기존 진료 데이터와 DR 연결을 유지한다. RDS 삭제 보호를 유지한다. |
| 두 VPC, 서브넷·라우팅·피어링·NAT·SSM 엔드포인트, 관리 EC2 | 기존 DB와 복구용 관리 서버가 계속 통신해야 한다. |
| Grafana EC2 및 디스크 | 디스크에 보관한 대시보드와 설정을 유지한다. 빌드 서버와 수명이 다르다. |
| 공개 DNS 영역·레코드, ACM 인증서·검증 레코드, WAF, CloudFront 배포 및 정적 S3 버킷 | 운영 도메인과 인증서, 웹 파일, 배포 ID를 유지한다. ALB 교체 시 CloudFront 원본 연결은 순서대로 전환한다. |
| CloudTrail·감사·아카이브 버킷, EKS 로그 그룹, 로그 수집 구성 및 유지되는 IAM | 클러스터가 사라진 뒤에도 기존 로그를 읽을 수 있다. 빌드 역할·프로파일·보안 그룹은 보존돼 새 EC2가 재사용한다. |

이 139개는 조회 시점의 **기존 자원**이다. 보존용 일반 plan에서 RDS 업그레이드 로그 그룹 1개가 새로 표시됐다. 이는 분리 전 main에서도 생성 예정이었다. PostgreSQL 로그 그룹은 기존 #82의 관리 주소 변경을 따른다. state 버킷은 별도 bootstrap, Azure DR은 별도 Azure Blob state가 관리하므로 위 169개 집계에 포함되지 않는다.

## 실제 삭제 없이 검증하기

PR의 **Preview split using local state copies** 검사 Summary에서 삭제 주소를 확인한다. 스크립트는 S3에서 읽은 사본을 임시 디렉터리에 복제한다. 두 새 루트는 이 검증 동안 local backend만 사용하며 실제 AWS 자원 정보는 조회한다. 모든 항목의 provider·종류·인스턴스 키·ID가 분리 전후에 일치하는지 대조한다.

1. 두 로컬 사본에 대해 일반 plan을 실행한다. 기존 자원의 삭제나 교체가 있으면 실패한다.
2. 재구축용 `plan -destroy`의 삭제 주소가 재구축 사본 전체와 정확히 일치하는지, 보존 사본과 겹치는 주소가 있는지 검사한다.
3. 재구축용 **임시 사본만** 비운 뒤 일반 plan이 같은 주소들을 다시 생성할지 확인한다. 실제 삭제나 생성, 애플리케이션 복구까지 시험한 결과는 아니다.

로컬 재현에는 Terraform 1.12.2, AWS CLI, Bash, jq, Python 3과 기존 PROD 조회 권한이 필요하다. 저장소 루트에서 실행한다. `PROD_TFVARS`는 운영자의 기존 승인 입력 파일 절대 경로다. state·입력·원본 plan에는 비밀이 포함될 수 있어 Git 및 PR 첨부에서 제외한다.

```bash
umask 077
work=$(mktemp -d)
aws s3api get-object --region ap-northeast-2 --expected-bucket-owner 723926525504 \
  --bucket petclinic-prod-tfstate-seoul --key petclinic/aws-prod/terraform.tfstate \
  "$work/source.tfstate" >/dev/null
python3 scripts/preview-prod-state-split.py "$work/source.tfstate" "$PROD_TFVARS"
rm -f -- "$work/source.tfstate"
```

## 추후 승인된 운영 state 전환

이 PR에서 실행한 것은 사본 검증까지다. **새 key가 빈 상태에서 운영 apply를 시작하면 같은 이름의 자원을 다시 만들려고 한다.** 단일 state와 분리 state가 같은 AWS 자원을 동시에 변경하지 않도록 다음 순서를 사용한다.

1. 먼저 운영 Terraform·배포·복구 작업을 멈추고 진행 중인 잠금이 풀렸는지 확인한다. 원본 key의 S3 버전 ID와 state의 lineage·serial을 기록하고 그 버전을 별도 보관한다. 최초 전환이면 두 새 key가 비어 있는지, 두 디렉터리의 계정·리전·버킷·key가 표와 일치하는지 확인한다.
2. 가장 최근의 **고정된 S3 버전**을 다운로드해 위 검사를 다시 실행한다. `scripts/partition-prod-state.sh "$work/source.tfstate" "$work/split"`으로 인수할 로컬 사본 두 개를 만든다. 두 번째 인자는 새 디렉터리여야 한다. 이 도구는 원본 state를 읽고 로컬 사본끼리만 주소를 이동한다.
3. 운영자가 두 새 루트를 각각 독립적으로 `init`한다. 각 backend에 정확히 대응하는 사본 한 개만 인수한다. 보존 루트에는 `retained.tfstate`, 재구축 루트에는 `rebuild.tfstate`다. 전송 직전 원본 버전과 잠금을 다시 대조한다. 전환 중 한쪽만 성공하면 모든 apply를 계속 중지하고, 성공한 key를 다시 내려받아 로컬 사본의 관리 주소·실제 ID를 확인한 뒤 나머지 쪽을 처리한다. 강제 덮어쓰기는 사용하지 않는다.
   승인 후 전송할 때 사용하는 명령은 다음과 같다. 이번 검증에서는 실행하지 않았다. `work`는 새로 받은 원본 버전으로 사본을 만든 절대 경로다.

   ```bash
   terraform -chdir=infra/envs/aws-prod-retained init -lockfile=readonly
   terraform -chdir=infra/envs/aws-prod-rebuild init -lockfile=readonly
   terraform -chdir=infra/envs/aws-prod-retained state push -lock-timeout=2m "$work/split/retained.tfstate"
   terraform -chdir=infra/envs/aws-prod-rebuild state push -lock-timeout=2m "$work/split/rebuild.tfstate"
   ```

4. 새 key 양쪽을 다시 내려받아 보존/재구축 관리 주소와 ID를 대조한다. 보존 루트에서 출력값을 게시하고 두 루트의 일반 plan을 다시 검토한다. state 주소 이동 자체로 실제 자원 삭제·교체가 나오면 중단한다. 아래의 출력 전달 방법을 사용한다.
5. 두 새 key용 S3 읽기와 잠금 권한을 Plan 역할에, 새 key 및 잠금에 필요한 읽기·쓰기 권한을 운영/복구 역할에 준비한다. 저장소 변수 `AWS_PROD_STATE_LAYOUT=split`으로 전환하면 PR 검사와 복구 Actions가 새 루트를 사용한다. 지정 전에는 기존 단일 루트가 기본이다. 기존 key는 버전 백업으로 보존하고, 단일 루트의 수동 apply 및 구버전 워크플로의 쓰기 권한도 차단한다.
6. 원복은 **AWS 실물 변경 전**에만 원본 버전·양쪽 serial을 재확인하고 운영 자동화를 이전 layout으로 되돌린다. 새 state로 실물이 변경된 후에는 옛 사본을 덮어쓰지 말고 현재 AWS의 실제 ID를 기준으로 관리 상태를 재조정한다.

## 전환 후 재구축 순서

1. 유지보수 시간에 쓰기를 중지하고 RDS·보호자 API 복구점을 확인한다. 빌드 서버의 로컬 파일과 클러스터의 영속 볼륨 등 별도 보존 데이터는 백업한다.
2. 내부 ALB는 Kubernetes AWS Load Balancer Controller가 관리한다. **컨트롤러가 살아 있을 때** CloudFront에서 기존 ALB를 떼고 Kubernetes Gateway 및 관련 LoadBalancer 자원을 정리한다. 보존 루트에서 `cloudfront_enabled=false`와 기존 `eks_alb_arn`으로 배포를 비활성화해 연결을 먼저 해제한다. CloudFront 배포 완료 후 `eks_alb_arn=null`로 VPC origin을 제거하고 AWS에서 완료됐는지 확인한다. 이후 컨트롤러가 ALB·타깃 그룹 및 관련 ENI/보안 그룹을 정리했는지 확인한다. 이 단계의 원본 연결 변경은 위 30개 Terraform 삭제와 별도다. 전환 중에는 웹/API가 중단된다.
3. 보존 출력에서 재구축 입력을 만든다. 환경 파일에는 계정·리전·클러스터명, 승인된 관리자 ARN, 노드·애드온 버전을 지정한다. 예시에서 `PROD_TFVARS_JSON`은 기존 승인 입력 JSON이다. `REBUILD_TFVARS`와 `HANDOFF`에는 각각 다른 **절대 경로**를 지정하고 두 파일 모두 `.tfvars.json`으로 끝내야 한다. 기존 입력이 HCL이면 같은 키로 재구축용 입력 파일을 작성한다.

   ```bash
   umask 077
   # 기존 승인 입력이 JSON이면 EKS에 필요한 키만 복사한다. 비밀번호는 전달하지 않는다.
   jq 'with_entries(select(.key | IN("aws_account_id", "aws_region", "cluster_name",
     "admin_principal_arns", "kubernetes_version", "node_instance_type",
     "node_scaling", "node_release_version", "addon_versions")))' "$PROD_TFVARS_JSON" > "$REBUILD_TFVARS"
   terraform -chdir=infra/envs/aws-prod-retained output -json rebuild_inputs \
     | jq -e '{retained: .}' > "$HANDOFF"
   terraform -chdir=infra/envs/aws-prod-rebuild plan -destroy \
     -var-file="$REBUILD_TFVARS" -var-file="$HANDOFF"
   ```

4. 재구축 루트의 삭제 목록을 승인한 뒤 그 루트만 해체한다. 다시 올릴 때는 같은 루트·같은 두 입력으로 일반 plan을 검토해 apply한다. 보존 루트와 기존 단일 루트는 해체 대상으로 선택하지 않는다.
5. `terraform -chdir=infra/envs/aws-prod-rebuild output -json kubernetes_deploy`를 읽어 컨트롤러·WAS·Gateway를 배포한다. 새 내부 ALB가 준비되면 보존 루트에서 새 ARN으로 VPC origin을 준비하고 CloudFront를 다시 활성화한다. 기존 웹 파일과 CloudFront 배포 ID를 재사용한다. 최종적으로 운영 도메인의 웹 화면과 보호자 API 응답을 백업 시점과 대조한다. 체크포인트 기반 복원은 [기존 복구 절차](aws-recovery.md)를 따른다.
