$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot
$testRoot = Join-Path $workspace 'data\worker-test'
New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
$statePath = Join-Path $testRoot 'state.json'
$planPath = Join-Path $testRoot 'plan.json'
$plan = [ordered]@{
    schemaVersion=2;taskId='worker-test';tdlExe=(Join-Path $PSScriptRoot 'fixtures\mock-tdl.cmd')
    statePath=$statePath;outputDirectory=$testRoot;expectedFiles=1;safetyMode=$false;maxRetries=0
    steps=@([ordered]@{title='Synthetic download';phase='downloading';expectedFiles=1;arguments=@()})
}
[System.IO.File]::WriteAllText($planPath,($plan|ConvertTo-Json -Depth 8),[System.Text.UTF8Encoding]::new($false))
& (Join-Path $workspace 'app\Invoke-TdlPlan.ps1') -PlanPath $planPath | Out-Null
if ($LASTEXITCODE -notin @($null,0)) { throw "Unexpected worker exit code: $LASTEXITCODE" }
$state = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($state.state -ne 'completed') { throw "Unexpected worker state: $($state.state)" }
if ([double]$state.percent -ne 100) { throw "Unexpected worker percent: $($state.percent)" }
if ([int]$state.completedFiles -ne 1) { throw "Unexpected completed file count: $($state.completedFiles)" }
if ([int64]$state.totalBytes -le 0) { throw 'Worker did not calculate total bytes.' }
'Worker integration test passed.'

$lockPlanPath = Join-Path $testRoot 'lock-plan.json'
$lockStatePath = Join-Path $testRoot 'lock-state.json'
$lockCommand = Join-Path $testRoot 'mock-tdl-lock.cmd'
[System.IO.File]::WriteAllLines($lockCommand,@(
    '@echo off',
    'echo Current database is used by another process, please terminate it first',
    'exit /b 1'
),[System.Text.Encoding]::ASCII)
$plan.taskId = 'worker-lock-test'
$plan.tdlExe = $lockCommand
$plan.statePath = $lockStatePath
$plan.safetyMode = $true
$plan.maxRetries = 2
$plan.steps[0].optional = $true
[System.IO.File]::WriteAllText($lockPlanPath,($plan|ConvertTo-Json -Depth 8),[System.Text.UTF8Encoding]::new($false))
$worker = Join-Path $workspace 'app\Invoke-TdlPlan.ps1'
$childArguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -PlanPath "{1}"' -f $worker,$lockPlanPath
$childError = Join-Path $testRoot 'lock-worker-error.log'
$child = Start-Process -FilePath 'powershell.exe' -ArgumentList $childArguments -RedirectStandardError $childError -WindowStyle Hidden -Wait -PassThru
if ($child.ExitCode -ne 1) { throw "Expected lock failure, got exit $($child.ExitCode)." }
$locked = Get-Content -LiteralPath $lockStatePath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($locked.state -ne 'failed' -or $locked.exitReason -ne 'tdl-database-busy' -or $locked.retries -ne 0) {
    throw 'The worker must report a database lock immediately, including in optional analysis.'
}
'Worker database lock regression test passed.'
