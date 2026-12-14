# Revision : 1.0
# Description : Grant a user temporary local administrator rights on a computer for a set number of hours, list active and last grants, and end a grant early.
# Grant   : adds the user to local Administrators and registers a one-time SYSTEM scheduled task on that computer that removes the user at expiry (StartWhenAvailable, so a computer that was off cleans up at next boot).
# Status  : (default) checks every computer in the log for active grants; if none are active, shows the most recent grant. Reconciles expired grants into the log.
# Terminate : removes a grant early (named, or pick from the active list).
# Saved on the running computer : $psexports\TempLocalAdmin-Log.csv (one log, every run appends; falls back to C:\temp\powershell-exports if $psexports is not set).
# Saved on the impacted computer : scheduled task TempLocalAdmin-<user>, record file C:\ProgramData\IT\TempLocalAdmin\<user>.json (deleted when the grant ends), text log C:\temp\powershell\TempLocalAdmin-Log.txt, Application event log entries (source CooperTempAdmin: 4100 grant, 4101 expired, 4102 revoked).
# Remote computers: you are prompted for your admin credential each run (nothing is stored).
# REQUIRES manager approval and a Freshservice ticket for every grant. Run from an elevated PowerShell window as an account that is local admin on the target.
# Author : Jason Lamb
# Created Date : 2026-12-14
# Modified Date : 2026-12-14
#
# Examples:
#   .\Grant-TempLocalAdmin.ps1                                                            # status (active grants, or the last one)
#   .\Grant-TempLocalAdmin.ps1 -Grant -ComputerName PC01 -Member COOPERSERVICES\jsmith -Hours 4 -Ticket INC-1234
#   .\Grant-TempLocalAdmin.ps1 -Terminate                                                 # pick an active grant to end
#   .\Grant-TempLocalAdmin.ps1 -Terminate -ComputerName PC01 -Member COOPERSERVICES\jsmith
#   .\Grant-TempLocalAdmin.ps1 -Grant -ComputerName PC01 -Member COOPERSERVICES\jsmith -Ticket INC-1234 -WhatIf

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High', DefaultParameterSetName = 'Status')]
param(
    [Parameter(ParameterSetName = 'Grant', Mandatory = $true)]
    [switch]$Grant,

    [Parameter(ParameterSetName = 'Terminate', Mandatory = $true)]
    [switch]$Terminate,

    # Target computer(s). Grant: defaults to this computer. Terminate: omit to pick from the active list. Status: added to the computers found in the log.
    [string[]]$ComputerName,

    # DOMAIN\user
    [string]$Member,

    [ValidateRange(1, 24)]
    [int]$Hours = 4,

    # Freshservice ticket reference (required for -Grant)
    [ValidatePattern('^[A-Za-z0-9_\-# ]{1,40}$')]
    [string]$Ticket,

    # Log folder on the computer running the script. Uses $psexports from the shared profile when it is set.
    [string]$LogFolder = $(if ($psexports) { $psexports } else { 'C:\temp\powershell-exports' }),

    # Log folder on the impacted computer
    [string]$RemoteLogFolder = 'C:\temp\powershell'
)

$ErrorActionPreference = 'Stop'
$LogPath = Join-Path $LogFolder 'TempLocalAdmin-Log.csv'
$MemberPattern = '^[A-Za-z0-9_.\-]+\\[A-Za-z0-9_.\-$]+$'
$BlockedNames = '^(Administrator|Administrators|Domain Admins|Enterprise Admins|Schema Admins|Everyone|Authenticated Users|Domain Users)$'

# -NoTypeInformation is needed in Windows PowerShell 5.1 but is obsolete (warns) in PowerShell 7+.
$script:CsvExtra = if ($PSVersionTable.PSVersion.Major -lt 6) { @{ NoTypeInformation = $true } } else { @{} }

if (-not (Test-Path $LogFolder)) { New-Item -Path $LogFolder -ItemType Directory -Force | Out-Null }

# ---------------------------------------------------------------- helpers
function Test-IsLocal {
    param([string]$Name)
    $n = $Name.Split('.')[0]
    return ($Name -in @('.', 'localhost', '127.0.0.1') -or $n -ieq $env:COMPUTERNAME)
}

function Test-MemberValid {
    param([string]$Name)
    if ($Name -notmatch $MemberPattern) { throw "Member '$Name' must look like DOMAIN\user (letters, numbers, . _ - only)." }
    $user = $Name.Split('\')[1]
    if ($user -match $BlockedNames) { throw "Member '$Name' is not allowed for temporary admin." }
}

$script:Credential = $null
function Get-RemoteCredential {
    if ($script:Credential) { return $script:Credential }
    $script:Credential = Get-Credential -Message "Enter your admin account (local admin rights on the target computers)"
    if (-not $script:Credential) { throw "No credential entered." }
    return $script:Credential
}

# Runs a script block on the target. The local computer runs directly (WinRM to your own name often fails with Kerberos errors).
function Invoke-OnComputer {
    param([string]$Computer, [scriptblock]$Script, [object[]]$ArgList)
    if (Test-IsLocal $Computer) {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        if (-not (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw "This PowerShell window is not elevated. Run as administrator to manage the local computer."
        }
        return (& $Script @ArgList)
    }
    return (Invoke-Command -ComputerName $Computer -Credential (Get-RemoteCredential) -ScriptBlock $Script -ArgumentList $ArgList -ErrorAction Stop)
}

function Write-GrantLog {
    param($Action, $Computer, $User, $HoursValue, $ExpiresAt, $TicketValue, $Status, $Message)
    [pscustomobject][ordered]@{
        Time      = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        Action    = $Action
        Computer  = $Computer
        User      = $User
        Hours     = $HoursValue
        ExpiresAt = $ExpiresAt
        Ticket    = $TicketValue
        RanBy     = "$env:USERDOMAIN\$env:USERNAME"
        Status    = $Status
        Message   = $Message
    } | Export-Csv -Path $LogPath -Append -Encoding UTF8 @script:CsvExtra
}

function Get-GrantLog {
    if (Test-Path $LogPath) { @(Import-Csv -Path $LogPath) } else { @() }
}

# ---------------------------------------------------------------- remote script blocks (self-contained)
$GrantBlock = {
    param([string]$Member, [int]$Hours, [string]$Ticket, [string]$RanBy, [string]$RemoteLogFolder)
    $ErrorActionPreference = 'Stop'
    $dir = Join-Path $env:ProgramData 'IT\TempLocalAdmin'
    $key = $Member -replace '[\\ ]', '_'
    $json = Join-Path $dir "$key.json"
    $taskName = "TempLocalAdmin-$key"
    $remoteLog = Join-Path $RemoteLogFolder 'TempLocalAdmin-Log.txt'
    function Write-RemoteLog([string]$Text) {
        try {
            if (-not (Test-Path $RemoteLogFolder)) { New-Item -Path $RemoteLogFolder -ItemType Directory -Force | Out-Null }
            Add-Content -Path $remoteLog -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Text)
        } catch { }
    }

    function Write-Evt([int]$Id, [string]$Text) {
        try {
            if (-not [System.Diagnostics.EventLog]::SourceExists('CooperTempAdmin')) {
                [System.Diagnostics.EventLog]::CreateEventSource('CooperTempAdmin', 'Application')
            }
            [System.Diagnostics.EventLog]::WriteEntry('CooperTempAdmin', $Text, 'Information', $Id)
        } catch { }
    }

    $existing = Get-LocalGroupMember -Group 'Administrators' -ErrorAction SilentlyContinue | Where-Object { $_.Name -ieq $Member }
    if ($existing) {
        return [pscustomobject]@{ Computer = $env:COMPUTERNAME; Status = 'AlreadyMember'; ExpiresAt = $null; Message = "$Member is already in Administrators; nothing changed and no expiry task created." }
    }

    $expires = (Get-Date).AddHours($Hours)
    New-Item -Path $dir -ItemType Directory -Force | Out-Null
    Add-LocalGroupMember -Group 'Administrators' -Member $Member
    try {
        $record = [pscustomobject]@{
            User = $Member; GrantedBy = $RanBy; Ticket = $Ticket
            GrantedUnix = [DateTimeOffset]::Now.ToUnixTimeSeconds()
            ExpiresUnix = [DateTimeOffset]::new($expires).ToUnixTimeSeconds()
        }
        $record | ConvertTo-Json | Set-Content -Path $json -Encoding UTF8

        $cmd = @"
`$m = '$Member'
Remove-LocalGroupMember -Group 'Administrators' -Member `$m -ErrorAction SilentlyContinue
try {
    if (-not [System.Diagnostics.EventLog]::SourceExists('CooperTempAdmin')) { [System.Diagnostics.EventLog]::CreateEventSource('CooperTempAdmin','Application') }
    [System.Diagnostics.EventLog]::WriteEntry('CooperTempAdmin', "Temporary local admin expired and was removed: `$m (ticket $Ticket)", 'Information', 4101)
} catch { }
try {
    New-Item -Path '$RemoteLogFolder' -ItemType Directory -Force | Out-Null
    Add-Content -Path '$remoteLog' -Value ("{0}  EXPIRED: `$m removed from Administrators (ticket $Ticket)" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
} catch { }
Remove-Item -LiteralPath '$json' -Force -ErrorAction SilentlyContinue
Unregister-ScheduledTask -TaskName '$taskName' -Confirm:`$false
"@
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))
        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded"
        $trigger = New-ScheduledTaskTrigger -Once -At $expires
        $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
            -Description "Removes temporary local admin $Member at $($expires.ToString('s')). Ticket $Ticket. Granted by $RanBy." -Force | Out-Null
    } catch {
        # No expiry task means no grant: roll back.
        Remove-LocalGroupMember -Group 'Administrators' -Member $Member -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $json -Force -ErrorAction SilentlyContinue
        throw "Could not register the expiry task, grant rolled back: $_"
    }
    Write-Evt 4100 "Temporary local admin granted: $Member until $($expires.ToString('yyyy-MM-dd HH:mm:ss')) (ticket $Ticket) by $RanBy"
    Write-RemoteLog "GRANTED: $Member until $($expires.ToString('yyyy-MM-dd HH:mm:ss')) (ticket $Ticket) by $RanBy"
    [pscustomobject]@{ Computer = $env:COMPUTERNAME; Status = 'Granted'; ExpiresAt = $expires.ToString('yyyy-MM-dd HH:mm:ss'); Message = "$Member added to Administrators until $($expires.ToString('yyyy-MM-dd HH:mm:ss'))" }
}

$StatusBlock = {
    $ErrorActionPreference = 'Stop'
    $dir = Join-Path $env:ProgramData 'IT\TempLocalAdmin'
    $admins =@(Get-LocalGroupMember -Group 'Administrators' -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    $tasks = @(Get-ScheduledTask -TaskName 'TempLocalAdmin-*' -ErrorAction SilentlyContinue | ForEach-Object { $_.TaskName })
    if (Test-Path $dir) {
        foreach ($f in Get-ChildItem -Path $dir -Filter *.json -ErrorAction SilentlyContinue) {
            $j = Get-Content -Path $f.FullName -Raw | ConvertFrom-Json
            $key = $j.User -replace '[\\ ]', '_'
            [pscustomobject]@{
                Computer    = $env:COMPUTERNAME
                User        = $j.User
                GrantedUnix = [long]$j.GrantedUnix
                ExpiresUnix = [long]$j.ExpiresUnix
                Ticket      = $j.Ticket
                GrantedBy   = $j.GrantedBy
                StillAdmin  = [bool]($admins | Where-Object { $_ -ieq $j.User })
                TaskExists  = ($tasks -contains "TempLocalAdmin-$key")
            }
        }
    }
}

$TerminateBlock = {
    param([string]$Member, [string]$RanBy, [string]$RemoteLogFolder)
    $ErrorActionPreference = 'Stop'
    $dir = Join-Path $env:ProgramData 'IT\TempLocalAdmin'
    $key = $Member -replace '[\\ ]', '_'
    $json = Join-Path $dir "$key.json"
    $taskName = "TempLocalAdmin-$key"

    $wasAdmin = [bool](Get-LocalGroupMember -Group 'Administrators' -ErrorAction SilentlyContinue | Where-Object { $_.Name -ieq $Member })
    $hadTask = [bool](Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue)
    $hadJson = Test-Path $json

    if ($wasAdmin) { Remove-LocalGroupMember -Group 'Administrators' -Member $Member }
    if ($hadTask) { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false }
    if ($hadJson) { Remove-Item -LiteralPath $json -Force }

    if ($wasAdmin) {
        try {
            if (-not [System.Diagnostics.EventLog]::SourceExists('CooperTempAdmin')) { [System.Diagnostics.EventLog]::CreateEventSource('CooperTempAdmin', 'Application') }
            [System.Diagnostics.EventLog]::WriteEntry('CooperTempAdmin', "Temporary local admin revoked early: $Member by $RanBy", 'Information', 4102)
        } catch { }
    }
    $still = [bool](Get-LocalGroupMember -Group 'Administrators' -ErrorAction SilentlyContinue | Where-Object { $_.Name -ieq $Member })
    try {
        if (-not (Test-Path $RemoteLogFolder)) { New-Item -Path $RemoteLogFolder -ItemType Directory -Force | Out-Null }
        Add-Content -Path (Join-Path $RemoteLogFolder 'TempLocalAdmin-Log.txt') -Value ("{0}  TERMINATE: {1} wasAdmin={2} stillAdmin={3} by {4}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Member, $wasAdmin, $still, $RanBy)
    } catch { }
    [pscustomobject]@{
        Computer = $env:COMPUTERNAME
        Status   = if ($still) { 'Failed' } elseif ($wasAdmin) { 'Revoked' } else { 'AlreadyEnded' }
        Message  = if ($still) { "$Member is STILL in Administrators" } elseif ($wasAdmin) { "$Member removed from Administrators; task and record cleaned up" } else { "$Member was not an administrator; leftovers cleaned up" }
    }
}

# ---------------------------------------------------------------- status engine
function Get-ActiveGrants {
    # Returns @{ Active = <rows>; Unreachable = <names>; Reachable = <names> }
    param([string[]]$Computers)
    $active = @(); $unreachable = @(); $reachable = @()
    foreach ($c in $Computers) {
        try {
            $rows = @(Invoke-OnComputer -Computer $c -Script $StatusBlock -ArgList @())
            $reachable += $c
            foreach ($r in $rows) {
                $exp = [DateTimeOffset]::FromUnixTimeSeconds($r.ExpiresUnix).LocalDateTime
                $active += [pscustomobject]@{
                    Computer  = $r.Computer
                    Target    = $c
                    User      = $r.User
                    GrantedAt = [DateTimeOffset]::FromUnixTimeSeconds($r.GrantedUnix).LocalDateTime
                    ExpiresAt = $exp
                    TimeLeft  = if ($exp -gt (Get-Date)) { ('{0:hh\:mm}' -f ($exp - (Get-Date))) } else { 'OVERDUE' }
                    Ticket    = $r.Ticket
                    GrantedBy = $r.GrantedBy
                    StillAdmin = $r.StillAdmin
                    TaskExists = $r.TaskExists
                }
            }
        } catch {
            Write-Host "Cannot reach $c : $($_.Exception.Message)" -ForegroundColor Red
            $unreachable += $c
        }
    }
    [pscustomobject]@{ Active = $active; Unreachable = $unreachable; Reachable = $reachable }
}

function Update-LogFromTargets {
    # Marks log grants as Expired when the computer is reachable, nothing is active for that user, and the expiry time has passed.
    param($Result)
    $log = Get-GrantLog
    foreach ($g in ($log | Where-Object { $_.Action -eq 'Grant' -and $_.Status -eq 'Granted' })) {
        if ($g.Computer -notin $Result.Reachable) { continue }
        $ended = $log | Where-Object { $_.Computer -eq $g.Computer -and $_.User -eq $g.User -and $_.Action -in 'Revoke', 'Expired' -and [datetime]$_.Time -ge [datetime]$g.Time }
        if ($ended) { continue }
        $stillActive = $Result.Active | Where-Object { $_.Target -eq $g.Computer -and $_.User -eq $g.User }
        if ($stillActive) { continue }
        if ([datetime]$g.ExpiresAt -lt (Get-Date)) {
            Write-GrantLog -Action 'Expired' -Computer $g.Computer -User $g.User -HoursValue $g.Hours -ExpiresAt $g.ExpiresAt -TicketValue $g.Ticket -Status 'Expired' -Message 'Confirmed removed on the computer at status check (expiry task ran)'
        }
    }
}

function Show-Status {
    $computers = @(Get-GrantLog | Where-Object { $_.Action -eq 'Grant' } | ForEach-Object { $_.Computer }) + @($ComputerName)
    $computers = @($computers | Where-Object { $_ } | Sort-Object -Unique)
    if (-not $computers) {
        Write-Host "No temporary admin history in $LogPath and no -ComputerName given. Nothing to check." -ForegroundColor Yellow
        return $null
    }
    Write-Host "Checking $($computers.Count) computer(s)..." -ForegroundColor Cyan
    $res = Get-ActiveGrants -Computers $computers
    Update-LogFromTargets -Result $res

    if ($res.Active.Count -gt 0) {
        Write-Host "`nACTIVE temporary admins:" -ForegroundColor Green
        $res.Active | Sort-Object ExpiresAt | Format-Table Computer, User, GrantedAt, ExpiresAt, TimeLeft, Ticket, GrantedBy -AutoSize | Out-String | Write-Host
        $bad = $res.Active | Where-Object { $_.TimeLeft -eq 'OVERDUE' -or -not $_.TaskExists }
        foreach ($b in $bad) {
            Write-Host "WARNING: $($b.User) on $($b.Computer) is overdue or has no expiry task. Use -Terminate to remove it." -ForegroundColor Yellow
        }
    } else {
        Write-Host "`nNo temporary admins are active on the computers checked." -ForegroundColor Green
        $last = Get-GrantLog | Where-Object { $_.Action -eq 'Grant' -and $_.Status -eq 'Granted' } | Sort-Object { [datetime]$_.Time } | Select-Object -Last 1
        if ($last) {
            $end = Get-GrantLog | Where-Object { $_.Computer -eq $last.Computer -and $_.User -eq $last.User -and $_.Action -in 'Revoke', 'Expired' -and [datetime]$_.Time -ge [datetime]$last.Time } | Select-Object -Last 1
            Write-Host "Last grant on record:" -ForegroundColor Cyan
            [pscustomobject]@{
                Granted  = $last.Time
                Computer = $last.Computer
                User     = $last.User
                Hours    = $last.Hours
                Expires  = $last.ExpiresAt
                Ticket   = $last.Ticket
                RanBy    = $last.RanBy
                Ended    = if ($end) { "$($end.Action) $($end.Time)" } else { 'not confirmed (computer unreachable or not yet checked)' }
            } | Format-List | Out-String | Write-Host
        } else {
            Write-Host "The log has no completed grants yet."
        }
    }
    if ($res.Unreachable.Count -gt 0) {
        Write-Host "UNREACHABLE, status unknown: $($res.Unreachable -join ', ')" -ForegroundColor Yellow
    }
    Write-Host "Log: $LogPath" -ForegroundColor Cyan
    return $res
}

# ---------------------------------------------------------------- modes
switch ($PSCmdlet.ParameterSetName) {

    'Grant' {
        if (-not $Member) { throw "-Member is required (DOMAIN\user)." }
        if (-not $Ticket) { throw "-Ticket is required. Temporary admin needs manager approval and a Freshservice ticket." }
        Test-MemberValid $Member
        if (-not $ComputerName) { $ComputerName = @($env:COMPUTERNAME) }

        foreach ($c in $ComputerName) {
            Write-Host "`n==== Grant $Member on $c for $Hours hour(s), ticket $Ticket ====" -ForegroundColor Cyan
            if (-not (Test-IsLocal $c) -and -not (Test-Connection -ComputerName $c -Count 1 -Quiet)) {
                Write-Host "No ping response from $c (ICMP may be blocked) - attempting anyway" -ForegroundColor Yellow
            }
            if (-not $PSCmdlet.ShouldProcess($c, "Grant $Member local Administrators for $Hours hour(s) (ticket $Ticket)")) { continue }
            try {
                $r = Invoke-OnComputer -Computer $c -Script $GrantBlock -ArgList @($Member, $Hours, $Ticket, "$env:USERDOMAIN\$env:USERNAME", $RemoteLogFolder)
                $color = if ($r.Status -eq 'Granted') { 'Green' } else { 'Yellow' }
                Write-Host "$($r.Computer): $($r.Status) - $($r.Message)" -ForegroundColor $color
                Write-GrantLog -Action 'Grant' -Computer $c -User $Member -HoursValue $Hours -ExpiresAt $r.ExpiresAt -TicketValue $Ticket -Status $r.Status -Message $r.Message
            } catch {
                Write-Host "Error on $c : $_" -ForegroundColor Red
                Write-GrantLog -Action 'Error' -Computer $c -User $Member -HoursValue $Hours -ExpiresAt '' -TicketValue $Ticket -Status 'Error' -Message ($_.ToString())
            }
        }
        Write-Host "`nLog: $LogPath" -ForegroundColor Cyan
    }

    'Terminate' {
        $targets = @()   # each: @{ Computer; User }
        if ($ComputerName -and $Member) {
            Test-MemberValid $Member
            foreach ($c in $ComputerName) { $targets += [pscustomobject]@{ Computer = $c; User = $Member } }
        } elseif ($Member -and -not $ComputerName) {
            throw "-Member needs -ComputerName. Omit both to pick from the active list."
        } else {
            $res = Show-Status
            if (-not $res -or $res.Active.Count -eq 0) { Write-Host "Nothing active to terminate."; return }
            $list = @($res.Active | Sort-Object ExpiresAt)
            Write-Host "Active grants:" -ForegroundColor Cyan
            for ($i = 0; $i -lt $list.Count; $i++) {
                Write-Host ("  [{0}] {1}  {2}  expires {3} ({4} left)" -f ($i + 1), $list[$i].Computer, $list[$i].User, $list[$i].ExpiresAt, $list[$i].TimeLeft)
            }
            $pick = Read-Host "Number(s) to terminate (comma separated), 'All', or Enter to cancel"
            if (-not $pick) { Write-Host "Cancelled."; return }
            if ($pick -ieq 'all') {
                $chosen = $list
            } else {
                $chosen = @()
                foreach ($p in ($pick -split '[,\s]+' | Where-Object { $_ })) {
                    if ($p -match '^\d+$' -and [int]$p -ge 1 -and [int]$p -le $list.Count) { $chosen += $list[[int]$p - 1] }
                    else { Write-Host "Ignoring '$p'" -ForegroundColor Yellow }
                }
            }
            foreach ($ch in $chosen) { $targets += [pscustomobject]@{ Computer = $ch.Target; User = $ch.User } }
        }

        foreach ($t in $targets) {
            Write-Host "`n==== Terminate $($t.User) on $($t.Computer) ====" -ForegroundColor Cyan
            if (-not $PSCmdlet.ShouldProcess($t.Computer, "Remove $($t.User) from local Administrators now")) { continue }
            try {
                $r = Invoke-OnComputer -Computer $t.Computer -Script $TerminateBlock -ArgList @($t.User, "$env:USERDOMAIN\$env:USERNAME", $RemoteLogFolder)
                $color = if ($r.Status -eq 'Revoked') { 'Green' } elseif ($r.Status -eq 'Failed') { 'Red' } else { 'Yellow' }
                Write-Host "$($r.Computer): $($r.Status) - $($r.Message)" -ForegroundColor $color
                $action = if ($r.Status -eq 'Revoked') { 'Revoke' } elseif ($r.Status -eq 'AlreadyEnded') { 'Expired' } else { 'Error' }
                Write-GrantLog -Action $action -Computer $t.Computer -User $t.User -HoursValue '' -ExpiresAt '' -TicketValue '' -Status $r.Status -Message $r.Message
            } catch {
                Write-Host "Error on $($t.Computer) : $_" -ForegroundColor Red
                Write-GrantLog -Action 'Error' -Computer $t.Computer -User $t.User -HoursValue '' -ExpiresAt '' -TicketValue '' -Status 'Error' -Message ($_.ToString())
            }
        }
        Write-Host "`nLog: $LogPath" -ForegroundColor Cyan
    }

    default {
        $hasHistory = @(Get-GrantLog | Where-Object { $_.Action -eq 'Grant' }).Count -gt 0
        if ($hasHistory -or $ComputerName) {
            [void](Show-Status)
        } else {
            # First run: nothing in the log yet, so walk through setup instead of stopping.
            Write-Host "No temporary admin history yet ($LogPath). Quick setup:" -ForegroundColor Cyan
            $c = Read-Host "Computer name (Enter = this computer, $env:COMPUTERNAME)"
            if (-not $c) { $c = $env:COMPUTERNAME }
            Write-Host "  [1] Grant temporary admin on $c"
            Write-Host "  [2] Check who has temporary admin on $c"
            $choice = Read-Host "Choose 1 or 2 (Enter to exit)"
            switch ($choice) {
                '1' {
                    $m = Read-Host "User to grant (DOMAIN\user)"
                    $hrs = Read-Host "Hours (1-24, Enter = 4)"
                    if (-not $hrs) { $hrs = 4 }
                    $tk = Read-Host "Freshservice ticket (required; needs manager approval)"
                    if (-not $m -or -not $tk) { Write-Host "User and ticket are required. Exiting." -ForegroundColor Yellow; break }
                    & $PSCommandPath -Grant -ComputerName $c -Member $m -Hours ([int]$hrs) -Ticket $tk -LogFolder $LogFolder -RemoteLogFolder $RemoteLogFolder
                }
                '2' {
                    $ComputerName = @($c)
                    [void](Show-Status)
                }
                default { Write-Host "Nothing selected. Exiting." }
            }
        }
    }
}
