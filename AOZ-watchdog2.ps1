$instances = @(
    @{
        Name = "Pie64_6"
        File = "C:\Program Files\BlueStacks_nxt\HD-Player.exe"
        Args = '--instance Pie64_6'
    },
    @{
        Name = "Pie64_7"
        File = "C:\Program Files\BlueStacks_nxt\HD-Player.exe"
        Args = '--instance Pie64_7'
    },
    @{
        Name = "Pie64"
        File = "C:\Program Files\BlueStacks_nxt\HD-Player.exe"
        Args = '--instance Pie64'
    },
    @{
        Name = "Pie64_1"
        File = "C:\Program Files\BlueStacks_nxt\HD-Player.exe"
        Args = '--instance Pie64_1'
    },
    @{
        Name = "Pie64_8"
        File = "C:\Program Files\BlueStacks_nxt\HD-Player.exe"
        Args = '--instance Pie64_8'
    },
    @{
        Name = "Pie64_9"
        File = "C:\Program Files\BlueStacks_nxt\HD-Player.exe"
        Args = '--instance Pie64_9'
    }
)

$pollSeconds = 10
$launchSpacing = 20
$startupGrace = 120
$retrySeconds = 120
$failureLimit = 3
$logPath = 'C:\BlueStacks\Watchdog\watchdog.log'
$state = @{}
$script:nextAction = [datetime]::MinValue

function Write-Log([string]$Message) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message"
    Write-Host $line
    try { Add-Content -LiteralPath $logPath -Value $line -ErrorAction Stop }
    catch { Write-Warning $_.Exception.Message }
}

if (-not ('Watchdog.WindowProbe' -as [type])) {
    Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Watchdog {
    public static class WindowProbe {
        [DllImport("user32.dll")]
        static extern bool IsHungAppWindow(IntPtr window);
        [DllImport("user32.dll", SetLastError=true)]
        static extern IntPtr SendMessageTimeoutW(IntPtr window, uint msg,
            IntPtr w, IntPtr l, uint flags, uint timeout, out IntPtr result);

        public static string Check(IntPtr window) {
            if (window == IntPtr.Zero) return "No main window";
            if (IsHungAppWindow(window)) return "Windows reports a hang";
            IntPtr result;
            // WM_NULL with SMTO_ABORTIFHUNG. No clicks or focus changes.
            if (SendMessageTimeoutW(window, 0, IntPtr.Zero, IntPtr.Zero,
                2, 3000, out result) != IntPtr.Zero) return "OK";
            int error = Marshal.GetLastWin32Error();
            if (error == 0 || error == 1460) return "Window probe timed out";
            throw new System.ComponentModel.Win32Exception(error);
        }
    }
}
'@
}

$unknownPlayers = @{}
function Get-PlayerInventory {
    $seen = @{}
    foreach ($row in (Get-CimInstance Win32_Process -Filter "Name = 'HD-Player.exe'" -ErrorAction Stop)) {
        if (!$row.CommandLine -or $row.CommandLine -notmatch '(?:^|\s)"?--instance"?(?:\s+|=)(?:"([^"]+)"|([^"\s]+))(?=\s|$)') {
            # A missing command line must not cancel checks for other players.
            # Trust a previous observation only for the same process lifetime.
            $name = $null
            foreach ($candidate in $state.Keys) {
                $known = $state[$candidate]
                if ($row.CreationDate -and $known.Started -and $known.PlayerId -eq $row.ProcessId -and
                    [math]::Abs(($known.Started - $row.CreationDate).TotalMilliseconds) -le 1) {
                    $name = $candidate
                    break
                }
            }
            if (!$name) {
                $identity = "$($row.ProcessId)/$($row.CreationDate)"
                $seen[$identity] = $true
                if (!$unknownPlayers.ContainsKey($identity)) {
                    $reason = if ($row.CommandLine) { 'unrecognized arguments' } else { 'command line unavailable' }
                    Write-Log "Ignoring unidentified HD-Player PID $($row.ProcessId) ($reason). Continuing scan."
                }
                $unknownPlayers[$identity] = $true
                continue
            }
        }
        else {
            $name = $Matches[1]
            if (!$name) { $name = $Matches[2] }
        }
        [pscustomobject]@{ Name = $name; Id = $row.ProcessId; Created = $row.CreationDate }
    }
    foreach ($identity in @($unknownPlayers.Keys)) {
        if (!$seen.ContainsKey($identity)) { $unknownPlayers.Remove($identity) }
    }
}

function Get-WindowStatus($Process) {
    $Process.Refresh()
    [Watchdog.WindowProbe]::Check($Process.MainWindowHandle)
}

function Update-Player($Instance, $Players) {
    $name = $Instance.Name
    if (!$state.ContainsKey($name)) {
        $state[$name] = @{ Key = ''; Failures = 0; Retry = [datetime]::MinValue }
    }
    $entry = $state[$name]
    $now = Get-Date
    $found = @($Players | Where-Object { $_.Name -eq $name })
    if ($found.Count -gt 1) {
        $entry.Failures = 0
        Write-Log "$name has multiple processes. Skipping."
        return
    }
    if (!$found.Count) {
        $entry.Failures = 0
        if ($now -lt $entry.Retry -or $now -lt $script:nextAction) { return }
        # Avoid repeated launches when a player hands off to an unreadable process.
        if (!$unknownPlayers.Count) { $entry.Unconfirmed = $false }
        if ($entry.Unconfirmed) { return }
        $entry.Retry = $now.AddSeconds($retrySeconds)
        $script:nextAction = $now.AddSeconds($launchSpacing)
        Write-Log "Starting missing instance $name."
        $launched = Start-Process -FilePath $Instance.File -ArgumentList $Instance.Args -WorkingDirectory (Split-Path $Instance.File) -PassThru -ErrorAction Stop
        $entry.Unconfirmed = $true
        if ($launched) {
            try {
                $entry.Started = $null
                $entry.PlayerId = $launched.Id
                $entry.Started = $launched.StartTime
                Write-Log "Launched $name PID $($launched.Id)."
            }
            finally { $launched.Dispose() }
        }
        return
    }

    $row = $found[0]
    $player = Get-Process -Id $row.Id -ErrorAction Stop
    try {
        # Acquire a handle before validating identity and retain it through recovery.
        $null = $player.Handle
        $started = $player.StartTime
        if ($player.Path -ne $Instance.File -or !$row.Created -or
            [math]::Abs(($started - $row.Created).TotalMilliseconds) -gt 1) {
            throw "Process identity could not be verified for PID $($row.Id)."
        }
        $entry.Unconfirmed = $false
        $entry.PlayerId = $row.Id
        $entry.Started = $started
        $key = "$($row.Id)/$($started.Ticks)"
        if ($entry.Key -ne $key) {
            $entry.Key = $key
            $entry.Failures = 0
            Write-Log "Tracking $name PID $($row.Id)."
        }
        if ($now -lt $started.AddSeconds($startupGrace)) { return }
        $status = Get-WindowStatus $player
        if ($status -eq 'OK') {
            if ($entry.Failures) { Write-Log "$name responding again." }
            $entry.Failures = 0
            return
        }
        $entry.Failures++
        Write-Log "$name PID $($row.Id) failed check $($entry.Failures) of $failureLimit. $status."
        if ($entry.Failures -lt $failureLimit -or $now -lt $script:nextAction) { return }

        # Recheck before stopping. Only one recovery at a time during a shared stall.
        if ($player.HasExited -or (Get-WindowStatus $player) -eq 'OK') {
            $entry.Failures = 0
            return
        }
        Write-Log "Force closing $name PID $($row.Id)."
        $player.Kill()
        $entry.Failures = 0
        $entry.Retry = (Get-Date).AddSeconds(5)
        $script:nextAction = $entry.Retry
        # The next inventory must confirm exit before relaunch.
    }
    finally { $player.Dispose() }
}

function Invoke-WatchdogScan {
    try { $players = @(Get-PlayerInventory) }
    catch {
        foreach ($entry in $state.Values) { $entry.Failures = 0 }
        Write-Log "Skipping scan. $($_.Exception.Message)"
        return
    }
    # Relaunch missing players before stopping another stalled player.
    $activeNames = @($players | ForEach-Object { $_.Name })
    $ordered = $instances | Sort-Object -Property @{ Expression = { [int]($activeNames -contains $_.Name) } }, @{ Expression = { [array]::IndexOf($instances, $_) } }
    foreach ($instance in $ordered) {
        try { Update-Player $instance $players }
        catch {
            if ($state.ContainsKey($instance.Name)) { $state[$instance.Name].Failures = 0 }
            Write-Log "$($instance.Name) error. $($_.Exception.Message)"
        }
    }
}

$mutex = [Threading.Mutex]::new($false, 'Local\AgeOfOriginsWatchdog')
$owned = $false
try {
    try { $owned = $mutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $owned = $true }
    if (!$owned) { throw 'Another watchdog is already running.' }
    New-Item -ItemType Directory -Force -Path (Split-Path $logPath) -ErrorAction Stop | Out-Null
    Write-Log 'Watchdog started. Monitoring six instances.'
    while ($true) {
        Invoke-WatchdogScan
        Start-Sleep -Seconds $pollSeconds
    }
}
finally {
    if ($owned) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
