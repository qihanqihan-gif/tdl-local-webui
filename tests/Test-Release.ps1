param(
    [ValidatePattern('^\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$')]
    [string]$Version = '0.4.2-ci'
)

$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot
$powershellExe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"

function Assert-True {
    param([bool]$Condition,[string]$Message)
    if (-not $Condition) { throw $Message }
}

foreach ($script in Get-ChildItem -LiteralPath (Join-Path $workspace 'app') -Filter '*.ps1' -File) {
    $tokens = $null
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($script.FullName,[ref]$tokens,[ref]$parseErrors) | Out-Null
    Assert-True ($parseErrors.Count -eq 0) "PowerShell parse failure: $($script.Name)"
}

& $powershellExe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Test-Progress.ps1')
Assert-True ($LASTEXITCODE -eq 0) 'Progress parser tests failed.'
& $powershellExe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Test-Worker.ps1')
Assert-True ($LASTEXITCODE -eq 0) 'Worker integration tests failed.'
& $powershellExe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Test-WorkerArgs.ps1')
Assert-True ($LASTEXITCODE -eq 0) 'Worker argument-integrity regression tests failed.'
& $powershellExe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Test-LogWindowUnblock.ps1')
Assert-True ($LASTEXITCODE -eq 0) 'Log-window-does-not-block-frontend regression tests failed.'
& $powershellExe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Test-InstanceIsolation.ps1')
Assert-True ($LASTEXITCODE -eq 0) 'WebUI instance-isolation regression tests failed.'

$sourceCmdFiles = @(Get-ChildItem -LiteralPath $workspace -Filter '*.cmd' -File)
Assert-True ($sourceCmdFiles.Count -eq 2) 'Expected exactly two source cmd launchers.'
foreach ($cmdFile in $sourceCmdFiles) {
    $name = $cmdFile.Name
    $bytes = [System.IO.File]::ReadAllBytes($cmdFile.FullName)
    $text = [System.Text.Encoding]::UTF8.GetString($bytes)
    Assert-True ($text.Contains("`r`n")) "$name does not contain CRLF line endings."
    Assert-True (-not [regex]::IsMatch($text,"(?<!`r)`n")) "$name contains bare LF line endings."
}

$ignoreText = [System.IO.File]::ReadAllText((Join-Path $workspace '.gitignore'))
Assert-True ($ignoreText -match '(?m)^data/\r?$') 'data/ is not ignored.'
Assert-True ($ignoreText -match '(?m)^config\.json\r?$') 'config.json is not ignored.'
foreach ($path in @('downloads/','exports/','logs/','_audit_sources/','_reasonix_work/','_package_temp/','dist/','/--storage')) {
    Assert-True ($ignoreText -match ('(?m)^' + [regex]::Escape($path) + '\r?$')) "$path is not ignored."
}

$example = Get-Content -LiteralPath (Join-Path $workspace 'config.example.json') -Raw -Encoding UTF8 | ConvertFrom-Json
Assert-True ([string]::IsNullOrWhiteSpace([string]$example.outputDirectory)) 'Example output directory is not clean.'
Assert-True ([string]::IsNullOrWhiteSpace([string]$example.proxy)) 'Example proxy is not clean.'

& $powershellExe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $workspace 'packaging\Build-Portable.ps1') -Version $Version
Assert-True ($LASTEXITCODE -eq 0) 'Portable package build failed.'

$zipMatches = @(Get-ChildItem -LiteralPath (Join-Path $workspace 'dist') -Filter "*-v$Version-windows-x64.zip" -File)
Assert-True ($zipMatches.Count -eq 1) 'Expected exactly one package ZIP for the requested version.'
$zipPath = $zipMatches[0].FullName
$verifyRoot = Join-Path $workspace ("_verify_release_" + [guid]::NewGuid().ToString('N'))
$serverProcess = $null

try {
    New-Item -ItemType Directory -Path $verifyRoot | Out-Null
    Expand-Archive -LiteralPath $zipPath -DestinationPath $verifyRoot

    foreach ($name in @('data','downloads','exports','logs')) {
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $verifyRoot $name))) "Runtime folder leaked into package: $name"
    }

    $manifestPath = Join-Path $verifyRoot 'MANIFEST-SHA256.txt'
    $manifestEntries = @(Get-Content -LiteralPath $manifestPath -Encoding UTF8 | Where-Object { $_ -match '^([0-9a-f]{64})  (.+)$' })
    Assert-True ($manifestEntries.Count -gt 0) 'Package manifest is empty.'
    foreach ($line in $manifestEntries) {
        $null = $line -match '^([0-9a-f]{64})  (.+)$'
        $expectedHash = $matches[1]
        $filePath = Join-Path $verifyRoot $matches[2]
        Assert-True (Test-Path -LiteralPath $filePath -PathType Leaf) "Manifest file is missing: $($matches[2])"
        $actualHash = (Get-FileHash -LiteralPath $filePath -Algorithm SHA256).Hash.ToLowerInvariant()
        Assert-True ($actualHash -eq $expectedHash) "Manifest mismatch: $($matches[2])"
    }

    $packageConfig = Get-Content -LiteralPath (Join-Path $verifyRoot 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ([string]::IsNullOrWhiteSpace([string]$packageConfig.outputDirectory)) 'Package contains a local output path.'
    Assert-True ([string]::IsNullOrWhiteSpace([string]$packageConfig.proxy)) 'Package contains a local proxy.'
    Assert-True (Test-Path -LiteralPath (Join-Path $verifyRoot 'app\Run-WorkerWithLogWindow.ps1') -PathType Leaf) 'Packaged worker log-window wrapper is missing.'

    $packageCmdFiles = @(Get-ChildItem -LiteralPath $verifyRoot -Filter '*.cmd' -File)
    Assert-True ($packageCmdFiles.Count -eq 2) 'Expected exactly two packaged cmd launchers.'
    foreach ($cmdFile in $packageCmdFiles) {
        $name = $cmdFile.Name
        $bytes = [System.IO.File]::ReadAllBytes($cmdFile.FullName)
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        Assert-True ($text.Contains("`r`n")) "Packaged $name does not contain CRLF."
        Assert-True (-not [regex]::IsMatch($text,"(?<!`r)`n")) "Packaged $name contains bare LF."
    }

    $port = Get-Random -Minimum 19000 -Maximum 25000
    $serverScript = Join-Path $verifyRoot 'app\WebServer.ps1'
    $stdoutPath = Join-Path $verifyRoot 'release-test-server.log'
    $stderrPath = Join-Path $verifyRoot 'release-test-server-error.log'
    $arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -STA -File `"$serverScript`" -Port $port"
    $serverProcess = Start-Process -FilePath $powershellExe -ArgumentList $arguments -WorkingDirectory $verifyRoot -WindowStyle Hidden -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath -PassThru

    $health = $null
    for ($attempt = 0; $attempt -lt 50; $attempt++) {
        Start-Sleep -Milliseconds 200
        try {
            $health = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/health" -TimeoutSec 1
            if ($health.ok) { break }
        } catch {}
        if ($serverProcess.HasExited) { break }
    }
    Assert-True ($null -ne $health -and $health.ok) 'Isolated packaged WebUI did not start.'
    Assert-True (-not [string]::IsNullOrWhiteSpace([string]$health.instanceId)) 'Packaged WebUI did not expose an instance id.'
    Assert-True ([int]$health.port -eq $port) 'Packaged WebUI reported the wrong port.'

    $tokenPath = Join-Path $verifyRoot 'data\webui.token'
    Assert-True (Test-Path -LiteralPath $tokenPath -PathType Leaf) 'Mutation token was not created.'
    $token = Get-Content -LiteralPath $tokenPath -Raw
    Invoke-WebRequest -Uri "http://127.0.0.1:$port/api/shutdown" -Method Post -Headers @{'X-TG-Token'=$token} -ContentType 'application/json' -Body '{"force":false}' -UseBasicParsing -TimeoutSec 3 | Out-Null
    $serverProcess.WaitForExit(5000) | Out-Null

    [pscustomobject]@{
        version = $Version
        package = $zipPath
        manifestEntries = $manifestEntries.Count
        webuiVersion = $health.version
        cmdLineEndings = 'CRLF'
        result = 'passed'
    } | ConvertTo-Json -Compress
} finally {
    if ($null -ne $serverProcess -and -not $serverProcess.HasExited) {
        Stop-Process -Id $serverProcess.Id -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $verifyRoot) {
        $verifyFull = [System.IO.Path]::GetFullPath($verifyRoot)
        $workspaceFull = [System.IO.Path]::GetFullPath($workspace).TrimEnd('\') + '\'
        if ($verifyFull.StartsWith($workspaceFull,[System.StringComparison]::OrdinalIgnoreCase) -and (Split-Path -Leaf $verifyFull) -like '_verify_release_*') {
            [System.IO.Directory]::Delete($verifyFull,$true)
        }
    }
}
