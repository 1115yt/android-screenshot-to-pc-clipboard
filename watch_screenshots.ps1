$ErrorActionPreference = "Continue"

# Single-instance guard
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, "Local\AndroidScreenshotToClipboardWatcher", [ref]$createdNew)
if (-not $createdNew) {
    exit 0
}

$workDir = $PSScriptRoot
$configPath = Join-Path $workDir "config.json"

# Default configuration
$cfg = @{
    saveDir             = Join-Path $workDir "screenshots"
    maxKeep             = 100
    adbPath             = ""
    soundFile           = ""
    pollIntervalSec     = 0.2
    heartbeatTimeoutSec = 35
    targetUsbSerial     = ""
    watchDirs           = @("/sdcard/DCIM/Screenshots", "/sdcard/Pictures/Screenshots")
}

if (Test-Path $configPath) {
    try {
        $json = Get-Content $configPath -Raw -Encoding utf8 | ConvertFrom-Json
        if ($json.saveDir) {
            $cfg.saveDir = if ([System.IO.Path]::IsPathRooted($json.saveDir)) { $json.saveDir } else { [System.IO.Path]::GetFullPath((Join-Path $workDir $json.saveDir)) }
        }
        if ($null -ne $json.maxKeep -and [int]$json.maxKeep -ge 1) { $cfg.maxKeep = [int]$json.maxKeep }
        if ($json.adbPath) { $cfg.adbPath = [string]$json.adbPath }
        if ($json.soundFile) {
            $cfg.soundFile = if ([System.IO.Path]::IsPathRooted($json.soundFile)) { $json.soundFile } else { [System.IO.Path]::GetFullPath((Join-Path $workDir $json.soundFile)) }
        }
        if ($null -ne $json.pollIntervalSec -and [double]$json.pollIntervalSec -ge 0.05) { $cfg.pollIntervalSec = [double]$json.pollIntervalSec }
        if ($null -ne $json.heartbeatTimeoutSec -and [int]$json.heartbeatTimeoutSec -ge 20) { $cfg.heartbeatTimeoutSec = [int]$json.heartbeatTimeoutSec }
        if ($json.targetUsbSerial) { $cfg.targetUsbSerial = ([string]$json.targetUsbSerial).Trim() }
        if ($json.watchDirs -and $json.watchDirs.Count -gt 0) { $cfg.watchDirs = @($json.watchDirs) }
    } catch {}
}

$saveDir            = $cfg.saveDir
$maxKeep            = $cfg.maxKeep
$targetUsbSerial    = $cfg.targetUsbSerial
$heartbeatTimeoutMs = [int]$cfg.heartbeatTimeoutSec * 1000
$maxLogBytes        = 262144
$keepLogBytes       = 131072

New-Item -ItemType Directory -Force -Path $saveDir | Out-Null

$ipFile  = Join-Path $workDir "phone_ip.txt"
$logFile = Join-Path $workDir "watcher.log"
$pidFile = Join-Path $workDir "watcher.pid"
$PID | Out-File $pidFile -Encoding ascii -Force

function Write-Log($msg, [switch]$Reset) {
    try {
        if (-not $Reset -and (Test-Path $logFile)) {
            $fi = Get-Item $logFile -ErrorAction SilentlyContinue
            if ($fi -and $fi.Length -gt $maxLogBytes) {
                $bytes = [System.IO.File]::ReadAllBytes($logFile)
                $start = $bytes.Length - $keepLogBytes
                $trimmed = New-Object byte[] $keepLogBytes
                [System.Array]::Copy($bytes, $start, $trimmed, 0, $keepLogBytes)
                [System.IO.File]::WriteAllBytes($logFile, $trimmed)
            }
        }
        $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $msg"
        if ($Reset) {
            $line | Out-File $logFile -Encoding utf8
        } else {
            $line | Out-File $logFile -Append -Encoding utf8
        }
    } catch {}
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
if (-not $adb) {
    Write-Log "ERROR: adb.exe not found. Install Android platform-tools or set adbPath in config.json." -Reset
    exit 1
}

Add-Type -ReferencedAssemblies @("System.Windows.Forms", "System.Drawing") -TypeDefinition @"
using System;
using System.Drawing;
using System.IO;
using System.Threading;
using System.Windows.Forms;

public static class SafeClipboardHelper {
    public static void SetImageFromFile(string path) {
        Exception threadEx = null;
        Thread t = new Thread(() => {
            try {
                byte[] bytes = File.ReadAllBytes(path);
                using (MemoryStream ms = new MemoryStream(bytes))
                using (Image img = Image.FromStream(ms))
                using (Bitmap bmp = new Bitmap(img)) {
                    Clipboard.SetDataObject(bmp, true, 5, 50);
                }
            } catch (Exception ex) {
                threadEx = ex;
            }
        });
        t.SetApartmentState(ApartmentState.STA);
        t.IsBackground = true;
        t.Start();
        t.Join();
        if (threadEx != null) {
            throw threadEx;
        }
    }
}
"@

function Get-OnlineDevices {
    $lines = & $adb devices 2>$null
    $devs = @()
    foreach ($line in $lines) {
        if ($line -match '^(\S+)\s+device$') {
            $devs += $Matches[1]
        } elseif ($line -match '^(\S+:\d+)\s+offline$') {
            & $adb disconnect $Matches[1] 2>$null | Out-Null
        }
    }
    return $devs
}

function Set-ClipboardFromFile($path) {
    [SafeClipboardHelper]::SetImageFromFile($path)
}

function Trim-SavedScreenshots {
    $files = Get-ChildItem -Path $saveDir -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -match '^\.(jpg|jpeg|png|webp)$' } |
        Sort-Object LastWriteTime -Descending
    if ($files.Count -gt $maxKeep) {
        $files | Select-Object -Skip $maxKeep | Remove-Item -Force -ErrorAction SilentlyContinue
    }
}

$soundPlayer = $null
$soundPath = $cfg.soundFile
if (-not $soundPath -or -not (Test-Path $soundPath)) {
    $defaultWinSound = Join-Path $env:WINDIR "Media\Windows Notify Messaging.wav"
    if (Test-Path $defaultWinSound) { $soundPath = $defaultWinSound }
}
if ($soundPath -and (Test-Path $soundPath)) {
    $soundPlayer = New-Object System.Media.SoundPlayer $soundPath
    try { $soundPlayer.Load() } catch {}
}

# Build persistent phone-side O(1) directory mtime watcher with 15s heartbeat
$initParts = @()
$loopParts = @()
for ($i = 0; $i -lt $cfg.watchDirs.Count; $i++) {
    $d = $cfg.watchDirs[$i]
    $initParts += "d$i=$d; p$i=`$(stat -c %y `$d$i 2>/dev/null | tr -d ' ')"
    $loopParts += "c$i=`$(stat -c %y `$d$i 2>/dev/null | tr -d ' '); if [ x`$c$i != x ] && [ x`$c$i != x`$p$i ]; then p$i=`$c$i; f=`$(ls -1 `$d$i 2>/dev/null | grep '^Screenshot_' | sort -r | head -n 1); [ x`$f != x ] && echo `$d$i/`$f; fi"
}
$pollSec = $cfg.pollIntervalSec.ToString([System.Globalization.CultureInfo]::InvariantCulture)
$hbTicks = [math]::Max(1, [int][math]::Round(15.0 / $cfg.pollIntervalSec))
$remoteCmd = ($initParts -join "; ") + "; hb=0; while true; do " + ($loopParts -join "; ") + "; hb=`$((hb+1)); if [ `$hb -ge $hbTicks ]; then hb=0; echo __HB__; fi; sleep $pollSec; done"

$lastCopied = ""
$targetDesc = if ($targetUsbSerial) { $targetUsbSerial } else { "any" }
Write-Log "Watcher started (PID $PID, dirs=$($cfg.watchDirs.Count), target=$targetDesc, keep=$maxKeep)" -Reset

try {
    while ($true) {
        $savedIp = ""
        if (Test-Path $ipFile) {
            $savedIp = (Get-Content $ipFile -Raw -ErrorAction SilentlyContinue).Trim()
        }

        $devices = @(Get-OnlineDevices)
        $usbDev = if ($targetUsbSerial) {
            $devices | Where-Object { $_ -eq $targetUsbSerial } | Select-Object -First 1
        } else {
            $devices | Where-Object { $_ -notmatch ':' } | Select-Object -First 1
        }
        $wifiDev = if ($savedIp) {
            $devices | Where-Object { $_ -eq "${savedIp}:5555" } | Select-Object -First 1
        } else {
            $devices | Where-Object { $_ -match ':' } | Select-Object -First 1
        }
        $serial = if ($usbDev) { $usbDev } else { $wifiDev }

        if (-not $serial) {
            if ($savedIp) {
                & $adb connect "${savedIp}:5555" 2>$null | Out-Null
            }
            Start-Sleep -Seconds 3
            continue
        }

        # Refresh saved Wi-Fi IP whenever USB is connected and pre-connect wireless ADB
        if ($usbDev) {
            try {
                $ipOut = & $adb -s $usbDev shell "ip -f inet addr show wlan0" 2>$null | Out-String
                if ($ipOut -match 'inet\s+(\d+\.\d+\.\d+\.\d+)/') {
                    $newIp = $Matches[1]
                    $newIp | Out-File $ipFile -Encoding ascii -NoNewline
                    if (-not ($devices -contains "${newIp}:5555")) {
                        & $adb connect "${newIp}:5555" 2>$null | Out-Null
                    }
                }
            } catch {}
        }

        Write-Log "Listening on [$serial]"

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $adb
        $psi.Arguments = "-s $serial shell `"$remoteCmd`""
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true

        $proc = [System.Diagnostics.Process]::Start($psi)

        while ($true) {
            $readTask = $proc.StandardOutput.ReadLineAsync()
            if (-not $readTask.Wait($heartbeatTimeoutMs)) {
                Write-Log "Heartbeat timeout on [$serial] (${heartbeatTimeoutMs}ms), reconnecting"
                try { if (-not $proc.HasExited) { $proc.Kill() } } catch {}
                if ($serial -match ':') {
                    & $adb disconnect $serial 2>$null | Out-Null
                }
                break
            }

            $remotePath = $readTask.Result
            if ($null -eq $remotePath) { break }
            $remotePath = $remotePath.Trim()
            if ((-not $remotePath) -or ($remotePath -eq "__HB__")) { continue }

            $name = [System.IO.Path]::GetFileName($remotePath)

            if ((-not $name) -or ($name -like ".*") -or ($name -notmatch '\.(jpg|jpeg|png|webp)$')) {
                continue
            }
            if ($remotePath -eq $lastCopied) {
                continue
            }

            $lastCopied = $remotePath
            $localPath = Join-Path $saveDir $name

            & $adb -s $serial pull $remotePath $localPath 2>$null | Out-Null
            if (Test-Path $localPath) {
                try {
                    Set-ClipboardFromFile $localPath
                    if ($soundPlayer) { $soundPlayer.Play() }
                    Trim-SavedScreenshots
                    Write-Log "Copied [$serial] $name"
                } catch {
                    Start-Sleep -Milliseconds 150
                    & $adb -s $serial pull $remotePath $localPath 2>$null | Out-Null
                    try {
                        Set-ClipboardFromFile $localPath
                        if ($soundPlayer) { $soundPlayer.Play() }
                        Trim-SavedScreenshots
                        Write-Log "Copied(retry) [$serial] $name"
                    } catch {
                        Write-Log "Error: $($_.Exception.Message)"
                    }
                }
            }
        }

        try { if (-not $proc.HasExited) { $proc.Kill() } } catch {}
        try { $proc.Dispose() } catch {}
        Start-Sleep -Seconds 1
    }
} finally {
    $mutex.ReleaseMutex() | Out-Null
    $mutex.Dispose()
}
