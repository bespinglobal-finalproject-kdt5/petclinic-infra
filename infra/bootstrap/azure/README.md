# Azure 입력 Blob

AWS의 `petclinic/aws-prod/config/terraform.tfvars.json`과 같은 역할의 Azure 입력 파일이다. Storage account `stpetclinicdrtfstate`는 그대로 두고, 컨테이너만 `tfstate`와 분리한다.

| 항목 | 값 |
|---|---|
| 컨테이너 | `tfinputs` |
| Blob | `petclinic/azure-dr/config/terraform.tfvars.json` |
| 팀 권한 | 컨테이너 범위의 **Storage Blob Data Reader** |
| state 키 | `petclinic/azure-bootstrap/terraform.tfstate` |

Reader는 파일을 내려받을 수 있다. 올리기, 수정, 삭제는 이 역할에 없다. 실제 비밀번호가 든 JSON은 Git에 올리지 않고, apply로 만든 빈 `{}` Blob 위에 배포 담당자가 덮어쓴다. Terraform은 그 이후의 본문 변경을 되돌리지 않는다.

`infra/envs/azure-dr`를 destroy해도 이 컨테이너는 대상이 아니다. 이 디렉터리를 destroy하면 입력 컨테이너와 Blob, Reader 할당이 삭제된다. Storage account와 `tfstate` 컨테이너는 여기서 만들지 않으므로 남지 않고 그대로다.

로컬 `terraform.tfvars`는 예시 파일을 복사해 구독 ID와 팀 그룹 개체 ID만 채운다. `apply` 전에 `plan`으로 컨테이너 추가, Blob 추가, 역할 할당 추가만 있는지 확인한다.
