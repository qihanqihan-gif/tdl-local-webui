param([int]$Port = 17322)

$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot
$root = Join-Path $workspace ("_package_temp\ui-progress-test-" + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
if (Test-Path -LiteralPath $root) { throw 'The isolated UI test directory unexpectedly already exists.' }

New-Item -ItemType Directory -Path $root | Out-Null
foreach ($dir in @('app','web')) {
    Copy-Item -LiteralPath (Join-Path $workspace $dir) -Destination (Join-Path $root $dir) -Recurse
}
New-Item -ItemType Directory -Path (Join-Path $root 'bin') | Out-Null
# Tests must not depend on the developer's ignored, machine-local config.json.
# Start every isolated fixture from the tracked public template instead.
Copy-Item -LiteralPath (Join-Path $workspace 'config.example.json') -Destination (Join-Path $root 'config.json')
$compiler = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) { throw 'C# compiler for the UI fixture was not found.' }
& $compiler /nologo /target:exe "/out:$(Join-Path $root 'bin\tdl.exe')" (Join-Path $PSScriptRoot 'fixtures\MockTdl.cs')
if ($LASTEXITCODE -ne 0) { throw "Failed to compile mock tdl: $LASTEXITCODE" }

$serverScript = Join-Path $root 'app\WebServer.ps1'
$arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -STA -File `"$serverScript`" -Port $Port"
$process = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WorkingDirectory $root -WindowStyle Hidden -PassThru
$ready = $false
for ($attempt=0; $attempt -lt 40; $attempt++) {
    Start-Sleep -Milliseconds 200
    try {
        $health = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/api/health" -TimeoutSec 1
        if ($health.ok) { $ready = $true; break }
    } catch { }
}
if (-not $ready) { throw 'The isolated UI test service did not start.' }

[pscustomobject]@{root=$root;serverPid=$process.Id;health=$health.version;mockExe=(Get-Item -LiteralPath (Join-Path $root 'bin\tdl.exe')).Length} | ConvertTo-Json -Compress
