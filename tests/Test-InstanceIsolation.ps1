$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot
$powershellExe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$fixtureParent = Join-Path $workspace '_package_temp'
$compiler = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$roots = New-Object System.Collections.Generic.List[string]
$serverA = $null
$launcherBProcess = $null
$basePort = 0

. (Join-Path $workspace 'app\Instance.ps1')

function New-IsolatedFixture {
    param([string]$Label)

    $root = Join-Path $fixtureParent ("instance-test-$Label-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $root | Out-Null
    $roots.Add($root)
    foreach ($dir in @('app','web')) {
        Copy-Item -LiteralPath (Join-Path $workspace $dir) -Destination (Join-Path $root $dir) -Recurse
    }
    New-Item -ItemType Directory -Path (Join-Path $root 'bin') | Out-Null
    Copy-Item -LiteralPath (Join-Path $workspace 'config.example.json') -Destination (Join-Path $root 'config.json')
    & $compiler /nologo /target:exe "/out:$(Join-Path $root 'bin\tdl.exe')" (Join-Path $PSScriptRoot 'fixtures\MockTdl.cs')
    if ($LASTEXITCODE -ne 0) { throw "Failed to compile mock tdl for fixture $Label." }
    return $root
}

function Wait-InstanceHealth {
    param([int]$Port,[string]$InstanceId,[bool]$ExpectedOnline=$true)

    for ($attempt = 0; $attempt -lt 40; $attempt++) {
        $health = Get-TgWebUiHealth $Port
        $matches = $null -ne $health -and [string]$health.instanceId -eq $InstanceId
        if ($matches -eq $ExpectedOnline) { return $true }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

try {
    if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) { throw 'C# compiler for the instance fixture was not found.' }
    New-Item -ItemType Directory -Path $fixtureParent -Force | Out-Null
    for ($attempt = 0; $attempt -lt 100; $attempt++) {
        $candidate = Get-Random -Minimum 18000 -Maximum 24000
        if (Test-TgTcpPortAvailable $candidate -and Test-TgTcpPortAvailable ($candidate + 1)) {
            $basePort = $candidate
            break
        }
    }
    if ($basePort -eq 0) { throw 'Could not find two adjacent ports for instance isolation test.' }

    $rootA = New-IsolatedFixture 'a'
    $rootB = New-IsolatedFixture 'b'
    $instanceA = Get-TgWorkspaceInstanceId $rootA
    $instanceB = Get-TgWorkspaceInstanceId $rootB
    if ($instanceA -eq $instanceB) { throw 'Different fixture roots produced the same instance id.' }

    $serverScriptA = Join-Path $rootA 'app\WebServer.ps1'
    $argumentsA = "-NoLogo -NoProfile -ExecutionPolicy Bypass -STA -File `"$serverScriptA`" -Port $basePort"
    $serverA = Start-Process -FilePath $powershellExe -ArgumentList $argumentsA -WorkingDirectory $rootA -WindowStyle Hidden -PassThru
    if (-not (Wait-InstanceHealth $basePort $instanceA)) { throw 'First fixture did not start on the preferred port.' }

    $launcherB = Join-Path $rootB 'app\Start-WebUI.ps1'
    $launcherArguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$launcherB`" -Port $basePort -PortSearchLimit 4 -NoBrowser"
    $launcherBProcess = Start-Process -FilePath $powershellExe -ArgumentList $launcherArguments -WorkingDirectory $rootB -WindowStyle Hidden -PassThru
    $portBPath = Join-Path $rootB 'data\webui.port'
    for ($attempt = 0; $attempt -lt 50 -and -not (Test-Path -LiteralPath $portBPath -PathType Leaf); $attempt++) { Start-Sleep -Milliseconds 200 }
    if (-not (Test-Path -LiteralPath $portBPath -PathType Leaf)) { throw 'Second fixture launcher did not record a port.' }
    $portB = [int](Get-Content -LiteralPath $portBPath -Raw)
    if ($portB -eq $basePort) { throw 'Second fixture reused the first fixture port.' }
    if (-not (Wait-InstanceHealth $portB $instanceB)) { throw 'Second fixture did not start on its recorded fallback port.' }
    if (-not (Wait-InstanceHealth $basePort $instanceA)) { throw 'Starting the second fixture disturbed the first fixture.' }
    if (-not $launcherBProcess.WaitForExit(10000)) { throw 'Second fixture launcher did not return after the WebUI became ready.' }
    if ($launcherBProcess.ExitCode -ne 0) { throw 'Second fixture launcher failed.' }

    $stopperB = Join-Path $rootB 'app\Stop-WebUI.ps1'
    & $powershellExe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $stopperB -Port $basePort | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Second fixture stop command failed.' }
    if (-not (Wait-InstanceHealth $portB $instanceB $false)) { throw 'Second fixture did not stop through its recorded fallback port.' }
    if (-not (Wait-InstanceHealth $basePort $instanceA)) { throw 'Stopping the second fixture stopped the first fixture.' }

    Write-Output 'WebUI instance-isolation regression test passed.'
} finally {
    if ($basePort -gt 0 -and $roots.Count -gt 0) {
        try {
            $tokenAPath = Join-Path $roots[0] 'data\webui.token'
            if (Test-Path -LiteralPath $tokenAPath -PathType Leaf) {
                $tokenA = Get-Content -LiteralPath $tokenAPath -Raw
                Invoke-WebRequest -Uri "http://127.0.0.1:$basePort/api/shutdown" -Method Post -Headers @{'X-TG-Token'=$tokenA} -ContentType 'application/json' -Body '{"force":true}' -UseBasicParsing -TimeoutSec 2 | Out-Null
            }
        } catch { }
    }
    Start-Sleep -Milliseconds 300

    foreach ($root in $roots) {
        Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
            $_.ProcessId -ne $PID -and $_.CommandLine -and $_.CommandLine.IndexOf($root,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
        } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    }
    if ($null -ne $launcherBProcess -and -not $launcherBProcess.HasExited) { Stop-Process -Id $launcherBProcess.Id -Force -ErrorAction SilentlyContinue }
    if ($null -ne $serverA -and -not $serverA.HasExited) { Stop-Process -Id $serverA.Id -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 300

    $parentFull = [System.IO.Path]::GetFullPath($fixtureParent).TrimEnd('\') + '\'
    foreach ($root in $roots) {
        $rootFull = [System.IO.Path]::GetFullPath($root)
        if ($rootFull.StartsWith($parentFull,[System.StringComparison]::OrdinalIgnoreCase) -and (Split-Path -Leaf $rootFull) -like 'instance-test-*') {
            for ($attempt = 0; $attempt -lt 20 -and (Test-Path -LiteralPath $rootFull); $attempt++) {
                try { [System.IO.Directory]::Delete($rootFull,$true) } catch { Start-Sleep -Milliseconds 150 }
            }
            if (Test-Path -LiteralPath $rootFull) { throw "Instance fixture cleanup failed: $(Split-Path -Leaf $rootFull)" }
        }
    }
}
