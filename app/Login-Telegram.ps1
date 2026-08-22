param(
    [ValidateSet('qr', 'code', 'desktop')]
    [string]$Method = 'qr',
    [string]$Proxy = '',
    [string]$Namespace = 'tg-local-v1',
    [string]$DesktopPath = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::Title = 'TG 本地媒体下载器 - Telegram 登录'

$workspace = Split-Path -Parent $PSScriptRoot
$tdlExe = Join-Path $workspace 'bin\tdl.exe'
$storagePath = Join-Path $workspace 'data\tdl'
$loginStatePath = Join-Path $workspace 'data\login-state.json'

if (-not (Test-Path -LiteralPath $tdlExe -PathType Leaf)) {
    throw "找不到下载引擎：$tdlExe"
}

New-Item -ItemType Directory -Path $storagePath -Force | Out-Null
$globalArguments = @(
    '--storage', "type=bolt,path=$storagePath",
    '-n', $Namespace,
    '--disable-progress-ps'
)
if ($Proxy) { $globalArguments += @('--proxy', $Proxy) }

$loginArguments = switch ($Method) {
    'qr'      { @('login', '-T', 'qr') }
    'code'    { @('login', '-T', 'code') }
    'desktop' {
        if ($DesktopPath) { @('login', '-T', 'desktop', '-d', $DesktopPath) }
        else { @('login', '-T', 'desktop') }
    }
}

Write-Host 'TG 本地下载器 - 账号登录' -ForegroundColor Cyan
Write-Host '登录态只保存在当前工作区 data\tdl 中。' -ForegroundColor DarkGray
if ($Proxy) { Write-Host "已使用 WebUI 中的代理：$Proxy" -ForegroundColor DarkGray }
switch ($Method) {
    'desktop' {
        Write-Host '接下来可能出现的英文：' -ForegroundColor Yellow
        Write-Host '  Choose a user id：用方向键选择账号，再按 Enter。'
        Write-Host '  Do you want to logout existing desktop session?：建议输入 n，不注销桌面端。'
        if (-not $DesktopPath) {
            Write-Host '正在按当前系统用户的标准安装位置自动寻找 Telegram Desktop。' -ForegroundColor DarkGray
        }
    }
    'qr' {
        Write-Host '请在手机 Telegram 中打开：设置 → 设备 → 连接桌面设备，然后扫描下方二维码。' -ForegroundColor Yellow
        Write-Host '若出现 Enter 2FA Password，请输入 Telegram 两步验证密码。'
    }
    'code' {
        Write-Host '接下来英文提示的含义：' -ForegroundColor Yellow
        Write-Host '  Enter your phone number：输入带国家区号的手机号，例如 +86...'
        Write-Host '  Enter Code：输入 Telegram 发到已登录客户端中的验证码。'
        Write-Host '  Enter 2FA Password：若已开启两步验证，请输入两步验证密码。'
        Write-Host '程序不会把手机号、验证码或密码写入 WebUI 日志。' -ForegroundColor DarkGray
    }
}
Write-Host ''

& $tdlExe @globalArguments @loginArguments
$exitCode = $LASTEXITCODE

Write-Host ''
if ($exitCode -eq 0) {
    [ordered]@{
        ready = $true
        method = $Method
        verified = $true
        namespace = $Namespace
        updatedAt = (Get-Date).ToString('o')
    } | ConvertTo-Json | Set-Content -LiteralPath $loginStatePath -Encoding UTF8
    Write-Host '登录流程已完成，可以关闭此窗口。' -ForegroundColor Green
} else {
    Write-Host "登录未完成，tdl 退出码：$exitCode" -ForegroundColor Yellow
}
Read-Host '按 Enter 关闭'
exit $exitCode
