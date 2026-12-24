# Filename: Get-ComputerUsage.ps1
# Revision : 1.5.1
# Description : Tracks active vs idle time per computer and reports it by day, week, and month
# Author : Jason Lamb (with help from Claude)
# Created Date : 2026-12-22
# Modified Date : 2026-12-23
# Changelog :
# 1.0.0 - Initial release
# 1.1.0 - Default data and report folder is now C:\ProgramData\CooperIT\UsageTracker
# 1.2.0 - Optional network path that receives a duplicate copy of data and reports
# 1.2.1 - Create the log folder in collect mode so a first run without -Install works
# 1.2.2 - Clear error when -Install is not elevated; reject mapped drives; accept single-quoted paths
# 1.3.0 - Prompt to create the network folder if it is not found
# 1.4.0 - Record RAM percent used and report the average
# 1.4.1 - Install folder is now C:\Program Files\CooperIT\UsageTracker
# 1.5.0 - Everything now lives under ProgramData; script copy is in a bin folder users cannot change
# 1.5.1 - Start collecting right after install instead of waiting for the next logon

#Requires -Version 7.0

[CmdletBinding(DefaultParameterSetName = 'Collect')]
param(
    [Parameter(ParameterSetName = 'Install', Mandatory)]
    [switch]$Install,

    [Parameter(ParameterSetName = 'Report', Mandatory)]
    [switch]$Report,

    # Folder the samples are written to (Collect) or read from (Report)
    [string]$LogPath = "$env:ProgramData\CooperIT\UsageTracker",

    # Optional second location (UNC path) that receives a copy; local files are always kept
    [string]$NetworkPath,

    [Parameter(ParameterSetName = 'Report')]
    [string]$OutputPath = "$env:ProgramData\CooperIT\UsageTracker",

    # A sample counts as Active if the last input was less than this many minutes ago
    [Parameter(ParameterSetName = 'Report')]
    [int]$IdleThresholdMinutes = 10
)

$ErrorActionPreference = 'Stop'

if ($Install -and -not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw '-Install needs an elevated window. Open PowerShell 7 with Run as administrator and try again.'
}

# Ask for the optional network copy only when a person is there to answer
if (($Install -or $Report) -and -not $PSBoundParameters.ContainsKey('NetworkPath') -and
    [Environment]::UserInteractive -and -not [Console]::IsInputRedirected) {
    try { $NetworkPath = Read-Host 'Optional network folder for a second copy, e.g. \\server\share\Usage (Enter to skip)' }
    catch { Write-Verbose 'Non-interactive session; skipping network path prompt' }
}
# Strip pasted quotes and any trailing backslash, which would break the task's quoting
$NetworkPath = "$NetworkPath".Trim(' ', '"', "'").TrimEnd('\')
# Mapped drive letters differ per user and are usually missing in elevated windows
if ($Install -and $NetworkPath -and -not $NetworkPath.StartsWith('\\')) {
    throw "Use a \\server\share path for the network folder, not '$NetworkPath'."
}

# Offer to create a missing network folder; a problem here never blocks the local files
if (($Install -or $Report) -and $NetworkPath -and -not (Test-Path -LiteralPath $NetworkPath -ErrorAction SilentlyContinue)) {
    try {
        if ((Read-Host "'$NetworkPath' was not found. Create it? (Y/N)") -eq 'y') {
            New-Item -ItemType Directory -Path $NetworkPath -Force | Out-Null
            Write-Host "Created $NetworkPath"
        }
        else { Write-Warning 'Network copies will fail until the folder exists.' }
    }
    catch { Write-Warning "Could not create ${NetworkPath}: $($_.Exception.Message)" }
}

if ($Install) {
    $vendorPath = "$env:ProgramData\CooperIT"
    $rootPath = "$vendorPath\UsageTracker"
    $appPath = "$rootPath\bin"
    $system = '*S-1-5-18'; $admins = '*S-1-5-32-544'; $users = '*S-1-5-32-545'

    function Invoke-Icacls {
        & icacls.exe @args | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "icacls failed: $args" }
    }

    New-Item -ItemType Directory -Path $rootPath -Force | Out-Null

    # ProgramData lets users create folders and own them, so take ownership and replace permissions.
    # Every user's logon runs the script, so standard users must not be able to change or swap it.
    foreach ($folder in $vendorPath, $rootPath) {
        Invoke-Icacls $folder /setowner $admins
        Invoke-Icacls $folder /inheritance:r /grant:r "${system}:(OI)(CI)F" "${admins}:(OI)(CI)F" "${users}:(RX)"
    }
    # Data folder: users may add files and change files, but not add or remove folders
    Invoke-Icacls $rootPath /grant:r "${users}:(RX,WD)"
    Invoke-Icacls $rootPath /grant "${users}:(OI)(IO)M"

    # Rebuild bin so nothing created before this install survives
    if ($PSScriptRoot -ne $appPath -and (Test-Path $appPath)) { Remove-Item -Path $appPath -Recurse -Force }
    New-Item -ItemType Directory -Path $appPath -Force | Out-Null
    Invoke-Icacls $appPath /inheritance:r /grant:r "${system}:(OI)(CI)F" "${admins}:(OI)(CI)F" "${users}:(OI)(CI)RX"
    if ($PSScriptRoot -ne $appPath) { Copy-Item -Path $PSCommandPath -Destination "$appPath\Get-ComputerUsage.ps1" -Force }

    # conhost --headless keeps a console window from appearing for the user
    $pwsh = "$env:ProgramFiles\PowerShell\7\pwsh.exe"
    $arguments = "--headless `"$pwsh`" -NoProfile -ExecutionPolicy Bypass -File `"$appPath\Get-ComputerUsage.ps1`""
    if ($NetworkPath) { $arguments += " -NetworkPath `"$NetworkPath`"" }
    $action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument $arguments
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    # BUILTIN\Users: runs inside each logged-on user's session, which is required to see input
    $principal = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545'
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances Parallel
    # Stop any copy started by an earlier install
    Stop-ScheduledTask -TaskName 'UsageTracker' -ErrorAction SilentlyContinue
    Register-ScheduledTask -TaskName 'UsageTracker' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
    Start-ScheduledTask -TaskName 'UsageTracker'
    Write-Host "Installed and started. Check $LogPath for new rows; if none appear, log off and back on."
    return
}

if ($Report) {
    New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null

    $samples = Get-ChildItem -Path $LogPath -Filter 'usage_*.csv' -Recurse | Import-Csv
    if (-not $samples) { Write-Warning "No samples found in $LogPath"; return }

    # One row per computer per minute; active if any session on that computer was active
    $minutes = $samples | Group-Object Computer, Timestamp | ForEach-Object {
        $active = @($_.Group | Where-Object { $_.Locked -eq 'False' -and [int]$_.IdleSeconds -lt ($IdleThresholdMinutes * 60) })
        $time = [datetime]$_.Group[0].Timestamp
        [pscustomobject]@{
            Computer = $_.Group[0].Computer
            Day      = $time.ToString('yyyy-MM-dd')
            Week     = '{0}-W{1:d2}' -f [System.Globalization.ISOWeek]::GetYear($time), [System.Globalization.ISOWeek]::GetWeekOfYear($time)
            Month    = $time.ToString('yyyy-MM')
            Active   = [int]($active.Count -gt 0)
            Cpu      = [int]$_.Group[0].CpuPercent
            Ram      = $_.Group[0].RamPercent    # blank for samples taken before 1.4.0
        }
    }

    foreach ($period in 'Day', 'Week', 'Month') {
        $summary = $minutes | Group-Object Computer, $period | ForEach-Object {
            $activeMinutes = ($_.Group | Measure-Object Active -Sum).Sum
            [pscustomobject]@{
                Computer      = $_.Group[0].Computer
                $period       = $_.Group[0].$period
                ActiveHours   = [math]::Round($activeMinutes / 60, 2)
                IdleHours     = [math]::Round(($_.Count - $activeMinutes) / 60, 2)
                ActivePercent = [math]::Round(100 * $activeMinutes / $_.Count, 1)
                AvgCpuPercent = [math]::Round(($_.Group | Measure-Object Cpu -Average).Average, 1)
                AvgRamPercent = $(
                    $ram = @($_.Group.Ram | Where-Object { $_ })
                    if ($ram) { [math]::Round(($ram | Measure-Object -Average).Average, 1) }
                )
                DaysWithData  = @($_.Group.Day | Sort-Object -Unique).Count
            }
        } | Sort-Object Computer, $period

        $file = Join-Path $OutputPath "ComputerUsage_By${period}.csv"
        $summary | Export-Csv -Path $file
        Write-Host "Wrote $file"
        if ($NetworkPath) {
            try {
                Copy-Item -Path $file -Destination $NetworkPath
                Write-Host "Copied to $NetworkPath"
            }
            catch { Write-Warning "Network copy failed: $($_.Exception.Message)" }
        }
    }
    return
}

# Collect mode: one sample per minute
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class IdleTime {
    [StructLayout(LayoutKind.Sequential)]
    struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO info);
    [DllImport("kernel32.dll")] static extern uint GetTickCount();
    public static uint Seconds() {
        var info = new LASTINPUTINFO();
        info.cbSize = (uint)Marshal.SizeOf(info);
        if (!GetLastInputInfo(ref info)) throw new InvalidOperationException("GetLastInputInfo failed");
        return unchecked(GetTickCount() - info.dwTime) / 1000;
    }
}
'@

$sessionId = (Get-Process -Id $PID).SessionId

# Export-Csv creates the file but not its folder
New-Item -ItemType Directory -Path $LogPath -Force | Out-Null

$sampleCount = 0

while ($true) {
    try {
        $now = Get-Date
        $file = Join-Path $LogPath ('usage_{0}_{1}_{2}.csv' -f $env:COMPUTERNAME, $env:USERNAME, $now.ToString('yyyy-MM'))
        # Files started by an older version need the new column, or -Append drops it
        if ((Test-Path $file) -and (Get-Content $file -TotalCount 1) -notmatch 'RamPercent') {
            $old = Import-Csv $file | Select-Object *, RamPercent
            $old | Export-Csv -Path $file
        }

        $os = Get-CimInstance Win32_OperatingSystem
        [pscustomobject]@{
            Computer    = $env:COMPUTERNAME
            Timestamp   = $now.ToString('yyyy-MM-dd HH:mm')
            IdleSeconds = [IdleTime]::Seconds()
            Locked      = [bool](Get-Process -Name LogonUI -ErrorAction SilentlyContinue | Where-Object SessionId -EQ $sessionId)
            CpuPercent  = (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
            RamPercent  = [math]::Round(100 * ($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / $os.TotalVisibleMemorySize)
        } | Export-Csv -Path $file -Append
    }
    catch {
        Write-Warning $_.Exception.Message
    }
    # Every 15 minutes, copy this user's recent files to the network; a missed copy catches up next time
    if ($NetworkPath -and ($sampleCount % 15 -eq 0)) {
        try {
            Get-ChildItem -Path $LogPath -Filter "usage_${env:COMPUTERNAME}_${env:USERNAME}_*.csv" |
                Where-Object LastWriteTime -GT (Get-Date).AddDays(-35) |
                Copy-Item -Destination $NetworkPath
        }
        catch {
            Write-Warning "Network copy failed: $($_.Exception.Message)"
        }
    }
    $sampleCount++
    Start-Sleep -Seconds 60
}

# Example usage:
# Install on a target (elevated, PS7):   pwsh -File .\Get-ComputerUsage.ps1 -Install
# Gather logs from several computers:
#   New-Item -ItemType Directory -Path "$PSExports\Usage" -Force
#   'PC01','PC02' | ForEach-Object { Copy-Item "\\$_\c$\ProgramData\CooperIT\UsageTracker\usage_*.csv" "$PSExports\Usage" }
# Install with a network copy:           pwsh -File .\Get-ComputerUsage.ps1 -Install -NetworkPath '\\server\share\Usage'
# Build the reports:                     .\Get-ComputerUsage.ps1 -Report -LogPath "$PSExports\Usage"