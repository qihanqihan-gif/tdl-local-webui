param(
    [ValidateRange(1024,65535)]
    [int]$Port = 17321
)

$ErrorActionPreference = 'SilentlyContinue'
$workspace = Split-Path -Parent $PSScriptRoot
$instanceScript = Join-Path $PSScriptRoot 'Instance.ps1'
$tokenPath = Join-Path $workspace 'data\webui.token'
$portPath = Join-Path $workspace 'data\webui.port'
. $instanceScript
$instanceId = Get-TgWorkspaceInstanceId $workspace

if (Test-Path -LiteralPath $portPath -PathType Leaf) {
    $savedPort = 0
    if ([int]::TryParse((Get-Content -LiteralPath $portPath -Raw).Trim(),[ref]$savedPort) -and $savedPort -ge 1024 -and $savedPort -le 65535) {
        $Port = $savedPort
    }
}

if (-not (Test-Path -LiteralPath $tokenPath -PathType Leaf)) {
    Write-Output '当前程序目录的 WebUI 未运行。'
    exit 0
}

$health = Get-TgWebUiHealth $Port
$isCurrentInstance = $null -ne $health -and [string]$health.instanceId -eq $instanceId
$isCurrentLegacyInstance = $null -ne $health -and [string]::IsNullOrWhiteSpace([string]$health.instanceId) -and (Test-TgLegacyWorkspaceProcess $workspace)
if (-not $isCurrentInstance -and -not $isCurrentLegacyInstance) {
    Write-Output "端口 $Port 上不是当前程序目录的 WebUI，未发送关闭指令。"
    exit 0
}

$token = Get-Content -LiteralPath $tokenPath -Raw
$url = "http://127.0.0.1:$Port/api/shutdown"
Invoke-WebRequest -Uri $url -Method Post -Headers @{ 'X-TG-Token'=$token } -ContentType 'application/json' -Body '{"force":false}' -UseBasicParsing -TimeoutSec 3 | Out-Null
Write-Output "当前程序目录的 WebUI 已关闭（端口 $Port）。"
