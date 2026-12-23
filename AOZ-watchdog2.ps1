# Watchdog 2.06
# Increment by 0.01 per release. Reserve 2.10 for verified freeze recovery.
param([switch]$MonitorOnly, [switch]$LearnLoader)
$watchdogVersion = '2.06'
$script:nextReport = [datetime]::MinValue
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
$startupGrace = 15
$retrySeconds = 120
# One full scan interval between failures, then an immediate final recheck.
$failureLimit = 2
$logPath = 'C:\BlueStacks\Watchdog\watchdog.log'
$state = @{}
$script:nextAction = [datetime]::MinValue

function Write-Log([string]$Message) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message"
    Write-Host $line
    try { Add-Content -LiteralPath $logPath -Value $line -ErrorAction Stop }
    catch { Write-Warning $_.Exception.Message }
}

if (-not ('Watchdog.WindowProbe204' -as [type])) {
    Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Watchdog {
    public static class WindowProbe204 {
        [DllImport("kernel32.dll", SetLastError=true)]
        static extern Microsoft.Win32.SafeHandles.SafeProcessHandle OpenProcess(
            uint access, bool inherit, int pid);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern bool QueryFullProcessImageName(
            Microsoft.Win32.SafeHandles.SafeProcessHandle handle, uint flags,
            System.Text.StringBuilder path, ref int size);

        public static Microsoft.Win32.SafeHandles.SafeProcessHandle Pin(int pid) {
            // PROCESS_QUERY_LIMITED_INFORMATION keeps the PID bound during verification.
            var handle = OpenProcess(0x1000, false, pid);
            if (handle.IsInvalid) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            return handle;
        }
        public static string Image(Microsoft.Win32.SafeHandles.SafeProcessHandle handle) {
            int size = 32768;
            var path = new System.Text.StringBuilder(size);
            if (!QueryFullProcessImageName(handle, 0, path, ref size))
                throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            return path.ToString();
        }

        [DllImport("user32.dll")]
        static extern bool IsHungAppWindow(IntPtr window);
        [DllImport("user32.dll", SetLastError=true)]
        static extern IntPtr SendMessageTimeoutW(IntPtr window, uint msg,
            IntPtr w, IntPtr l, uint flags, uint timeout, out IntPtr result);

        delegate bool Callback(IntPtr hwnd, IntPtr data);
        [DllImport("user32.dll", SetLastError=true)]
        static extern bool EnumWindows(Callback callback, IntPtr data);
        [DllImport("user32.dll")]
        static extern bool IsWindowVisible(IntPtr hwnd);
        [DllImport("user32.dll")]
        static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);

        public static string Check(uint pid, IntPtr main) {
            // A visible player window can have a different UI thread from the main window.
            string failure = null;
            int count = 0;
            bool complete = EnumWindows(delegate(IntPtr hwnd, IntPtr data) {
                uint owner;
                GetWindowThreadProcessId(hwnd, out owner);
                if (owner != pid || !IsWindowVisible(hwnd)) return true;
                count++;
                if (IsHungAppWindow(hwnd)) {
                    failure = "Windows reports hung window " + hwnd;
                    return false;
                }
                return true;
            }, IntPtr.Zero);
            if (failure != null) return failure;
            if (!complete) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            if (main == IntPtr.Zero && count > 0) return "OK";
            return Ping(main);
        }

        static string Ping(IntPtr window) {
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

$titleMap = @{}
# Only compare with a user-confirmed stuck loader. Never classify idle apps by inactivity.
if (-not ('Watchdog.Loader206' -as [type])) {
    Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Watchdog {
    public static class Loader206 {
        [StructLayout(LayoutKind.Sequential)] struct Point { public int x,y; }
        [StructLayout(LayoutKind.Sequential)] struct Rect { public int left,top,right,bottom; }
        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr w,out Rect r);
        [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr w,ref Point p);
        [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point p);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w,out int id);
        [DllImport("user32.dll")] static extern bool IsIconic(IntPtr w);
        [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr w);
        [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr w,IntPtr dc);
        [DllImport("gdi32.dll")] static extern uint GetPixel(IntPtr dc,int x,int y);

        public static int[] Sample(IntPtr window,int pid) {
            Rect r;
            Point origin = new Point();
            if (window == IntPtr.Zero || IsIconic(window) || !GetClientRect(window,out r)
                || r.right < 100 || r.bottom < 100 || !ClientToScreen(window,ref origin)) return null;
            IntPtr dc = GetDC(IntPtr.Zero);
            if (dc == IntPtr.Zero) return null;
            try {
                int[] pixels = new int[120];
                for (int i=0; i<pixels.Length; i++) {
                    Point p = new Point();
                    p.x = origin.x + r.right*(10+7*(i%12))/100;
                    p.y = origin.y + r.bottom*(14+9*(i/12))/100;
                    int owner;
                    GetWindowThreadProcessId(WindowFromPoint(p),out owner);
                    if (owner != pid) return null;
                    uint color = GetPixel(dc,p.x,p.y);
                    if (color == 0xffffffff) return null;
                    pixels[i] = (int)color;
                }
                return pixels;
            } finally { ReleaseDC(IntPtr.Zero,dc); }
        }
        public static bool Matches(int[] a,int[] b) {
            if(a==null || b==null || a.Length!=120 || b.Length!=120) return false;
            int changed=0;
            for(int i=0;i<a.Length;i++) {
                for(int shift=0;shift<=16;shift+=8) {
                    if(Math.Abs(((a[i]>>shift)&255)-((b[i]>>shift)&255))>12) {
                        changed++;
                        break;
                    }
                }
            }
            return changed<=4;
        }
    }
}
'@
}
$loaderReference = $null
function Get-LoaderState($Player) {
    if (!$loaderReference) { return 'Disabled' }
    $sample = [Watchdog.Loader206]::Sample($Player.MainWindowHandle,$Player.Id)
    if (!$sample) { return 'Unavailable' }
    if ([Watchdog.Loader206]::Matches($loaderReference,$sample)) { return 'Loader' }
    return 'Different'
}

function Save-LoaderReference($Path) {
    Write-Host 'Within 8 seconds select the stuck BlueStacks loader. Keep it fully visible.'
    Start-Sleep -Seconds 8
    $front = [Watchdog.Loader206]::GetForegroundWindow()
    $target = Get-Process -Name HD-Player | Where-Object { $_.MainWindowHandle -eq $front } | Select-Object -First 1
    if (!$target) { throw 'Select a BlueStacks main window and try again.' }
    $first = [Watchdog.Loader206]::Sample($front,$target.Id)
    Start-Sleep -Seconds 3
    $last = [Watchdog.Loader206]::Sample($front,$target.Id)
    if (![Watchdog.Loader206]::Matches($first,$last) -or @($first | Sort-Object -Unique).Count -lt 6) {
        throw 'Cannot learn a clear, stable loader. Keep the entire window visible.'
    }
    if ((Read-Host "Confirm $($target.MainWindowTitle) is stuck at 1-5 percent. Type YES") -ne 'YES') { return }
    ConvertTo-Json -InputObject $last -Compress | Set-Content -LiteralPath $Path -ErrorAction Stop
    Write-Host "Saved local loader reference to $Path. Restart Watchdog to use it."
}

function Import-PlayerTitles([string]$Path) {
    if (!(Test-Path -LiteralPath $Path)) { return }
    $config = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    foreach ($instance in $instances) {
        $title = $config.($instance.Name)
        if ($title -isnot [string] -or [string]::IsNullOrWhiteSpace($title)) {
            throw "Missing title for $($instance.Name) in watchdog.local.json"
        }
        if ($titleMap.ContainsKey($title)) { throw 'Duplicate window titles in watchdog.local.json' }
        $titleMap[$title] = $instance.Name
    }
}
function Test-PlayerOwner($Row) {
    try {
        $owner = Invoke-CimMethod -InputObject $Row -MethodName GetOwnerSid -OperationTimeoutSec 5 -ErrorAction Stop
        return ($owner.ReturnValue -eq 0 -and $owner.Sid -eq [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    }
    catch { return $false }
}

$unknownPlayers = @{}
function Get-PlayerInventory {
    $seen = @{}
    foreach ($row in (Get-CimInstance Win32_Process -Filter "Name = 'HD-Player.exe'" -ErrorAction Stop)) {
        $fromLaunch = $false
        $matchedTitle = $null
        if (!$row.CommandLine -or $row.CommandLine -notmatch '(?:^|\s)"?--instance"?(?:\s+|=)(?:"([^"]+)"|([^"\s]+))(?=\s|$)') {
            # A missing command line must not cancel checks for other players.
            # Trust a previous observation only for the same process lifetime.
            $name = $null
            foreach ($candidate in $state.Keys) {
                $known = $state[$candidate]
                if ($known.ByTitle -or !$known.Started -or $known.PlayerId -ne $row.ProcessId) { continue }
                # Compare .NET times with .NET times, even when CIM omits CreationDate.
                $current = Get-Process -Id $row.ProcessId -ErrorAction SilentlyContinue
                if (!$current) { continue }
                try {
                    if ($current.StartTime -eq $known.Started) {
                        $name = $candidate
                        $fromLaunch = $true
                        break
                    }
                }
                finally { $current.Dispose() }
            }
            if (!$name -and $titleMap.Count -and !$row.CommandLine) {
                $candidateProcess = Get-Process -Id $row.ProcessId -ErrorAction SilentlyContinue
                if ($candidateProcess) {
                    try {
                        $title = $candidateProcess.MainWindowTitle
                        if ($title -and $titleMap.ContainsKey($title) -and (Test-PlayerOwner $row)) {
                            $matchedTitle = $title
                            $name = $titleMap[$title]
                        }
                    }
                    finally { $candidateProcess.Dispose() }
                }
            }
            if (!$name) {
                $identity = "$($row.ProcessId)/$($row.CreationDate)"
                $seen[$identity] = $true
                if (!$unknownPlayers.ContainsKey($identity)) {
                    $reason = if ($row.CommandLine) { 'unrecognized arguments' } else { 'command line unavailable' }
                    Write-Log "Ignoring unidentified HD-Player PID $($row.ProcessId) ($reason). Continuing scan."
                }
                $unknownPlayers[$identity] = $row.ProcessId
                continue
            }
        }
        else {
            $name = $Matches[1]
            if (!$name) { $name = $Matches[2] }
        }
        [pscustomobject]@{ Name = $name; Id = $row.ProcessId; Created = $row.CreationDate; Image = $row.ExecutablePath; FromCache = $fromLaunch; Title = $matchedTitle }
    }
    foreach ($identity in @($unknownPlayers.Keys)) {
        if (!$seen.ContainsKey($identity)) { $unknownPlayers.Remove($identity) }
    }
}

function Get-WindowStatus($Process) {
    $Process.Refresh()
    [Watchdog.WindowProbe204]::Check($Process.Id, $Process.MainWindowHandle)
}

function Open-PlayerIdentity($PlayerId) { [Watchdog.WindowProbe204]::Pin($PlayerId) }
function Get-PlayerImage($Identity) { [Watchdog.WindowProbe204]::Image($Identity) }

function Update-Player($Instance, $Players) {
    $name = $Instance.Name
    if (!$state.ContainsKey($name)) {
        $state[$name] = @{ NextRecovery = [datetime]::MinValue; Key = ''; Failures = 0; Retry = [datetime]::MinValue }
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
        # An unidentified player could already be this instance.
        if ($MonitorOnly -or $unknownPlayers.Count -or $script:holdLaunches) { return }
        $entry.Retry = $now.AddSeconds($retrySeconds)
        $script:nextAction = $now.AddSeconds($launchSpacing)
        Write-Log "Starting missing instance $name."
        $launched = Start-Process -FilePath $Instance.File -ArgumentList $Instance.Args -WorkingDirectory (Split-Path $Instance.File) -PassThru -ErrorAction Stop
        if ($launched) {
            try {
                $entry.Started = $null
                $entry.PlayerId = $launched.Id
                $entry.Started = $launched.StartTime
                $entry.ByTitle = $false
                $entry.Trusted = $true
                Write-Log "Launched $name PID $($launched.Id)."
            }
            finally { $launched.Dispose() }
        }
        return
    }

    $row = $found[0]
    $identityHandle = $null
    $player = Get-Process -Id $row.Id -ErrorAction Stop
    try {
        # Acquire a handle before validating identity and retain it through recovery.
        try { $identityHandle = Open-PlayerIdentity $row.Id }
        catch {
            $entry.Failures = 0
            $probe = Get-WindowStatus $player
            Write-Log "$name PID $($row.Id) monitor only. Window=$probe. Cannot open process handle. $($_.Exception.Message)"
            return
        }
        $started = $player.StartTime
        if (!$started) { throw "Cannot read start time for PID $($row.Id)." }
        $sameLifetime = $entry.PlayerId -eq $row.Id -and $entry.Started -eq $started
        if ($row.FromCache -and !$sameLifetime) { throw "PID $($row.Id) changed during scan." }
        $image = $null
        try { $image = Get-PlayerImage $identityHandle }
        catch { Write-Log "$name PID $($row.Id) image query failed. $($_.Exception.Message)" }
        if (!$image) { $image = $player.Path }
        $verified = $false
        if ($image -and $image -ne $Instance.File) {
            $reason = "Unexpected executable $image"
        }
        elseif ($row.Title) {
            $verified = $image -eq $Instance.File -and $player.MainWindowTitle -eq $row.Title
            $reason = 'Executable path unavailable or window title changed'
        }
        elseif ($sameLifetime -and $entry.Trusted) {
            $verified = $true
        }
        elseif (!$image) { $reason = 'Executable path unavailable' }
        elseif (!$row.FromCache) {
            # Re-read the instance argument while holding the process handle.
            # CIM and .NET timestamps can differ even for the same live player.
            $live = Get-CimInstance Win32_Process -Filter "Name = 'HD-Player.exe' AND ProcessId = $($row.Id)" -ErrorAction Stop
            $pattern = '(?:^|\s)"?--instance"?(?:\s+|=)"?' + [regex]::Escape($name) + '"?(?=\s|$)'
            $verified = $live.ProcessId -eq $row.Id -and $live.CommandLine -match $pattern
            $reason = 'Could not reconfirm instance argument'
        }
        else { $reason = 'No verified launch or instance argument' }
        if (!$verified -and $entry.Warning -ne $reason) {
            Write-Log "$name PID $($row.Id) monitor only. $reason."
            $entry.Warning = $reason
        }
        if ($verified) { $entry.Warning = $null }
        $entry.ByTitle = [bool]$row.Title
        $entry.Trusted = $verified
        $entry.PlayerId = $row.Id
        $entry.Started = $started
        $key = "$($row.Id)/$($started.Ticks)"
        if ($entry.Key -ne $key) {
            $entry.CheckLoader = $true
            $entry.LoaderSeen = $false
            $entry.FailKind = $null
            $entry.Key = $key
            $entry.Failures = 0
            Write-Log "Tracking $name PID $($row.Id). TitleMatch=$($entry.ByTitle)"
        }
        $age = ($now - $started).TotalSeconds
        if ($age -lt $startupGrace) {
            $script:holdLaunches = $true
            return
        }
        $status = Get-WindowStatus $player
        $visual = $false
        if ($entry.CheckLoader) {
            $view = Get-LoaderState $player
            if ($view -eq 'Loader') {
                $entry.LoaderSeen = $true
                $visual = $true
                $status = 'Stuck loader reference matched'
            }
            elseif ($view -eq 'Unavailable') {
                if ($entry.LoaderSeen -or $age -lt 120) {
                    $script:holdLaunches = $true
                    if ($report) { Write-Log "$name loader obscured. Waiting for a visible window or exit." }
                }
                else { $entry.CheckLoader = $false }
            }
            else {
                $entry.LoaderSeen = $false
                $entry.CheckLoader = $false
            }
        }
        # One extra early recovery for a replacement that fails during boot.
        # Separate retry timer prevents a launch/kill loop.
        $bootFailure = $visual -or ($age -lt 120 -and $status -notin @('OK','No main window'))
        if ($bootFailure -or ($age -lt 120 -and $status -eq 'No main window')) {
            $script:holdLaunches = $true
        }
        $allowedAt = $entry.NextRecovery
        if ($bootFailure -and $entry.BootRetry -and $now -ge $entry.BootRetry) {
            $allowedAt = $entry.BootRetry
        }
        $enabled = $verified -and !$MonitorOnly -and !$unknownPlayers.Count -and ($now -ge $allowedAt)
        if ($report) {
            Write-Log "$name PID $($row.Id) window=$status verified=$verified recoveryEnabled=$enabled"
        }
        if ($status -eq 'No main window') {
            if (!$entry.NoWindow -or $report) { Write-Log "$name PID $($row.Id) no main window. Waiting without recovery." }
            $entry.NoWindow = $true
            $entry.Failures = 0
            return
        }
        $entry.NoWindow = $false
        if ($status -eq 'OK') {
            if ($entry.Failures) { Write-Log "$name responding again." }
            $entry.Failures = 0
            return
        }
        if ($entry.FailKind -ne $visual) {
            $entry.FailKind = $visual
            $entry.Failures = 0
        }
        $entry.Failures++
        Write-Log "$name PID $($row.Id) failed check $($entry.Failures) of $failureLimit. $status."
        # Launch spacing must never delay closing a confirmed hung player.
        if ($enabled) { $script:holdLaunches = $true }
        if ($entry.Failures -lt $failureLimit -or $script:closeAttempted) { return }

        if (!$verified) {
            Write-Log "$name PID $($row.Id) recovery blocked. $reason."
            return
        }
        if (!$enabled) {
            $pause = if ($MonitorOnly) { 'MonitorOnly' }
                     elseif ($unknownPlayers.Count) { 'Unidentified players present' }
                     else { "Retry after $($entry.NextRecovery)" }
            Write-Log "$name PID $($row.Id) recovery paused. $pause."
            return
        }
        # Recheck before stopping. Only one recovery at a time during a shared stall.
        $player.Refresh()
        if ($player.HasExited -or
            ($visual -and (Get-LoaderState $player) -ne 'Loader') -or
            (!$visual -and (Get-WindowStatus $player) -in @('OK','No main window'))) {
            $entry.Failures = 0
            return
        }
        if ($row.Title -and $player.MainWindowTitle -ne $row.Title) {
            Write-Log "$name PID $($row.Id) recovery cancelled. Window title changed."
            $entry.Failures = 0
            return
        }
        Write-Log "Force closing $name PID $($row.Id)."
        # A termination request can return while the player is still running.
        $entry.NextRecovery = (Get-Date).AddSeconds(60)
        $entry.BootRetry = $entry.NextRecovery
        try {
            $script:closeAttempted = $true
            $player.Kill()
            if (!$player.WaitForExit(5000)) {
                Write-Log "$name PID $($row.Id) exit unconfirmed after 5 seconds. Recheck before retry in 60 seconds."
                return
            }
        }
        catch {
            $detail = $_.Exception.GetBaseException()
            Write-Log "$name PID $($row.Id) close or exit check failed. $($detail.Message) NativeError=$($detail.NativeErrorCode). Retry in 60 seconds."
            return
        }
        Write-Log "$name PID $($row.Id) exit confirmed."
        $entry.NextRecovery = (Get-Date).AddMinutes(15)
        if ($bootFailure) {
            $entry.BootRetry = $entry.NextRecovery
            $entry.Retry = (Get-Date).AddSeconds(60)
        }
        else {
            $entry.BootRetry = Get-Date
            $entry.Retry = (Get-Date).AddSeconds(5)
        }
        $entry.Failures = 0
        $settle = (Get-Date).AddSeconds(5)
        if ($settle -gt $script:nextAction) { $script:nextAction = $settle }
        # The next inventory must confirm exit before relaunch.
    }
    finally {
        if ($identityHandle) { $identityHandle.Dispose() }
        $player.Dispose()
    }
}

function Invoke-WatchdogScan {
    try { $players = @(Get-PlayerInventory) }
    catch {
        foreach ($entry in $state.Values) { $entry.Failures = 0 }
        Write-Log "Skipping scan. $($_.Exception.Message)"
        return
    }
    if (@($players | Group-Object Name | Where-Object { $_.Count -gt 1 }).Count) {
        foreach ($entry in $state.Values) { $entry.Failures = 0 }
        Write-Log 'Duplicate instance matches. Skipping scan.'
        return
    }
    $report = (Get-Date) -ge $script:nextReport
    if ($report) {
        Write-Log "Watchdog $watchdogVersion scan. Identified=$($players.Count) Unknown=$($unknownPlayers.Count)"
        if ($unknownPlayers.Count) {
            Write-Log 'Automatic actions paused. Unidentified players present.'
            foreach ($playerId in $unknownPlayers.Values) {
                $unknown = Get-Process -Id $playerId -ErrorAction SilentlyContinue
                if (!$unknown) { continue }
                try {
                    if ($unknown.ProcessName -eq 'HD-Player') {
                        $result = Get-WindowStatus $unknown
                        Write-Log "Unidentified PID $playerId window=$result"
                    }
                }
                catch { Write-Log "Cannot probe PID $playerId. $($_.Exception.Message)" }
                finally { $unknown.Dispose() }
            }
        }
        $script:nextReport = (Get-Date).AddSeconds(60)
    }
    # Check existing players first. Allow at most one close attempt per scan.
    $script:holdLaunches = $false
    $script:closeAttempted = $false
    $activeNames = @($players | ForEach-Object { $_.Name })
    $ordered = $instances | Sort-Object -Property @{ Expression = { [int]($activeNames -notcontains $_.Name) } }, @{ Expression = { [array]::IndexOf($instances, $_) } }
    foreach ($instance in $ordered) {
        try { Update-Player $instance $players }
        catch {
            if ($state.ContainsKey($instance.Name)) { $state[$instance.Name].Failures = 0 }
            Write-Log "$($instance.Name) error. $($_.Exception.Message)"
        }
    }
}

$loaderPath = Join-Path $env:LOCALAPPDATA 'AOZ-loader-v1.json'
if ($LearnLoader) { Save-LoaderReference $loaderPath; return }
if (Test-Path -LiteralPath $loaderPath) {
    $loaderReference = [int[]](Get-Content -LiteralPath $loaderPath -Raw | ConvertFrom-Json -ErrorAction Stop)
    if ($loaderReference.Count -ne 120) { throw 'Invalid loader reference.' }
}

$mutex = [Threading.Mutex]::new($false, 'Local\AgeOfOriginsWatchdog')
$owned = $false
try {
    try { $owned = $mutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $owned = $true }
    if (!$owned) { throw 'Another watchdog is already running.' }
    New-Item -ItemType Directory -Force -Path (Split-Path $logPath) -ErrorAction Stop | Out-Null
    Import-PlayerTitles (Join-Path $PSScriptRoot 'watchdog.local.json')
    Write-Log "Loaded $($titleMap.Count) local window titles."
    Write-Log "Watchdog $watchdogVersion started. LoaderReference=$([bool]$loaderReference) MonitorOnly=$MonitorOnly"
    while ($true) {
        Invoke-WatchdogScan
        Start-Sleep -Seconds $pollSeconds
    }
}
finally {
    if ($owned) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
