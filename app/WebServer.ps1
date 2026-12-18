param(
    [ValidateRange(1024, 65535)]
    [int]$Port = 17321
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$workspace = Split-Path -Parent $PSScriptRoot
$webRoot = Join-Path $workspace 'web'
$tdlExe = Join-Path $workspace 'bin\tdl.exe'
$workerScript = Join-Path $PSScriptRoot 'Invoke-TdlPlan.ps1'
$progressScript = Join-Path $PSScriptRoot 'Progress.ps1'
$instanceScript = Join-Path $PSScriptRoot 'Instance.ps1'
$loginScript = Join-Path $PSScriptRoot 'Login-Telegram.ps1'
$configPath = Join-Path $workspace 'config.json'
$storagePath = Join-Path $workspace 'data\tdl'
$exportsPath = Join-Path $workspace 'exports'
$logsPath = Join-Path $workspace 'logs'
$dataPath = Join-Path $workspace 'data'
$appearancePath = Join-Path $dataPath 'appearance'
$backgroundPath = Join-Path $appearancePath 'custom-background.bin'
$appearanceSettingsPath = Join-Path $appearancePath 'settings.json'
$defaultOutputPath = Join-Path $workspace 'downloads'
$tokenPath = Join-Path $dataPath 'webui.token'
$pidPath = Join-Path $dataPath 'webui.pid'
$portPath = Join-Path $dataPath 'webui.port'
$loginStatePath = Join-Path $dataPath 'login-state.json'
$taskStatePath = Join-Path $dataPath 'task-state.json'
$namespace = 'tg-local-v1'

foreach ($directory in @($webRoot,$storagePath,$exportsPath,$logsPath,$dataPath,$appearancePath,$defaultOutputPath)) {
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
}

$logWindowScript = Join-Path $PSScriptRoot 'Run-WorkerWithLogWindow.ps1'

foreach ($requiredFile in @($tdlExe,$workerScript,$progressScript,$instanceScript,$loginScript,$logWindowScript,(Join-Path $webRoot 'index.html'),(Join-Path $webRoot 'app.js'),(Join-Path $webRoot 'style.css'))) {
    if (-not (Test-Path -LiteralPath $requiredFile -PathType Leaf)) {
        throw "缺少 WebUI 必需文件：$requiredFile"
    }
}

. $progressScript
. $instanceScript
$instanceId = Get-TgWorkspaceInstanceId $workspace

$randomBytes = New-Object byte[] 32
$rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
$rng.GetBytes($randomBytes)
$rng.Dispose()
$serverToken = [Convert]::ToBase64String($randomBytes).TrimEnd('=').Replace('+','-').Replace('/','_')

$script:DownloadProcess = $null
$script:LoginProcess = $null
$script:CurrentStdout = $null
$script:CurrentStderr = $null
$script:CurrentOutput = $defaultOutputPath
$script:RunState = 'idle'
$script:LastExitCode = $null
$script:ShutdownRequested = $false
$script:CurrentTaskState = $taskStatePath
$script:CurrentTaskId = ''

function Send-Bytes {
    param(
        [System.Net.HttpListenerContext]$Context,
        [byte[]]$Bytes,
        [string]$ContentType,
        [int]$StatusCode = 200
    )
    $Context.Response.StatusCode = $StatusCode
    $Context.Response.ContentType = $ContentType
    $Context.Response.ContentLength64 = $Bytes.Length
    $Context.Response.Headers['X-Content-Type-Options'] = 'nosniff'
    $Context.Response.Headers['Referrer-Policy'] = 'no-referrer'
    $Context.Response.Headers['Cache-Control'] = 'no-store'
    $Context.Response.Headers['Content-Security-Policy'] = "default-src 'self'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:"
    $Context.Response.OutputStream.Write($Bytes,0,$Bytes.Length)
    $Context.Response.OutputStream.Close()
}

function Send-Text {
    param(
        [System.Net.HttpListenerContext]$Context,
        [string]$Text,
        [string]$ContentType = 'text/plain; charset=utf-8',
        [int]$StatusCode = 200
    )
    Send-Bytes $Context ([System.Text.UTF8Encoding]::new($false).GetBytes($Text)) $ContentType $StatusCode
}

function Send-Json {
    param(
        [System.Net.HttpListenerContext]$Context,
        [object]$Value,
        [int]$StatusCode = 200
    )
    $json = $Value | ConvertTo-Json -Depth 10 -Compress
    Send-Text $Context $json 'application/json; charset=utf-8' $StatusCode
}

function Read-JsonBody {
    param([System.Net.HttpListenerRequest]$Request)
    if ($Request.ContentLength64 -gt 1048576) { throw '请求内容过大。' }
    # Browser fetch() encodes JSON as UTF-8. HttpListener on Windows PowerShell 5.1
    # otherwise falls back to the active ANSI code page when charset is omitted.
    $reader = [System.IO.StreamReader]::new($Request.InputStream,[System.Text.UTF8Encoding]::new($false),$true)
    try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
    if (-not $body) { return [pscustomobject]@{} }
    return $body | ConvertFrom-Json
}

function Read-RawBody {
    param([System.Net.HttpListenerRequest]$Request,[int64]$MaximumBytes = 20971520)
    if ($Request.ContentLength64 -lt 1 -or $Request.ContentLength64 -gt $MaximumBytes) { throw '背景图大小必须在 1 B 到 20 MB 之间。' }
    $memory = [System.IO.MemoryStream]::new()
    try {
        $buffer = New-Object byte[] 81920
        $total = 0L
        while (($read = $Request.InputStream.Read($buffer,0,$buffer.Length)) -gt 0) {
            $total += $read
            if ($total -gt $MaximumBytes) { throw '背景图不能超过 20 MB。' }
            $memory.Write($buffer,0,$read)
        }
        return $memory.ToArray()
    } finally { $memory.Dispose() }
}

function Get-ImageContentType {
    param([byte[]]$Bytes)
    if ($Bytes.Length -ge 8 -and $Bytes[0] -eq 0x89 -and $Bytes[1] -eq 0x50 -and $Bytes[2] -eq 0x4E -and $Bytes[3] -eq 0x47) { return 'image/png' }
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xD8 -and $Bytes[2] -eq 0xFF) { return 'image/jpeg' }
    if ($Bytes.Length -ge 12 -and [System.Text.Encoding]::ASCII.GetString($Bytes,0,4) -eq 'RIFF' -and [System.Text.Encoding]::ASCII.GetString($Bytes,8,4) -eq 'WEBP') { return 'image/webp' }
    if ($Bytes.Length -ge 6) {
        $signature = [System.Text.Encoding]::ASCII.GetString($Bytes,0,6)
        if ($signature -in @('GIF87a','GIF89a')) { return 'image/gif' }
    }
    throw '无法识别图片格式；仅支持 JPG、PNG、WebP 和 GIF。'
}

function Get-AppearanceSettings {
    $settings = [ordered]@{panelOpacity=76;glassBlur=22;backgroundDim=62}
    if (Test-Path -LiteralPath $appearanceSettingsPath -PathType Leaf) {
        try {
            $saved = Get-Content -LiteralPath $appearanceSettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ([int]$saved.panelOpacity -ge 45 -and [int]$saved.panelOpacity -le 95) { $settings.panelOpacity = [int]$saved.panelOpacity }
            if ([int]$saved.glassBlur -ge 0 -and [int]$saved.glassBlur -le 40) { $settings.glassBlur = [int]$saved.glassBlur }
            if ([int]$saved.backgroundDim -ge 20 -and [int]$saved.backgroundDim -le 90) { $settings.backgroundDim = [int]$saved.backgroundDim }
        } catch { }
    }
    return $settings
}

function Save-AppearanceSettings {
    param([object]$Body)
    $panelOpacity = Get-PositiveIntegerValue $Body.panelOpacity '面板透明度' 45 95
    $glassBlur = if ([string]$Body.glassBlur -match '^\d+$') { [int]$Body.glassBlur } else { -1 }
    if ($glassBlur -lt 0 -or $glassBlur -gt 40) { throw '模糊强度必须是 0 到 40。' }
    $backgroundDim = Get-PositiveIntegerValue $Body.backgroundDim '背景遮罩' 20 90
    $settings = [ordered]@{panelOpacity=$panelOpacity;glassBlur=$glassBlur;backgroundDim=$backgroundDim}
    [System.IO.File]::WriteAllText($appearanceSettingsPath,($settings | ConvertTo-Json -Compress),[System.Text.UTF8Encoding]::new($false))
    return $settings
}

function Assert-MutationToken {
    param([System.Net.HttpListenerRequest]$Request)
    if ($Request.Headers['X-TG-Token'] -ne $serverToken) {
        throw '本地请求令牌无效，请刷新页面。'
    }
}

function Get-PositiveIntegerValue {
    param([object]$Value,[string]$Label,[int]$Minimum,[int]$Maximum)
    $parsed = 0
    if (-not [int]::TryParse([string]$Value,[ref]$parsed) -or $parsed -lt $Minimum -or $parsed -gt $Maximum) {
        throw "$Label 必须是 $Minimum 到 $Maximum 之间的整数。"
    }
    return $parsed
}

function Get-SystemProxy {
    try {
        $settings = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction Stop
        if ([int]$settings.ProxyEnable -ne 1) { return '' }
        $value = ([string]$settings.ProxyServer).Trim()
        if (-not $value) { return '' }
        if ($value -match '=') {
            $entries = @{}
            foreach ($entry in ($value -split ';')) {
                $parts = $entry -split '=',2
                if ($parts.Count -eq 2) { $entries[$parts[0].ToLowerInvariant()] = $parts[1] }
            }
            $value = if ($entries.ContainsKey('https')) { $entries['https'] } elseif ($entries.ContainsKey('http')) { $entries['http'] } else { '' }
        }
        if ($value -and $value -notmatch '^[a-z][a-z0-9+.-]*://') { $value = 'http://' + $value }
        if ($value -match '^(socks5|http|https)://[^\s"'']+$') { return $value }
    } catch { }
    return ''
}

function Get-TelegramDesktopPath {
    foreach ($path in @(
        (Join-Path $env:APPDATA 'Telegram Desktop'),
        (Join-Path $env:LOCALAPPDATA 'Telegram Desktop')
    )) {
        if (Test-Path -LiteralPath (Join-Path $path 'tdata') -PathType Container) { return $path }
    }
    return ''
}

function Get-LoginState {
    $state = [ordered]@{ready=$false;method='';verified=$false;namespace=$namespace}
    if (Test-Path -LiteralPath $loginStatePath -PathType Leaf) {
        try {
            $saved = Get-Content -LiteralPath $loginStatePath -Raw -Encoding UTF8 | ConvertFrom-Json
            $state.ready = [bool]$saved.ready
            $state.method = [string]$saved.method
            $state.verified = [bool]$saved.verified
        } catch { }
    }
    return $state
}

function Get-GlobalArguments {
    param([int]$Pool,[string]$Proxy)
    $arguments = @('--storage',"type=bolt,path=$storagePath",'-n',$namespace,'--pool',[string]$Pool,'--disable-progress-ps')
    if ($Proxy) { $arguments += @('--proxy',$Proxy) }
    return $arguments
}

function Get-SafeFolderName {
    param([string]$Name)
    $safe = ([string]$Name).Trim() -replace '[<>:"/\\|?*\x00-\x1F]','_'
    $safe = $safe.Trim().TrimEnd('.')
    if (-not $safe) { $safe = 'telegram-source' }
    if ($safe -match '^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') { $safe = '_' + $safe }
    if ($safe.Length -gt 80) { $safe = $safe.Substring(0,80).TrimEnd() }
    return $safe
}

function Get-LinkSourceName {
    param([string]$Link)
    try {
        $parts = @(([Uri]$Link).AbsolutePath.Trim('/') -split '/' | Where-Object { $_ })
        if ($parts.Count -ge 2 -and $parts[0] -ieq 'c') { return Get-SafeFolderName ("private-" + $parts[1]) }
        if ($parts.Count -ge 3 -and $parts[0] -ieq 's') { return Get-SafeFolderName $parts[1] }
        if ($parts.Count -ge 1) { return Get-SafeFolderName $parts[0] }
    } catch { }
    return 'telegram-links'
}

function Get-LinkDetails {
    param([string]$Link)
    $uri = [Uri]$Link
    $parts = @($uri.AbsolutePath.Trim('/') -split '/' | Where-Object { $_ })
    if ($parts.Count -lt 2) { throw "无法识别消息链接：$Link" }
    if ($parts[0] -ieq 'c') {
        if ($parts.Count -lt 3) { throw "无法识别私有消息链接：$Link" }
        $chat = $parts[1]
        $messageId = [int]$parts[$parts.Count - 1]
    } elseif ($parts[0] -ieq 's' -and $parts.Count -ge 3) {
        $chat = $parts[1]
        $messageId = [int]$parts[$parts.Count - 1]
    } else {
        $chat = $parts[0]
        $messageId = [int]$parts[$parts.Count - 1]
    }
    $canInspect = $uri.Query -notmatch '(?:^|[?&])comment=\d+'
    return [pscustomobject]@{link=$Link;chat=$chat;messageId=$messageId;sourceName=(Get-LinkSourceName $Link);canInspect=$canInspect}
}

function Get-ChannelSourceName {
    param([string]$Target)
    $value = ([string]$Target).Trim()
    if ($value -match '^https://t\.me/(?:s/)?(?<name>[^/?#]+)') { return Get-SafeFolderName $matches.name }
    $value = $value.TrimStart('@')
    if ($value -match '^-?\d+$') { $value = 'chat-' + $value }
    return Get-SafeFolderName $value
}

function Get-ProgressState {
    if ($script:CurrentTaskState -and (Test-Path -LiteralPath $script:CurrentTaskState -PathType Leaf)) {
        try {
            $saved = Get-Content -LiteralPath $script:CurrentTaskState -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($null -ne $saved -and (-not $script:CurrentTaskId -or [string]$saved.taskId -eq $script:CurrentTaskId)) { return $saved }
        }
        catch { }
    }
    return [ordered]@{schemaVersion=2;state=$script:RunState;phase='idle';phaseLabel='等待任务';expectedFiles=0;discoveredFiles=0;completedFiles=0;skippedFiles=0;handledFiles=0;failedFiles=0;downloadedBytes=0;totalBytes=0;speedBytesPerSecond=0;etaSeconds=$null;percent=0;totalKnown=$false;inventoryComplete=$false;progressBasis='files';currentItems=@();files=@();fileListTruncated=$false;retries=0;warnings=@()}
}

function Set-ProgressStateStatus {
    param([string]$State,[string]$Phase,[string]$Label,[object]$ExitCode=$null,[string]$ExitReason='')
    if (-not $script:CurrentTaskState -or -not (Test-Path -LiteralPath $script:CurrentTaskState -PathType Leaf)) { return }
    try {
        $saved = Get-Content -LiteralPath $script:CurrentTaskState -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($script:CurrentTaskId -and [string]$saved.taskId -ne $script:CurrentTaskId) { return }
        $saved.state = $State
        $saved.phase = $Phase
        $saved.phaseLabel = $Label
        $saved.speedBytesPerSecond = 0
        $saved.etaSeconds = $null
        if ($null -ne $ExitCode) {
            if ($saved.PSObject.Properties.Name -contains 'exitCode') { $saved.exitCode = [int]$ExitCode }
            else { $saved | Add-Member -NotePropertyName exitCode -NotePropertyValue ([int]$ExitCode) }
            if ($saved.PSObject.Properties.Name -contains 'exitReason') { $saved.exitReason = $ExitReason }
            else { $saved | Add-Member -NotePropertyName exitReason -NotePropertyValue $ExitReason }
            if ($saved.PSObject.Properties.Name -contains 'finishedAt') { $saved.finishedAt = (Get-Date).ToString('o') }
            else { $saved | Add-Member -NotePropertyName finishedAt -NotePropertyValue ((Get-Date).ToString('o')) }
        }
        Write-WorkerState $saved $script:CurrentTaskState
    } catch { }
}

function Update-ProcessState {
    if (-not $script:DownloadProcess) { return }
    if ($script:DownloadProcess.HasExited) {
        try {
            $script:DownloadProcess.WaitForExit()
            $script:LastExitCode = $script:DownloadProcess.ExitCode
        } catch { $script:LastExitCode = $null }
        $finishedProgress = Get-ProgressState
        if ($null -eq $script:LastExitCode) {
            $script:LastExitCode = if ([string]$finishedProgress.state -eq 'completed') { 0 } else { 1 }
        }
        $script:RunState = if ([string]$finishedProgress.state -in @('stopping','stopped')) {
            Set-ProgressStateStatus 'stopped' 'stopped' '任务已停止；已完成文件已保留' $script:LastExitCode 'user-stopped'
            'stopped'
        } elseif ([string]$finishedProgress.state -in @('completed','failed')) {
            [string]$finishedProgress.state
        } elseif ($script:LastExitCode -eq 0) { 'completed' } else { 'failed' }
        if ($script:RunState -eq 'failed' -and [string]$finishedProgress.state -eq 'running') {
            Set-ProgressStateStatus 'failed' 'failed' "后台进程意外退出（退出码 $($script:LastExitCode)）" $script:LastExitCode 'worker-exited-unexpectedly'
        }
        $script:DownloadProcess.Dispose()
        $script:DownloadProcess = $null
        return
    }
    # The visible log-window wrapper (Run-WorkerWithLogWindow.ps1) stays open
    # after the worker finishes, so the real completion signal is the state file
    # reaching a terminal state. Finalize promptly so an idle log window can NOT
    # keep the frontend in a "task still running" state.
    $stateObject = Get-ProgressState
    if ([string]$stateObject.state -in @('completed','failed','stopped')) {
        $script:RunState = [string]$stateObject.state
        $script:LastExitCode = if ($stateObject.PSObject.Properties.Name -contains 'exitCode') { [int]$stateObject.exitCode } else { if ([string]$script:RunState -eq 'completed') { 0 } else { 1 } }
        # Release the process handle so "already running" checks see idle,
        # without killing the log window (it can stay for review).
        try { $script:DownloadProcess.Dispose() } catch { }
        $script:DownloadProcess = $null
        return
    }
}

function Get-LogTail {
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($path in @($script:CurrentStdout,$script:CurrentStderr)) {
        if ($path -and (Test-Path -LiteralPath $path -PathType Leaf)) {
            $prefix = if ($path -eq $script:CurrentStderr) { '[stderr] ' } else { '' }
            Get-Content -LiteralPath $path -Tail 350 -Encoding UTF8 -ErrorAction SilentlyContinue | ForEach-Object { $lines.Add($prefix + $_) }
        }
    }
    $text = $lines -join [Environment]::NewLine
    if ($text.Length -gt 50000) { $text = $text.Substring($text.Length - 50000) }
    return $text
}

function Get-StatusObject {
    Update-ProcessState
    $login = Get-LoginState
    return [ordered]@{
        ok = $true
        state = $script:RunState
        running = [bool]($script:DownloadProcess -and [string]$script:RunState -eq 'running')
        exitCode = $script:LastExitCode
        outputDirectory = $script:CurrentOutput
        log = Get-LogTail
        serverPid = $PID
        port = $Port
        loginReady = $login.ready
        loginMethod = $login.method
        loginVerified = $login.verified
        loginInProgress = (Test-LoginWindowActive)
        progress = Get-ProgressState
    }
}

function Test-LoginWindowActive {
    if (-not $script:LoginProcess) { return $false }
    if (-not $script:LoginProcess.HasExited) { return $true }
    $script:LoginProcess.Dispose()
    $script:LoginProcess = $null
    return $false
}

function Stop-DownloadProcess {
    Update-ProcessState
    if (-not $script:DownloadProcess) { return $false }
    $processId = $script:DownloadProcess.Id
    & taskkill.exe /PID $processId /T /F 2>&1 | Out-Null
    $script:RunState = 'stopping'
    Set-ProgressStateStatus 'stopping' 'stopping' '正在停止任务；已完成文件会保留'
    return $true
}

function Start-DownloadPlan {
    param([object]$Body)
    Update-ProcessState
    if ($script:DownloadProcess) { throw '已有下载任务正在运行。' }
    if (Test-LoginWindowActive) { throw '请先完成登录并关闭登录窗口，再开始下载。' }

    $mode = [string]$Body.mode
    if ($mode -notin @('channel','links')) { throw '下载模式无效。' }
    $targetText = ([string]$Body.target).Trim()
    if (-not $targetText) { throw '请填写频道、群组或消息链接。' }

    $outputDirectory = ([string]$Body.outputDirectory).Trim()
    if (-not $outputDirectory) { $outputDirectory = $defaultOutputPath }
    New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null

    $autoOrganize = [bool]$Body.autoOrganize
    $safetyMode = [bool]$Body.safetyMode
    $smartNaming = [bool]$Body.smartNaming
    $inspectLinks = [bool]$Body.inspectLinks
    if ($safetyMode) {
        $freeBytes = Get-FreeSpaceBytes $outputDirectory
        if ($null -ne $freeBytes -and $freeBytes -lt 2GB) { throw '保存磁盘剩余空间不足 2 GB；请更换目录或关闭批量保护。' }
    }

    $pool = Get-PositiveIntegerValue $Body.pool '连接池' 1 64
    $threads = Get-PositiveIntegerValue $Body.threads '单文件线程' 1 64
    $concurrent = Get-PositiveIntegerValue $Body.concurrentFiles '并发文件' 1 16
    $proxy = ([string]$Body.proxy).Trim()
    if (-not $proxy) { $proxy = Get-SystemProxy }
    if ($proxy -and $proxy -notmatch '^(socks5|http|https)://[^\s"'']+$') { throw '代理地址格式无效，必须以 socks5://、http:// 或 https:// 开头。' }

    $globalArguments = Get-GlobalArguments $pool $proxy
    if ($safetyMode) { $globalArguments += @('--delay','500ms') }
    $downloadOptions = @('-t',[string]$threads,'-l',[string]$concurrent,'--continue')
    if ([bool]$Body.skipSame) { $downloadOptions += '--skip-same' }
    if ([bool]$Body.groupAlbums) { $downloadOptions += '--group' }
    if ([bool]$Body.takeout) { $downloadOptions += '--takeout' }
    if ($smartNaming) {
        $downloadOptions += @('--template','{{ if .FileCaption }}{{ filenamify .FileCaption 48 }}_{{ .MessageID }}_{{ filenamify .FileName 72 }}{{ else }}{{ .MessageID }}_{{ filenamify .FileName 120 }}{{ end }}')
    }

    $extensions = (([string]$Body.extensions).Trim().Trim('.') -replace '\s+','')
    if ($extensions) {
        if ($extensions -notmatch '^[A-Za-z0-9,+_-]+$') { throw '扩展名白名单格式无效，例如 mp4,mkv,jpg。' }
        $downloadOptions += @('-i',$extensions)
    }

    $steps = @()
    $initialWarnings = @()
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
    if ($mode -eq 'channel') {
        $targets = @($targetText -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($targets.Count -ne 1) { throw '整频道模式一次只能填写一个频道或群组。' }
        $exportFile = Join-Path $exportsPath "tdl-export-$stamp.json"
        $exportArguments = @($globalArguments) + @('chat','export','-c',$targets[0],'-o',$exportFile)
        $scopeMode = [string]$Body.scopeMode
        $scopeValue = ([string]$Body.scopeValue).Trim()
        if ($scopeMode -eq 'last') {
            $last = Get-PositiveIntegerValue $scopeValue '最新媒体数量' 1 10000000
            $exportArguments += @('-T','last','-i',[string]$last)
        } elseif ($scopeMode -eq 'id') {
            if ($scopeValue -notmatch '^\d+\s*,\s*\d+$') { throw '消息 ID 范围格式应为 100,500。' }
            $exportArguments += @('-T','id','-i',($scopeValue -replace '\s+',''))
        }
        $channelOutput = if ($autoOrganize) { Join-Path $outputDirectory (Get-ChannelSourceName $targets[0]) } else { $outputDirectory }
        New-Item -ItemType Directory -Path $channelOutput -Force | Out-Null
        $steps += [ordered]@{title='扫描频道媒体';phase='scanning';expectedFiles=0;exportFile=$exportFile;arguments=$exportArguments}
        $steps += [ordered]@{title='下载频道媒体';phase='downloading';expectedFiles=0;outputDirectory=$channelOutput;arguments=@($globalArguments)+@('dl','-f',$exportFile,'-d',$channelOutput)+$downloadOptions}
    } else {
        $links = @($targetText -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($links.Count -gt 500) { throw '单次最多粘贴 500 条消息链接。' }
        $normalizedLinks = @()
        foreach ($link in $links) {
            if ($link -match '^t\.me/') { $link = 'https://' + $link }
            if ($link -notmatch '^https://t\.me/.+/\d+(?:\?.*)?$') { throw "无法识别消息链接：$link" }
            if ($link -match '^https://t\.me/s/(?<name>[^/?#]+)/(?<id>\d+)(?<query>\?.*)?$') {
                $link = "https://t.me/$($matches.name)/$($matches.id)$($matches.query)"
            }
            $normalizedLinks += $link
        }
        $linkDetails = @($normalizedLinks | ForEach-Object { Get-LinkDetails $_ })

        # ---- 每个链接：先识别（可选），再单独下载到自己的文件夹 ----
        $linkIndex = 0
        foreach ($detail in $linkDetails) {
            $linkIndex++
            $lower = [Math]::Max(1,[int]$detail.messageId - 10)
            $upper = [int]$detail.messageId + 10
            $linkOutput = Join-Path $outputDirectory "__FOLDER_PLACEHOLDER_${linkIndex}__"
            $baseOutput = $outputDirectory

            if ($inspectLinks -and [bool]$detail.canInspect) {
                $inspectFile = Join-Path $exportsPath "tdl-inspect-$stamp-$linkIndex.json"
                $inspectArguments = @($globalArguments) + @('chat','export','-c',[string]$detail.chat,'-T','id','-i',"$lower,$upper",'--with-content','--raw','-o',$inspectFile)
                $steps += [ordered]@{
                    title="分析文件清单（$linkIndex/$($linkDetails.Count)）";phase='inspecting';expectedFiles=1
                    exportFile=$inspectFile;optional=$true;maxRetries=0
                    metadataSpec=[ordered]@{targetMessageId=[int]$detail.messageId;includeGrouped=[bool]$Body.groupAlbums;sourceTitle=[string]$detail.sourceName;outputDirectory=$baseOutput}
                    arguments=$inspectArguments
                }
            }

            $arguments = @($globalArguments)+@('dl','-u',[string]$detail.link,'-d',$linkOutput)+$downloadOptions
            $steps += [ordered]@{
                title="下载 $linkIndex/$($linkDetails.Count)";phase='downloading';expectedFiles=1
                outputDirectory=$baseOutput
                linkFolderPlaceholder=$linkOutput
                targetMessageId=[int]$detail.messageId
                chat=[string]$detail.chat
                sourceName=[string]$detail.sourceName
                arguments=$arguments
            }
        }
        if ($inspectLinks -and $linkDetails.Count -gt 40) {
            $initialWarnings += '链接超过 40 条，已逐条预识别；若 Telegram 限频会按需要自动重试或跳过识别直接下载。'
        }
        if (@($linkDetails | Where-Object { -not $_.canInspect }).Count -gt 0) {
            $initialWarnings += '评论区链接无法提前导出清单，将在实际下载时动态补全。'
        }
    }

    $settings = [ordered]@{
        outputDirectory=$outputDirectory;proxy=$proxy;pool=$pool;threads=$threads;concurrentFiles=$concurrent
        skipSame=[bool]$Body.skipSame;groupAlbums=[bool]$Body.groupAlbums;takeout=[bool]$Body.takeout
        autoOrganize=$autoOrganize;safetyMode=$safetyMode
        smartNaming=$smartNaming;inspectLinks=$inspectLinks
    }
    $settings | ConvertTo-Json | Set-Content -LiteralPath $configPath -Encoding UTF8

    $planPath = Join-Path $dataPath "plan-$stamp.json"
    $plan = [ordered]@{schemaVersion=3;taskId=$stamp;createdAt=(Get-Date).ToString('o');tdlExe=$tdlExe;statePath=$taskStatePath;outputDirectory=$outputDirectory;expectedFiles=if($mode -eq 'links'){$normalizedLinks.Count}else{0};initialWarnings=$initialWarnings;safetyMode=$safetyMode;maxRetries=2;steps=$steps}
    $plan | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $planPath -Encoding UTF8
    Write-WorkerState (New-WorkerState $plan) $taskStatePath
    $script:CurrentTaskId = $stamp
    $script:CurrentTaskState = $taskStatePath
    $script:CurrentStdout = Join-Path $logsPath "run-$stamp.log"
    $script:CurrentStderr = Join-Path $logsPath "run-$stamp-error.log"
    $arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$logWindowScript`" -PlanPath `"$planPath`" -StdoutLog `"$script:CurrentStdout`" -StderrLog `"$script:CurrentStderr`""
    # Launch with a visible console window: this is the persistent log window and,
    # crucially, gives tdl a real terminal so its progress lines are not truncated
    # to 30 characters (See tdl pkg/prog/prog.go: non-terminal stdout falls back
    # to width 100, snip at 30 chars). The wrapper tees output to the log files.
    $script:DownloadProcess = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WorkingDirectory $workspace -WindowStyle Normal -PassThru
    $script:CurrentOutput = $outputDirectory
    $script:LastExitCode = $null
    $script:RunState = 'running'
    return Get-StatusObject
}

function Get-ConfigObject {
    $config = [ordered]@{outputDirectory=$defaultOutputPath;proxy='';pool=8;threads=8;concurrentFiles=3;skipSame=$true;groupAlbums=$true;takeout=$false;autoOrganize=$true;safetyMode=$true;smartNaming=$true;inspectLinks=$true;backgroundReady=(Test-Path -LiteralPath $backgroundPath -PathType Leaf);appearance=(Get-AppearanceSettings)}
    if (Test-Path -LiteralPath $configPath -PathType Leaf) {
        try {
            $saved = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($key in @('outputDirectory','proxy','pool','threads','concurrentFiles','skipSame','groupAlbums','takeout','autoOrganize','safetyMode','smartNaming','inspectLinks')) {
                if ($null -ne $saved.$key) { $config[$key] = $saved.$key }
            }
        } catch { }
    }
    if (-not ([string]$config.outputDirectory).Trim()) { $config.outputDirectory = $defaultOutputPath }
    if (-not ([string]$config.proxy).Trim()) { $config.proxy = Get-SystemProxy }
    return $config
}

$listener = [System.Net.HttpListener]::new()
$listener.Prefixes.Add("http://127.0.0.1:$Port/")

try {
    $listener.Start()
    [System.IO.File]::WriteAllText($tokenPath,$serverToken,[System.Text.UTF8Encoding]::new($false))
    [System.IO.File]::WriteAllText($pidPath,[string]$PID,[System.Text.UTF8Encoding]::new($false))
    [System.IO.File]::WriteAllText($portPath,[string]$Port,[System.Text.UTF8Encoding]::new($false))
    Write-Output "TG WebUI listening on http://127.0.0.1:$Port/"

    while ($listener.IsListening -and -not $script:ShutdownRequested) {
        $context = $listener.GetContext()
        try {
            $request = $context.Request
            $path = $request.Url.AbsolutePath
            $method = $request.HttpMethod.ToUpperInvariant()
            if ($request.UserHostName -notin @("127.0.0.1:$Port","localhost:$Port")) { throw 'Host 无效。' }

            if ($method -eq 'GET' -and $path -eq '/') {
                $html = Get-Content -LiteralPath (Join-Path $webRoot 'index.html') -Raw -Encoding UTF8
                $html = $html.Replace('__TG_LOCAL_TOKEN__',$serverToken)
                Send-Text $context $html 'text/html; charset=utf-8'
            } elseif ($method -eq 'GET' -and $path -eq '/app.js') {
                Send-Text $context (Get-Content -LiteralPath (Join-Path $webRoot 'app.js') -Raw -Encoding UTF8) 'application/javascript; charset=utf-8'
            } elseif ($method -eq 'GET' -and $path -eq '/style.css') {
                Send-Text $context (Get-Content -LiteralPath (Join-Path $webRoot 'style.css') -Raw -Encoding UTF8) 'text/css; charset=utf-8'
            } elseif ($method -eq 'GET' -and $path -eq '/api/background') {
                if (-not (Test-Path -LiteralPath $backgroundPath -PathType Leaf)) { throw '尚未设置自定义背景。' }
                $bytes = [System.IO.File]::ReadAllBytes($backgroundPath)
                Send-Bytes $context $bytes (Get-ImageContentType $bytes)
            } elseif ($method -eq 'GET' -and $path -eq '/api/health') {
                Send-Json $context ([ordered]@{ok=$true;version='0.4.2';instanceId=$instanceId;port=$Port;pid=$PID})
            } elseif ($method -eq 'GET' -and $path -eq '/api/config') {
                Send-Json $context ([ordered]@{ok=$true;config=(Get-ConfigObject)})
            } elseif ($method -eq 'GET' -and $path -eq '/api/status') {
                Send-Json $context (Get-StatusObject)
            } elseif ($method -eq 'POST' -and $path -eq '/api/start') {
                Assert-MutationToken $request
                Send-Json $context (Start-DownloadPlan (Read-JsonBody $request))
            } elseif ($method -eq 'POST' -and $path -eq '/api/stop') {
                Assert-MutationToken $request
                Send-Json $context ([ordered]@{ok=$true;stopped=(Stop-DownloadProcess)})
            } elseif ($method -eq 'POST' -and $path -eq '/api/background') {
                Assert-MutationToken $request
                $bytes = Read-RawBody $request
                $contentType = Get-ImageContentType $bytes
                $tempBackground = Join-Path $appearancePath "background-$PID.tmp"
                [System.IO.File]::WriteAllBytes($tempBackground,$bytes)
                Move-Item -LiteralPath $tempBackground -Destination $backgroundPath -Force
                Send-Json $context ([ordered]@{ok=$true;contentType=$contentType;size=$bytes.Length})
            } elseif ($method -eq 'POST' -and $path -eq '/api/appearance') {
                Assert-MutationToken $request
                $settings = Save-AppearanceSettings (Read-JsonBody $request)
                Send-Json $context ([ordered]@{ok=$true;appearance=$settings})
            } elseif ($method -eq 'POST' -and $path -eq '/api/background/clear') {
                Assert-MutationToken $request
                if (Test-Path -LiteralPath $backgroundPath -PathType Leaf) { Remove-Item -LiteralPath $backgroundPath -Force }
                Send-Json $context ([ordered]@{ok=$true})
            } elseif ($method -eq 'POST' -and $path -eq '/api/login') {
                Assert-MutationToken $request
                $body = Read-JsonBody $request
                Update-ProcessState
                if ($script:DownloadProcess) { throw '下载任务仍在运行，请先等任务结束或停止任务。' }
                if (Test-LoginWindowActive) { throw '已有 Telegram 登录窗口，请在原窗口操作。' }
                $methodName = [string]$body.method
                if ($methodName -notin @('qr','code','desktop')) { throw '登录方式无效。' }
                $proxy = ([string]$body.proxy).Trim()
                if (-not $proxy) { $proxy = Get-SystemProxy }
                if ($proxy -and $proxy -notmatch '^(socks5|http|https)://[^\s"'']+$') { throw '代理地址格式无效。' }
                $desktopPath = ''
                if ($methodName -eq 'desktop') {
                    $requestedDesktopPath = ([string]$body.desktopPath).Trim()
                    if ($requestedDesktopPath) {
                        if ($requestedDesktopPath -match '["\r\n]') { throw 'Telegram Desktop 目录包含无效字符。' }
                        if (-not (Test-Path -LiteralPath $requestedDesktopPath -PathType Container)) { throw '指定的 Telegram Desktop 目录不存在。' }
                        $desktopPath = (Resolve-Path -LiteralPath $requestedDesktopPath).Path
                        if ((Split-Path -Leaf $desktopPath) -ieq 'tdata') { $desktopPath = Split-Path -Parent $desktopPath }
                        if (-not (Test-Path -LiteralPath (Join-Path $desktopPath 'tdata') -PathType Container)) {
                            throw '所选目录中没有 tdata；请填写 Telegram Desktop 根目录或 tdata 目录。'
                        }
                    } else {
                        $desktopPath = Get-TelegramDesktopPath
                    }
                }
                $arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$loginScript`" -Method $methodName -Namespace $namespace"
                if ($proxy) { $arguments += " -Proxy `"$proxy`"" }
                if ($desktopPath) { $arguments += " -DesktopPath `"$desktopPath`"" }
                $script:LoginProcess = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WorkingDirectory $workspace -WindowStyle Normal -PassThru
                Send-Json $context ([ordered]@{ok=$true;message='账号切换窗口已打开；当前账号已可用时无需重复操作。'})
            } elseif ($method -eq 'POST' -and $path -eq '/api/open-folder') {
                Assert-MutationToken $request
                $body = Read-JsonBody $request
                $folder = ([string]$body.path).Trim()
                if (-not $folder) { $folder = $defaultOutputPath }
                New-Item -ItemType Directory -Path $folder -Force | Out-Null
                Start-Process -FilePath 'explorer.exe' -ArgumentList @($folder) | Out-Null
                Send-Json $context ([ordered]@{ok=$true})
            } elseif ($method -eq 'POST' -and $path -eq '/api/shutdown') {
                Assert-MutationToken $request
                $body = Read-JsonBody $request
                Update-ProcessState
                if ($script:DownloadProcess -and -not [bool]$body.force) { throw '下载仍在运行，请先停止任务。' }
                if ($script:DownloadProcess) { Stop-DownloadProcess | Out-Null }
                Send-Json $context ([ordered]@{ok=$true;message='WebUI 正在关闭'})
                $script:ShutdownRequested = $true
            } else {
                Send-Json $context ([ordered]@{ok=$false;error='Not found'}) 404
            }
        } catch {
            if ($context.Response.OutputStream.CanWrite) {
                Send-Json $context ([ordered]@{ok=$false;error=$_.Exception.Message}) 400
            }
        }
    }
} finally {
    if ($listener.IsListening) { $listener.Stop() }
    $listener.Close()
    if ((Test-Path -LiteralPath $tokenPath) -and (Get-Content -LiteralPath $tokenPath -Raw -ErrorAction SilentlyContinue) -eq $serverToken) { Remove-Item -LiteralPath $tokenPath -Force -ErrorAction SilentlyContinue }
    if ((Test-Path -LiteralPath $pidPath) -and (Get-Content -LiteralPath $pidPath -Raw -ErrorAction SilentlyContinue) -eq [string]$PID) { Remove-Item -LiteralPath $pidPath -Force -ErrorAction SilentlyContinue }
    if ((Test-Path -LiteralPath $portPath) -and (Get-Content -LiteralPath $portPath -Raw -ErrorAction SilentlyContinue) -eq [string]$Port) { Remove-Item -LiteralPath $portPath -Force -ErrorAction SilentlyContinue }
}
