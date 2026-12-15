# Filename: Set-ArcBackendMailRbac.ps1
# Revision : 1.0.0
# Description : Lets ONE Entra app (e.g. "ARC Backend") send mail as ONE mailbox using Exchange Online
#               RBAC for Applications (no Graph Mail.Send in Entra). Creates the Exchange service principal,
#               a management scope limited to the mailbox, and an "Application Mail.Send" role assignment
#               bound to that scope. Idempotent: existing items are reused. Does NOT remove or change any
#               existing Send-As / mailbox permissions. -WhatIf is read-only.
# Author : Jason Lamb (with help from Claude Code CLI)
# Created Date : 2026-12-15
# Modified Date : 2026-12-15
# Changelog :
# 1.0.0 initial release
#
# Requires : ExchangeOnlineManagement v3.x module; an account in a role that can run
#            New-ServicePrincipal / New-ManagementScope / New-ManagementRoleAssignment
#            (Organization Management / Role Management).
# Usage    : .\Set-ArcBackendMailRbac.ps1 -AppId <client id> -ServicePrincipalObjectId <enterprise app object id> -Mailbox <address> -WhatIf -UseDeviceAuth
#            .\Set-ArcBackendMailRbac.ps1 -AppId <...> -ServicePrincipalObjectId <...> -Mailbox <address> -UseDeviceAuth
#
# Do NOT add Graph Mail.Send to the app in Entra; that would allow sending as any mailbox.
# Exchange RBAC changes can take up to ~30 minutes to take effect.
# Review by the responsible Cooper IT/security owner before running in production.

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F-]{36}$')][string]$AppId,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F-]{36}$')][string]$ServicePrincipalObjectId,
    [Parameter(Mandatory)][string]$Mailbox,
    [string]$DisplayName = 'ARC Backend',
    [string]$ScopeName   = 'ARC automation mailbox',
    [string]$RoleName    = 'Application Mail.Send',
    [string]$OutOfScopeMailbox,
    [switch]$UseDeviceAuth
)

$ErrorActionPreference = 'Stop'
$PlanOnly = [bool]$WhatIfPreference
$WhatIfPreference = $false   # keep -WhatIf out of module loading/sign-in; plan mode returns before any write

# --- Logging (standard psexports pattern) ---
$timestamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$logDir = $env:psexports
if (-not $logDir -or -not (Test-Path $logDir)) {
    $logDir = 'c:\temp\psexports'
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}
$logExport = Join-Path $logDir "Set-ArcBackendMailRbac_$timestamp.log"
Start-Transcript -Path $logExport | Out-Null

function Write-Step($m) { Write-Host "`n== $m" -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host "   OK   $m" -ForegroundColor Green }
function Write-Note($m) { Write-Host "   NOTE $m" -ForegroundColor Yellow }
function Write-Plan($m) { Write-Host "   PLAN $m" -ForegroundColor Magenta }

try {
    if (-not (Get-Module -ListAvailable -Name ExchangeOnlineManagement)) {
        Write-Host 'Installing ExchangeOnlineManagement...' -ForegroundColor Cyan
        Install-Module ExchangeOnlineManagement -Scope CurrentUser -Force
    }
    Import-Module ExchangeOnlineManagement

    # Fresh sign-in so a cached regular-user session is never reused
    Disconnect-ExchangeOnline -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
    if ($UseDeviceAuth) { Connect-ExchangeOnline -Device -ShowBanner:$false } else { Connect-ExchangeOnline -ShowBanner:$false }
    $conn = Get-ConnectionInformation | Select-Object -First 1
    Write-Host "Signed in as: $($conn.UserPrincipalName)   Tenant: $($conn.TenantID)" -ForegroundColor Yellow
    $who = Read-Host 'Is this your Exchange/Entra ADMIN account? (Y/N)'
    if ($who -notmatch '^(y|yes)$') { throw 'Not the admin account. Re-run and sign in with the admin account.' }

    # --- Read-only checks ---
    Write-Step 'Checking mailbox'
    $mbx = Get-Mailbox -Identity $Mailbox -ErrorAction Stop
    $primary = $mbx.PrimarySmtpAddress.ToString()
    if ($primary -ne $Mailbox) { throw "Primary SMTP address is '$primary', not '$Mailbox'. The scope filter matches PrimarySmtpAddress, so it would not match. Re-run with -Mailbox $primary after confirming it is the right mailbox." }
    Write-Ok "Mailbox found: $primary ($($mbx.RecipientTypeDetails))"

    $sendAsBefore = @(Get-RecipientPermission -Identity $primary -ErrorAction SilentlyContinue | Where-Object { $_.AccessRights -contains 'SendAs' })
    Write-Ok "Existing Send-As entries on mailbox (will NOT be changed): $($sendAsBefore.Count)"

    Write-Step 'Checking existing Exchange objects'
    $sp = Get-ServicePrincipal -Identity $AppId -ErrorAction SilentlyContinue
    if ($sp) { Write-Note "Exchange service principal already exists: $($sp.DisplayName) (AppId $($sp.AppId))" } else { Write-Ok 'No Exchange service principal yet; will create.' }

    $scope = Get-ManagementScope -Identity $ScopeName -ErrorAction SilentlyContinue
    $wantFilter = "PrimarySmtpAddress -eq '$primary'"
    if ($scope) {
        Write-Note "Management scope '$ScopeName' exists. Filter: $($scope.RecipientFilter)"
        if ($scope.RecipientFilter -notmatch [regex]::Escape($primary)) { throw "Existing scope '$ScopeName' does not target $primary. Stopping; resolve manually (do not widen an existing scope)." }
    } else { Write-Ok 'No scope yet; will create.' }

    $assign = $null
    try { $assign = Get-ManagementRoleAssignment -RoleAssignee $AppId -Role $RoleName -ErrorAction Stop } catch { }
    if ($assign) { Write-Note "Role assignment already exists: $($assign.Name -join ', ')" } else { Write-Ok 'No role assignment yet; will create.' }

    if ($PlanOnly) {
        Write-Step 'WhatIf: nothing will be changed. Planned actions:'
        if (-not $sp)     { Write-Plan "New-ServicePrincipal -AppId $AppId -ObjectId $ServicePrincipalObjectId -DisplayName '$DisplayName'" }
        if (-not $scope)  { Write-Plan "New-ManagementScope -Name '$ScopeName' -RecipientRestrictionFilter `"$wantFilter`"" }
        if (-not $assign) { Write-Plan "New-ManagementRoleAssignment -App $AppId -Role '$RoleName' -CustomResourceScope '$ScopeName'" }
        Write-Plan 'Existing Send-As permissions left in place. Graph Mail.Send NOT used.'
        Write-Plan "Verify: Test-ServicePrincipalAuthorization -Identity $AppId -Resource $primary  (expect InScope True)"
        return
    }

    $ans = Read-Host "Create/modify Exchange RBAC objects in tenant $($conn.TenantID)? Type YES to continue"
    if ($ans -ne 'YES') { Write-Host 'Cancelled.'; return }

    # --- Writes (each explicit) ---
    Write-Step 'Exchange RBAC for Applications'
    if (-not $sp) {
        New-ServicePrincipal -AppId $AppId -ObjectId $ServicePrincipalObjectId -DisplayName $DisplayName | Out-Null
        Write-Ok "Created Exchange service principal '$DisplayName'"
    }
    if (-not $scope) {
        New-ManagementScope -Name $ScopeName -RecipientRestrictionFilter $wantFilter | Out-Null
        Write-Ok "Created management scope '$ScopeName' ($wantFilter)"
    }
    if (-not $assign) {
        New-ManagementRoleAssignment -App $AppId -Role $RoleName -CustomResourceScope $ScopeName | Out-Null
        Write-Ok "Created role assignment: $RoleName limited to '$ScopeName'"
    }

    # --- Verify ---
    Write-Step 'Verification (changes can take up to ~30 minutes to apply)'
    Write-Host "In-scope check ($primary):" -ForegroundColor Cyan
    Test-ServicePrincipalAuthorization -Identity $AppId -Resource $primary | Format-Table -AutoSize | Out-String | Write-Host

    if (-not $OutOfScopeMailbox) { $OutOfScopeMailbox = Read-Host 'Another mailbox to prove it is OUT of scope (Enter to skip)' }
    if ($OutOfScopeMailbox) {
        Write-Host "Out-of-scope check ($OutOfScopeMailbox) - expect InScope False:" -ForegroundColor Cyan
        Test-ServicePrincipalAuthorization -Identity $AppId -Resource $OutOfScopeMailbox | Format-Table -AutoSize | Out-String | Write-Host
    }

    $sendAsAfter = @(Get-RecipientPermission -Identity $primary -ErrorAction SilentlyContinue | Where-Object { $_.AccessRights -contains 'SendAs' })
    if ($sendAsAfter.Count -eq $sendAsBefore.Count) { Write-Ok "Existing Send-As entries unchanged ($($sendAsAfter.Count))" }
    else { Write-Host "Send-As count changed: $($sendAsBefore.Count) -> $($sendAsAfter.Count). Investigate." -ForegroundColor Red }
    Write-Note 'If InScope shows False for the target mailbox right after creation, wait and re-run the test; propagation can take up to ~30 minutes.'
    Write-Host "Log: $logExport"
}
catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
    throw
}
finally {
    Disconnect-ExchangeOnline -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
    Stop-Transcript | Out-Null
}
