# 데이터 비교 완료 후 승인 함수를 호출하여 대기 중인 같은 실행을 재개한다.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^arn:aws:states:us-east-1:723926525504:execution:petclinic-db-failover:[A-Za-z0-9_-]{1,80}$')]
    [string]$ExecutionArn,
    [ValidateSet('comparison', 'preflight', 'app_start')]
    [string]$Stage = 'comparison',
    [string]$Profile = 'my-prod-login',
    [string]$OutputDirectory = (Get-Location).Path
)
$ErrorActionPreference = 'Stop'
$Account = & aws --profile $Profile --region us-east-1 sts get-caller-identity --query Account --output text
if ($LASTEXITCODE -ne 0 -or "$Account".Trim() -ne '723926525504') {
    throw 'AWS 인증 또는 계정 불일치'
}
$OutputDirectory = (Resolve-Path $OutputDirectory).Path
$RecordPath = Join-Path $OutputDirectory "$Stage-decision.json"
# 제출 결과가 불명확해도 같은 로컬 작업을 자동 재제출하지 않는다.
$Record = [System.IO.File]::Open($RecordPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write)
$InputPath = [System.IO.Path]::GetTempFileName()
$ResponsePath = [System.IO.Path]::GetTempFileName()
$Utf8 = [System.Text.UTF8Encoding]::new($false)
try {
    $Payload = @{ execution_arn = $ExecutionArn; decision = 'approve'; stage = $Stage } | ConvertTo-Json
    [System.IO.File]::WriteAllText($InputPath, $Payload, $Utf8)
    $Response = & aws --profile $Profile --region us-east-1 --output json --no-cli-pager lambda invoke --function-name petclinic-db-failover-approval --payload "fileb://$InputPath" $ResponsePath
    if ($LASTEXITCODE -ne 0) {
        throw '승인 요청 실패 또는 결과 불명. 재제출 전에 같은 실행 상태를 확인하세요.'
    }
    $Metadata = ($Response -join "`n") | ConvertFrom-Json
    if ($Metadata.FunctionError) { throw '승인 함수 오류. AWS 콘솔에서 같은 실행과 함수 결과를 확인하세요.' }
    $Text = [System.IO.File]::ReadAllText($ResponsePath, $Utf8)
    $Bytes = $Utf8.GetBytes($Text)
    $Record.Write($Bytes, 0, $Bytes.Length)
    $Text
}
finally {
    $Record.Dispose()
    Remove-Item -LiteralPath $InputPath, $ResponsePath -ErrorAction SilentlyContinue
}
