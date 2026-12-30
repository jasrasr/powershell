# Filename: check-powershell-update.ps1
# Revision : 1.1.0
# Description : Checks Microsoft's stable release metadata and alerts if a newer PowerShell is available than what is currently running
# Author : Jason Lamb (with help from Claude Code)
# Created Date : 2026-04-23
# Modified Date : 2026-12-23
# Changelog :
# 1.0.0 initial release
# 1.1.0 Chocolatey atom feed returns 404: use aka.ms/pwsh-buildinfo-stable; a failed check now warns instead of reporting "up to date"

$installedVersion = $PSVersionTable.PSVersion.ToString()

try {
    $release = Invoke-RestMethod 'https://aka.ms/pwsh-buildinfo-stable' -TimeoutSec 20 -ErrorAction Stop
    $latestVersion = [version]($release.ReleaseTag -replace '^v')
    # Drop any prerelease label (e.g. -preview.1) so [version] can parse it
    if ($latestVersion -gt [version]($installedVersion -replace '-.*$')) {
        Write-Host "PowerShell update available!" -ForegroundColor Yellow
        Write-Host "  Installed : $installedVersion"
        Write-Host "  Available : $latestVersion"
        Write-Host "  Update through the Microsoft Store (Library > Get updates)" -ForegroundColor Cyan
    } else {
        Write-Host "PowerShell is up to date ($installedVersion)." -ForegroundColor Green
    }
} catch {
    Write-Warning "PowerShell update check failed: $($_.Exception.Message)"
}

# Example Usage:
#   .\check-powershell-update.ps1
