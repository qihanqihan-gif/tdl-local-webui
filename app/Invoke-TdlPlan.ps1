param(
    [Parameter(Mandatory = $true)]
    [string]$PlanPath,
    [string]$StdoutLog = '',
    [string]$StderrLog = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

if (-not (Test-Path -LiteralPath $PlanPath -PathType Leaf)) {
    throw "任务计划不存在：$PlanPath"
}

$plan = Get-Content -LiteralPath $PlanPath -Raw -Encoding UTF8 | ConvertFrom-Json
if (-not (Test-Path -LiteralPath $plan.tdlExe -PathType Leaf)) {
    throw "tdl 引擎不存在：$($plan.tdlExe)"
}

function ConvertTo-CommandLineArgument {
    param([string]$Value)
    # Build a single correctly-quoted token for the Windows command line.
    # Rules: wrap in quotes when the value contains space, tab, or a quote;
    # backslashes before a closing quote must be doubled.
    if ($Value -notmatch '[\s"]') { return $Value }
    $escaped = $Value.Replace('"','\"')
    return '"' + $escaped + '"'
}

function ConvertTo-CommandLine {
    param([string[]]$Values,[string]$Executable)
    $parts = New-Object System.Collections.Generic.List[string]
    $parts.Add((ConvertTo-CommandLineArgument $Executable))
    foreach ($value in $Values) {
        if ($null -eq $value) { continue }
        $parts.Add((ConvertTo-CommandLineArgument ([string]$value)))
    }
    return ($parts -join ' ')
}

. (Join-Path $PSScriptRoot 'Progress.ps1')
$statePath = [string]$plan.statePath
$state = New-WorkerState $plan
$trackers = @{}
$nextStateWrite = Get-Date
$inventorySteps = @($plan.steps | Where-Object { $null -ne $_.metadataSpec }).Count
$inventoryFinished = 0
Write-WorkerState $state $statePath

function Write-AppLog {
    param([string]$Text = '')
    Write-Output $Text
    if ($StdoutLog) {
        try { Add-Content -LiteralPath $StdoutLog -Value $Text -Encoding UTF8 } catch { }
    }
}

$stepIndex = 0
foreach ($step in $plan.steps) {
    $stepIndex++
    $state.currentStep = $stepIndex
    $state.phase = [string]$step.phase
    $state.phaseLabel = [string]$step.title
    if ([int]$step.expectedFiles -gt 0) { $state.expectedFiles = [Math]::Max([int]$state.expectedFiles,[int]$step.expectedFiles) }
    Write-WorkerState $state $statePath
    Write-AppLog ""
    Write-AppLog "===== [$stepIndex/$($plan.steps.Count)] $($step.title) ====="

    $arguments = @($step.arguments | ForEach-Object { [string]$_ })
    # 每条链接对应一个文件夹：下载步骤的 -d 参数里带 __FOLDER_PLACEHOLDER_n__，
    # 在此用前置识别步骤拿到的消息正文（caption）解析成真实文件夹名。
    if ($step.linkFolderPlaceholder -and [string]$step.linkFolderPlaceholder -like '*__FOLDER_PLACEHOLDER_*__*') {
        $folderName = ''
        if ([int]$step.targetMessageId -gt 0) {
            $matched = @($trackers.GetEnumerator() | Where-Object {
                $_.Key -is [string] -and $_.Key -ne '__dialogSeq' -and [int]$_.Value.messageId -eq [int]$step.targetMessageId -and [string]$_.Value.sourceTitle -eq [string]$step.sourceName
            } | Select-Object -First 1)
            if ($matched.Count -gt 0) {
                $caption = ([string]$matched[0].Value.caption -replace '\s+',' ').Trim()
                if ($caption) {
                    $folderName = $caption -replace '[<>:"/\\|?*\x00-\x1F]','_'
                    $folderName = $folderName.Trim().TrimEnd('.')
                    if ($folderName -match '^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') { $folderName = '_' + $folderName }
                    if ($folderName.Length -gt 48) { $folderName = $folderName.Substring(0,48).TrimEnd() }
                    if (-not $folderName) { $folderName = "$([string]$step.sourceName)_$([int]$step.targetMessageId)" }
                }
            }
        }
        if (-not $folderName) { $folderName = "$([string]$step.sourceName)_$([int]$step.targetMessageId)" }
        $resolved = [string]$step.linkFolderPlaceholder -replace '__FOLDER_PLACEHOLDER_\d+__', $folderName
        for ($i = 0; $i -lt $arguments.Count; $i++) {
            if ([string]$arguments[$i] -eq [string]$step.linkFolderPlaceholder) { $arguments[$i] = $resolved }
        }
        New-Item -ItemType Directory -Path $resolved -Force | Out-Null
        Write-AppLog "下载到文件夹：$resolved"
    }
    $attempt = 0
    $maxRetries = if ($null -ne $step.maxRetries) { [int]$step.maxRetries } elseif ([bool]$plan.safetyMode) { [int]$plan.maxRetries } else { 0 }
    do {
        $attempt++
        # tdl 是原生 exe。PowerShell 5.1 的 `& exe 2>&1 | ForEach-Object` 在子进程退出后
        # 可能因 tdl 子进程仍持有 stdout 句柄而永久阻塞（表现为下载到最后一步卡死）；
        # 而 Start-Process -ArgumentList 会把含空格/引号/{{}} 的参数拆散（tdl 报 unclosed action）。
        # 所以这里用 System.Diagnostics.Process 精确传参 + 异步读 stdout，两个坑都绕开。
        $argList = [string[]]$arguments
        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = [string]$plan.tdlExe
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
        $psi.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
        # ps 5.1 的 ProcessStartInfo 没有 .ArgumentList（.NET Core 2.1 才有），
        # 只能把参数正确转义后塞进 .Arguments 单个字符串。
        $argStrings = New-Object System.Collections.Generic.List[string]
        if ($psi.FileName -match '\.(cmd|bat)$') {
            # .cmd/.bat 无法由 CreateProcess 直接运行（测试 mock 用），换用 cmd /c。
            $argStrings.Add('/c')
            $argStrings.Add('"' + [string]$plan.tdlExe + '"')
            $psi.FileName = [string]$env:ComSpec
        }
        foreach ($value in $argList) {
            if ($null -ne $value) { $argStrings.Add((ConvertTo-CommandLineArgument ([string]$value))) }
        }
        $psi.Arguments = ($argStrings -join ' ')
        $proc = [System.Diagnostics.Process]::Start($psi)
        $exitCode = 0
        # 异步读 stdout，避免死锁（子进程输出超过管道缓冲时会阻塞直到有人读）。
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errText = $proc.StandardError.ReadToEnd()
        $proc.WaitForExit()
        $exitCode = $proc.ExitCode
        $null = $outTask.Wait()
        $outLines = [string]$outTask.Result
        foreach ($line in ($outLines -split "`r?`n")) {
            if ([string]::IsNullOrEmpty($line)) { continue }
            Write-Output $line
            if ($StdoutLog) {
                try { Add-Content -LiteralPath $StdoutLog -Value $line -Encoding UTF8 } catch { }
            }
            Update-WorkerProgress $state $trackers $line
            if ((Get-Date) -ge $nextStateWrite) {
                Write-WorkerState $state $statePath
                $nextStateWrite = (Get-Date).AddMilliseconds(350)
            }
        }
        if ([string]$errText) {
            foreach ($line in ([string]$errText -split "`r?`n")) {
                if ([string]::IsNullOrEmpty($line)) { continue }
                $line = '[stderr] ' + $line
                Write-Output $line
                if ($StdoutLog) {
                    try { Add-Content -LiteralPath $StdoutLog -Value $line -Encoding UTF8 } catch { }
                }
            }
        }
        $proc.Dispose()
        Update-WorkerProgress $state $trackers ''
        Write-WorkerState $state $statePath
        if ($exitCode -ne 0 -and $attempt -le $maxRetries) {
            $state.retries = [int]$state.retries + 1
            $state.warnings = @("步骤失败，正在进行第 $attempt 次自动重试。")
            Write-WorkerState $state $statePath
            Write-AppLog "步骤失败，5 秒后自动重试（$attempt/$maxRetries）..."
            Start-Sleep -Seconds 5
        }
    } while ($exitCode -ne 0 -and $attempt -le $maxRetries)

    if ($exitCode -ne 0 -and [bool]$step.optional) {
        $state.warnings = @($state.warnings) + @('有一条链接的预分析未成功；下载仍会继续，文件会在实际下载时补入清单。')
        if ($null -ne $step.metadataSpec) {
            $inventoryFinished++
            if ($inventoryFinished -ge $inventorySteps) { $state.inventoryComplete = $true }
        }
        Write-WorkerState $state $statePath
        continue
    }
    if ($exitCode -ne 0) {
        $state.state = 'failed'
        $state.phase = 'failed'
        $state.phaseLabel = "步骤失败：$($step.title)"
        $state.exitCode = $exitCode
        $state.exitReason = 'tdl-step-failed'
        $state.finishedAt = (Get-Date).ToString('o')
        $state.warnings = @("tdl 退出码：$exitCode。可以保留现有文件后重新开始，已完成项目会被跳过。")
        Write-WorkerState $state $statePath
        Write-Error "步骤“$($step.title)”失败，退出码：$exitCode"
        exit $exitCode
    }
    if ([string]$step.exportFile -and (Test-Path -LiteralPath ([string]$step.exportFile) -PathType Leaf)) {
        try {
            $exportData = Get-Content -LiteralPath ([string]$step.exportFile) -Raw -Encoding UTF8 | ConvertFrom-Json
            $exportCount = @($exportData.messages).Count
            if ($exportCount -gt 0 -and ($null -eq $step.metadataSpec -or [int]$step.metadataSpec.targetMessageId -le 0)) {
                $state.expectedFiles = [Math]::Max([int]$state.expectedFiles,$exportCount)
            }
            if ($null -ne $step.metadataSpec) {
                $spec = $step.metadataSpec
                $null = Add-ExportInventory $state $trackers ([string]$step.exportFile) ([int]$spec.targetMessageId) ([bool]$spec.includeGrouped) ([string]$spec.sourceTitle) ([string]$spec.outputDirectory) $exportData
            }
            Write-WorkerState $state $statePath
        } catch {
            $state.warnings = @($state.warnings) + @('扫描已完成，但部分媒体清单未能提前解析；下载时会继续自动发现。')
            Write-WorkerState $state $statePath
        }
    }
    if ($null -ne $step.metadataSpec) {
        $inventoryFinished++
        if ($inventoryFinished -ge $inventorySteps) { $state.inventoryComplete = $true }
        Update-WorkerProgress $state $trackers ''
        Write-WorkerState $state $statePath
    }
}

Write-AppLog ""
Write-AppLog "===== 全部任务已完成 ====="
$state.state = 'completed'
$state.phase = 'completed'
$state.phaseLabel = '全部任务已完成'
$state.inventoryComplete = $true
$state.etaSeconds = 0
$state.speedBytesPerSecond = [int64]0
foreach ($tracker in @($trackers.GetEnumerator() | Where-Object { $_.Key -ne '__dialogSeq' } | ForEach-Object { $_.Value })) {
    if ([string]$tracker.status -notin @('completed','failed','skipped')) {
        $tracker.status = 'skipped'
        $tracker.percent = 100.0
        $tracker.speedBytesPerSecond = [int64]0
        if ([int64]$tracker.totalBytes -gt 0) { $tracker.downloadedBytes = [int64]$tracker.totalBytes }
        $tracker.updatedAt = (Get-Date).ToString('o')
    }
}
Update-WorkerProgress $state $trackers ''
if ([int64]$state.totalBytes -gt 0) { $state.downloadedBytes = [int64]$state.totalBytes }
$state.percent = 100.0
$state.exitCode = 0
$state.exitReason = if ([int]$state.failedFiles -gt 0) { 'completed-with-file-errors' } else { 'completed' }
$state.finishedAt = (Get-Date).ToString('o')
if ([int]$state.failedFiles -gt 0) { $state.warnings = @($state.warnings) + @("有 $($state.failedFiles) 个文件下载失败，可重新开始任务进行补传。") }
Write-WorkerState $state $statePath
exit 0
