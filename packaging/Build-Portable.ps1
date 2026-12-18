param(
    [ValidatePattern('^\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$')]
    [string]$Version = '0.4.2'
)

$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot
$packageName = "TG本地媒体下载器-v$Version-windows-x64"
$temporaryRoot = Join-Path $workspace '_package_temp'
$stagePath = Join-Path $temporaryRoot $packageName
$distPath = Join-Path $workspace 'dist'
$zipPath = Join-Path $distPath ($packageName + '.zip')
$checksumPath = $zipPath + '.sha256.txt'
$expectedTdlHash = '2C4057446D95FB0EBEFE3AC6D81BF534B5B34363D01109C64AAE1C3143CEE56B'
$utf8 = [System.Text.UTF8Encoding]::new($false)

function Assert-ChildPath {
    param([string]$Parent,[string]$Child)
    $parentFull = [System.IO.Path]::GetFullPath($Parent).TrimEnd('\') + '\'
    $childFull = [System.IO.Path]::GetFullPath($Child)
    if (-not $childFull.StartsWith($parentFull,[System.StringComparison]::OrdinalIgnoreCase)) {
        throw "拒绝操作工作区之外的路径：$childFull"
    }
}

$requiredFiles = @(
    'TG下载器.cmd',
    '关闭WebUI.cmd',
    'LICENSE',
    'bin\tdl.exe',
    'app\Start-WebUI.ps1',
    'app\Stop-WebUI.ps1',
    'app\Instance.ps1',
    'app\WebServer.ps1',
    'app\Login-Telegram.ps1',
    'app\Invoke-TdlPlan.ps1',
    'app\Progress.ps1',
    'app\Run-WorkerWithLogWindow.ps1',
    'web\index.html',
    'web\app.js',
    'web\style.css',
    'third_party\tdl\LICENSE',
    'third_party\tdl\SOURCE.txt',
    'packaging\README-PACKAGE.md',
    'packaging\THIRD_PARTY_NOTICES.md'
)

foreach ($relativePath in $requiredFiles) {
    $source = Join-Path $workspace $relativePath
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
        throw "缺少发行文件：$relativePath"
    }
}

$actualTdlHash = (Get-FileHash -LiteralPath (Join-Path $workspace 'bin\tdl.exe') -Algorithm SHA256).Hash
if ($actualTdlHash -ne $expectedTdlHash) {
    throw "tdl.exe 哈希不匹配。期望 $expectedTdlHash，实际 $actualTdlHash"
}

New-Item -ItemType Directory -Path $temporaryRoot,$distPath -Force | Out-Null
Assert-ChildPath $temporaryRoot $stagePath
Assert-ChildPath $distPath $zipPath
Assert-ChildPath $distPath $checksumPath
if (Test-Path -LiteralPath $stagePath) { Remove-Item -LiteralPath $stagePath -Recurse -Force }
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
if (Test-Path -LiteralPath $checksumPath) { Remove-Item -LiteralPath $checksumPath -Force }
New-Item -ItemType Directory -Path $stagePath -Force | Out-Null

$copyMap = [ordered]@{
    'TG下载器.cmd' = 'TG下载器.cmd'
    '关闭WebUI.cmd' = '关闭WebUI.cmd'
    'LICENSE' = 'LICENSE'
    'bin\tdl.exe' = 'bin\tdl.exe'
    'app\Start-WebUI.ps1' = 'app\Start-WebUI.ps1'
    'app\Stop-WebUI.ps1' = 'app\Stop-WebUI.ps1'
    'app\Instance.ps1' = 'app\Instance.ps1'
    'app\WebServer.ps1' = 'app\WebServer.ps1'
    'app\Login-Telegram.ps1' = 'app\Login-Telegram.ps1'
    'app\Invoke-TdlPlan.ps1' = 'app\Invoke-TdlPlan.ps1'
    'app\Progress.ps1' = 'app\Progress.ps1'
    'app\Run-WorkerWithLogWindow.ps1' = 'app\Run-WorkerWithLogWindow.ps1'
    'web\index.html' = 'web\index.html'
    'web\app.js' = 'web\app.js'
    'web\style.css' = 'web\style.css'
    'third_party\tdl\LICENSE' = 'third_party\tdl\LICENSE'
    'third_party\tdl\SOURCE.txt' = 'third_party\tdl\SOURCE.txt'
    'packaging\README-PACKAGE.md' = 'README.md'
    'packaging\THIRD_PARTY_NOTICES.md' = 'THIRD_PARTY_NOTICES.md'
}

foreach ($entry in $copyMap.GetEnumerator()) {
    $source = Join-Path $workspace $entry.Key
    $destination = Join-Path $stagePath $entry.Value
    New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
    Copy-Item -LiteralPath $source -Destination $destination -Force
}

$cleanConfig = [ordered]@{
    outputDirectory = ''
    proxy = ''
    pool = 8
    threads = 8
    concurrentFiles = 3
    autoOrganize = $true
    safetyMode = $true
    smartNaming = $true
    inspectLinks = $true
    skipSame = $true
    groupAlbums = $true
    takeout = $false
} | ConvertTo-Json
[System.IO.File]::WriteAllText((Join-Path $stagePath 'config.json'),$cleanConfig + [Environment]::NewLine,$utf8)
[System.IO.File]::WriteAllText((Join-Path $stagePath 'VERSION.txt'),"TG Local Downloader $Version`r`ntdl 0.20.4 (9d7d49e)`r`n",$utf8)

$forbiddenTopLevel = @('data','downloads','exports','logs','_audit_sources','_package_temp','.playwright-cli')
foreach ($name in $forbiddenTopLevel) {
    if (Test-Path -LiteralPath (Join-Path $stagePath $name)) { throw "发行目录意外包含运行数据：$name" }
}

$leakPatterns = New-Object System.Collections.Generic.List[string]
if (-not [string]::IsNullOrWhiteSpace([string]$env:USERNAME) -and [string]$env:USERNAME -notmatch '^(runneradmin|defaultuser0)$') {
    $leakPatterns.Add([string]$env:USERNAME)
}
$localConfigPath = Join-Path $workspace 'config.json'
if (Test-Path -LiteralPath $localConfigPath -PathType Leaf) {
    try {
        $localConfig = Get-Content -LiteralPath $localConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($candidate in @([string]$localConfig.outputDirectory,[string]$localConfig.proxy)) {
            if (-not [string]::IsNullOrWhiteSpace($candidate) -and $candidate.Length -ge 4) {
                $leakPatterns.Add($candidate)
            }
        }
    } catch {
        throw '无法解析本机 config.json，已停止打包以避免隐私数据泄漏。'
    }
}
foreach ($file in Get-ChildItem -LiteralPath $stagePath -File -Recurse | Where-Object { $_.Extension -ne '.exe' }) {
    $text = [System.IO.File]::ReadAllText($file.FullName)
    foreach ($pattern in $leakPatterns) {
        if ($text.IndexOf($pattern,[System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $relativeLeakPath = $file.FullName.Substring($stagePath.Length + 1)
            throw "发行文件疑似包含本机数据：$relativeLeakPath"
        }
    }
}

$manifestLines = New-Object System.Collections.Generic.List[string]
$manifestLines.Add("TG Local Downloader v$Version")
$manifestLines.Add('SHA-256 manifest')
$manifestLines.Add('')
foreach ($file in Get-ChildItem -LiteralPath $stagePath -File -Recurse | Sort-Object FullName) {
    $relative = $file.FullName.Substring($stagePath.Length + 1)
    $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    $manifestLines.Add("$hash  $relative")
}
[System.IO.File]::WriteAllLines((Join-Path $stagePath 'MANIFEST-SHA256.txt'),$manifestLines,$utf8)

Compress-Archive -Path (Join-Path $stagePath '*') -DestinationPath $zipPath -CompressionLevel Optimal
$zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
[System.IO.File]::WriteAllText($checksumPath,"$zipHash  $([System.IO.Path]::GetFileName($zipPath))`r`n",$utf8)

[pscustomobject]@{
    Version = $Version
    Package = $zipPath
    SizeMiB = [math]::Round((Get-Item -LiteralPath $zipPath).Length / 1MB,2)
    Sha256 = $zipHash
    TdlSha256 = $actualTdlHash.ToLowerInvariant()
} | Format-List
