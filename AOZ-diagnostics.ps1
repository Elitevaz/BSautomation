# BlueStacks diagnostics 1.00 for Watchdog 2.02
# Run once in your normal PowerShell terminal. No player changes or uploads.
$report = Join-Path ([IO.Path]::GetTempPath()) ("AOZ-{0}.txt" -f (Get-Date -Format yyyyMMdd-HHmmss-fff))
$config = Join-Path $PSScriptRoot 'watchdog.local.json'
$lines = @(
    "BlueStacks diagnostics 1.00 at $(Get-Date -Format s)"
    "Local title configuration present = $(Test-Path -LiteralPath $config -PathType Leaf)"
    $players = @(Get-Process -Name HD-Player -ErrorAction SilentlyContinue)
    "Players found = $($players.Count)"
    foreach ($player in $players) {
        $sameUser = 'Unknown'
        $commandAvailable = 'Unknown'
        try {
            $row = Get-CimInstance Win32_Process -Filter "Name='HD-Player.exe' AND ProcessId=$($player.Id)" -OperationTimeoutSec 5 -ErrorAction Stop
            if ($row) {
                $commandAvailable = ![string]::IsNullOrWhiteSpace($row.CommandLine)
                $owner = Invoke-CimMethod -InputObject $row -MethodName GetOwnerSid -OperationTimeoutSec 5 -ErrorAction Stop
                if ($owner.ReturnValue -eq 0 -and $owner.Sid) {
                    $sameUser = $owner.Sid -eq [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
                }
            }
        } catch { } # Keep the window results even when Windows denies owner queries.
        "PID $($player.Id) | SameUser=$sameUser | CommandLineAvailable=$commandAvailable"
        "MainWindowTitle = [$($player.MainWindowTitle)]"
        "MainWindowHandle = $($player.MainWindowHandle) | Responding = $($player.Responding)"
        $player.Dispose()
    }
)
$lines
$lines | Set-Content -LiteralPath $report -Encoding UTF8 -ErrorAction Stop
Write-Host "Review window titles before sharing. Report saved to $report"
