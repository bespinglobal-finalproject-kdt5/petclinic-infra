# [추가] CloudFront Standard Logs v2 활성화 (CloudWatch Log Delivery, us-east-1)
# - 기존 EKS web 파드(Nginx access.log)를 대체하여 프론트엔드 + API 전체 HTTP 요청 원문을 S3에 저장한다.
# - S3/access.tf 버킷은 BucketOwnerEnforced(ACL 비활성화) + delivery.logs.amazonaws.com(/cloudfront/*) 정책으로
#   구성되어 있으므로, ACL이 필요한 구형 로깅(v1, logging_config) 대신 Standard Logs v2를 사용한다.
# - 배달 설정 리소스 3개는 반드시 us-east-1에 생성하며, 목적지 S3 버킷은 서울(ap-northeast-2) 교차 리전 적재를 지원한다.

# [1단계] 로그 발신지(Source): CloudFront 배포의 액세스 로그 스트림 등록
resource "aws_cloudwatch_log_delivery_source" "cloudfront_access" {
  region       = "us-east-1"                       # CloudFront 로그 배달 API는 반드시 us-east-1 사용
  name         = "petclinic-prod-cf-access-source" # 배달 소스 식별 이름
  log_type     = "ACCESS_LOGS"                     # 표준 액세스 로그(요청 원문) 타입 지정
  resource_arn = aws_cloudfront_distribution.edge.arn
}

# [2단계] 로그 목적지(Destination): 서울 액세스 로그 S3 버킷의 /cloudfront 경로를 Parquet 형식으로 지정
resource "aws_cloudwatch_log_delivery_destination" "cloudfront_s3" {
  region        = "us-east-1" # 배달 리소스는 us-east-1 (목적지 S3는 서울 리전 가능)
  name          = "petclinic-prod-cf-access-s3-dest"
  output_format = "parquet" # Athena 스캔 비용 절감용 (일반 텍스트 원하면 "plain")

  delivery_destination_configuration {
    # S3/access.tf 버킷 정책이 "/cloudfront/*" 경로만 허용하므로 반드시 /cloudfront 포함
    destination_resource_arn = "${var.access_log_bucket_arn}/cloudfront"
  }
}

# [3단계] 로그 배달 연결(Delivery): 발신지(CloudFront)와 목적지(S3)를 연결하고 파티션 경로 지정
resource "aws_cloudwatch_log_delivery" "cloudfront_access" {
  region                   = "us-east-1"
  delivery_source_name     = aws_cloudwatch_log_delivery_source.cloudfront_access.name
  delivery_destination_arn = aws_cloudwatch_log_delivery_destination.cloudfront_s3.arn

  s3_delivery_configuration {
    enable_hive_compatible_path = true                                     # Athena 파티션 자동 인식용(year=.../month=...)
    suffix_path                 = "{DistributionId}/{yyyy}/{MM}/{dd}/{HH}" # 배포 ID + 시간별 폴더 분리 저장
  }
}
