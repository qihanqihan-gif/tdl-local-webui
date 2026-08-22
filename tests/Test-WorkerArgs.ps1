$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot
$testRoot = Join-Path $workspace 'data\worker-argtest'
New-Item -ItemType Directory -Path $testRoot -Force | Out-Null

# 编译一个会输出原始命令行的 mock exe（.cmd 会重新拆分参数，无法验证）
$mockExe = Join-Path $testRoot 'mock-arg-echo.exe'
$compiler = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) { throw 'csc.exe not found.' }
& $compiler /nologo /target:exe "/out:$mockExe" (Join-Path $PSScriptRoot 'fixtures\MockArgEcho.cs')
if ($LASTEXITCODE -ne 0) { throw 'mock compile failed.' }

$argDumpPath = Join-Path $testRoot 'mock-argdump.txt'
if (Test-Path -LiteralPath $argDumpPath) { Remove-Item -LiteralPath $argDumpPath -Force }
$statePath = Join-Path $testRoot 'state.json'
$planPath = Join-Path $testRoot 'plan.json'
$template = '{{ if .FileCaption }}{{ filenamify .FileCaption 48 }}_{{ .MessageID }}_{{ filenamify .FileName 72 }}{{ else }}{{ .MessageID }}_{{ filenamify .FileName 120 }}{{ end }}'
$spacedDir = Join-Path $testRoot 'output with spaces 和中文'
$plan = [ordered]@{
    schemaVersion=2;taskId='worker-arg-test';tdlExe=$mockExe
    statePath=$statePath;outputDirectory=$spacedDir;expectedFiles=1;safetyMode=$false;maxRetries=0;initialWarnings=@()
    steps=@([ordered]@{
        title='arg integrity';phase='downloading';expectedFiles=1
        arguments=@('--storage','type=bolt,path=' + ($testRoot -replace ' ','_'),'-n','tg-local-v1','--pool','8','--disable-progress-ps','--proxy','http://192.0.2.1:6553','--delay','500ms','dl','-u','https://t.me/Demo/101','-d',$spacedDir,'-t','8','-l','1','--continue','--skip-same','--group','--template',$template)
    })
}
[System.IO.File]::WriteAllText($planPath,($plan|ConvertTo-Json -Depth 10),[System.Text.UTF8Encoding]::new($false))

& (Join-Path $workspace 'app\Invoke-TdlPlan.ps1') -PlanPath $planPath | Out-Null
if ($LASTEXITCODE -notin @($null,0)) { throw "worker exit code: $LASTEXITCODE" }

$state = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($state.state -ne 'completed') { throw "state=$($state.state)" }
if (-not (Test-Path -LiteralPath $argDumpPath -PathType Leaf)) { throw 'arg dump file was not created.' }
$raw = Get-Content -LiteralPath $argDumpPath -Raw -Encoding UTF8

# template 必须完整无缺地出现在命令行里（不能被拆散）
if ($raw.IndexOf('{{ if .FileCaption }}{{ filenamify .FileCaption 48 }}_{{ .MessageID }}') -lt 0) {
    throw "template was mangled in command line: $raw"
}
# 带空格+中文的目录也必须完整
if ($raw.IndexOf('output with spaces') -lt 0) {
    throw "spaced directory was mangled: $raw"
}
# 没出现 unclosed action 的前提就是 template 括号成对
if ($raw.IndexOf('{{ else }}') -lt 0 -or $raw.IndexOf('{{ end }}') -lt 0) {
    throw "template tail missing: $raw"
}
Write-Output 'Worker arg-integrity regression test passed.'
