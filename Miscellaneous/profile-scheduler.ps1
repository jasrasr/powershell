# Filename: profile-scheduler.ps1
# Revision : 2.6.6
# Description : Runs scripts on per-script intervals based on each script's own last run time
# Author : Jason Lamb (with help from Claude Code)
# Created Date : 2026-04-01
# Modified Date : 2026-12-23
# Changelog :
# 2.6.6 security-now-download runs from the GRC-TWIT-SecurityNow-Transcripts repository (falls back to the old folder if not cloned)
# 2.6.5 m365-version-update-download runs in its own minimized window (stays open only if it fails)
# 2.6.4 opt-in personal GitHub profile stats publishing after 06:00; shared daily publishing cap in GitHub Admin, local success marker and no secrets in the profile
# 1.0.0 initial release
# 1.1.0 added per-script last run tracking to state JSON
# 1.1.1 added Security Now transcript/PDF downloader to weekly tasks
# 2.0.0 switched from shared block timestamps to per-script interval tracking
# 2.1.0 added run/skip status output with time-remaining at session start
# 2.2.0 added daily sort-scans-by-date for PackingSlips-Panels and PackingSlips-Production
# 2.2.1 sort-scans-by-date now called once via Scans\IT\sort-scans-all-folders.ps1 (runs the Panels and Production scripts)
# 2.2.2 shared-folder-growth: a scan window older than 4 hours no longer blocks the daily run (warns instead)
# 2.3.0 move-s-it-public-to-g-it uses new 'Monday' interval: due every Monday after 12:00 AM if not yet run that day (was 168-hour rolling window)
# 2.4.0 added daily git-update-all (own minimized window, log in $psexports) and daily load of https://jasr.me/fs in Chrome (page JS triggers the ticket pull)
# 2.4.1 sort-scans-by-date now runs sort-scans-all-folders.ps1 with -NoEmail so the scheduled run never prompts for an email draft
# 2.4.2 shared-folder-growth is skipped (retried next session) when altfs01v is not reachable on TCP 445, i.e. off the corporate network/VPN
# 2.6.0 added handoff-sync: every profile launch (not interval-tracked) starts github-admin\scripts\Sync-HandoffFiles.ps1 in a hidden background pwsh to copy all HANDOFF*.md into github-admin\handoffs
# 2.6.1 git-update-all window imports GitUpdate by path: it failed with "not recognized" because -NoProfile starts before the profile adds Modules to PSModulePath
# 2.6.2 git-update-all window stays open (waits for Enter) when a repo is skipped or fails, or the run throws; a clean run still closes by itself
# 2.6.3 shared-folder-growth window now ends with "Press any key to close" (replaces -NoExit, so no more typing exit); git-update-all review prompt also takes any key
# 2.5.0 scheduler state is now per computer (profile-scheduler-state_<COMPUTERNAME>.json, seeded once from the old shared file minus git-update-all) since $psexports syncs through OneDrive;
#       git-update-all uses new 'Daily0600' interval (once per computer per day, day rolls over at 06:00 so the first run of the day is never held back) and writes a per-computer log git-update-all_<COMPUTERNAME>_yyyyMMdd_HHmmss.log (30-day cleanup)

# $psexports syncs through OneDrive, so one shared state file would make every computer look like it already ran.
# Keep state per computer; on first run seed it from the old shared file so existing last-run dates carry over.
$schedulerLegacyStatePath = "$psexports\profile-scheduler-state.json"
$schedulerStatePath = "$psexports\profile-scheduler-state_$env:COMPUTERNAME.json"
if (-not (Test-Path $schedulerStatePath) -and (Test-Path $schedulerLegacyStatePath)) {
    # git-update-all is dropped from the seed: the shared file holds whichever computer ran last, not this one.
    $legacyState = Get-Content $schedulerLegacyStatePath | ConvertFrom-Json
    if ($legacyState.Scripts) { $legacyState.Scripts.PSObject.Properties.Remove('git-update-all') }
    $legacyState | ConvertTo-Json -Depth 3 | Set-Content $schedulerStatePath
}

# Load or initialize state
if (Test-Path $schedulerStatePath) {
    $stateRaw = Get-Content $schedulerStatePath | ConvertFrom-Json
    $scriptState = @{}
    if ($stateRaw.Scripts) {
        $stateRaw.Scripts.PSObject.Properties | ForEach-Object {
            $scriptState[$_.Name] = $_.Value
        }
    }
} else {
    $scriptState = @{}
}

$now = Get-Date
$stateChanged = $false
$easternTimeZone = [TimeZoneInfo]::FindSystemTimeZoneById('Eastern Standard Time')

function ConvertFrom-SchedulerTimestamp {
    param([string]$Value)

    # Existing state files use ISO 8601. New state files use a local Eastern timestamp.
    if ($Value -match '^(?<Stamp>\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) (?:EDT|EST)$') {
        return [datetime]::ParseExact($Matches.Stamp, 'yyyy-MM-dd HH:mm:ss', [cultureinfo]::InvariantCulture)
    }
    return [datetime]$Value
}

function Format-SchedulerTimestamp {
    param([datetime]$Value)

    $easternTime = [TimeZoneInfo]::ConvertTime($Value, $easternTimeZone)
    $abbreviation = if ($easternTimeZone.IsDaylightSavingTime($easternTime)) { 'EDT' } else { 'EST' }
    return '{0} {1}' -f $easternTime.ToString('yyyy-MM-dd HH:mm:ss'), $abbreviation
}

# Migrate existing entries on the next scheduler run without changing their run dates.
foreach ($entry in $scriptState.Values) {
    $formatted = Format-SchedulerTimestamp (ConvertFrom-SchedulerTimestamp $entry.LastRun)
    if ($entry.LastRun -ne $formatted) {
        $entry.LastRun = $formatted
        $stateChanged = $true
    }
}

# Tail for the windows the scheduler opens: wait for any key, then let the window close. Buffered keystrokes are
# drained first so typing done during a long run cannot close it unread. No double quotes (passed inside them).
$schedulerPressAnyKey = 'while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) }; $null = [Console]::ReadKey($true)'

function Get-SchedulerDayStart {
    # Most recent 06:00 (today's if it is already 06:00 or later, otherwise yesterday's)
    if ($now.Hour -ge 6) { return $now.Date.AddHours(6) }
    return $now.Date.AddDays(-1).AddHours(6)
}

function Should-RunScript {
    param([string]$Key, [string]$Interval)
    $lastRun = if ($scriptState.ContainsKey($Key)) { ConvertFrom-SchedulerTimestamp $scriptState[$Key].LastRun } else { [DateTime]::MinValue }
    switch ($Interval) {
        'Daily'   { return $lastRun.Date -lt $now.Date }
        # Daily with a 06:00 rollover: due once per "day" that starts at 06:00, so the first run after 06:00 is never held back
        'Daily0600' { return $lastRun -lt (Get-SchedulerDayStart) }
        'Weekly'  { return ($now - $lastRun).TotalHours -ge 168 }
        # Calendar-based: due on any Monday once the last run is before today's 12:00 AM
        'Monday'  { return ($now.DayOfWeek -eq [DayOfWeek]::Monday) -and ($lastRun -lt $now.Date) }
        'Monthly' { return ($now - $lastRun).TotalDays -ge 30 }
    }
}

function Get-TimeRemaining {
    param([string]$Key, [string]$Interval)
    $lastRun = if ($scriptState.ContainsKey($Key)) { ConvertFrom-SchedulerTimestamp $scriptState[$Key].LastRun } else { [DateTime]::MinValue }
    $nextRun = switch ($Interval) {
        'Daily'   { $lastRun.Date.AddDays(1) }
        'Daily0600' { (Get-SchedulerDayStart).AddDays(1) }
        'Weekly'  { $lastRun.AddHours(168) }
        'Monday'  {
            # Next Monday 12:00 AM after today (only shown when not currently due)
            $daysAhead = (8 - [int]$now.DayOfWeek) % 7
            if ($daysAhead -eq 0) { $daysAhead = 7 }
            $now.Date.AddDays($daysAhead)
        }
        'Monthly' { $lastRun.AddDays(30) }
    }
    $remaining = $nextRun - $now
    if ($remaining.TotalDays -ge 1) {
        "$([int]$remaining.TotalDays)d $($remaining.Hours)h left"
    } elseif ($remaining.TotalHours -ge 1) {
        "$([int]$remaining.TotalHours)h $($remaining.Minutes)m left"
    } else {
        "$([int]$remaining.TotalMinutes)m left"
    }
}

Write-Host "`nScheduler:" -ForegroundColor Cyan

####################
# Daily scripts
####################
if (Should-RunScript 'check-choco-updates' 'Daily') {
    Write-Host "  [RAN]  check-choco-updates (Daily)" -ForegroundColor Green
    . 'C:\Users\Jason.Lamb\OneDrive - Cooper Machinery Services\Documents\Github\powershell\Miscellaneous\check-choco-updates.ps1'
    $scriptState['check-choco-updates'] = [PSCustomObject]@{ LastRun = Format-SchedulerTimestamp $now; Interval = 'Daily' }
    $stateChanged = $true
} else {
    Write-Host "  [SKIP] check-choco-updates (Daily) — $(Get-TimeRemaining 'check-choco-updates' 'Daily')" -ForegroundColor DarkGray
}

if (Should-RunScript 'sort-scans-by-date' 'Daily') {
    # IT runner calls the Panels and Production sort scripts back to back
    $sortScansScript = '\\altfs01v\Teams\Scans\IT\sort-scans-all-folders.ps1'
    if (Test-Path -LiteralPath $sortScansScript) {
        Write-Host "  [RAN]  sort-scans-by-date (Daily)" -ForegroundColor Green
        try {
            & $sortScansScript -NoEmail
            $scriptState['sort-scans-by-date'] = [PSCustomObject]@{ LastRun = Format-SchedulerTimestamp $now; Interval = 'Daily' }
            $stateChanged = $true
        } catch {
            Write-Warning "sort-scans-by-date failed: $_"
        }
    } else {
        Write-Host "  [SKIP] sort-scans-by-date (Daily) — script not reachable, will retry next session" -ForegroundColor Yellow
    }
} else {
    Write-Host "  [SKIP] sort-scans-by-date (Daily) — $(Get-TimeRemaining 'sort-scans-by-date' 'Daily')" -ForegroundColor DarkGray
}

# git-update-all: commits and pushes every allowlisted repo under Github. Runs in its own minimized window
# so the profile is not held up; -NoProfile avoids re-running this scheduler, so GitUpdate is imported by path.
# Once per computer per day (state is per computer; the day rolls over at 06:00). Each computer writes its own log,
# $psexports\git-update-all_<COMPUTERNAME>_yyyyMMdd_HHmmss.log; this computer's logs older than 30 days are removed.
if (Should-RunScript 'git-update-all' 'Daily0600') {
    $gitUpdateParent = "$env:OneDrive\Documents\Github"
    $gitUpdateModule = "$gitUpdateParent\powershell\Modules\GitUpdate"
    if (Test-Path -LiteralPath $gitUpdateModule) {
        Write-Host "  [RAN]  git-update-all (Daily 06:00) — started in a separate minimized window" -ForegroundColor Green
        Get-ChildItem -Path $psexports -Filter "git-update-all_$($env:COMPUTERNAME)_*.log" -ErrorAction SilentlyContinue |
            Where-Object LastWriteTime -lt $now.AddDays(-30) | Remove-Item -Force -ErrorAction SilentlyContinue
        $gitUpdateLog = "$psexports\git-update-all_$($env:COMPUTERNAME)_$($now.ToString('yyyyMMdd_HHmmss')).log"
        # No double quotes inside this command: it is passed to pwsh wrapped in them.
        $gitUpdateCmd = @(
            "Start-Transcript -LiteralPath '$gitUpdateLog' -Force | Out-Null"
            "try { Import-Module '$gitUpdateModule' -DisableNameChecking -ErrorAction Stop; git-update-all -ParentPath '$gitUpdateParent' -WarningVariable gitWarnings; `$needsReview = [bool](`$gitWarnings -match 'Skipped or failed|Clone failed|^Skipping') } catch { Write-Host `$_ -ForegroundColor Red; `$needsReview = `$true }"
            "Stop-Transcript | Out-Null"
            "if (`$needsReview) { `$Host.UI.RawUI.WindowTitle = 'git-update-all: needs review'; Write-Host 'A repo was skipped or failed (see above). Press any key to close this window.' -ForegroundColor Yellow; $schedulerPressAnyKey }"
        ) -join '; '
        Start-Process -FilePath 'pwsh.exe' -WindowStyle Minimized -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', "`"$gitUpdateCmd`""
        )
        $scriptState['git-update-all'] = [PSCustomObject]@{ LastRun = Format-SchedulerTimestamp $now; Interval = 'Daily0600' }
        $stateChanged = $true
    } else {
        Write-Host "  [SKIP] git-update-all (Daily 06:00) — GitUpdate module not found, will retry next session" -ForegroundColor Yellow
    }
} else {
    Write-Host "  [SKIP] git-update-all (Daily 06:00) — $(Get-TimeRemaining 'git-update-all' 'Daily0600')" -ForegroundColor DarkGray
}

# Personal GitHub profile statistics. Opt in on a personal computer only by
# setting JASR_PROFILE_STATS_PROJECT; credentials are current-user/machine DPAPI
# files under LOCALAPPDATA. A completed publication or remote-cap skip writes the
# marker, while a failed child leaves it untouched for the next profile launch.
if ($env:JASR_PROFILE_STATS_PROJECT -and $env:LOCALAPPDATA) {
    $profileStatsScript = Join-Path $env:JASR_PROFILE_STATS_PROJECT 'scripts/Invoke-GitHubProfileStats.ps1'
    $profileStatsCredDir = Join-Path $env:LOCALAPPDATA 'JASR/GitProfileStats'
    $profileStatsMarker = Join-Path $profileStatsCredDir 'github-last-success.json'
    $profileStatsDone = $false
    if (Test-Path -LiteralPath $profileStatsMarker) {
        try {
            $completed = (Get-Content -LiteralPath $profileStatsMarker -Raw | ConvertFrom-Json).completedAt
            $completedEastern = [TimeZoneInfo]::ConvertTime([DateTimeOffset]$completed,$easternTimeZone)
            $profileStatsDone = $completedEastern.DateTime -ge (Get-SchedulerDayStart)
        } catch { Write-Warning 'Could not read GitHub profile stats completion marker; retrying safely.' }
    }
    if ($profileStatsDone) {
        Write-Host "  [SKIP] github-profile-stats (Daily 06:00) — finished or already published today" -ForegroundColor DarkGray
    } elseif (!(Test-Path -LiteralPath $profileStatsScript) -or !(Test-Path -LiteralPath (Join-Path $profileStatsCredDir 'github-read.xml')) -or !(Test-Path -LiteralPath (Join-Path $profileStatsCredDir 'github-publish.xml'))) {
        Write-Host "  [SKIP] github-profile-stats — local setup incomplete; see GitHub Admin workflow guide" -ForegroundColor Yellow
    } else {
        $profileStatsRunning = @(Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" -ErrorAction SilentlyContinue |
            Where-Object CommandLine -like '*Invoke-GitHubProfileStats.ps1*')
        if ($profileStatsRunning.Count) {
            Write-Host "  [SKIP] github-profile-stats — already running" -ForegroundColor Yellow
        } else {
            $profileStatsLog = Join-Path $profileStatsCredDir "scheduler_$($now.ToString('yyyyMMdd_HHmmss')).log"
            $profileStatsError = "$profileStatsLog.error"
            Write-Host "  [RUN]  github-profile-stats (Daily 06:00) — starting the guarded public update" -ForegroundColor Green
            try {
                Start-Process -FilePath 'pwsh.exe' -WindowStyle Hidden -ArgumentList @(
                    '-NoProfile', '-File', "`"$profileStatsScript`"", '-Publish', '-Scheduled'
                ) -RedirectStandardOutput $profileStatsLog -RedirectStandardError $profileStatsError -ErrorAction Stop
            } catch {
                Write-Warning 'GitHub profile stats could not start; it will retry in a later profile session.'
            }
        }
    }
}

# Freshservice ticket tracker: the page's own JavaScript calls api/auto.php on load, which pulls the tickets,
# so the page has to be loaded in a browser. Opens as a new Chrome tab once per day.
if (Should-RunScript 'freshservice-tracker-load' 'Daily') {
    $chromeExe = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe") |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if ($chromeExe) {
        Write-Host "  [RAN]  freshservice-tracker-load (Daily) — https://jasr.me/fs opened in Chrome" -ForegroundColor Green
        Start-Process -FilePath $chromeExe -ArgumentList 'https://jasr.me/fs'
        $scriptState['freshservice-tracker-load'] = [PSCustomObject]@{ LastRun = Format-SchedulerTimestamp $now; Interval = 'Daily' }
        $stateChanged = $true
    } else {
        Write-Host "  [SKIP] freshservice-tracker-load (Daily) — Chrome not found, will retry next session" -ForegroundColor Yellow
    }
} else {
    Write-Host "  [SKIP] freshservice-tracker-load (Daily) — $(Get-TimeRemaining 'freshservice-tracker-load' 'Daily')" -ForegroundColor DarkGray
}

# Long-running network scan: launched in its own minimized window so it doesn't block this session.
# -NoProfile is required, otherwise the new window would load this profile and re-run the scheduler.
# Gated on a run that actually FINISHED today (script's run log), not on launch time, so a reboot or
# hung run gets retried by the next session; skipped while a scan window is already open.
$sharedFolderGrowthScript = "$env:OneDrive\Documents\Github\powershell-private\altronic-scripts\Get-AltronicSharedFolderGrowth.ps1"
$sharedFolderGrowthRunLog = "$env:OneDrive\powershell-exports\shared-folder-growth\SharedFolderRunLog.csv"
$sharedFolderGrowthDoneToday = $null
if (Test-Path -LiteralPath $sharedFolderGrowthRunLog) {
    $sharedFolderGrowthDoneToday = Import-Csv -LiteralPath $sharedFolderGrowthRunLog |
        Where-Object { ([datetime]$_.RunEnd).Date -eq $now.Date } | Select-Object -Last 1
}
# A normal run takes ~40 minutes; a window older than this is a hung one, or one still waiting for a key, and is ignored.
$sharedFolderGrowthMaxAgeHours = 4
$sharedFolderGrowthWindows = @(Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" -ErrorAction SilentlyContinue |
    Where-Object CommandLine -like '*Get-AltronicSharedFolderGrowth.ps1*')
$sharedFolderGrowthRunning = $sharedFolderGrowthWindows |
    Where-Object { ($now - $_.CreationDate).TotalHours -lt $sharedFolderGrowthMaxAgeHours } | Select-Object -First 1
foreach ($staleWindow in ($sharedFolderGrowthWindows | Where-Object { ($now - $_.CreationDate).TotalHours -ge $sharedFolderGrowthMaxAgeHours })) {
    Write-Host "  [WARN] stale shared-folder-growth window ignored (started $($staleWindow.CreationDate.ToString('MM-dd HH:mm')), PID $($staleWindow.ProcessId)) - close it" -ForegroundColor Yellow
}

# Only launch from a machine on the corporate network (office or VPN): the scan needs the Altronic file server over SMB.
# A quick TCP 445 check keeps home / off-VPN computers from opening a window that just fails after its retries.
$sharedFolderGrowthServer = 'altfs01v'
$sharedFolderGrowthOnNetwork = $false
if (-not $sharedFolderGrowthDoneToday -and -not ($now.DayOfWeek -in @([DayOfWeek]::Saturday, [DayOfWeek]::Sunday))) {
    $smbClient = [System.Net.Sockets.TcpClient]::new()
    try {
        $smbConnect = $smbClient.ConnectAsync($sharedFolderGrowthServer, 445)
        $sharedFolderGrowthOnNetwork = $smbConnect.Wait(2000) -and $smbClient.Connected
    } catch {
        $sharedFolderGrowthOnNetwork = $false
    } finally {
        $smbClient.Dispose()
    }
}

if ($now.DayOfWeek -in @([DayOfWeek]::Saturday, [DayOfWeek]::Sunday)) {
    Write-Host "  [SKIP] shared-folder-growth (Daily) — weekends excluded" -ForegroundColor DarkGray
} elseif ($sharedFolderGrowthDoneToday) {
    Write-Host "  [SKIP] shared-folder-growth (Daily) — finished today at $(([datetime]$sharedFolderGrowthDoneToday.RunEnd).ToString('HH:mm')) (took $($sharedFolderGrowthDoneToday.Duration))" -ForegroundColor DarkGray
} elseif ($sharedFolderGrowthRunning) {
    Write-Host "  [SKIP] shared-folder-growth (Daily) — already running since $($sharedFolderGrowthRunning.CreationDate.ToString('MM-dd HH:mm')) (PID $($sharedFolderGrowthRunning.ProcessId))" -ForegroundColor Yellow
} elseif (-not $sharedFolderGrowthOnNetwork) {
    Write-Host "  [SKIP] shared-folder-growth (Daily) — $sharedFolderGrowthServer not reachable (not on corporate network/VPN), will retry next session" -ForegroundColor Yellow
} else {
    Write-Host "  [RAN]  shared-folder-growth (Daily) — started in a separate minimized window" -ForegroundColor Green
    # No double quotes inside this command: it is passed to pwsh wrapped in them.
    $sharedFolderGrowthCmd = @(
        "try { & '$sharedFolderGrowthScript' } catch { Write-Host `$_ -ForegroundColor Red }"
        "Write-Host 'Press any key to close this window.' -ForegroundColor Yellow"
        $schedulerPressAnyKey
    ) -join '; '
    Start-Process -FilePath 'pwsh.exe' -WindowStyle Minimized -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', "`"$sharedFolderGrowthCmd`""
    )
    $scriptState['shared-folder-growth'] = [PSCustomObject]@{ LastRun = Format-SchedulerTimestamp $now; Interval = 'Daily' }
    $stateChanged = $true
}

####################
# Every-session scripts (no interval, run on every profile launch)
####################
# handoff-sync: copies every HANDOFF*.md under Github into github-admin\handoffs (private repo). Copy only;
# git-update-all commits and pushes it. Hidden background process so the ~4 s scan doesn't delay the profile.
$handoffSyncScript = "$env:OneDrive\Documents\Github\github-admin\scripts\Sync-HandoffFiles.ps1"
if (Test-Path -LiteralPath $handoffSyncScript) {
    Write-Host "  [RAN]  handoff-sync (every session) — copying HANDOFF files to github-admin\handoffs in the background" -ForegroundColor Green
    Start-Process -FilePath 'pwsh.exe' -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$handoffSyncScript`"",
        '-LogPath', "`"$psexports\handoff-sync_$($env:COMPUTERNAME).log`""
    )
} else {
    Write-Host "  [SKIP] handoff-sync (every session) — github-admin not cloned on this computer" -ForegroundColor Yellow
}

####################
# Weekly scripts
####################
if (Should-RunScript 'check-powershell-update' 'Weekly') {
    Write-Host "  [RAN]  check-powershell-update (Weekly)" -ForegroundColor Green
    . 'C:\Users\Jason.Lamb\OneDrive - Cooper Machinery Services\Documents\Github\powershell\Miscellaneous\check-powershell-update.ps1'
    $scriptState['check-powershell-update'] = [PSCustomObject]@{ LastRun = Format-SchedulerTimestamp $now; Interval = 'Weekly' }
    $stateChanged = $true
} else {
    Write-Host "  [SKIP] check-powershell-update (Weekly) — $(Get-TimeRemaining 'check-powershell-update' 'Weekly')" -ForegroundColor DarkGray
}

if (Should-RunScript 'download-next-security-now-txt-transcriptions-and-pdf-show-notes-from-grc_com' 'Weekly') {
    Write-Host "  [RAN]  security-now-download (Weekly)" -ForegroundColor Green
    # Own repository since 2.6.6; computers that have not cloned it yet keep using the copy in powershell
    $securityNowScript = "$githubpath\GRC-TWIT-SecurityNow-Transcripts\download-next-security-now-txt-transcriptions-and-pdf-show-notes-from-grc_com.ps1"
    if (-not (Test-Path -LiteralPath $securityNowScript)) {
        $securityNowScript = "$githubpath\powershell\GRC-TWIT-SecurityNow-Transcripts\download-next-security-now-txt-transcriptions-and-pdf-show-notes-from-grc_com.ps1"
    }
    . $securityNowScript
    $scriptState['download-next-security-now-txt-transcriptions-and-pdf-show-notes-from-grc_com'] = [PSCustomObject]@{ LastRun = Format-SchedulerTimestamp $now; Interval = 'Weekly' }
    $stateChanged = $true
} else {
    Write-Host "  [SKIP] security-now-download (Weekly) — $(Get-TimeRemaining 'download-next-security-now-txt-transcriptions-and-pdf-show-notes-from-grc_com' 'Weekly')" -ForegroundColor DarkGray
}

if (Should-RunScript 'm365-version-update-download' 'Weekly') {
    $m365Script = "$githubpath\powershell\File-Management-Scripts\m365-version-update-download.ps1"
    $m365Running = Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" -ErrorAction SilentlyContinue |
        Where-Object CommandLine -like '*m365-version-update-download.ps1*' | Select-Object -First 1
    if ($m365Running) {
        Write-Host "  [SKIP] m365-version-update-download (Weekly) — already running (PID $($m365Running.ProcessId))" -ForegroundColor Yellow
    } else {
        Write-Host "  [RAN]  m365-version-update-download (Weekly) — started in a separate minimized window" -ForegroundColor Green
        # The script reads $onedrivepath and $psexports from the profile, which -NoProfile skips, so set them here.
        # Exit code 9 means failed; the window then stays open. No double quotes inside this command.
        $m365Cmd = @(
            "`$onedrivepath = '$onedrivepath'; `$psexports = '$psexports'"
            "& '$m365Script' -Force"
            "if (`$LASTEXITCODE -eq 9) { Write-Host 'Download failed (see above). Press any key to close this window.' -ForegroundColor Yellow; $schedulerPressAnyKey }"
        ) -join '; '
        Start-Process -FilePath 'pwsh.exe' -WindowStyle Minimized -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', "`"$m365Cmd`""
        )
        $scriptState['m365-version-update-download'] = [PSCustomObject]@{ LastRun = Format-SchedulerTimestamp $now; Interval = 'Weekly' }
        $stateChanged = $true
    }
} else {
    Write-Host "  [SKIP] m365-version-update-download (Weekly) — $(Get-TimeRemaining 'm365-version-update-download' 'Weekly')" -ForegroundColor DarkGray
}

if (Should-RunScript 'move-s-it-public-to-g-it' 'Monday') {
    Write-Host "  [RAN]  move-s-it-public-to-g-it (Weekly, Monday)" -ForegroundColor Green
    . 'C:\Users\Jason.Lamb\OneDrive - Cooper Machinery Services\Documents\Github\powershell\File-Management-Scripts\move-s-it-public-to-g-it.ps1'
    $scriptState['move-s-it-public-to-g-it'] = [PSCustomObject]@{ LastRun = Format-SchedulerTimestamp $now; Interval = 'Monday' }
    $stateChanged = $true
} else {
    Write-Host "  [SKIP] move-s-it-public-to-g-it (Monday) — next Monday: $(Get-TimeRemaining 'move-s-it-public-to-g-it' 'Monday')" -ForegroundColor DarkGray
}

####################
# Monthly scripts
####################
# Add monthly scripts here

####################
# Save state
####################
if ($stateChanged) {
    [PSCustomObject]@{
        Scripts = $scriptState
    } | ConvertTo-Json -Depth 3 | Set-Content $schedulerStatePath
}
