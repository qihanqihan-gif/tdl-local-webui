$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'app\Progress.ps1')

$plan = [pscustomobject]@{taskId='test';steps=@(1);expectedFiles=1;outputDirectory='D:\test'}
$state = New-WorkerState $plan
$state.inventoryComplete = $true
$trackers = @{}

Update-WorkerProgress $state $trackers 'Demo Channel(123):456 -> D:\test\123_456_video.mp4.tmp  50.0% [====....] [100 MB in 10s; 10 MB/s]'
if ($state.discoveredFiles -ne 1) { throw 'Active file was not discovered.' }
if ($state.percent -lt 49.9 -or $state.percent -gt 50.1) { throw "Unexpected active percent: $($state.percent)" }
if ($state.speedBytesPerSecond -le 0) { throw 'Speed was not parsed.' }

Update-WorkerProgress $state $trackers 'Demo Channel(123):456 -> D:\test\123_456_video.mp4.tmp done! [200 MB in 20s; 10 MB/s]'
if ($state.completedFiles -ne 1) { throw 'Completed state was not parsed.' }
if (-not $state.totalKnown) { throw 'Total size should be known after completion.' }
if ($state.percent -ne 100) { throw "Unexpected completed percent: $($state.percent)" }

$ansi = [char]27 + '[A' + [char]27 + '[Khello'
if ((Remove-TerminalControl $ansi) -ne 'hello') { throw 'ANSI cleanup failed.' }

$albumState = New-WorkerState ([pscustomobject]@{taskId='album';steps=@(1);expectedFiles=1;outputDirectory='D:\test';initialWarnings=@()})
$albumTrackers = @{}
$albumExport = Join-Path $PSScriptRoot 'fixtures\export-album.json'
$added = Add-ExportInventory $albumState $albumTrackers $albumExport 101 $true 'Synthetic source' 'D:\test'
if ($added -ne 3 -or $albumState.discoveredFiles -ne 3) { throw "Unexpected album inventory count: $added / $($albumState.discoveredFiles)" }
if ([int64]$albumState.totalBytes -ne 1304576) { throw "Unexpected album total size: $($albumState.totalBytes)" }
if (@($albumState.files).Count -ne 3) { throw 'Album files were not kept in the persistent list.' }
if ([string]::IsNullOrWhiteSpace([string]$albumState.files[0].caption) -or -not ([string]$albumState.files[0].displayName).StartsWith([string]$albumState.files[0].caption)) { throw 'Message caption was not used as the display title.' }

$truncatedState = New-WorkerState ([pscustomobject]@{taskId='truncated';steps=@(1);expectedFiles=1;outputDirectory='D:\test';initialWarnings=@()})
$truncatedTrackers = @{}
Update-WorkerProgress $truncatedState $truncatedTrackers 'Demo(123):201 -> ~ ...  25.0% [==......] [25 KB in 1s; 25 KB/s]'
Update-WorkerProgress $truncatedState $truncatedTrackers 'Demo(123):202 -> ~ ...  50.0% [====....] [50 KB in 1s; 50 KB/s]'
if ($truncatedState.discoveredFiles -ne 2) { throw 'Truncated terminal paths merged distinct files.' }

Update-WorkerProgress $truncatedState $truncatedTrackers 'Demo(123):203 -> ~ ... error: progress: synthetic download failure'
if ($truncatedState.discoveredFiles -ne 3) { throw 'Failed file was not added to the persistent list.' }
if ($truncatedState.failedFiles -ne 1) { throw 'tdl error output was not recognized.' }
if (@($truncatedState.files | Where-Object status -eq 'failed').Count -ne 1) { throw 'Failed status was not written to the file list.' }

# New: tdl truncates long titles to "Long Channel(123):~ ..." and, once ETA
# appears, the line becomes "... 68.4% [...] [1.30 GB in 5m32.852s; ~ETA: 2m37s; 3.99 MB/s]".
$etaState = New-WorkerState ([pscustomobject]@{taskId='eta';steps=@(1);expectedFiles=2;outputDirectory='D:\test';initialWarnings=@()})
$etaTrackers = @{}
Update-WorkerProgress $etaState $etaTrackers 'Long Channel(1757242048):~ ...  1.0% [........] [20.37 MB in 5.0s; ~ETA: 25m0s; 4.18 MB/s]'
if ($etaState.discoveredFiles -ne 1) { throw "ETA+truncated-title file was not discovered: $($etaState.discoveredFiles)" }
if ([int64]$etaState.speedBytesPerSecond -le 0) { throw 'ETA+truncated speed was not parsed.' }
Update-WorkerProgress $etaState $etaTrackers 'Long Channel(1757242048):~ ... done! [1.90 GB in 8m41.9s; 3.64 MB/s]'
if ($etaState.completedFiles -ne 1) { throw "ETA+truncated done was not tracked: $($etaState.completedFiles)" }
Update-WorkerProgress $etaState $etaTrackers 'Long Channel(1757242048):~ ...  5.3% [........] [101.00 MB in 1m38.194s; ~ETA: 31m6s; 1.03 MB/s]'
if ($etaState.discoveredFiles -ne 2) { throw "Truncated-title files still merge into one: $($etaState.discoveredFiles)" }

# Regression: total size > 2 GB must not overflow [Math]::Max (Int32) when computing
# remaining bytes. Reported crash: "Cannot convert value 67199900938 to Int32".
$bigState = New-WorkerState ([pscustomobject]@{taskId='big';steps=@(1);expectedFiles=1;outputDirectory='D:\test';initialWarnings=@()})
$bigState.inventoryComplete = $true
$bigTrackers = @{}
Update-WorkerProgress $bigState $bigTrackers 'Big Channel(100):1 -> D:\test\big.mp4  99.0% [........] [63.3 GB in 10s; 6.0 GB/s]'
if ([int64]$bigState.totalBytes -le 2GB) { throw "Expected multi-GB total size, got $($bigState.totalBytes)" }
if ([int64]$bigState.downloadedBytes -lt 60GB) { throw "Expected large downloaded bytes, got $($bigState.downloadedBytes)" }
# The remaining-bytes computation must not throw and ETA must be a sane non-negative value.
if ($bigState.totalKnown) {
    if ($bigState.etaSeconds -is [int] -and $bigState.etaSeconds -lt 0) { throw "Negative ETA: $($bigState.etaSeconds)" }
}
if (-not [int64]$bigState.totalBytes -gt 2GB) { throw "multi-GB total was lost: $($bigState.totalBytes)" }

'Progress parser tests passed.'
