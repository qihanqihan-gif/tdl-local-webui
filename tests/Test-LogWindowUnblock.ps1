param([int]$Port = 17377)
$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot

# 启动隔离 UI fixture（内部编译 mock tdl；mock 会很快跑完两个文件）
$fixtureRaw = & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $workspace 'tests\Start-UiFixture.ps1') -Port $Port
$fixture = $fixtureRaw | ConvertFrom-Json
$root = [string]$fixture.root
$token = Get-Content -LiteralPath (Join-Path $root 'data\webui.token') -Raw

function Invoke-Api {
    param([string]$Path,[string]$Method='GET',[string]$Body=$null)
    $headers = @{}
    if ($Method -eq 'POST') { $headers['X-TG-Token'] = $token }
    $params = @{ Uri = "http://127.0.0.1:$Port$Path"; Method = $Method; Headers = $headers; TimeoutSec = 10 }
    if ($Body) { $params.ContentType = 'application/json; charset=utf-8'; $params.Body = $Body }
    return Invoke-RestMethod @params
}

try {
    $payload = [ordered]@{
        mode='links'
        target=("https://t.me/Demo/101" + [char]10 + "https://t.me/Demo/102")
        scopeMode='all'; scopeValue=''
        outputDirectory=(Join-Path $root 'downloads')
        proxy=''; extensions=''; pool=8; threads=8; concurrentFiles=1
        autoOrganize=$false; smartNaming=$false; inspectLinks=$false
        safetyMode=$false; skipSame=$true; groupAlbums=$false; takeout=$false
    } | ConvertTo-Json -Compress

    try { Invoke-Api '/api/start' 'POST' $payload | Out-Null } catch { Write-Output ("start1 err: " + $_.Exception.Message) }

    # 等下载完成（mock 约 1-2 秒）
    $terminal = $false
    $liveProgressSeen = $false
    $deadline = [DateTime]::UtcNow.AddSeconds(60)
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 500
        try {
            $s = Invoke-Api '/api/status'
            if ($s.running -and [long]$s.progress.downloadedBytes -gt 0) { $liveProgressSeen = $true }
            if (-not $s.running -and $s.state -in @('completed','failed','stopped')) { $terminal = $true; break }
        } catch { }
    }
    if (-not $terminal -or $s.state -ne 'completed') {
        throw "Mock download did not complete: $($s.state) / $($s.progress.phase) / $($s.exitCode). $($s.log)"
    }
    if (-not $liveProgressSeen) { throw 'The worker did not emit byte progress while still running.' }

    # 关键断言1：日志窗进程可能仍活着（我们不理会它），状态必须是 running=false
    $s = Invoke-Api '/api/status'
    if ($s.running) { throw "frontend still thinks a task is running: state=$($s.state)" }

    # 关键断言2：不关日志窗，直接开第二个任务，必须成功而不是报"已有下载任务正在运行"。
    # start 必须立即返回新任务状态，即使新 worker 尚未写出第一帧。
    $result2 = $null
    try {
        $payload2 = $payload -replace 'Demo/101','Demo/103'
        $payload2 = $payload2 -replace 'Demo/102','Demo/104'
        $result2 = Invoke-Api '/api/start' 'POST' $payload2
    } catch {
        throw ("second start blocked by stale log window: " + $_.Exception.Message)
    }
    $task1 = [string]$s.progress.taskId
    if (-not $result2.running -or -not $result2.progress.taskId -or [string]$result2.progress.taskId -eq $task1) { throw 'Second start returned stale state or released the live worker early.' }
    $newTaskSeen = $false
    for ($i=0; $i -lt 20; $i++) {
        Start-Sleep -Milliseconds 400
        try {
            $st = Invoke-Api '/api/status'
            if ($st.progress -and $st.progress.taskId -and ([string]$st.progress.taskId -ne $task1)) { $newTaskSeen = $true; break }
        } catch { }
    }
    if (-not $newTaskSeen) { throw "second task never produced a new taskId (stale state persisted)" }
    Write-Output 'Log-window-does-not-block-frontend regression test passed.'
} finally {
    try { Invoke-Api '/api/shutdown' 'POST' '{"force":true}' | Out-Null } catch { }
    Start-Sleep -Milliseconds 300

    # Completed log windows are intentionally persistent in the product, but a
    # regression test must terminate only the processes that belong to its own
    # isolated fixture before deleting that fixture.
    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessId -ne $PID -and (
            ($_.CommandLine -and $_.CommandLine.IndexOf($root,[System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
            ($_.ExecutablePath -and $_.ExecutablePath.IndexOf($root,[System.StringComparison]::OrdinalIgnoreCase) -ge 0)
        )
    } | ForEach-Object {
        Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Milliseconds 300

    $rootFull = [System.IO.Path]::GetFullPath($root)
    $fixtureParent = [System.IO.Path]::GetFullPath((Join-Path $workspace '_package_temp')).TrimEnd('\') + '\'
    if ($rootFull.StartsWith($fixtureParent,[System.StringComparison]::OrdinalIgnoreCase) -and (Split-Path -Leaf $rootFull) -like 'ui-progress-test-*') {
        for ($attempt = 0; $attempt -lt 20 -and (Test-Path -LiteralPath $rootFull); $attempt++) {
            try { [System.IO.Directory]::Delete($rootFull,$true) } catch { Start-Sleep -Milliseconds 150 }
        }
        if (Test-Path -LiteralPath $rootFull) { throw 'isolated UI fixture cleanup failed' }
    }
}
