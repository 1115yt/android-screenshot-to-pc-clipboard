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
    saveDir         = Join-Path $workDir "screenshots"
    maxKeep         = 100
    adbPath         = ""
    soundFile       = ""
    pollIntervalSec = 0.2
    watchDirs       = @("/sdcard/DCIM/Screenshots", "/sdcard/Pictures/Screenshots")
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
        if ($json.watchDirs -and $json.watchDirs.Count -gt 0) { $cfg.watchDirs = @($json.watchDirs) }
    } catch {}
}

$saveDir = $cfg.saveDir
$maxKeep = $cfg.maxKeep
New-Item -ItemType Directory -Force -Path $saveDir | Out-Null

$ipFile  = Join-Path $workDir "phone_ip.txt"
$logFile = Join-Path $workDir "watcher.log"
$pidFile = Join-Path $workDir "watcher.pid"
$PID | Out-File $pidFile -Encoding ascii -Force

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
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') ERROR: adb.exe not found. Install Android platform-tools or set adbPath in config.json." | Out-File $logFile -Encoding utf8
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

# Build persistent phone-side O(1) directory mtime watcher for all configured directories
$initParts = @()
$loopParts = @()
for ($i = 0; $i -lt $cfg.watchDirs.Count; $i++) {
    $d = $cfg.watchDirs[$i]
    $initParts += "d$i=$d; p$i=`$(stat -c %y `$d$i 2>/dev/null | tr -d ' ')"
    $loopParts += "c$i=`$(stat -c %y `$d$i 2>/dev/null | tr -d ' '); if [ x`$c$i != x ] && [ x`$c$i != x`$p$i ]; then p$i=`$c$i; f=`$(ls -1 `$d$i 2>/dev/null | grep '^Screenshot_' | sort -r | head -n 1); [ x`$f != x ] && echo `$d$i/`$f; fi"
}
$pollSec = $cfg.pollIntervalSec.ToString([System.Globalization.CultureInfo]::InvariantCulture)
$remoteCmd = ($initParts -join "; ") + "; while true; do " + ($loopParts -join "; ") + "; sleep $pollSec; done"

$lastCopied = ""
"$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') Watcher started (PID $PID, dirs=$($cfg.watchDirs.Count), keep=$maxKeep)" | Out-File $logFile -Encoding utf8

try {
    while ($true) {
        $devices = @(Get-OnlineDevices)

        if ($devices.Count -eq 0) {
            if (Test-Path $ipFile) {
                $savedIp = (Get-Content $ipFile -Raw).Trim()
                if ($savedIp) {
                    & $adb connect "${savedIp}:5555" 2>$null | Out-Null
                }
            }
            Start-Sleep -Seconds 3
            continue
        }

        $usbDev  = $devices | Where-Object { $_ -notmatch ':' } | Select-Object -First 1
        $wifiDev = $devices | Where-Object { $_ -match ':' } | Select-Object -First 1
        $serial  = if ($usbDev) { $usbDev } else { $wifiDev }

        # Refresh saved Wi-Fi IP whenever USB is connected
        if ($usbDev) {
            try {
                $ipOut = & $adb -s $usbDev shell "ip -f inet addr show wlan0" 2>$null | Out-String
                if ($ipOut -match 'inet\s+(\d+\.\d+\.\d+\.\d+)/') {
                    $Matches[1] | Out-File $ipFile -Encoding ascii -NoNewline
                }
            } catch {}
        }

        "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') Listening on [$serial]" | Out-File $logFile -Append -Encoding utf8

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $adb
        $psi.Arguments = "-s $serial shell `"$remoteCmd`""
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true

        $proc = [System.Diagnostics.Process]::Start($psi)

        while (-not $proc.StandardOutput.EndOfStream) {
            $remotePath = $proc.StandardOutput.ReadLine()
            if (-not $remotePath) { continue }
            $remotePath = $remotePath.Trim()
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
                    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') Copied [$serial] $name" | Out-File $logFile -Append -Encoding utf8
                } catch {
                    Start-Sleep -Milliseconds 150
                    & $adb -s $serial pull $remotePath $localPath 2>$null | Out-Null
                    try {
                        Set-ClipboardFromFile $localPath
                        if ($soundPlayer) { $soundPlayer.Play() }
                        Trim-SavedScreenshots
                        "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') Copied(retry) [$serial] $name" | Out-File $logFile -Append -Encoding utf8
                    } catch {
                        "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') Error: $($_.Exception.Message)" | Out-File $logFile -Append -Encoding utf8
                    }
                }
            }
        }

        try { $proc.Dispose() } catch {}
        Start-Sleep -Seconds 1
    }
} finally {
    $mutex.ReleaseMutex() | Out-Null
    $mutex.Dispose()
}
