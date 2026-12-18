param(
    [ValidateRange(1024,65436)]
    [int]$Port = 17321,
    [ValidateRange(1,100)]
    [int]$PortSearchLimit = 50,
    [switch]$NoBrowser
)

$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot
$serverScript = Join-Path $PSScriptRoot 'WebServer.ps1'
$instanceScript = Join-Path $PSScriptRoot 'Instance.ps1'
$logsPath = Join-Path $workspace 'logs'
$pidPath = Join-Path $workspace 'data\webui.pid'
$portPath = Join-Path $workspace 'data\webui.port'

New-Item -ItemType Directory -Path $logsPath,(Split-Path -Parent $pidPath) -Force | Out-Null
. $instanceScript
$instanceId = Get-TgWorkspaceInstanceId $workspace
$mutex = [System.Threading.Mutex]::new($false,"Local\TGLocalWebUI-$instanceId")
$mutexOwned = $false

function Open-WebUi {
    param([int]$SelectedPort)
    $selectedUrl = "http://127.0.0.1:$SelectedPort/"
    Write-Output "TG 下载器 WebUI 已就绪：$selectedUrl"
    if (-not $NoBrowser) { Start-Process $selectedUrl }
}

try {
    $mutexOwned = $mutex.WaitOne(15000)
    if (-not $mutexOwned) { throw '另一个启动过程仍在运行，请稍后重试。' }

    $candidatePorts = New-Object System.Collections.Generic.List[int]
    if (Test-Path -LiteralPath $portPath -PathType Leaf) {
        $savedPort = 0
        if ([int]::TryParse((Get-Content -LiteralPath $portPath -Raw).Trim(),[ref]$savedPort) -and $savedPort -ge 1024 -and $savedPort -le 65535) {
            $candidatePorts.Add($savedPort)
        }
    }
    if (-not $candidatePorts.Contains($Port)) { $candidatePorts.Add($Port) }

    foreach ($candidatePort in $candidatePorts) {
        $health = Get-TgWebUiHealth $candidatePort
        if ($null -ne $health -and [string]$health.instanceId -eq $instanceId) {
            [System.IO.File]::WriteAllText($portPath,[string]$candidatePort,[System.Text.UTF8Encoding]::new($false))
            Open-WebUi $candidatePort
            exit 0
        }
        if ($null -ne $health -and [string]::IsNullOrWhiteSpace([string]$health.instanceId) -and (Test-TgLegacyWorkspaceProcess $workspace)) {
            Write-Output '检测到当前目录启动的旧版后台；本次继续复用。关闭后再次启动即可升级后台。'
            Open-WebUi $candidatePort
            exit 0
        }
    }

    $selectedPort = 0
    for ($offset = 0; $offset -lt $PortSearchLimit; $offset++) {
        $candidatePort = $Port + $offset
        if ($candidatePort -gt 65535) { break }
        if (Test-TgTcpPortAvailable $candidatePort) { $selectedPort = $candidatePort; break }
    }
    if ($selectedPort -eq 0) { throw "端口 $Port 起的 $PortSearchLimit 个本地端口均被占用。" }

    $stdoutPath = Join-Path $logsPath 'webui-server.log'
    $stderrPath = Join-Path $logsPath 'webui-server-error.log'
    $arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -STA -File `"$serverScript`" -Port $selectedPort"
    $process = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WorkingDirectory $workspace -WindowStyle Hidden -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -PassThru

    $ready = $false
    for ($attempt = 0; $attempt -lt 50; $attempt++) {
        Start-Sleep -Milliseconds 200
        $health = Get-TgWebUiHealth $selectedPort
        if ($null -ne $health -and [string]$health.instanceId -eq $instanceId) {
            $ready = $true
            break
        }
        if ($process.HasExited) { break }
    }

    if (-not $ready) {
        $detail = if (Test-Path -LiteralPath $stderrPath) { Get-Content -LiteralPath $stderrPath -Raw -ErrorAction SilentlyContinue } else { '' }
        throw "本地 WebUI 启动失败。日志：$stderrPath`n$detail"
    }

    Open-WebUi $selectedPort
} finally {
    if ($mutexOwned) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
