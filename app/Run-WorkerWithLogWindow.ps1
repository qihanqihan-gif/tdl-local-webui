param(
    [Parameter(Mandatory = $true)]
    [string]$PlanPath,
    [string]$StdoutLog = '',
    [string]$StderrLog = ''
)

# 常驻下载日志窗口：在可见控制台里运行 worker，同时把 tdl 原始输出写到日志文件。
# 运行结束后窗口保持打开，方便查看结果；任务运行中关闭窗口会中断当前任务。
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
try {
    [Console]::SetWindowSize([Math]::Max([Console]::WindowWidth, 160), [Console]::WindowHeight)
    [Console]::SetBufferSize([Math]::Max([Console]::BufferWidth, 220), 9001)
} catch { }

$workspace = Split-Path -Parent $PSScriptRoot
$workerScript = Join-Path $workspace 'app\Invoke-TdlPlan.ps1'

Write-Host "TG 下载日志窗口（任务完成后保留；运行中请勿关闭）" -ForegroundColor Cyan
Write-Host "日志同时写入：$StdoutLog" -ForegroundColor DarkGray
Write-Host ""

$workerArgs = @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',$workerScript,'-PlanPath',$PlanPath)
if ($StdoutLog) { $workerArgs += @('-StdoutLog',$StdoutLog) }
if ($StderrLog) { $workerArgs += @('-StderrLog',$StderrLog) }
& powershell.exe @workerArgs
$exitCode = $LASTEXITCODE

Write-Host ""
if ($exitCode -eq 0) {
    Write-Host "===== 下载任务已完成 =====" -ForegroundColor Green
} else {
    Write-Host "===== 下载任务结束（退出码 $exitCode）=====" -ForegroundColor Yellow
}
Write-Host "按回车键关闭本窗口……" -ForegroundColor DarkGray
Read-Host
exit $exitCode
