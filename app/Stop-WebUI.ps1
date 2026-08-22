param(
    [int]$Port = 17321
)

$ErrorActionPreference = 'SilentlyContinue'
$workspace = Split-Path -Parent $PSScriptRoot
$tokenPath = Join-Path $workspace 'data\webui.token'
$url = "http://127.0.0.1:$Port/api/shutdown"

if (-not (Test-Path -LiteralPath $tokenPath -PathType Leaf)) {
    Write-Output 'WebUI 未运行。'
    exit 0
}

$token = Get-Content -LiteralPath $tokenPath -Raw
Invoke-WebRequest -Uri $url -Method Post -Headers @{ 'X-TG-Token'=$token } -ContentType 'application/json' -Body '{"force":false}' -UseBasicParsing -TimeoutSec 3 | Out-Null
Write-Output 'WebUI 已关闭。'
