function ConvertFrom-ProgressSize {
    param([string]$Text)
    if (-not $Text -or $Text -notmatch '^\s*(?<value>[0-9.]+)\s*(?<unit>[KMGTPE]?i?B)(?:/s)?\s*$') { return [int64]0 }
    $value = [double]$matches.value
    $unit = $matches.unit.ToUpperInvariant()
    $power = switch -Regex ($unit) {
        '^K' { 1; break }
        '^M' { 2; break }
        '^G' { 3; break }
        '^T' { 4; break }
        '^P' { 5; break }
        '^E' { 6; break }
        default { 0 }
    }
    return [int64][Math]::Round($value * [Math]::Pow(1024,$power))
}

function Remove-TerminalControl {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    return [regex]::Replace($Text,'\x1b\[[0-9;?]*[ -/]*[@-~]','')
}

function Get-FreeSpaceBytes {
    param([string]$Path)
    try {
        $resolved = [System.IO.Path]::GetFullPath($Path)
        $root = [System.IO.Path]::GetPathRoot($resolved)
        if (-not $root) { return $null }
        return [int64]([System.IO.DriveInfo]::new($root).AvailableFreeSpace)
    } catch { return $null }
}

function Get-ProgressDialogId {
    param([string]$Label)
    $matchFound = [regex]::Match([string]$Label,'\((?<dialog>-?\d+)\)')
    if ($matchFound.Success) { return [int64]$matchFound.Groups['dialog'].Value }
    return [int64]0
}

function Get-ProgressMessageId {
    param([string]$Label)
    $matchFound = [regex]::Match([string]$Label,'\(-?\d+\):(?<message>\d+)')
    if ($matchFound.Success) { return [int]$matchFound.Groups['message'].Value }
    return 0
}

function Resolve-ProgressKey {
    param([string]$Label,[string]$TargetPath,[hashtable]$Trackers)
    # 1) Full identity "dialogId:messageId" survives title truncation as long as
    #    the "(id):messageId" part is intact.
    $dialogId = Get-ProgressDialogId $Label
    $messageId = Get-ProgressMessageId $Label
    if ($dialogId -ne 0 -and $messageId -ne 0) { return "$dialogId`:$messageId" }

    # 2) tdl truncated to "Long Channel(1757242048):~ ..." — message id is gone.
    #    With -l concurrent files there is usually a single active file per
    #    dialog, so a truncated line belongs to that dialog's currently active
    #    (non-finished) tracker. Reuse it instead of minting a new key each line.
    if ($dialogId -ne 0) {
        $candidates = @($Trackers.GetEnumerator() | Where-Object {
            $_.Key -is [string] -and $_.Key -ne '__dialogSeq' -and $_.Value.dialogId -eq $dialogId -and
            $_.Value.status -notin @('completed','skipped','failed')
        } | Sort-Object { [int]$_.Value.order })
        # Prefer a tracker whose file name/path matches the line (reliable when
        # tdl prints a full path but a truncated title).
        foreach ($entry in $candidates) {
            if ($entry.Value.targetPath -and $TargetPath -and ([string]$entry.Value.targetPath).ToLowerInvariant() -eq ([string]$TargetPath).ToLowerInvariant()) {
                return [string]$entry.Key
            }
        }
        if ($candidates.Count -gt 0) { return [string]$candidates[0].Key }
        # No active tracker yet (first line ever for this dialog): mint one.
        $seqKey = "dialog-$dialogId"
        if (-not $Trackers.ContainsKey('__dialogSeq')) { $Trackers['__dialogSeq'] = @{} }
        $seq = $Trackers['__dialogSeq']
        if ($null -eq $seq[$seqKey]) { $seq[$seqKey] = 1 }
        $n = [int]$seq[$seqKey]; $seq[$seqKey] = $n + 1
        return "$dialogId`:`_seq$n"
    }

    # 3) No dialog id at all: fall back to the (lowercased) target path.
    return ([string]$TargetPath).ToLowerInvariant()
}

function Get-ProgressMessageIdentity {
    param([string]$Label)
    $dialogId = Get-ProgressDialogId $Label
    $messageId = Get-ProgressMessageId $Label
    if ($dialogId -eq 0 -and $messageId -eq 0) { return $null }
    return [pscustomobject]@{dialogId=$dialogId;messageId=$messageId}
}

function Get-ProgressSourceTitle {
    param([string]$Label)
    return ([string]$Label -replace '\s*\(-?\d+\)(:~|\:\d+)?\s*->.*$','').Trim()
}

function Get-ExportMediaSize {
    param([object]$Message)
    $media = $Message.raw.Media
    if ($null -eq $media) { return [int64]0 }
    if ($null -ne $media.Document -and [int64]$media.Document.Size -gt 0) { return [int64]$media.Document.Size }
    if ($null -ne $media.Photo) {
        $sizes = @($media.Photo.Sizes)
        for ($index = $sizes.Count - 1; $index -ge 0; $index--) {
            $size = $sizes[$index]
            if ([int64]$size.Size -gt 0) { return [int64]$size.Size }
            $progressive = @($size.Sizes)
            if ($progressive.Count -gt 0) { return [int64]$progressive[$progressive.Count - 1] }
        }
    }
    return [int64]0
}

function Get-ExportMediaMime {
    param([object]$Message)
    $media = $Message.raw.Media
    if ($null -ne $media.Document -and [string]$media.Document.MimeType) { return [string]$media.Document.MimeType }
    if ($null -ne $media.Photo) { return 'image/jpeg' }
    return ''
}

function Get-CompactCaption {
    param([object]$Message,[int]$MaximumLength = 120)
    $text = [string]$Message.text
    if (-not $text -and $null -ne $Message.raw) { $text = [string]$Message.raw.Message }
    $text = ($text -replace '\s+',' ').Trim()
    if ($text.Length -gt $MaximumLength) { $text = $text.Substring(0,$MaximumLength).Trim() + '...' }
    return $text
}

function Add-ExportInventory {
    param(
        [object]$State,
        [hashtable]$Trackers,
        [string]$ExportFile,
        [int]$TargetMessageId = 0,
        [bool]$IncludeGrouped = $false,
        [string]$SourceTitle = 'Telegram',
        [string]$OutputDirectory = '',
        [object]$ExportData = $null
    )
    if (-not (Test-Path -LiteralPath $ExportFile -PathType Leaf)) { return 0 }
    $export = if ($null -ne $ExportData) { $ExportData } else { Get-Content -LiteralPath $ExportFile -Raw -Encoding UTF8 | ConvertFrom-Json }
    $messages = @($export.messages)
    if ($TargetMessageId -gt 0) {
        $target = @($messages | Where-Object { [int]$_.id -eq $TargetMessageId } | Select-Object -First 1)
        if ($target.Count -eq 0) { return 0 }
        $groupedId = if ($null -ne $target[0].raw) { [int64]$target[0].raw.GroupedID } else { [int64]0 }
        if ($IncludeGrouped -and $groupedId -ne 0) {
            $messages = @($messages | Where-Object { $null -ne $_.raw -and [int64]$_.raw.GroupedID -eq $groupedId })
        } else { $messages = @($target[0]) }
    }

    $added = 0
    $dialogId = [int64]$export.id
    foreach ($message in $messages) {
        $messageId = [int]$message.id
        if ($messageId -le 0) { continue }
        $fileName = ([string]$message.file).Trim()
        if (-not $fileName) { continue }
        $key = "$dialogId`:$messageId"
        $caption = Get-CompactCaption $message
        $size = Get-ExportMediaSize $message
        $displayName = if ($caption) { "$caption - $fileName" } else { $fileName }
        if (-not $Trackers.ContainsKey($key)) {
            $Trackers[$key] = [pscustomobject][ordered]@{
                id = $key
                order = $Trackers.Count + 1
                dialogId = $dialogId
                messageId = $messageId
                fileName = $fileName
                originalFileName = $fileName
                displayName = $displayName
                caption = $caption
                mimeType = Get-ExportMediaMime $message
                sourceTitle = $SourceTitle
                targetPath = if ($OutputDirectory) { Join-Path $OutputDirectory $fileName } else { $fileName }
                percent = 0.0
                downloadedBytes = [int64]0
                totalBytes = $size
                speedBytesPerSecond = [int64]0
                status = 'queued'
                updatedAt = (Get-Date).ToString('o')
            }
            $added++
        } else {
            $tracker = $Trackers[$key]
            if ($caption) { $tracker.caption = $caption; $tracker.displayName = $displayName }
            if ($size -gt 0) { $tracker.totalBytes = $size }
            if ([string](Get-ExportMediaMime $message)) { $tracker.mimeType = Get-ExportMediaMime $message }
        }
    }
    Update-WorkerProgress $State $Trackers ''
    return $added
}

function New-WorkerState {
    param([object]$Plan)
    return [ordered]@{
        schemaVersion = 2
        taskId = [string]$Plan.taskId
        state = 'running'
        phase = 'starting'
        phaseLabel = '正在准备任务'
        startedAt = (Get-Date).ToString('o')
        finishedAt = $null
        updatedAt = (Get-Date).ToString('o')
        exitCode = $null
        exitReason = ''
        currentStep = 0
        totalSteps = @($Plan.steps).Count
        expectedFiles = [int]$Plan.expectedFiles
        discoveredFiles = 0
        completedFiles = 0
        skippedFiles = 0
        handledFiles = 0
        failedFiles = 0
        downloadedBytes = [int64]0
        totalBytes = [int64]0
        speedBytesPerSecond = [int64]0
        etaSeconds = $null
        percent = 0.0
        totalKnown = $false
        inventoryComplete = $false
        progressBasis = 'files'
        currentItems = @()
        files = @()
        fileListTruncated = $false
        retries = 0
        warnings = @($Plan.initialWarnings)
        outputDirectory = [string]$Plan.outputDirectory
    }
}

function Write-WorkerState {
    param([object]$State,[string]$Path)
    $State.updatedAt = (Get-Date).ToString('o')
    $json = $State | ConvertTo-Json -Depth 10 -Compress
    $tempPath = "$Path.$PID.tmp"
    try {
        [System.IO.File]::WriteAllText($tempPath,$json,[System.Text.UTF8Encoding]::new($false))
    } catch {
        # The reader (WebServer) holds the temp file open only briefly; retry is
        # normally unnecessary here because each writer PID uses its own temp file.
        throw
    }
    # Replacing the destination is the racy part: WebServer.ps1 reads the file
    # between our delete and our rename on Windows, so Move-Item fails with
    # "Cannot create a file when that file already exists". Retry with a short
    # backoff instead of letting the worker crash and lose the whole run.
    $attempt = 0
    $maxAttempts = 25
    while ($attempt -lt $maxAttempts) {
        $attempt++
        try {
            Move-Item -LiteralPath $tempPath -Destination $Path -Force -ErrorAction Stop
            return
        } catch {
            if (Test-Path -LiteralPath $tempPath -PathType Leaf) {
                # If the destination now has content and the rename simply could
                # not delete it, copy over it as a last resort (slower but safe).
                try {
                    $bytes = [System.IO.File]::ReadAllBytes($tempPath)
                    [System.IO.File]::WriteAllText($Path,$json,[System.Text.UTF8Encoding]::new($false))
                    Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
                    return
                } catch { }
            }
            if ($attempt -ge $maxAttempts) {
                # Do not throw away the entire download over a state-file write:
                # log-throttle and keep going. The next periodic write retries.
                continue
            }
            Start-Sleep -Milliseconds (20 * $attempt)
        }
    }
}

function Update-WorkerProgress {
    param([object]$State,[hashtable]$Trackers,[string]$Line)
    if (-not $Trackers.ContainsKey('__dialogSeq')) { $Trackers['__dialogSeq'] = @{} }
    $clean = Remove-TerminalControl $Line
    # tdl's go-pretty in-progress line has two shapes:
    #   ... 68.4% [...] [1.30 GB in 5m32.852s; 3.99 MB/s]               (old, no ETA)
    #   ... 68.4% [...] [1.29 GB in 5m31.853s; ~ETA: 2m36s; 3.99 MB/s]  (new, ETA inserted)
    # Matching the speed requires tolerating the optional "~ETA: <time>;" field.
    $pattern = '(?<label>.*?)\s+(?<percent>\d{1,3}(?:\.\d+)?)%\s+\[[^\]]*\]\s+\[(?<downloaded>[0-9.]+\s+[KMGTPE]?i?B)\s+in\s+[^;\]]+;(?:\s*~ETA:\s*[^;]*;)?\s*(?<speed>[0-9.]+\s+[KMGTPE]?i?B/s)\]'
    foreach ($match in [regex]::Matches($clean,$pattern)) {
        $label = $match.Groups['label'].Value.Trim()
        $percent = [Math]::Max(0,[Math]::Min(100,[double]$match.Groups['percent'].Value))
        $downloaded = ConvertFrom-ProgressSize $match.Groups['downloaded'].Value
        $speed = ConvertFrom-ProgressSize $match.Groups['speed'].Value
        $targetPath = if ($label -match '->\s*(?<path>.+?)\s*$') { $matches.path.Trim() } else { $label }
        if (-not $targetPath) { continue }
        $key = Resolve-ProgressKey $label $targetPath $Trackers
        if (-not $Trackers.ContainsKey($key)) {
            $identity = Get-ProgressMessageIdentity $label
            $sourceTitle = Get-ProgressSourceTitle $label
            $fileName = try { Split-Path -Leaf $targetPath } catch { $targetPath }
            if ($fileName.EndsWith('.tmp',[System.StringComparison]::OrdinalIgnoreCase)) { $fileName = $fileName.Substring(0,$fileName.Length-4) }
            $Trackers[$key] = [pscustomobject][ordered]@{
                id = $key
                order = $Trackers.Count + 1
                dialogId = if ($identity) { $identity.dialogId } else { [int64]0 }
                messageId = if ($identity) { $identity.messageId } else { 0 }
                fileName = $fileName
                originalFileName = $fileName
                displayName = $fileName
                caption = ''
                mimeType = ''
                sourceTitle = $sourceTitle
                targetPath = $targetPath
                percent = 0.0
                downloadedBytes = [int64]0
                totalBytes = [int64]0
                speedBytesPerSecond = [int64]0
                status = 'downloading'
                updatedAt = (Get-Date).ToString('o')
            }
        }
        $tracker = $Trackers[$key]
        $parsedFileName = try { Split-Path -Leaf $targetPath } catch { $targetPath }
        if ($parsedFileName.EndsWith('.tmp',[System.StringComparison]::OrdinalIgnoreCase)) { $parsedFileName = $parsedFileName.Substring(0,$parsedFileName.Length-4) }
        if ($parsedFileName -and $parsedFileName -notmatch '\.\.\.|^~\s') {
            $tracker.fileName = $parsedFileName
            if (-not [string]$tracker.caption) { $tracker.displayName = $parsedFileName }
        }
        $tracker.targetPath = $targetPath
        $tracker.percent = $percent
        $tracker.downloadedBytes = $downloaded
        $tracker.speedBytesPerSecond = $speed
        if ($percent -ge 1 -and $downloaded -gt 0) {
            $tracker.totalBytes = [int64][Math]::Round($downloaded * 100 / $percent)
        }
        $tracker.status = if ($percent -ge 99.9) { 'finishing' } else { 'downloading' }
        $tracker.updatedAt = (Get-Date).ToString('o')
    }

    $donePattern = '(?<label>.*?)\s+done!\s+\[(?<total>[0-9.]+\s+[KMGTPE]?i?B)\s+in\s+[^;\]]+;\s*(?<speed>[0-9.]+\s+[KMGTPE]?i?B/s)\]'
    foreach ($match in [regex]::Matches($clean,$donePattern)) {
        $label = $match.Groups['label'].Value.Trim()
        $targetPath = if ($label -match '->\s*(?<path>.+?)\s*$') { $matches.path.Trim() } else { $label }
        $key = Resolve-ProgressKey $label $targetPath $Trackers
        if (-not $Trackers.ContainsKey($key)) {
            $identity = Get-ProgressMessageIdentity $label
            $fileName = try { Split-Path -Leaf $targetPath } catch { $targetPath }
            if ($fileName.EndsWith('.tmp',[System.StringComparison]::OrdinalIgnoreCase)) { $fileName = $fileName.Substring(0,$fileName.Length-4) }
            $Trackers[$key] = [pscustomobject][ordered]@{id=$key;order=$Trackers.Count+1;dialogId=if($identity){$identity.dialogId}else{[int64]0};messageId=if($identity){$identity.messageId}else{0};fileName=$fileName;originalFileName=$fileName;displayName=$fileName;caption='';mimeType='';sourceTitle=(Get-ProgressSourceTitle $label);targetPath=$targetPath;percent=0.0;downloadedBytes=[int64]0;totalBytes=[int64]0;speedBytesPerSecond=[int64]0;status='downloading';updatedAt=(Get-Date).ToString('o')}
        }
        $total = ConvertFrom-ProgressSize $match.Groups['total'].Value
        $tracker = $Trackers[$key]
        $tracker.percent = 100.0
        $tracker.downloadedBytes = $total
        $tracker.totalBytes = $total
        $tracker.speedBytesPerSecond = [int64]0
        $tracker.status = 'completed'
        $tracker.updatedAt = (Get-Date).ToString('o')
    }

    $errorPattern = '(?<label>.*?\(-?\d+\)(?::\d+|:~)\s*->\s*.+?)\s+(?:failed!|error:\s*.+)$'
    foreach ($match in [regex]::Matches($clean,$errorPattern)) {
        $label = $match.Groups['label'].Value.Trim()
        $targetPath = if ($label -match '->\s*(?<path>.+?)\s*$') { $matches.path.Trim() } else { $label }
        $key = Resolve-ProgressKey $label $targetPath $Trackers
        if (-not $Trackers.ContainsKey($key)) {
            $identity = Get-ProgressMessageIdentity $label
            $fileName = try { Split-Path -Leaf $targetPath } catch { $targetPath }
            if ($fileName.EndsWith('.tmp',[System.StringComparison]::OrdinalIgnoreCase)) { $fileName = $fileName.Substring(0,$fileName.Length-4) }
            $Trackers[$key] = [pscustomobject][ordered]@{id=$key;order=$Trackers.Count+1;dialogId=if($identity){$identity.dialogId}else{[int64]0};messageId=if($identity){$identity.messageId}else{0};fileName=$fileName;originalFileName=$fileName;displayName=$fileName;caption='';mimeType='';sourceTitle=(Get-ProgressSourceTitle $label);targetPath=$targetPath;percent=0.0;downloadedBytes=[int64]0;totalBytes=[int64]0;speedBytesPerSecond=[int64]0;status='failed';updatedAt=(Get-Date).ToString('o')}
        }
        $Trackers[$key].status = 'failed'
        $Trackers[$key].speedBytesPerSecond = [int64]0
        $Trackers[$key].updatedAt = (Get-Date).ToString('o')
    }

    $items = @($Trackers.GetEnumerator() | Where-Object { $_.Key -ne '__dialogSeq' } | ForEach-Object { $_.Value })
    $completed = 0
    $skipped = 0
    $failed = 0
    $downloadedTotal = [int64]0
    $sizeTotal = [int64]0
    $speedTotal = [int64]0
    $activePercent = 0.0
    foreach ($item in $items) {
        $finalPath = if ($item.targetPath.EndsWith('.tmp',[System.StringComparison]::OrdinalIgnoreCase)) { $item.targetPath.Substring(0,$item.targetPath.Length-4) } else { $item.targetPath }
        if (Test-Path -LiteralPath $finalPath -PathType Leaf) {
            $actualSize = (Get-Item -LiteralPath $finalPath -ErrorAction SilentlyContinue).Length
            if ($null -ne $actualSize) {
                $item.totalBytes = [int64]$actualSize
                $item.downloadedBytes = [int64]$actualSize
                $item.percent = 100.0
                $item.speedBytesPerSecond = [int64]0
                $item.status = 'completed'
            }
        }
        if ($item.status -eq 'completed') { $completed++ }
        elseif ($item.status -eq 'skipped') { $skipped++ }
        elseif ($item.status -eq 'failed') { $failed++ }
        else { $activePercent += [double]$item.percent / 100 }
        $downloadedTotal += [int64]$item.downloadedBytes
        $sizeTotal += [int64]$item.totalBytes
        $speedTotal += [int64]$item.speedBytesPerSecond
    }

    $discovered = $items.Count
    if ($discovered -gt [int]$State.expectedFiles) { $State.expectedFiles = $discovered }
    $allSizesKnown = $discovered -gt 0 -and @($items | Where-Object { [int64]$_.totalBytes -le 0 }).Count -eq 0
    $State.discoveredFiles = $discovered
    $State.completedFiles = $completed
    $State.skippedFiles = $skipped
    $State.handledFiles = $completed + $skipped
    $State.failedFiles = $failed
    $State.downloadedBytes = $downloadedTotal
    $State.totalBytes = $sizeTotal
    $State.speedBytesPerSecond = $speedTotal
    $State.totalKnown = [bool]([bool]$State.inventoryComplete -and $allSizesKnown -and [int]$State.expectedFiles -gt 0 -and $discovered -ge [int]$State.expectedFiles)
    if ($State.totalKnown -and $sizeTotal -gt 0) {
        $State.progressBasis = 'bytes'
        $State.percent = [Math]::Min(100,[Math]::Round($downloadedTotal * 100.0 / $sizeTotal,1))
        $remaining = [Math]::Max([int64]0,$sizeTotal-$downloadedTotal)
        $State.etaSeconds = if ($speedTotal -gt 0) { [int][Math]::Ceiling($remaining/[double]$speedTotal) } else { $null }
    } elseif ([int]$State.expectedFiles -gt 0) {
        $State.progressBasis = 'files'
        $State.percent = [Math]::Min(99.9,[Math]::Round(($completed+$skipped+$activePercent)*100.0/[int]$State.expectedFiles,1))
        $State.etaSeconds = $null
    }
    $State.currentItems = @($items | Where-Object { $_.status -notin @('completed','skipped') } | Sort-Object updatedAt -Descending | Select-Object -First 8 | ForEach-Object {
        [ordered]@{id=$_.id;displayName=$_.displayName;fileName=$_.fileName;caption=$_.caption;sourceTitle=$_.sourceTitle;messageId=$_.messageId;mimeType=$_.mimeType;percent=$_.percent;downloadedBytes=$_.downloadedBytes;totalBytes=$_.totalBytes;speedBytesPerSecond=$_.speedBytesPerSecond;status=$_.status}
    })
    $orderedItems = @($items | Sort-Object order)
    $State.fileListTruncated = $orderedItems.Count -gt 500
    $State.files = @($orderedItems | Select-Object -First 500 | ForEach-Object {
        [ordered]@{id=$_.id;displayName=$_.displayName;fileName=$_.fileName;caption=$_.caption;sourceTitle=$_.sourceTitle;messageId=$_.messageId;mimeType=$_.mimeType;percent=$_.percent;downloadedBytes=$_.downloadedBytes;totalBytes=$_.totalBytes;speedBytesPerSecond=$_.speedBytesPerSecond;status=$_.status}
    })
}
