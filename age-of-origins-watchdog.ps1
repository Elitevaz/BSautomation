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

# Match BlueStacks instance identifiers to their window titles.
$configPath = Join-Path $PSScriptRoot "watchdog.local.json"

$settings = Get-Content -LiteralPath $configPath -Raw -ErrorAction Stop |
    ConvertFrom-Json -ErrorAction Stop

$instanceWindowTitles = @{}

foreach ($property in $settings.PSObject.Properties) {
    $instanceWindowTitles[$property.Name] = [string]$property.Value
}

foreach ($instance in $instances) {
    if ([string]::IsNullOrWhiteSpace($instanceWindowTitles[$instance.Name])) {
        throw "Missing window title for $($instance.Name) in watchdog.local.json"
    }
}



$logPath = "C:\BlueStacks\Watchdog\watchdog.log"
New-Item -ItemType Directory -Force -Path (Split-Path $logPath) | Out-Null
$hungChecksBeforeRecovery = 2
$hungCheckCounts = @{}


function Write-Log {
    param([string]$Message)
    Add-Content -Path $logPath -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message"
}

if (-not ("Watchdog.NativeMethods" -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace Watchdog
{
    public static class NativeMethods
    {
        [DllImport("user32.dll", SetLastError = true)]
        public static extern IntPtr SendMessageTimeout(
            IntPtr hWnd,
            uint Msg,
            IntPtr wParam,
            IntPtr lParam,
            uint fuFlags,
            uint uTimeout,
            out IntPtr lpdwResult);
    }
}
'@
}

$knownInstances = @{}

function Get-InstanceProcess {
    param([string]$InstanceName)

    $title = $instanceWindowTitles[$InstanceName]

    $matches = @(
        Get-Process -Name HD-Player -ErrorAction SilentlyContinue |
            Where-Object { $_.MainWindowTitle -ieq $title }
    )

    if ($matches.Count -gt 1) {
        throw "More than one BlueStacks window matches $InstanceName."
    }

    if ($matches.Count -eq 1) {
        $process = $matches[0]

        if (
    -not $knownInstances.ContainsKey($InstanceName) -or
    $knownInstances[$InstanceName].ProcessId -ne $process.Id
            ) {
    Write-Log "Tracking $InstanceName with process ID $($process.Id)."
    }


        $knownInstances[$InstanceName] = @{
            ProcessId      = $process.Id
            StartTimeTicks = $process.StartTime.ToUniversalTime().Ticks
        }

        return [PSCustomObject]@{
            ProcessId = $process.Id
        }
    }
}



function Test-InstanceWindowResponsive {
    param(
        [Parameter(Mandatory)]
        $InstanceProcess
    )

    try {
        $process = Get-Process -Id $InstanceProcess.ProcessId -ErrorAction Stop
        $windowHandle = $process.MainWindowHandle

        if ($windowHandle -eq [IntPtr]::Zero) {
            return $false
        }

        $messageResult = [IntPtr]::Zero

        $callResult = [Watchdog.NativeMethods]::SendMessageTimeout(
            $windowHandle,
            0,
            [IntPtr]::Zero,
            [IntPtr]::Zero,
            0x0002,
            5000,
            [ref]$messageResult
        )

        return ($callResult -ne [IntPtr]::Zero)
    }
    catch {
        return $false
    }
}

while ($true) {
    foreach ($instance in $instances) {
        $running = Get-InstanceProcess -InstanceName $instance.Name |
            Select-Object -First 1

        if (-not $running) {
    $hungCheckCounts[$instance.Name] = 0

    if (-not $knownInstances.ContainsKey($instance.Name)) {
        Write-Log "$($instance.Name) window not found and no process was previously recorded. No restart attempted."
        continue
    }

    $known = $knownInstances[$instance.Name]
    $previousProcess = $null

    try {
        $previousProcess = Get-Process -Id $known.ProcessId -ErrorAction Stop
    }
    catch {
        if ($_.FullyQualifiedErrorId -notlike "NoProcessFoundForGivenId*") {
            Write-Log "Could not check $($instance.Name) process: $($_.Exception.Message)"
            continue
        }
    }

    if ($null -ne $previousProcess) {
        Write-Log "$($instance.Name) window not found, but its recorded process ID is still in use. No restart attempted."
        continue
    }

    # Allow only one launch attempt until the window is observed again.
    [void]$knownInstances.Remove($instance.Name)

    try {
        Write-Log "$($instance.Name) recorded process has exited. Starting it."

        Start-Process `
            -FilePath $instance.File `
            -ArgumentList $instance.Args `
            -WorkingDirectory (Split-Path $instance.File) `
            -ErrorAction Stop

        Start-Sleep -Seconds 60
    }
    catch {
        Write-Log "Failed to start $($instance.Name): $($_.Exception.Message)"
    }
}


        elseif (Test-InstanceWindowResponsive -InstanceProcess $running) {
            if (
                $hungCheckCounts.ContainsKey($instance.Name) -and
                $hungCheckCounts[$instance.Name] -gt 0
            ) {
                Write-Log "$($instance.Name) is responsive again. Resetting hang counter."
            }

            $hungCheckCounts[$instance.Name] = 0
        }
        else {
            $failureCount = 0

            if ($hungCheckCounts.ContainsKey($instance.Name)) {
                $failureCount = [int]$hungCheckCounts[$instance.Name]
            }

            $failureCount++
            $hungCheckCounts[$instance.Name] = $failureCount

            $pidKey = "$($instance.Name):pid"

            if ($failureCount -eq 1) {
                $hungCheckCounts[$pidKey] = $running.ProcessId
                Write-Log "$($instance.Name) window is unresponsive. Failure 1 of $hungChecksBeforeRecovery."
            }
            elseif ($failureCount -ge $hungChecksBeforeRecovery) {
                if ($hungCheckCounts[$pidKey] -ne $running.ProcessId) {
                    # The process changed since the first failure; start checking again.
                    $hungCheckCounts[$instance.Name] = 1
                    $hungCheckCounts[$pidKey] = $running.ProcessId
                    Write-Log "$($instance.Name) process changed. Restarting hang checks."
                }
                else {
                    try {
                        Write-Log "$($instance.Name) is still unresponsive. Stopping process $($running.ProcessId)."
            
                        Stop-Process -Id $running.ProcessId -Force -ErrorAction Stop
            
                        $hungCheckCounts[$instance.Name] = 0
                    }
                    catch {
                        Write-Log "Could not stop $($instance.Name): $($_.Exception.Message)"
                    }
                }
            }

        }
    }

    Start-Sleep -Seconds 60
}
