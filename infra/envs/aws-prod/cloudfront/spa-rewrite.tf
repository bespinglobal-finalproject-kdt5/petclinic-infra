# [신규] Angular SPA 라우팅 + 루트 리다이렉트 처리용 CloudFront Function
resource "aws_cloudfront_function" "spa_rewrite" {
  name    = "petclinic-prod-spa-rewrite"
  runtime = "cloudfront-js-2.0"
  comment = "Rewrite Angular SPA routes without file extension to /index.html"
  publish = true

  code = <<-EOF
    function handler(event) {
      var request = event.request;
      var uri = request.uri;

      // 0. API 경로(/petclinic/api 및 /petclinic/api/*)는 절대 /index.html로 치환하지 않음 (이중 안전장치)
      if (uri === '/petclinic/api' || uri.startsWith('/petclinic/api/')) {
        return request;
      }

      // 1. 루트(/) 또는 슬래시 없는 /petclinic 요청은 엣지에서 /petclinic/으로 즉시 302 리다이렉트
      //    -> Angular <base href="/petclinic">과 URL/캐시 키를 하나로 통일
      if (uri === '/' || uri === '/petclinic') {
        return {
          statusCode: 302,
          statusDescription: 'Found',
          headers: {
            location: { value: '/petclinic/' },
            'cache-control': { value: 'no-store' }
          }
        };
      }

      // 마지막 경로 조각만 분리해 파일 확장자 유무 판별 (중간 경로에 '.'이 있는 라우트 오인 방지)
      var lastSegment = uri.split('/').pop();

      // 2. 마지막 경로 조각에 확장자(.)가 없으면 SPA 화면 경로(/petclinic/, /petclinic/owners 등)로 판단
      //    -> S3에 파일이 없으므로 내부적으로 /index.html 조회 (브라우저 URL 유지)
      if (!lastSegment.includes('.')) {
        request.uri = '/index.html';
      }

      // 3. 확장자가 있는 정적 파일(/main-*.js, /favicon.ico, /assets/... 등)은 원래 URI 그대로 S3 조회
      return request;
    }
  EOF
}