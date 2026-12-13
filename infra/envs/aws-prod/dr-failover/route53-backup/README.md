# Route 53 DNS 백업

[route53_backup.py](./route53_backup.py)는 운영 공개 존의 A·AAAA 원본과 조회 시각·해시를 반환하고 로그에 기록한다. DNS를 변경하거나 VM·Gateway·DB를 시작하지 않는다.

별도 Lambda나 별도 Terraform state를 만들지 않는다. azure-preparation의 패키지 빌드가 이 파일을 route53_backup.py 이름으로 같은 Lambda ZIP에 넣고 진입 코드가 호출한다. 실제 사용 순서는 [통합 안내](../azure-preparation/ROUTE53-BACKUP.md)를 따른다.

기존 Terraform 리소스 주소를 보존하기 위해 IAM·공개 존 조회 정의는 azure-preparation/main.tf에 유지한다.
