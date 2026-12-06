# Argo CD 독립 Terraform 실행 루트

기존 EKS를 조회해 이미 설치된 Argo CD Helm 릴리스를 별도 state에서 관리한다. 새 EKS·VPC·EC2·RDS를 생성하지 않는다.

## 상태와 실행 경계

- 실행 위치: private EKS API에 접근 가능한 관리 EC2 등 승인된 환경의 이 폴더.
- Terraform 1.12.2, AWS provider 6.74.0, Helm provider 3.3.0을 잠금 파일로 유지한다.
- 클러스터: 계정 723926525504, ap-northeast-2, petclinic-prod-eks.
- 차트·릴리스·namespace: argo-cd 10.20.4, argocd, argocd.
- 기존 state: s3://petclinic-prod-tfstate-seoul/petclinic/aws-prod/terraform.tfstate
- 새 state: s3://petclinic-prod-tfstate-seoul/petclinic/argocd/terraform.tfstate
- 이전 주소: module.argocd.helm_release.argocd → helm_release.argocd.
- backend는 별도 key만 사용하며 기존 운영 backend는 변경하지 않는다.
- 현재 코드는 이전 준비 상태다. 코드 작성·검증은 실제 state 이전 완료를 뜻하지 않는다.

[providers.tf](providers.tf)는 AWS API로 기존 EKS endpoint·CA를 조회하고 실행 신원으로 EKS 토큰을 얻는다. 부모 모듈이나 운영 state를 참조하지 않는다. [variables.tf](variables.tf)의 기본값은 확인한 운영 대상이며 변경 시 대상 계정을 먼저 확인한다.

[backend.tf](backend.tf)는 실제 운영 backend다. 기존 로컬 backend.hcl·.terraform·저장 plan이 있더라도 무조건 재사용하지 않는다. 다른 key나 workspace를 사용하는 override는 중단한다. 기존 설치가 있으므로 새 루트에서 일반 설치 apply부터 실행하지 않는다.

## 설치를 유지하는 이전 절차 — 유지보수 시간에만

운영 인프라 담당자와 Argo CD 담당자가 두 루트의 동시 plan·apply를 중단한다. 두 state를 동시에 바꾸는 원자적 작업은 아니므로 전체 이전 동안 writer를 중단해야 한다. S3 잠금을 끄거나 강제 해제하지 않는다.

1. 소스·대상 계정·리전·backend key·default workspace를 확인한다. 대상 state가 이미 있다면 리소스와 이력을 확인하고 덮어쓰지 않는다.
2. 기존 state를 권한이 제한된 운영 백업 위치에 보존하고 S3 버전 ID를 기록한다. 대상 state가 있다면 동일하게 백업한다. state·plan·Secret은 Git이나 채팅에 올리지 않는다.
3. 기존 운영 state에 module.argocd.helm_release.argocd만 있고 실제 Helm 릴리스가 namespace argocd / name argocd인지 확인한다. 다른 Argo CD 관리 리소스가 있으면 중단한다.
4. 기존 aws-prod의 [관리 해제 설정](../aws-prod/argocd-state-migration.tf)을 검토한다. removed의 destroy=false로 설치를 보존하고 module.argocd 관리 기록만 해제한다.
5. 기존 운영 전체 plan을 검토한다. Argo CD의 forget 외 생성·변경·삭제가 없어야 한다. provider configuration 관련 오류나 무관한 인프라 변경이 있으면 적용하지 않는다. 이 경우 기록 해제 방식부터 다시 검토한다.
6. 검토·승인한 소스 계획만 적용한다. 이후 소스 state에 Argo CD 기록이 없는지 확인한다.
7. 새 루트 backend를 별도 key로 초기화한다. 기존 .terraform를 사용하는 환경은 -reconfigure로 연결만 바꾸며 -migrate-state는 사용하지 않는다. PROD 전체 state를 새 key로 복사하는 작업이 아니다.
8. [imports.tf](imports.tf)의 argocd/argocd는 namespace/name 형식의 기존 Helm 릴리스 ID다. 새 plan에서 import 1건만, 생성·변경·삭제 0건인지 확인한다. 버전·values 등 변경이 같이 나오면 기존 설치를 조사하고 적용하지 않는다.
9. 검토·승인한 import 계획만 적용한다. 기존 Helm 릴리스와 Pod를 다시 설치하지 않는다.
10. 두 state의 리소스 주소를 대조한다. 기존은 Argo CD 없음, 새 state는 helm_release.argocd 한 개여야 한다. 이후 두 루트의 plan과 Argo CD·WAS 상태를 확인하고 작업 중단을 해제한다.

소스 forget과 대상 import 사이에 실패하면 작업을 계속 중단하고 백업·실제 릴리스·두 state를 대조한다. 임의 재설치·destroy·state push는 하지 않는다. Helm 연결 제거 후 소스 plan이 old provider를 요구하면 바로 적용하지 말고 이전 담당자와 단계별 제거 순서를 조정한다.

현재 backend key는 과거 독립 루트 시도와 같은 경로일 수 있다. 존재하지 않는 state라고 가정하지 않는다. 접근 오류 403은 state가 없다는 증거가 아니다.

## 이전 이후의 정상 운영

- aws-prod: AWS 인프라만 관리. Argo CD import가 끝나도 WAS·네트워크·기존 서비스는 변경하지 않는다.
- argocd: 기존 릴리스의 설치 버전·values 변경을 별도 plan·apply로 관리한다. GitOps Application의 Sync와 Terraform apply는 다른 작업이다.
- 현재 values의 ClusterIP·Ingress 비활성화를 유지한다. AppProject·Application·로그인 설정을 지우거나 초기화하지 않는다.
- removed/import 블록은 이전 기록으로 남겨둘 수 있다. 남아 있는 모듈 기록은 모듈 호출을 다시 추가해서 복원하지 않는다.
- 기존 운영 루트의 Helm 요구사항·잠금 항목은 state 이전이 끝날 때까지 임시로 유지한다. Helm 3.3.0의 Linux·Windows 체크섬을 포함하며, AWS·TLS·Archive의 기존 버전과 체크섬은 유지한다. 양쪽 state 이전과 후속 plan 검증을 완료한 뒤 운영 루트의 불필요한 Helm 의존성을 제거한다. 이전 전 소스 state에는 Helm 기록이 남아 있으므로 아래 검토 단계 없이 기존 코드로 운영을 재개하지 않는다.

## 코드 검증

기존 운영 캐시와 별도의 임시 TF_DATA_DIR에서 backend 없는 init·validate를 수행한다. PR CI에도 독립 루트를 포함한다. 초기화된 운영 디렉터리에서 -backend=false만으로 S3 접근을 완전히 차단한다고 가정하지 않는다.

```bash
terraform fmt -check
terraform init -backend=false -input=false -lockfile=readonly
terraform validate
```

Windows·Linux 잠금 체크섬은 새 루트에서 provider 버전을 유지한 채 생성·검토한다.

```bash
terraform providers lock -platform=linux_amd64 -platform=windows_amd64
```

## 공식 참고

- [삭제 없는 state 분리](https://developer.hashicorp.com/terraform/language/state/refactor)
- [removed 블록](https://developer.hashicorp.com/terraform/language/block/removed)
- [Helm 3.3.0 import 형식](https://github.com/hashicorp/terraform-provider-helm/blob/v3.3.0/docs/resources/release.md#import)
