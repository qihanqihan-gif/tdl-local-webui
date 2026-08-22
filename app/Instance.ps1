function Get-TgWorkspaceInstanceId {
    param([Parameter(Mandatory=$true)][string]$Workspace)

    $canonicalPath = [System.IO.Path]::GetFullPath($Workspace).TrimEnd('\','/').ToLowerInvariant()
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($canonicalPath)
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha256.ComputeHash($bytes))).Replace('-','').ToLowerInvariant()
    } finally {
        $sha256.Dispose()
    }
}

function Get-TgWebUiHealth {
    param([ValidateRange(1024,65535)][int]$Port)

    try {
        return Invoke-RestMethod -Uri "http://127.0.0.1:$Port/api/health" -TimeoutSec 1
    } catch {
        return $null
    }
}

function Test-TgTcpPortAvailable {
    param([ValidateRange(1024,65535)][int]$Port)

    $listener = $null
    try {
        $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback,$Port)
        $listener.Start()
        return $true
    } catch {
        return $false
    } finally {
        if ($null -ne $listener) { $listener.Stop() }
    }
}

function Test-TgLegacyWorkspaceProcess {
    param([Parameter(Mandatory=$true)][string]$Workspace)

    $pidPath = Join-Path $Workspace 'data\webui.pid'
    if (-not (Test-Path -LiteralPath $pidPath -PathType Leaf)) { return $false }
    $legacyPid = 0
    if (-not [int]::TryParse((Get-Content -LiteralPath $pidPath -Raw -ErrorAction SilentlyContinue).Trim(),[ref]$legacyPid)) { return $false }
    try {
        $process = Get-CimInstance Win32_Process -Filter "ProcessId = $legacyPid" -ErrorAction Stop
        $serverScript = [System.IO.Path]::GetFullPath((Join-Path $Workspace 'app\WebServer.ps1'))
        return $null -ne $process -and $process.CommandLine -and $process.CommandLine.IndexOf($serverScript,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
    } catch {
        return $false
    }
}
