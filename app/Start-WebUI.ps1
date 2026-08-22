param(
    [int]$Port = 17321
)

$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot
$serverScript = Join-Path $PSScriptRoot 'WebServer.ps1'
$logsPath = Join-Path $workspace 'logs'
$pidPath = Join-Path $workspace 'data\webui.pid'
$url = "http://127.0.0.1:$Port/"

New-Item -ItemType Directory -Path $logsPath,(Split-Path -Parent $pidPath) -Force | Out-Null

function Test-ServerReady {
    try {
        $response = Invoke-WebRequest -Uri ($url + 'api/health') -UseBasicParsing -TimeoutSec 1
        return $response.StatusCode -eq 200
    } catch {
        return $false
    }
}

if (Test-ServerReady) {
    Start-Process $url
    exit 0
}

$stdoutPath = Join-Path $logsPath 'webui-server.log'
$stderrPath = Join-Path $logsPath 'webui-server-error.log'
$arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -STA -File `"$serverScript`" -Port $Port"
$process = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WorkingDirectory $workspace -WindowStyle Hidden -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -PassThru
[System.IO.File]::WriteAllText($pidPath, [string]$process.Id, [System.Text.UTF8Encoding]::new($false))

$ready = $false
for ($attempt = 0; $attempt -lt 50; $attempt++) {
    Start-Sleep -Milliseconds 200
    if (Test-ServerReady) {
        $ready = $true
        break
    }
    if ($process.HasExited) { break }
}

if (-not $ready) {
    $detail = if (Test-Path -LiteralPath $stderrPath) { Get-Content -LiteralPath $stderrPath -Raw -ErrorAction SilentlyContinue } else { '' }
    throw "本地 WebUI 启动失败。$detail"
}

Start-Process $url
