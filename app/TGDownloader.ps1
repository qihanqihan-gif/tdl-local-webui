param(
    [switch]$SelfTest,
    [switch]$UiSmokeTest
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$workspace = Split-Path -Parent $PSScriptRoot
$tdlExe = Join-Path $workspace 'bin\tdl.exe'
$workerScript = Join-Path $PSScriptRoot 'Invoke-TdlPlan.ps1'
$loginScript = Join-Path $PSScriptRoot 'Login-Telegram.ps1'
$configPath = Join-Path $workspace 'config.json'
$storagePath = Join-Path $workspace 'data\tdl'
$exportsPath = Join-Path $workspace 'exports'
$logsPath = Join-Path $workspace 'logs'
$defaultOutputPath = Join-Path $workspace 'downloads'
$planPath = Join-Path $workspace 'data\current-plan.json'

foreach ($directory in @($storagePath, $exportsPath, $logsPath, $defaultOutputPath, (Split-Path -Parent $planPath))) {
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
}

if ($SelfTest) {
    $required = @($tdlExe, $workerScript, $loginScript, $configPath)
    foreach ($path in $required) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "SelfTest: missing required file: $path"
        }
    }
    $null = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $versionOutput = & $tdlExe version 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0 -or $versionOutput -notmatch 'Version:\s*0\.20\.3') {
        throw "SelfTest: unexpected tdl version output: $versionOutput"
    }
    Write-Output 'SELFTEST_OK'
    Write-Output $versionOutput.Trim()
    exit 0
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="TG 本地媒体下载器" Height="790" Width="1040"
        MinHeight="720" MinWidth="900" WindowStartupLocation="CenterScreen"
        Background="#111827" Foreground="#E5E7EB" FontFamily="Microsoft YaHei UI">
  <Window.Resources>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#1F2937"/>
      <Setter Property="Foreground" Value="#F9FAFB"/>
      <Setter Property="BorderBrush" Value="#374151"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="9,7"/>
      <Setter Property="CaretBrush" Value="#22D3EE"/>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Background" Value="#1F2937"/>
      <Setter Property="Foreground" Value="#111827"/>
      <Setter Property="BorderBrush" Value="#4B5563"/>
      <Setter Property="Padding" Value="6"/>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Background" Value="#334155"/>
      <Setter Property="Foreground" Value="#F8FAFC"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="15,9"/>
      <Setter Property="Margin" Value="0,0,8,0"/>
      <Setter Property="Cursor" Value="Hand"/>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Margin" Value="0,0,18,0"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Margin" Value="0,0,22,0"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style TargetType="GroupBox">
      <Setter Property="BorderBrush" Value="#374151"/>
      <Setter Property="Foreground" Value="#CBD5E1"/>
      <Setter Property="Padding" Value="12"/>
      <Setter Property="Margin" Value="0,0,0,12"/>
    </Style>
  </Window.Resources>

  <Grid Margin="22">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <Grid Grid.Row="0" Margin="0,0,0,16">
      <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
      <StackPanel>
        <TextBlock Text="TG 本地媒体下载器" FontSize="28" FontWeight="SemiBold" Foreground="#F8FAFC"/>
        <TextBlock Text="纯本机界面 · tdl 多线程引擎 · 数据固定保存在当前工作区" Margin="0,5,0,0" Foreground="#94A3B8"/>
      </StackPanel>
      <Border Grid.Column="1" Background="#0F766E" CornerRadius="16" Padding="12,6" VerticalAlignment="Center">
        <TextBlock Text="LOCAL ONLY" FontWeight="Bold" Foreground="#CCFBF1"/>
      </Border>
    </Grid>

    <GroupBox Grid.Row="1" Header="1. Telegram 账号">
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="180"/><ColumnDefinition Width="Auto"/><ColumnDefinition/></Grid.ColumnDefinitions>
        <TextBlock Text="登录方式" VerticalAlignment="Center" Margin="0,0,10,0"/>
        <ComboBox x:Name="LoginMethod" Grid.Column="1" SelectedIndex="0">
          <ComboBoxItem Content="二维码（推荐）" Tag="qr"/>
          <ComboBoxItem Content="手机号 + 验证码" Tag="code"/>
          <ComboBoxItem Content="读取官方桌面端" Tag="desktop"/>
        </ComboBox>
        <Button x:Name="LoginButton" Grid.Column="2" Content="打开登录窗口" Margin="12,0,0,0" Background="#0E7490"/>
        <TextBlock Grid.Column="3" Text="登录态位于 data\tdl；程序不会要求你把 session 发给任何人。" Foreground="#94A3B8" VerticalAlignment="Center" Margin="14,0,0,0"/>
      </Grid>
    </GroupBox>

    <GroupBox Grid.Row="2" Header="2. 下载内容">
      <Grid>
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <StackPanel Grid.Row="0" Orientation="Horizontal" Margin="0,0,0,10">
          <RadioButton x:Name="ChannelMode" Content="整频道 / 群组" IsChecked="True" GroupName="Mode"/>
          <RadioButton x:Name="LinksMode" Content="消息链接（可多行）" GroupName="Mode"/>
        </StackPanel>
        <TextBox x:Name="TargetInput" Grid.Row="1" Height="72" AcceptsReturn="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"
                 ToolTip="整频道模式：@username、频道公开链接或数字 ID；消息链接模式：每行一个 t.me 消息链接"/>
        <Grid Grid.Row="2" Margin="0,10,0,0">
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="180"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="180"/><ColumnDefinition/></Grid.ColumnDefinitions>
          <TextBlock Text="频道范围" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <ComboBox x:Name="ScopeMode" Grid.Column="1" SelectedIndex="0">
            <ComboBoxItem Content="全部媒体" Tag="all"/>
            <ComboBoxItem Content="最新 N 条媒体" Tag="last"/>
            <ComboBoxItem Content="消息 ID 范围" Tag="id"/>
          </ComboBox>
          <TextBlock Grid.Column="2" Text="范围值" VerticalAlignment="Center" Margin="18,0,10,0"/>
          <TextBox x:Name="ScopeValue" Grid.Column="3" ToolTip="最新模式填数字，例如 100；ID 范围填 100,500"/>
          <TextBlock Grid.Column="4" Text="全部媒体无需填写；范围只在整频道模式生效。" Foreground="#94A3B8" VerticalAlignment="Center" Margin="14,0,0,0"/>
        </Grid>
      </Grid>
    </GroupBox>

    <GroupBox Grid.Row="3" Header="3. 保存位置与速度">
      <Grid>
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <Grid Grid.Row="0">
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <TextBlock Text="保存到" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <TextBox x:Name="OutputPath" Grid.Column="1"/>
          <Button x:Name="BrowseButton" Grid.Column="2" Content="选择文件夹" Margin="10,0,0,0"/>
        </Grid>
        <Grid Grid.Row="1" Margin="0,10,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/><ColumnDefinition Width="150"/>
            <ColumnDefinition Width="Auto"/><ColumnDefinition Width="80"/>
            <ColumnDefinition Width="Auto"/><ColumnDefinition Width="80"/>
            <ColumnDefinition Width="Auto"/><ColumnDefinition Width="80"/>
            <ColumnDefinition/>
          </Grid.ColumnDefinitions>
          <TextBlock Text="代理（可空）" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <TextBox x:Name="Proxy" Grid.Column="1" ToolTip="例如 socks5://127.0.0.1:7891"/>
          <TextBlock Grid.Column="2" Text="连接池" VerticalAlignment="Center" Margin="18,0,8,0"/>
          <TextBox x:Name="Pool" Grid.Column="3"/>
          <TextBlock Grid.Column="4" Text="单文件线程" VerticalAlignment="Center" Margin="18,0,8,0"/>
          <TextBox x:Name="Threads" Grid.Column="5"/>
          <TextBlock Grid.Column="6" Text="并发文件" VerticalAlignment="Center" Margin="18,0,8,0"/>
          <TextBox x:Name="Concurrent" Grid.Column="7"/>
          <TextBlock Grid.Column="8" Text="建议先用 8 / 8 / 3" Foreground="#94A3B8" VerticalAlignment="Center" Margin="12,0,0,0"/>
        </Grid>
        <Grid Grid.Row="2" Margin="0,10,0,0">
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="190"/><ColumnDefinition/></Grid.ColumnDefinitions>
          <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
            <CheckBox x:Name="SkipSame" Content="跳过同名同大小" IsChecked="True"/>
            <CheckBox x:Name="GroupAlbums" Content="下载完整相册" IsChecked="True"/>
            <CheckBox x:Name="Takeout" Content="大量导出模式"/>
          </StackPanel>
          <TextBlock Grid.Column="1" Text="扩展名白名单（可空）" VerticalAlignment="Center" Margin="5,0,8,0"/>
          <TextBox x:Name="Extensions" Grid.Column="2" ToolTip="例如 mp4,mkv,jpg,png；不要带点"/>
        </Grid>
      </Grid>
    </GroupBox>

    <GroupBox Grid.Row="4" Header="运行日志" Margin="0,0,0,12">
      <TextBox x:Name="LogBox" IsReadOnly="True" AcceptsReturn="True" TextWrapping="NoWrap"
               FontFamily="Consolas" FontSize="12" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"
               Background="#030712" Foreground="#D1FAE5"/>
    </GroupBox>

    <Grid Grid.Row="5">
      <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
      <TextBlock x:Name="StatusText" Text="就绪" Foreground="#94A3B8" VerticalAlignment="Center"/>
      <StackPanel Grid.Column="1" Orientation="Horizontal">
        <Button x:Name="OpenFolderButton" Content="打开下载目录"/>
        <Button x:Name="StopButton" Content="停止" IsEnabled="False" Background="#B45309"/>
        <Button x:Name="StartButton" Content="开始下载" Background="#059669" FontWeight="Bold" Margin="0"/>
      </StackPanel>
    </Grid>
  </Grid>
</Window>
'@

$reader = [System.Xml.XmlNodeReader]::new([xml]$xaml)
$window = [Windows.Markup.XamlReader]::Load($reader)

if ($UiSmokeTest) {
    Write-Output 'UI_SMOKE_OK'
    $window.Close()
    exit 0
}

$names = @(
    'LoginMethod','LoginButton','ChannelMode','LinksMode','TargetInput','ScopeMode','ScopeValue',
    'OutputPath','BrowseButton','Proxy','Pool','Threads','Concurrent','SkipSame','GroupAlbums',
    'Takeout','Extensions','LogBox','StatusText','OpenFolderButton','StopButton','StartButton'
)
foreach ($name in $names) {
    Set-Variable -Name $name -Value $window.FindName($name) -Scope Script
}

$script:CurrentProcess = $null
$script:StdoutTask = $null
$script:StderrTask = $null
$script:StdoutEnded = $true
$script:StderrEnded = $true
$script:RunStartedAt = $null

function Add-LogLine {
    param([string]$Line)
    if ($null -eq $Line) { return }
    $clean = $Line -replace "`e\[[0-9;?]*[ -/]*[@-~]", ''
    $script:LogBox.AppendText($clean + [Environment]::NewLine)
    $script:LogBox.ScrollToEnd()
}

function Show-ErrorMessage {
    param([string]$Message)
    [System.Windows.MessageBox]::Show($window, $Message, 'TG 本地媒体下载器', 'OK', 'Warning') | Out-Null
}

function Get-PositiveInteger {
    param([System.Windows.Controls.TextBox]$Control, [string]$Label, [int]$Minimum = 1, [int]$Maximum = 64)
    $value = 0
    if (-not [int]::TryParse($Control.Text.Trim(), [ref]$value) -or $value -lt $Minimum -or $value -gt $Maximum) {
        throw "$Label 必须是 $Minimum 到 $Maximum 之间的整数。"
    }
    return $value
}

function Get-GlobalArguments {
    param([int]$PoolSize)
    $arguments = @(
        '--storage', "type=bolt,path=$storagePath",
        '--pool', [string]$PoolSize,
        '--disable-progress-ps'
    )
    $proxyValue = $script:Proxy.Text.Trim()
    if ($proxyValue) {
        $arguments += @('--proxy', $proxyValue)
    }
    return $arguments
}

function Save-Settings {
    $settings = [ordered]@{
        outputDirectory = $script:OutputPath.Text.Trim()
        proxy = $script:Proxy.Text.Trim()
        pool = [int]$script:Pool.Text
        threads = [int]$script:Threads.Text
        concurrentFiles = [int]$script:Concurrent.Text
        skipSame = [bool]$script:SkipSame.IsChecked
        groupAlbums = [bool]$script:GroupAlbums.IsChecked
        takeout = [bool]$script:Takeout.IsChecked
    }
    $settings | ConvertTo-Json | Set-Content -LiteralPath $configPath -Encoding UTF8
}

function Set-RunningState {
    param([bool]$Running)
    $script:StartButton.IsEnabled = -not $Running
    $script:StopButton.IsEnabled = $Running
    $script:LoginButton.IsEnabled = -not $Running
    $script:StatusText.Text = if ($Running) { '正在运行…' } else { '就绪' }
}

function Save-RunLog {
    if (-not $script:RunStartedAt) { return }
    $logFile = Join-Path $logsPath ("run-{0}.log" -f $script:RunStartedAt.ToString('yyyyMMdd-HHmmss'))
    [System.IO.File]::WriteAllText($logFile, $script:LogBox.Text, [System.Text.UTF8Encoding]::new($false))
    $script:RunStartedAt = $null
}

function Complete-RunIfReady {
    if (-not $script:CurrentProcess) { return }
    if (-not $script:CurrentProcess.HasExited) { return }
    if (-not $script:StdoutEnded -or -not $script:StderrEnded) { return }

    $exitCode = $script:CurrentProcess.ExitCode
    if ($exitCode -eq 0) {
        Add-LogLine '下载流程正常结束。'
        $script:StatusText.Text = '已完成'
    } else {
        Add-LogLine "下载流程结束，退出码：$exitCode"
        $script:StatusText.Text = "失败（退出码 $exitCode）"
    }
    Save-RunLog
    $script:CurrentProcess.Dispose()
    $script:CurrentProcess = $null
    $script:StartButton.IsEnabled = $true
    $script:StopButton.IsEnabled = $false
    $script:LoginButton.IsEnabled = $true
}

$pollTimer = [System.Windows.Threading.DispatcherTimer]::new()
$pollTimer.Interval = [TimeSpan]::FromMilliseconds(90)
$pollTimer.Add_Tick({
    try {
        if ($script:StdoutTask -and $script:StdoutTask.IsCompleted) {
            $line = $script:StdoutTask.Result
            if ($null -eq $line) {
                $script:StdoutEnded = $true
                $script:StdoutTask = $null
            } else {
                Add-LogLine $line
                $script:StdoutTask = $script:CurrentProcess.StandardOutput.ReadLineAsync()
            }
        }
        if ($script:StderrTask -and $script:StderrTask.IsCompleted) {
            $line = $script:StderrTask.Result
            if ($null -eq $line) {
                $script:StderrEnded = $true
                $script:StderrTask = $null
            } else {
                Add-LogLine ("[错误] " + $line)
                $script:StderrTask = $script:CurrentProcess.StandardError.ReadLineAsync()
            }
        }
        Complete-RunIfReady
    } catch {
        Add-LogLine ("日志读取失败：" + $_.Exception.Message)
    }
})
$pollTimer.Start()

function Start-PlanProcess {
    param([object]$Plan)

    $Plan | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $planPath -Encoding UTF8

    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = 'powershell.exe'
    $startInfo.Arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$workerScript`" -PlanPath `"$planPath`""
    $startInfo.WorkingDirectory = $workspace
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $startInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    $script:LogBox.Clear()
    Add-LogLine '任务已启动。下载只会写入你选择的本地目录。'
    $script:RunStartedAt = Get-Date
    $script:CurrentProcess = [System.Diagnostics.Process]::new()
    $script:CurrentProcess.StartInfo = $startInfo
    if (-not $script:CurrentProcess.Start()) {
        throw '无法启动下载任务。'
    }
    $script:StdoutEnded = $false
    $script:StderrEnded = $false
    $script:StdoutTask = $script:CurrentProcess.StandardOutput.ReadLineAsync()
    $script:StderrTask = $script:CurrentProcess.StandardError.ReadLineAsync()
    Set-RunningState $true
}

function Stop-CurrentProcess {
    if (-not $script:CurrentProcess -or $script:CurrentProcess.HasExited) { return }
    $pidToStop = $script:CurrentProcess.Id
    Add-LogLine '正在停止任务…'
    & taskkill.exe /PID $pidToStop /T /F 2>&1 | ForEach-Object { Add-LogLine $_.ToString() }
}

function Update-ModeControls {
    $isChannel = [bool]$script:ChannelMode.IsChecked
    $script:ScopeMode.IsEnabled = $isChannel
    $script:ScopeValue.IsEnabled = $isChannel
    $script:TargetInput.ToolTip = if ($isChannel) {
        '填写 @username、频道公开链接或数字 ID。'
    } else {
        '每行一个 https://t.me/.../消息ID 链接。'
    }
}

try {
    $settings = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $script:OutputPath.Text = if ($settings.outputDirectory) { [string]$settings.outputDirectory } else { $defaultOutputPath }
    $script:Proxy.Text = [string]$settings.proxy
    $script:Pool.Text = [string]$settings.pool
    $script:Threads.Text = [string]$settings.threads
    $script:Concurrent.Text = [string]$settings.concurrentFiles
    $script:SkipSame.IsChecked = [bool]$settings.skipSame
    $script:GroupAlbums.IsChecked = [bool]$settings.groupAlbums
    $script:Takeout.IsChecked = [bool]$settings.takeout
} catch {
    $script:OutputPath.Text = $defaultOutputPath
    $script:Pool.Text = '8'
    $script:Threads.Text = '8'
    $script:Concurrent.Text = '3'
}

$script:LoginButton.Add_Click({
    try {
        $method = [string](($script:LoginMethod.SelectedItem).Tag)
        $arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$loginScript`" -Method $method"
        Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WorkingDirectory $workspace
    } catch {
        Show-ErrorMessage $_.Exception.Message
    }
})

$script:BrowseButton.Add_Click({
    $dialog = [System.Windows.Forms.FolderBrowserDialog]::new()
    $dialog.Description = '选择 Telegram 媒体保存目录'
    $dialog.SelectedPath = $script:OutputPath.Text
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:OutputPath.Text = $dialog.SelectedPath
    }
    $dialog.Dispose()
})

$script:OpenFolderButton.Add_Click({
    try {
        $path = $script:OutputPath.Text.Trim()
        if (-not $path) { $path = $defaultOutputPath }
        New-Item -ItemType Directory -Path $path -Force | Out-Null
        Start-Process -FilePath 'explorer.exe' -ArgumentList @($path)
    } catch {
        Show-ErrorMessage $_.Exception.Message
    }
})

$script:ChannelMode.Add_Checked({ Update-ModeControls })
$script:LinksMode.Add_Checked({ Update-ModeControls })
$script:StopButton.Add_Click({ Stop-CurrentProcess })

$script:StartButton.Add_Click({
    try {
        if ($script:CurrentProcess) { throw '已有任务正在运行。' }
        if (-not (Test-Path -LiteralPath $tdlExe -PathType Leaf)) { throw "找不到 tdl 引擎：$tdlExe" }

        $targetText = $script:TargetInput.Text.Trim()
        if (-not $targetText) { throw '请填写频道、群组或消息链接。' }

        $outputDirectory = $script:OutputPath.Text.Trim()
        if (-not $outputDirectory) { throw '请选择保存目录。' }
        New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null

        $poolSize = Get-PositiveInteger $script:Pool '连接池' 1 64
        $threadCount = Get-PositiveInteger $script:Threads '单文件线程' 1 64
        $concurrentFiles = Get-PositiveInteger $script:Concurrent '并发文件' 1 16
        $globalArguments = Get-GlobalArguments $poolSize

        $downloadOptions = @('-d', $outputDirectory, '-t', [string]$threadCount, '-l', [string]$concurrentFiles, '--continue')
        if ($script:SkipSame.IsChecked) { $downloadOptions += '--skip-same' }
        if ($script:GroupAlbums.IsChecked) { $downloadOptions += '--group' }
        if ($script:Takeout.IsChecked) { $downloadOptions += '--takeout' }

        $extensionsValue = $script:Extensions.Text.Trim().Trim('.') -replace '\s+', ''
        if ($extensionsValue) {
            if ($extensionsValue -notmatch '^[A-Za-z0-9,+_-]+$') { throw '扩展名白名单格式无效，请使用 mp4,mkv,jpg 这种格式。' }
            $downloadOptions += @('-i', $extensionsValue)
        }

        $steps = @()
        if ($script:ChannelMode.IsChecked) {
            if (($targetText -split "`r?`n" | Where-Object { $_.Trim() }).Count -ne 1) {
                throw '整频道模式一次填写一个频道或群组；需要多个频道时请分批运行。'
            }

            $exportFile = Join-Path $exportsPath ("tdl-export-{0}.json" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
            $exportArguments = @($globalArguments) + @('chat', 'export', '-c', $targetText, '-o', $exportFile)
            $scopeTag = [string](($script:ScopeMode.SelectedItem).Tag)
            $scopeValue = $script:ScopeValue.Text.Trim()
            switch ($scopeTag) {
                'last' {
                    $lastCount = 0
                    if (-not [int]::TryParse($scopeValue, [ref]$lastCount) -or $lastCount -lt 1) {
                        throw '“最新 N 条媒体”的范围值必须是正整数。'
                    }
                    $exportArguments += @('-T', 'last', '-i', [string]$lastCount)
                }
                'id' {
                    if ($scopeValue -notmatch '^\d+\s*,\s*\d+$') { throw '消息 ID 范围请填写为 start,end，例如 100,500。' }
                    $exportArguments += @('-T', 'id', '-i', ($scopeValue -replace '\s+', ''))
                }
            }
            $steps += [ordered]@{ title = '扫描并导出频道媒体清单'; arguments = $exportArguments }
            $steps += [ordered]@{ title = '并发下载频道媒体'; arguments = @($globalArguments) + @('dl', '-f', $exportFile) + $downloadOptions }
        } else {
            $links = @($targetText -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            foreach ($link in $links) {
                if ($link -match '^t\.me/') { $link = 'https://' + $link }
                if ($link -notmatch '^https://t\.me/.+/\d+(?:\?.*)?$') {
                    throw "不是可识别的 Telegram 消息链接：$link"
                }
            }
            $linkArguments = @($globalArguments) + @('dl')
            foreach ($link in $links) { $linkArguments += @('-u', $link) }
            $linkArguments += $downloadOptions
            $steps += [ordered]@{ title = '并发下载消息链接'; arguments = $linkArguments }
        }

        Save-Settings
        $plan = [ordered]@{
            schemaVersion = 1
            createdAt = (Get-Date).ToString('o')
            tdlExe = $tdlExe
            steps = $steps
        }
        Start-PlanProcess $plan
    } catch {
        Show-ErrorMessage $_.Exception.Message
    }
})

$window.Add_Closing({
    param($sender, $eventArgs)
    if ($script:CurrentProcess -and -not $script:CurrentProcess.HasExited) {
        $answer = [System.Windows.MessageBox]::Show($window, '下载任务仍在运行。要停止任务并退出吗？', '确认退出', 'YesNo', 'Question')
        if ($answer -ne 'Yes') {
            $eventArgs.Cancel = $true
            return
        }
        Stop-CurrentProcess
    }
    $pollTimer.Stop()
})

Update-ModeControls
Add-LogLine '首次使用请先点击“打开登录窗口”，推荐二维码登录。'
Add-LogLine '整频道模式会先扫描媒体清单，再进入多线程下载。'
$window.ShowDialog() | Out-Null
