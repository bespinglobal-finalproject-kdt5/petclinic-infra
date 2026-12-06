# Argo CD 하위 모듈 — 기존 AWS 서비스 state 사용

이 폴더는 독립 실행 루트가 아니다. [aws-prod의 호출 코드](../aws-prod/argocd.tf)가 `source = "../argocd"`로 호출하는 로컬 하위 모듈이다. 디스크상 형제 폴더여도 Terraform에서는 호출 관계로 부모·자식 모듈을 구분한다.

**init·plan·apply는 반드시 `infra/envs/aws-prod`에서 실행한다.** 이 폴더에서 독립 실행하거나 기존 서비스 backend key를 수동으로 설정하면 안 된다.

## 1. 구성과 소유권

- 실행 루트: `infra/envs/aws-prod`
- backend: 기존 [backend.tf](../aws-prod/backend.tf)를 그대로 사용한다.
- 버킷·리전: `petclinic-prod-tfstate-seoul` · `ap-northeast-2`
- 기존 state key: `petclinic/aws-prod/terraform.tfstate`
- 설치 리소스 주소: `module.argocd.helm_release.argocd`
- 기본 설치 버전: 차트 `argo-cd` `10.20.4`, 릴리스·namespace `argocd`
- 이 모듈이 추가하는 관리 대상: Argo CD Helm 릴리스. 차트가 Pod·Service·권한·CRD 등을 설치한다.
- 새 EKS·VPC·EC2·RDS는 이 모듈이 생성하지 않는다. 단, 부모의 전체 plan에는 기존 인프라도 포함되므로 실제 변경이 없다고 사전 보장하지 않는다.

[providers.tf](./providers.tf)는 Helm provider 요구사항만 선언한다. 접속·인증 설정은 부모 [providers.tf](../aws-prod/providers.tf)가 정의하고 모듈에 전달한다. 부모의 `module.eks` 출력으로 실제 endpoint·CA·이름을 연결하므로 EKS 주소를 따로 복사하지 않는다. Helm provider 잠금 정보도 부모 [.terraform.lock.hcl](../aws-prod/.terraform.lock.hcl)에서 관리한다.

[variables.tf](./variables.tf)는 부모가 전달하는 차트 버전을 받는다. 부모 [variables.tf](../aws-prod/variables.tf)의 기본값은 검토를 통해 변경할 수 있다. [argocd.tf](./argocd.tf)는 [argocd-values.yaml](./argocd-values.yaml)을 읽어 설치한다. 현재는 ClusterIP·Ingress 비활성화로 별도 외부 LB를 생성하지 않는다.

## 2. 기존 운영 흐름에 미치는 영향 — 적용 전 필수 합의

**같은 state를 사용하는 대신, 설치 후 기존 AWS 운영 전체 plan·apply에도 private EKS API 접속이 필요하다.** 하위 모듈로 나눈다고 이 연결 요구가 분리되지는 않는다. 이전 PR 리뷰에서 지적한 제한은 그대로 존재한다.

기존 운영 담당자와 Terraform 실행 위치·설치 담당자·권한을 합의하기 전에는 운영 apply하지 않는다. 일반 WSL에서 plan이 계산되더라도 private API 연결은 실패할 수 있다. 기존 팀원의 작업 PC에서 계속 같은 방식으로 실행할 수 있다고 가정하지 않는다.

실행 환경은 다음을 모두 충족해야 한다.

1. Terraform 1.12.2, AWS CLI, Git, 점검용 kubectl. Helm CLI 자체는 필수가 아니다.
2. private EKS API의 DNS·TCP 443 접속. 관리 EC2는 기존 노드 조회가 성공한 후보지만 매 실행 시 신원을 확인한다.
3. 차트·provider 다운로드 경로와 EKS 노드의 이미지 다운로드 경로.
4. 기존 서비스 S3 state·잠금 권한, 전체 구성의 AWS 조회 권한, 기존 운영 실행에 필요한 권한.
5. Helm 차트 설치·조회를 위한 Kubernetes 권한. 노드 조회 성공은 전체 설치 권한을 보장하지 않는다.

관리 EC2의 Role이 모든 권한을 가진다고 가정하지 않는다. IAM·보안 그룹·EKS 접근 권한을 이 변경에서 임의로 추가하지 않는다. 설치 권한과 기존 CD 전환은 **쿠버네티스 관리자와 의논해야 합니다.**

## 3. 과거 독립 루트에서 전환할 때

이 구성은 **Argo CD를 아직 apply하지 않았고 어느 state에도 설치 리소스가 등록되지 않은 경우**의 신규 설치를 전제로 한다.

- 과거 독립 backend key `petclinic/argocd/terraform.tfstate`를 새로 만들거나 기존 서비스 key로 바꾸지 않는다.
- 모듈 폴더에 남은 로컬 `backend.hcl`, `.terraform`, `*.tfplan`은 이번 루트의 입력이 아니므로 사용하지 않는다. 기존 로컬 파일은 이 변경에서 삭제하지 않았다.
- 기존 state·독립 state·Helm 설치 이력 중 어느 곳에든 Argo CD가 있다면 중단한다. 별도 state의 릴리스는 파일을 옮겨도 자동 편입되지 않으며, 독립 루트의 `helm_release.argocd`와 현재 `module.argocd.helm_release.argocd`도 다른 주소다.
- 승인된 소유권 이전·주소 이전 절차 없이 재설치·state 삭제·덮어쓰기·강제 잠금 해제를 하지 않는다.
- 이전에 저장한 `argocd.tfplan`은 모두 재사용하지 않고 부모 루트에서 새로 계산한다.

## 4. 코드 검증 — 운영 state 없이

PR CI는 부모 `aws-prod`를 초기화·검증하면서 하위 모듈을 함께 읽는다. 이 폴더를 독립 운영 루트로 CI에 나열하지 않는다. CI는 자동 apply하지 않는다.

승인된 코드를 새 체크아웃에 준비한 검증 환경에서 저장소 루트 기준으로 실행한다. 기존 backend가 초기화된 작업 폴더는 재사용하지 않는다.

```bash
terraform fmt -check -recursive infra
terraform -chdir=infra/envs/aws-prod init -backend=false -input=false -lockfile=readonly
terraform -chdir=infra/envs/aws-prod validate
```

이 검사는 실제 EKS 설치 성공이나 운영 전체 계획을 검증하지 않는다.

## 5. 승인된 운영 적용 순서

### 5-1. 기존 운영 루트·입력·대상 확인

설치 담당자는 승인된 커밋을 private EKS에 접근 가능한 실행 환경에 준비한다. 해당 환경의 저장소 체크아웃 안 `infra/envs/aws-prod`로 이동한다. WSL과 관리 EC2의 경로가 같다고 가정하지 않는다. 기존 인프라 담당자가 사용하는 운영 입력값과 기존 S3 backend를 유지한다. Grafana 비밀번호·AZ·애드온 버전 등을 임의의 값으로 채우지 않는다. 운영 입력 준비는 [팀 절차](../../bootstrap/aws/README.md)를 따른다.

```bash
pwd
git rev-parse HEAD
terraform version
aws sts get-caller-identity
aws eks update-kubeconfig --region ap-northeast-2 --name petclinic-prod-eks
kubectl config current-context
kubectl get nodes --request-timeout=10s
```

계정은 `723926525504`, 대상은 `petclinic-prod-eks`인지 확인한다. timeout·Forbidden·Unauthorized면 중단한다. 기존 설치와 state 등록 여부도 담당자가 확인한다. 새 클러스터 생성·네트워크 개방을 이 절차에 섞지 않는다.

### 5-2. 기존 backend 초기화·전체 plan

이후 명령은 **aws-prod에서만** 실행한다. 새 모듈이 추가되었으므로 init으로 연결을 갱신한다. 기존 backend override를 쓰던 환경은 담당자의 승인된 설정을 유지하며, Argo CD 독립 backend 파일을 넘기지 않는다. state 이전·덮어쓰기를 묻는 메시지가 나오면 중단한다.

```bash
terraform init -input=false -lockfile=readonly
terraform validate
terraform plan -input=false -lock-timeout=2m -out=reviewed-argocd.tfplan
```

최초 설치의 목표는 `module.argocd.helm_release.argocd` **1 to add, 0 to change, 0 to destroy**다. 기존 EKS·EC2·RDS 등의 수정·교체·삭제가 있으면 적용하지 않고 담당자와 원인을 검토한다. 모듈 폴더만 보고 부모의 변경이 없다고 판단하지 않는다.

plan·state·실제 운영 입력값은 Git·PR·채팅에 올리지 않는다. 같은 서비스 state의 동시 작업을 조율하고 `-lock=false`로 우회하지 않는다.

### 5-3. 검토·승인 후 설치

아래 명령은 실제 EKS 리소스를 변경한다. 저장된 plan은 별도 확인 질문 없이 적용될 수 있으므로 승인 후 같은 환경에서 실행한다.

```bash
terraform apply reviewed-argocd.tfplan
kubectl get pods,svc -n argocd
kubectl wait --for=condition=Available deployment --all -n argocd --timeout=300s
```

설치 실패나 timeout이 발생하면 state·리소스를 임의로 지우지 않는다. 이 문서는 실행 안내이며 적용 승인이나 설치 완료 기록이 아니다.

## 6. 이후 GitOps 연결·복구

화면 접속·Git 읽기 인증·Application 등록은 별도 단계다. 이 모듈은 앱을 자동 등록하지 않는다. 기존 Kubernetes SSM CD와 Argo CD가 동일 리소스를 함께 변경하지 않도록 전환 전에 담당자와 범위를 정한다.

동일 state에 있어도 EKS 삭제·재생성 시 Helm provider 초기화·API 연결·정리 순서까지 자동 해결된다고 보장할 수 없다. 계획된 철거에서는 EKS가 살아 있는 동안 Argo CD 처리 순서를 검토하고, 장애 복구는 state·실제 클러스터·릴리스 상태를 대조해 별도 승인된 절차로 진행한다. 이 문서는 destroy 실행을 승인하지 않는다.

## 공식 참고

- [하위 모듈과 provider 전달](https://developer.hashicorp.com/terraform/language/modules/develop/providers)
- [module 블록](https://developer.hashicorp.com/terraform/language/block/module)
- [S3 backend와 잠금](https://developer.hashicorp.com/terraform/language/backend/s3)
- [EKS private API 접근](https://docs.aws.amazon.com/eks/latest/userguide/cluster-endpoint.html)
