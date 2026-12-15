# Filename: New-ArcBackendProdApp.ps1
# Revision : 1.0.4
# Description : Creates the production "ARC Backend" Entra app registration (federated to Vercel, no secret),
#               exposes access_as_user, pre-authorizes the ARC front-end app, grants Graph application
#               permissions with admin consent, adds owners, and adds MailTips.ReadBasic.Shared (delegated,
#               admin consent) to the existing ARC app. Safe to re-run; existing items are reused.
# Author : Jason Lamb (with help from Claude Code CLI)
# Created Date : 2026-12-15
# Modified Date : 2026-12-15
# Changelog :
# 1.0.0 initial release
# 1.0.4 -WhatIf captured as plan-only flag (no module-load noise)
# 1.0.3 sign-in always fresh (process-scope, no cached user), shows account and asks to confirm it is the admin, disconnects at end
# 1.0.2 add -UseDeviceCode; -WhatIf no longer blocks log/transcript
# 1.0.1 ARC app change is opt-in (-IncludeArcMailTips), separate confirmation, JSON backup, post-change verify with auto-restore
#
# Requires : Microsoft.Graph.Authentication module; an account that can consent for the tenant
#            (Cloud Application Administrator or Application Administrator can create/own apps;
#             admin consent for Graph application permissions needs Privileged Role Administrator
#             or Global Administrator).
# Usage    : .\New-ArcBackendProdApp.ps1 -WhatIf                         (read-only plan, changes nothing)
#            .\New-ArcBackendProdApp.ps1 -OwnerSearchName 'Tim Webster','Ray White'
#            .\New-ArcBackendProdApp.ps1 -OwnerUpn user1@domain.com,user2@domain.com
#
# NOT included on purpose: Graph Mail.Send (mail is limited to one mailbox through Exchange, separate ticket).
# NOT included: SharePoint site/list grants (requester will make those).
# Review by a qualified Cooper IT/security approver before running in production.

[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$AppName            = 'ARC Backend',
    [string]$ArcClientId        = 'eea57f7f-4e87-4556-ab62-96f3a15011da',
    [string]$FedIssuer          = 'https://oidc.vercel.com/cms-apps',
    [string]$FedSubject         = 'owner:cms-apps:project:altronic-arc:environment:production',
    [string]$FedAudience        = 'https://vercel.com/cms-apps',
    [string]$FedCredentialName  = 'vercel-production',
    [string[]]$OwnerUpn,
    [string[]]$OwnerSearchName  = @('Tim Webster', 'Ray White'),
    [switch]$IncludeArcMailTips,
    [switch]$UseDeviceCode
)

$ErrorActionPreference = 'Stop'
# Capture -WhatIf as a plan-only flag, then stop it leaking into module loading/sign-in.
# Plan-only mode returns before any write call below; all writes are explicit Invoke-Graph POST/PATCH calls.
$PlanOnly = [bool]$WhatIfPreference
$WhatIfPreference = $false

# --- Logging (standard psexports pattern) ---
$timestamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$logDir = $env:psexports
if (-not $logDir -or -not (Test-Path $logDir)) {
    $logDir = 'c:\temp\psexports'
    New-Item -ItemType Directory -Path $logDir -Force -WhatIf:$false | Out-Null
}
$logExport = Join-Path $logDir "New-ArcBackendProdApp_$timestamp.log"
Start-Transcript -Path $logExport -WhatIf:$false | Out-Null

function Write-Step($m) { Write-Host "`n== $m" -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host "   OK   $m" -ForegroundColor Green }
function Write-Note($m) { Write-Host "   NOTE $m" -ForegroundColor Yellow }
function Write-Plan($m) { Write-Host "   PLAN $m" -ForegroundColor Magenta }

function Invoke-Graph {
    param([string]$Method = 'GET', [string]$Uri, $Body)
    $p = @{ Method = $Method; Uri = $Uri; OutputType = 'PSObject' }
    if ($null -ne $Body) { $p.Body = ($Body | ConvertTo-Json -Depth 10); $p.ContentType = 'application/json' }
    Invoke-MgGraphRequest @p
}

try {
    if (-not (Get-Module -ListAvailable -Name Microsoft.Graph.Authentication)) {
        Write-Host 'Installing Microsoft.Graph.Authentication...' -ForegroundColor Cyan
        Install-Module Microsoft.Graph.Authentication -Scope CurrentUser -Force
    }
    Import-Module Microsoft.Graph.Authentication

    $scopes = 'Application.ReadWrite.All', 'AppRoleAssignment.ReadWrite.All',
              'DelegatedPermissionGrant.ReadWrite.All', 'Directory.Read.All'
    # Always start clean so a cached regular-user sign-in is never reused; sign in with the Entra ADMIN account.
    Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null
    if ($UseDeviceCode) { Connect-MgGraph -Scopes $scopes -UseDeviceCode -ContextScope Process -NoWelcome } else { Connect-MgGraph -Scopes $scopes -ContextScope Process -NoWelcome }
    $ctx = Get-MgContext
    Write-Host "Signed in as: $($ctx.Account)" -ForegroundColor Yellow
    $who = Read-Host 'Is this your Entra ADMIN account? (Y/N)'
    if ($who -notmatch '^(y|yes)$') { Disconnect-MgGraph | Out-Null; throw 'Not the admin account. Re-run and sign in with the admin account.' }
    Write-Host "Tenant: $($ctx.TenantId)   Account: $($ctx.Account)" -ForegroundColor Green

    $graphAppId = '00000003-0000-0000-c000-000000000000'
    $graphSp = (Invoke-Graph -Uri "https://graph.microsoft.com/v1.0/servicePrincipals?`$filter=appId eq '$graphAppId'").value[0]

    # --- Resolve Graph permission IDs by name (no hard-coded GUIDs) ---
    Write-Step 'Resolving Microsoft Graph permission IDs'
    $appRoleNames = 'Sites.Selected', 'User.ReadBasic.All', 'Lists.SelectedOperations.Selected'
    $appRoles = foreach ($n in $appRoleNames) {
        $r = $graphSp.appRoles | Where-Object { $_.value -eq $n -and $_.allowedMemberTypes -contains 'Application' }
        if (-not $r) { throw "Graph application permission '$n' not found in this tenant." }
        Write-Ok "$n (application) = $($r.id)"
        $r
    }
    $mailTips = $graphSp.oauth2PermissionScopes | Where-Object { $_.value -eq 'MailTips.ReadBasic.Shared' }
    if (-not $mailTips -and $IncludeArcMailTips) { throw "Graph delegated permission 'MailTips.ReadBasic.Shared' not found." }

    # --- Existing state ---
    Write-Step 'Checking existing state'
    $existing = (Invoke-Graph -Uri "https://graph.microsoft.com/v1.0/applications?`$filter=displayName eq '$AppName'").value
    if ($existing.Count -gt 1) { throw "More than one app named '$AppName' exists. Resolve manually." }
    $app = $existing | Select-Object -First 1
    if ($app) { Write-Note "App '$AppName' already exists (appId $($app.appId)); will reuse and fill gaps." }
    else      { Write-Ok "No existing '$AppName'; will create." }

    $arcApp = (Invoke-Graph -Uri "https://graph.microsoft.com/v1.0/applications?`$filter=appId eq '$ArcClientId'").value | Select-Object -First 1
    if (-not $arcApp) { throw "ARC app $ArcClientId not found." }
    Write-Ok "ARC app found: $($arcApp.displayName)"

    # --- Resolve owners ---
    Write-Step 'Resolving owners'
    $ownerIds = @()
    foreach ($u in $OwnerUpn) {
        $usr = Invoke-Graph -Uri "https://graph.microsoft.com/v1.0/users/$([uri]::EscapeDataString($u))"
        $ownerIds += [pscustomobject]@{ Id = $usr.id; Name = "$($usr.displayName) <$($usr.userPrincipalName)>" }
    }
    if (-not $OwnerUpn) {
        foreach ($n in $OwnerSearchName) {
            $hits = (Invoke-Graph -Uri "https://graph.microsoft.com/v1.0/users?`$filter=displayName eq '$n'").value
            if ($hits.Count -eq 1) { $ownerIds += [pscustomobject]@{ Id = $hits[0].id; Name = "$($hits[0].displayName) <$($hits[0].userPrincipalName)>" } }
            else { Write-Note "'$n' matched $($hits.Count) users; skipped. Re-run with -OwnerUpn." }
        }
    }
    $ownerIds | ForEach-Object { Write-Ok "Owner: $($_.Name)" }

    # --- Plan only ---
    if ($PlanOnly) {
        Write-Step 'WhatIf: nothing will be changed. Planned actions:'
        Write-Plan "Create/reuse single-tenant app '$AppName' (no secret, no cert, no redirect URIs) and its service principal"
        Write-Plan "Federated credential '$FedCredentialName': issuer=$FedIssuer subject=$FedSubject audience=$FedAudience"
        Write-Plan 'Application ID URI api://<clientId>; scope access_as_user (Admins and users)'
        Write-Plan "Pre-authorize $ArcClientId for access_as_user"
        Write-Plan ("Graph application permissions + admin consent: " + ($appRoleNames -join ', '))
        Write-Plan 'Mail.Send NOT added'
        Write-Plan ("Owners: " + (($ownerIds.Name) -join '; '))
        if ($IncludeArcMailTips) { Write-Plan 'LIVE ARC APP: back up current state, then ADD ONLY delegated MailTips.ReadBasic.Shared + tenant-wide consent' } else { Write-Plan 'ARC app untouched (run later with -IncludeArcMailTips)' }
        return
    }

    # --- Confirm tenant before writing ---
    $ans = Read-Host "Create/modify objects in tenant $($ctx.TenantId)? Type YES to continue"
    if ($ans -ne 'YES') { Write-Host 'Cancelled.'; return }

    # --- 1. App registration ---
    Write-Step 'App registration'
    if (-not $app) {
        $app = Invoke-Graph -Method POST -Uri 'https://graph.microsoft.com/v1.0/applications' -Body @{
            displayName    = $AppName
            signInAudience = 'AzureADMyOrg'
        }
        Write-Ok "Created $AppName appId=$($app.appId) objectId=$($app.id)"
    }
    $appUri = "https://graph.microsoft.com/v1.0/applications/$($app.id)"

    # --- 2. Service principal (enterprise application) ---
    $sp = (Invoke-Graph -Uri "https://graph.microsoft.com/v1.0/servicePrincipals?`$filter=appId eq '$($app.appId)'").value | Select-Object -First 1
    if (-not $sp) {
        $sp = Invoke-Graph -Method POST -Uri 'https://graph.microsoft.com/v1.0/servicePrincipals' -Body @{ appId = $app.appId }
        Write-Ok "Created enterprise application objectId=$($sp.id)"
    } else { Write-Ok "Enterprise application exists objectId=$($sp.id)" }

    # --- 3. Federated credential ---
    Write-Step 'Federated credential'
    $fics = (Invoke-Graph -Uri "$appUri/federatedIdentityCredentials").value
    if ($fics | Where-Object { $_.issuer -eq $FedIssuer -and $_.subject -eq $FedSubject }) {
        Write-Ok 'Matching federated credential already present'
    } else {
        Invoke-Graph -Method POST -Uri "$appUri/federatedIdentityCredentials" -Body @{
            name      = $FedCredentialName
            issuer    = $FedIssuer
            subject   = $FedSubject
            audiences = @($FedAudience)
        } | Out-Null
        Write-Ok "Added '$FedCredentialName'"
    }

    # --- 4. Expose an API ---
    Write-Step 'Expose an API'
    $scope = $app.api.oauth2PermissionScopes | Where-Object { $_.value -eq 'access_as_user' }
    $scopeId = if ($scope) { $scope.id } else { [guid]::NewGuid().ToString() }
    if (-not $scope) {
        $newScope = @{
            id = $scopeId; value = 'access_as_user'; type = 'User'; isEnabled = $true
            adminConsentDisplayName = 'Access ARC Backend as the signed-in user'
            adminConsentDescription = 'Allows ARC to call the ARC Backend API on behalf of the signed-in user.'
            userConsentDisplayName  = 'Access ARC Backend on your behalf'
            userConsentDescription  = 'Allows ARC to call the ARC Backend API on your behalf.'
        }
        $scopes = @($app.api.oauth2PermissionScopes) + $newScope | Where-Object { $_ }
        Invoke-Graph -Method PATCH -Uri $appUri -Body @{
            identifierUris = @("api://$($app.appId)")
            api = @{ oauth2PermissionScopes = @($scopes) }
        } | Out-Null
        Write-Ok "Set Application ID URI api://$($app.appId) and scope access_as_user"
    } else { Write-Ok 'Scope access_as_user already present' }

    # Pre-authorize ARC (separate PATCH after the scope exists)
    $app = Invoke-Graph -Uri "$appUri"
    $pre = @($app.api.preAuthorizedApplications)
    if ($pre | Where-Object { $_.appId -eq $ArcClientId }) { Write-Ok 'ARC already authorized' }
    else {
        $pre += @{ appId = $ArcClientId; delegatedPermissionIds = @($scopeId) }
        Invoke-Graph -Method PATCH -Uri $appUri -Body @{ api = @{ preAuthorizedApplications = $pre } } | Out-Null
        Write-Ok "Authorized client $ArcClientId for access_as_user"
    }

    # --- 5. API permissions (declared) ---
    Write-Step 'Declared API permissions'
    $rra = @($app.requiredResourceAccess)
    $g = $rra | Where-Object { $_.resourceAppId -eq $graphAppId }
    $access = @(); if ($g) { $access = @($g.resourceAccess) }
    foreach ($r in $appRoles) {
        if (-not ($access | Where-Object { $_.id -eq $r.id })) { $access += @{ id = $r.id; type = 'Role' } }
    }
    $rra = @($rra | Where-Object { $_.resourceAppId -ne $graphAppId }) + @{ resourceAppId = $graphAppId; resourceAccess = $access }
    Invoke-Graph -Method PATCH -Uri $appUri -Body @{ requiredResourceAccess = $rra } | Out-Null
    Write-Ok 'Declared Sites.Selected, User.ReadBasic.All, Lists.SelectedOperations.Selected'

    # --- 6. Admin consent for application permissions ---
    Write-Step 'Admin consent (application permissions)'
    $granted = (Invoke-Graph -Uri "https://graph.microsoft.com/v1.0/servicePrincipals/$($sp.id)/appRoleAssignments").value
    foreach ($r in $appRoles) {
        if ($granted | Where-Object { $_.appRoleId -eq $r.id }) { Write-Ok "$($r.value) already consented"; continue }
        Invoke-Graph -Method POST -Uri "https://graph.microsoft.com/v1.0/servicePrincipals/$($sp.id)/appRoleAssignments" -Body @{
            principalId = $sp.id; resourceId = $graphSp.id; appRoleId = $r.id
        } | Out-Null
        Write-Ok "Consented $($r.value)"
    }

    # --- 7. Owners ---
    Write-Step 'Owners'
    $curOwners = (Invoke-Graph -Uri "$appUri/owners").value.id
    foreach ($o in $ownerIds) {
        if ($curOwners -contains $o.Id) { Write-Ok "$($o.Name) already owner"; continue }
        try {
            Invoke-Graph -Method POST -Uri "$appUri/owners/`$ref" -Body @{ '@odata.id' = "https://graph.microsoft.com/v1.0/directoryObjects/$($o.Id)" } | Out-Null
            Write-Ok "Added owner $($o.Name)"
        } catch { Write-Note "Could not add owner $($o.Name): $($_.Exception.Message)" }
    }

    # --- 8. ARC app: MailTips.ReadBasic.Shared ---
    if ($IncludeArcMailTips) {
        Write-Step 'LIVE ARC APP: MailTips.ReadBasic.Shared (delegated) - additive only'
        $arcAns = Read-Host 'This changes the LIVE ARC app. Type ARC to continue, anything else skips it'
        if ($arcAns -ne 'ARC') { Write-Note 'ARC app change skipped by user.'; $IncludeArcMailTips = $false }
    }
    if ($IncludeArcMailTips) {
        # Backup of current state BEFORE any change
        $arcSpPre = (Invoke-Graph -Uri "https://graph.microsoft.com/v1.0/servicePrincipals?`$filter=appId eq '$ArcClientId'").value | Select-Object -First 1
        $preGrants = (Invoke-Graph -Uri "https://graph.microsoft.com/v1.0/oauth2PermissionGrants?`$filter=clientId eq '$($arcSpPre.id)'").value
        $backup = Join-Path $logDir "ARC-app-backup_$timestamp.json"
        @{ application = $arcApp; oauth2PermissionGrants = $preGrants } | ConvertTo-Json -Depth 15 | Set-Content -Path $backup -Encoding UTF8
        Write-Ok "Backup of ARC app + grants saved: $backup"
        $arcBefore = @($arcApp.requiredResourceAccess | ForEach-Object { $rid = $_.resourceAppId; $_.resourceAccess | ForEach-Object { "$rid|$($_.id)|$($_.type)" } })
        $arcUri = "https://graph.microsoft.com/v1.0/applications/$($arcApp.id)"
        $arcRra = @($arcApp.requiredResourceAccess)
        $ag = $arcRra | Where-Object { $_.resourceAppId -eq $graphAppId }
        $aAccess = @(); if ($ag) { $aAccess = @($ag.resourceAccess) }
        if (-not ($aAccess | Where-Object { $_.id -eq $mailTips.id })) {
            $aAccess += @{ id = $mailTips.id; type = 'Scope' }
            $arcRra = @($arcRra | Where-Object { $_.resourceAppId -ne $graphAppId }) + @{ resourceAppId = $graphAppId; resourceAccess = $aAccess }
            Invoke-Graph -Method PATCH -Uri $arcUri -Body @{ requiredResourceAccess = $arcRra } | Out-Null
            Write-Ok 'Declared MailTips.ReadBasic.Shared on ARC app (existing permissions preserved)'
        } else { Write-Ok 'Already declared' }

        $arcSp = (Invoke-Graph -Uri "https://graph.microsoft.com/v1.0/servicePrincipals?`$filter=appId eq '$ArcClientId'").value | Select-Object -First 1
        if (-not $arcSp) { throw 'ARC enterprise application not found; cannot grant consent.' }
        $grant = (Invoke-Graph -Uri "https://graph.microsoft.com/v1.0/oauth2PermissionGrants?`$filter=clientId eq '$($arcSp.id)' and resourceId eq '$($graphSp.id)' and consentType eq 'AllPrincipals'").value | Select-Object -First 1
        if ($grant) {
            $have = @($grant.scope -split '\s+' | Where-Object { $_ })
            if ($have -notcontains 'MailTips.ReadBasic.Shared') {
                $new = (($have + 'MailTips.ReadBasic.Shared') -join ' ')
                Invoke-Graph -Method PATCH -Uri "https://graph.microsoft.com/v1.0/oauth2PermissionGrants/$($grant.id)" -Body @{ scope = $new } | Out-Null
                Write-Ok 'Added MailTips.ReadBasic.Shared to existing tenant-wide grant'
            } else { Write-Ok 'Admin consent already present' }
        } else {
            Invoke-Graph -Method POST -Uri 'https://graph.microsoft.com/v1.0/oauth2PermissionGrants' -Body @{
                clientId = $arcSp.id; consentType = 'AllPrincipals'; resourceId = $graphSp.id; scope = 'MailTips.ReadBasic.Shared'
            } | Out-Null
            Write-Ok 'Created tenant-wide admin consent'
        }
        # Verify nothing was removed; restore from backup if so
        $arcAfterApp = Invoke-Graph -Uri $arcUri
        $arcAfter = @($arcAfterApp.requiredResourceAccess | ForEach-Object { $rid = $_.resourceAppId; $_.resourceAccess | ForEach-Object { "$rid|$($_.id)|$($_.type)" } })
        $lost = @($arcBefore | Where-Object { $arcAfter -notcontains $_ })
        if ($lost.Count -gt 0) {
            Write-Host "ARC app lost permissions: $($lost -join ', '). Restoring original list." -ForegroundColor Red
            Invoke-Graph -Method PATCH -Uri $arcUri -Body @{ requiredResourceAccess = @($arcApp.requiredResourceAccess) } | Out-Null
            throw 'ARC verification failed; original permission list restored. Backup: ' + $backup
        }
        Write-Ok "Verified: all $($arcBefore.Count) original ARC permissions still present"
        Write-Note "Rollback if ever needed: remove MailTips.ReadBasic.Shared from ARC API permissions/consent. Backup: $backup"
    }

    # --- Result ---
    Write-Step 'RESULT - send these back'
    Write-Host "App registration     : $AppName"
    Write-Host "Client (application) ID    : $($app.appId)" -ForegroundColor Green
    Write-Host "Enterprise app object ID   : $($sp.id)" -ForegroundColor Green
    Write-Host "App registration object ID : $($app.id)"
    Write-Host "Application ID URI         : api://$($app.appId)"
    Write-Host "Log: $logExport"
}
catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
    throw
}
finally {
    Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null
    Stop-Transcript -WhatIf:$false | Out-Null
}
