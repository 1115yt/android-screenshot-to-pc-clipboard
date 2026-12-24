param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Paths
)

$ErrorActionPreference = "Continue"

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

$workDir    = $PSScriptRoot
$configPath = Join-Path $workDir "config.json"

$cfg = @{
    adbPath         = ""
    soundFile       = ""
    targetUsbSerial = ""
    sendToRemoteDir = "/sdcard/Download/FromPC"
}

if (Test-Path $configPath) {
    try {
        $json = Get-Content $configPath -Raw -Encoding utf8 | ConvertFrom-Json
        if ($json.adbPath) { $cfg.adbPath = [string]$json.adbPath }
        if ($json.soundFile) {
            $cfg.soundFile = if ([System.IO.Path]::IsPathRooted($json.soundFile)) { $json.soundFile } else { [System.IO.Path]::GetFullPath((Join-Path $workDir $json.soundFile)) }
        }
        if ($json.targetUsbSerial) { $cfg.targetUsbSerial = ([string]$json.targetUsbSerial).Trim() }
        if ($json.sendToRemoteDir) { $cfg.sendToRemoteDir = ([string]$json.sendToRemoteDir).TrimEnd('/') }
    } catch {}
}

$ipFile          = Join-Path $workDir "phone_ip.txt"
$logFile         = Join-Path $workDir "send_to_phone.log"
$targetUsbSerial = $cfg.targetUsbSerial
$remoteDir       = $cfg.sendToRemoteDir
$maxLogBytes     = 262144
$keepLogBytes    = 131072

$soundFile = $cfg.soundFile
if (-not $soundFile -or -not (Test-Path $soundFile)) {
    $defaultWinSound = Join-Path $env:WINDIR "Media\Windows Notify Messaging.wav"
    if (Test-Path $defaultWinSound) { $soundFile = $defaultWinSound }
}

function Resolve-AdbPath($configuredPath) {
    if ($configuredPath -and (Test-Path $configuredPath)) { return $configuredPath }
    $cmd = Get-Command adb.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA "Android\Sdk\platform-tools\adb.exe"),
        "C:\platform-tools\adb.exe",
        "D:\platform-tools\adb.exe"
    )
    return ($candidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1)
}

$adb = Resolve-AdbPath $cfg.adbPath

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="发送到手机"
        Width="370" SizeToContent="Height"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize">
    <Border Margin="12" CornerRadius="14" Background="#F51C1E26" BorderBrush="#33FFFFFF" BorderThickness="1">
        <Border.Effect>
            <DropShadowEffect BlurRadius="22" ShadowDepth="4" Direction="270" Color="#000000" Opacity="0.45"/>
        </Border.Effect>
        <Grid Margin="18,15,18,16">
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
            </Grid.RowDefinitions>

            <!-- Header -->
            <Grid Grid.Row="0" Margin="0,0,0,12">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                    <Border Width="26" Height="26" CornerRadius="8" Background="#263B82F6" Margin="0,0,9,0">
                        <TextBlock Text="&#xE8EA;" FontFamily="Segoe MDL2 Assets" FontSize="13" Foreground="#60A5FA"
                                   HorizontalAlignment="Center" VerticalAlignment="Center"/>
                    </Border>
                    <TextBlock x:Name="TitleText" Text="发送到手机" FontFamily="Microsoft YaHei UI" FontSize="14"
                               FontWeight="SemiBold" Foreground="#F3F4F6" VerticalAlignment="Center"/>
                    <Border x:Name="BadgeBorder" CornerRadius="6" Background="#2222C55E" Padding="7,2,7,2" Margin="8,0,0,0" VerticalAlignment="Center">
                        <TextBlock x:Name="BadgeText" Text="连接中..." FontFamily="Microsoft YaHei UI" FontSize="10.5" Foreground="#4ADE80"/>
                    </Border>
                </StackPanel>
                <Button x:Name="CloseBtn" Grid.Column="2" Content="&#x2715;" Width="24" Height="24"
                        Background="Transparent" BorderThickness="0" Foreground="#9CA3AF" FontSize="12"
                        Cursor="Hand" VerticalAlignment="Center" HorizontalAlignment="Right">
                    <Button.Template>
                        <ControlTemplate TargetType="Button">
                            <Border x:Name="bd" CornerRadius="6" Background="Transparent">
                                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                            </Border>
                            <ControlTemplate.Triggers>
                                <Trigger Property="IsMouseOver" Value="True">
                                    <Setter TargetName="bd" Property="Background" Value="#26FFFFFF"/>
                                    <Setter Property="Foreground" Value="#FFFFFF"/>
                                </Trigger>
                            </ControlTemplate.Triggers>
                        </ControlTemplate>
                    </Button.Template>
                </Button>
            </Grid>

            <!-- Current File -->
            <Grid Grid.Row="1" Margin="0,0,0,8">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock x:Name="FileText" Grid.Column="0" Text="正在准备文件..."
                           FontFamily="Microsoft YaHei UI" FontSize="12.5" Foreground="#E5E7EB"
                           TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
                <TextBlock x:Name="PercentText" Grid.Column="1" Text="0%" Margin="10,0,0,0"
                           FontFamily="Segoe UI" FontSize="12.5" FontWeight="SemiBold" Foreground="#60A5FA"
                           VerticalAlignment="Center"/>
            </Grid>

            <!-- Progress Bar -->
            <Border Grid.Row="2" Height="7" CornerRadius="3.5" Background="#22FFFFFF" ClipToBounds="True" Margin="0,0,0,10">
                <Border x:Name="ProgressFill" HorizontalAlignment="Left" Width="0" CornerRadius="3.5">
                    <Border.Background>
                        <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                            <GradientStop Color="#3B82F6" Offset="0"/>
                            <GradientStop Color="#38BDF8" Offset="1"/>
                        </LinearGradientBrush>
                    </Border.Background>
                </Border>
            </Border>

            <!-- Footer -->
            <Grid Grid.Row="3">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock x:Name="SubText" Grid.Column="0" Text="$remoteDir"
                           FontFamily="Microsoft YaHei UI" FontSize="11" Foreground="#9CA3AF"
                           TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
                <TextBlock x:Name="CountText" Grid.Column="1" Text="" Margin="8,0,0,0"
                           FontFamily="Microsoft YaHei UI" FontSize="11" Foreground="#9CA3AF"
                           VerticalAlignment="Center"/>
            </Grid>
        </Grid>
    </Border>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$win = [Windows.Markup.XamlReader]::Load($reader)

$TitleText    = $win.FindName("TitleText")
$BadgeBorder  = $win.FindName("BadgeBorder")
$BadgeText    = $win.FindName("BadgeText")
$CloseBtn     = $win.FindName("CloseBtn")
$FileText     = $win.FindName("FileText")
$PercentText  = $win.FindName("PercentText")
$ProgressFill = $win.FindName("ProgressFill")
$SubText      = $win.FindName("SubText")
$CountText    = $win.FindName("CountText")

$workArea = [System.Windows.SystemParameters]::WorkArea
$win.Left = $workArea.Right - $win.Width - 12
$win.Top  = $workArea.Bottom - 160

$win.Add_MouseLeftButtonDown({ try { $win.DragMove() } catch {} })

$sync = [hashtable]::Synchronized(@{
    Cancelled   = $false
    CurrentProc = $null
    Failed      = $false
})

$CloseBtn.Add_Click({
    $sync.Cancelled = $true
    try {
        if ($sync.CurrentProc -and -not $sync.CurrentProc.HasExited) {
            $sync.CurrentProc.Kill()
        }
    } catch {}
    $win.Close()
})

$updateUI = {
    param([string]$file, [double]$pct, [string]$sub, [string]$count, [string]$badge, [string]$state)
    $win.Dispatcher.Invoke([Action]{
        if ($file)  { $FileText.Text = $file }
        if ($sub)   { $SubText.Text = $sub }
        if ($null -ne $count) { $CountText.Text = $count }
        if ($badge) { $BadgeText.Text = $badge }
        if ($pct -ge 0) {
            $clamped = [math]::Max(0, [math]::Min(100, $pct))
            $PercentText.Text = "$([math]::Round($clamped))%"
            $ProgressFill.Width = 310.0 * ($clamped / 100.0)
        }
        if ($state -eq "ok") {
            $TitleText.Text = "发送完成"
            $PercentText.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#4ADE80")
            $BadgeBorder.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#2622C55E")
            $BadgeText.Foreground   = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#4ADE80")
            $ProgressFill.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#22C55E")
        } elseif ($state -eq "err") {
            $TitleText.Text = "发送失败"
            $PercentText.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F87171")
            $BadgeBorder.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#26EF4444")
            $BadgeText.Foreground   = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F87171")
            $ProgressFill.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#EF4444")
        }
    })
}

$rs = [runspacefactory]::CreateRunspace()
$rs.Open()
$ps = [powershell]::Create()
$ps.Runspace = $rs

$null = $ps.AddScript({
    param($Paths, $adb, $ipFile, $logFile, $soundFile, $targetUsbSerial, $remoteDir, $maxLogBytes, $keepLogBytes, $sync, $updateUI, $win)

    function Write-SendLog($msg) {
        try {
            if (Test-Path $logFile) {
                $fi = Get-Item $logFile -ErrorAction SilentlyContinue
                if ($fi -and $fi.Length -gt $maxLogBytes) {
                    $bytes = [System.IO.File]::ReadAllBytes($logFile)
                    $start = $bytes.Length - $keepLogBytes
                    $trimmed = New-Object byte[] $keepLogBytes
                    [System.Array]::Copy($bytes, $start, $trimmed, 0, $keepLogBytes)
                    [System.IO.File]::WriteAllBytes($logFile, $trimmed)
                }
            }
            "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $msg" | Out-File $logFile -Append -Encoding utf8
        } catch {}
    }

    function Format-Size([long]$bytes) {
        if ($bytes -ge 1GB) { return "{0:N2} GB" -f ($bytes / 1GB) }
        if ($bytes -ge 1MB) { return "{0:N2} MB" -f ($bytes / 1MB) }
        if ($bytes -ge 1KB) { return "{0:N1} KB" -f ($bytes / 1KB) }
        return "$bytes B"
    }

    if (-not $Paths -or $Paths.Count -eq 0) {
        & $updateUI "未收到文件，请通过右键“发送到”调用" 0 "无待传文件" "" "提示" "err"
        $sync.Failed = $true
        return
    }
    if (-not $adb) {
        & $updateUI "未找到 adb.exe，请检查 Platform-Tools 或 config.json" 0 "缺少 ADB" "" "未找到" "err"
        $sync.Failed = $true
        return
    }

    $savedIp = ""
    if (Test-Path $ipFile) {
        $savedIp = (Get-Content $ipFile -Raw -ErrorAction SilentlyContinue).Trim()
    }
    $serial = $null
    $lines = & $adb devices 2>$null
    $devs = @()
    foreach ($line in $lines) {
        if ($line -match '^(\S+)\s+device$') { $devs += $Matches[1] }
        elseif ($line -match '^(\S+:\d+)\s+offline$') { & $adb disconnect $Matches[1] 2>$null | Out-Null }
    }
    $usb = if ($targetUsbSerial) {
        $devs | Where-Object { $_ -eq $targetUsbSerial } | Select-Object -First 1
    } else {
        $devs | Where-Object { $_ -notmatch ':' } | Select-Object -First 1
    }
    if ($usb) {
        $serial = $usb
    } elseif ($savedIp) {
        $wifi = $devs | Where-Object { $_ -eq "${savedIp}:5555" } | Select-Object -First 1
        if ($wifi) {
            $serial = $wifi
        } else {
            & $updateUI "正在连接手机无线 ADB..." 5 "${savedIp}:5555" "" "重连中" ""
            & $adb connect "${savedIp}:5555" 2>$null | Out-Null
            $lines2 = & $adb devices 2>$null
            foreach ($line in $lines2) {
                if ($line -match '^(\S+)\s+device$' -and $Matches[1] -eq "${savedIp}:5555") {
                    $serial = $Matches[1]
                    break
                }
            }
        }
    } else {
        $serial = $devs | Where-Object { $_ -match ':' } | Select-Object -First 1
    }

    if (-not $serial) {
        & $updateUI "无法连接到手机，请检查 Wi-Fi 或插线重试" 0 "未检测到设备" "" "未连接" "err"
        Write-SendLog "Connect failed for $($Paths.Count) item(s)"
        $sync.Failed = $true
        return
    }

    $badge = if ($serial -match ':') { "无线 ADB" } else { "USB 直连" }
    & $updateUI "正在统计待发送文件..." 2 $remoteDir "" $badge ""

    $tasks = New-Object System.Collections.Generic.List[object]
    $dirsToMake = New-Object System.Collections.Generic.HashSet[string]
    $scanTargets = New-Object System.Collections.Generic.List[string]
    [long]$grandTotalBytes = 0

    $null = $dirsToMake.Add($remoteDir)
    foreach ($p in $Paths) {
        if (-not (Test-Path -LiteralPath $p)) { continue }
        $item = Get-Item -LiteralPath $p
        $destRoot = "$remoteDir/$($item.Name)"
        $scanTargets.Add($destRoot)
        if ($item.PSIsContainer) {
            $null = $dirsToMake.Add($destRoot)
            $subDirs = @(Get-ChildItem -LiteralPath $p -Recurse -Directory -ErrorAction SilentlyContinue)
            foreach ($sd in $subDirs) {
                $relDir = $sd.FullName.Substring($item.FullName.Length).TrimStart('\') -replace '\\', '/'
                $null = $dirsToMake.Add("$destRoot/$relDir")
            }
            $subFiles = @(Get-ChildItem -LiteralPath $p -Recurse -File -ErrorAction SilentlyContinue)
            foreach ($sf in $subFiles) {
                $relFile = $sf.FullName.Substring($item.FullName.Length).TrimStart('\') -replace '\\', '/'
                $tasks.Add([PSCustomObject]@{ Local = $sf.FullName; Remote = "$destRoot/$relFile"; Name = $sf.Name; Size = [long]$sf.Length })
                $grandTotalBytes += $sf.Length
            }
        } else {
            $tasks.Add([PSCustomObject]@{ Local = $item.FullName; Remote = $destRoot; Name = $item.Name; Size = [long]$item.Length })
            $grandTotalBytes += $item.Length
        }
    }

    if ($tasks.Count -eq 0) {
        & $updateUI "所选文件夹为空，无文件可发送" 0 $remoteDir "" $badge "err"
        $sync.Failed = $true
        return
    }

    foreach ($d in $dirsToMake) {
        $esc = $d -replace "'", "'\''"
        & $adb -s $serial shell "mkdir -p '$esc'" 2>$null | Out-Null
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    [long]$sentBytes = 0
    $okFiles = 0
    $failFiles = 0

    for ($i = 0; $i -lt $tasks.Count; $i++) {
        if ($sync.Cancelled) { break }
        $t = $tasks[$i]
        $idxText = "$($i + 1) / $($tasks.Count)"
        $basePct = if ($grandTotalBytes -gt 0) { ($sentBytes * 100.0) / $grandTotalBytes } else { ($i * 100.0) / $tasks.Count }
        & $updateUI "$($t.Name) ($(Format-Size $t.Size))" $basePct $remoteDir $idxText $badge ""

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $adb
        $psi.Arguments = "-s $serial push `"$($t.Local)`" `"$($t.Remote)`""
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8

        $proc = [System.Diagnostics.Process]::Start($psi)
        $sync.CurrentProc = $proc

        $sb = New-Object System.Text.StringBuilder
        $sr = $proc.StandardOutput
        while (-not $sr.EndOfStream) {
            $ch = $sr.Read()
            if ($ch -lt 0) { break }
            if ($ch -eq 13 -or $ch -eq 10) {
                $chunk = $sb.ToString()
                $sb.Clear() | Out-Null
                if ($chunk -match '\[\s*(\d+)%\]') {
                    $filePct = [double]$Matches[1]
                    $overall = if ($grandTotalBytes -gt 0) {
                        (($sentBytes + ($t.Size * ($filePct / 100.0))) * 100.0) / $grandTotalBytes
                    } else {
                        (($i + ($filePct / 100.0)) * 100.0) / $tasks.Count
                    }
                    & $updateUI "$($t.Name) ($(Format-Size $t.Size))" $overall $remoteDir $idxText $badge ""
                }
            } else {
                $sb.Append([char]$ch) | Out-Null
            }
        }
        $proc.WaitForExit()
        $exitCode = $proc.ExitCode
        $sync.CurrentProc = $null
        try { $proc.Dispose() } catch {}

        if ($sync.Cancelled) { break }
        if ($exitCode -eq 0) {
            $okFiles++
            $sentBytes += $t.Size
            $afterPct = if ($grandTotalBytes -gt 0) { ($sentBytes * 100.0) / $grandTotalBytes } else { (($i + 1) * 100.0) / $tasks.Count }
            & $updateUI "$($t.Name) ($(Format-Size $t.Size))" $afterPct $remoteDir $idxText $badge ""
        } else {
            $failFiles++
            Write-SendLog "FAIL [$serial] $($t.Name) exit=$exitCode"
        }
    }

    if ($sync.Cancelled) {
        Write-SendLog "Cancelled by user"
        return
    }

    foreach ($st in $scanTargets) {
        $esc = $st -replace "'", "'\''"
        & $adb -s $serial shell "content call --uri content://media --method scan_file --arg '$esc'" 2>$null | Out-Null
    }

    $sw.Stop()
    $elapsed = [math]::Max(0.1, [math]::Round($sw.Elapsed.TotalSeconds, 1))

    if ($failFiles -eq 0) {
        $speed = if ($sw.Elapsed.TotalSeconds -gt 0.05) { Format-Size ([long]($sentBytes / $sw.Elapsed.TotalSeconds)) + "/s" } else { "瞬传" }
        & $updateUI "已发送 $okFiles 个文件 · $(Format-Size $sentBytes)" 100 "已存至 $remoteDir" "${elapsed}s · $speed" $badge "ok"
        Write-SendLog "OK [$serial] $okFiles file(s) ($(Format-Size $sentBytes)) in ${elapsed}s"
        if ($soundFile -and (Test-Path $soundFile)) {
            try {
                $sp = New-Object System.Media.SoundPlayer $soundFile
                $sp.Play()
            } catch {}
        }
        Start-Sleep -Milliseconds 2500
        $win.Dispatcher.Invoke([Action]{ try { $win.Close() } catch {} })
    } else {
        & $updateUI "成功 $okFiles 个，失败 $failFiles 个，请检查空间或 Wi-Fi" 100 "点击右上角关闭" "" "部分失败" "err"
        $sync.Failed = $true
    }
}).AddArgument($Paths).AddArgument($adb).AddArgument($ipFile).AddArgument($logFile).AddArgument($soundFile).AddArgument($targetUsbSerial).AddArgument($remoteDir).AddArgument($maxLogBytes).AddArgument($keepLogBytes).AddArgument($sync).AddArgument($updateUI).AddArgument($win)

$async = $ps.BeginInvoke()
$null = $win.ShowDialog()
try { $ps.EndInvoke($async) } catch {}
$ps.Dispose()
$rs.Close()
$rs.Dispose()