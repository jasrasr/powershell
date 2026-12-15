# Filename: Reset-MyAdminPassword.ps1
# Revision : 1.4.0
# Description : Lets a user change the password on their own admin.* account using a real password-change operation, or verify the current password by leaving the new password blank
# Author : Jason Lamb (with help from Claude Code CLI)
# Created Date : 2026-08-12
# Modified Date : 2026-12-15
# Changelog :
# 1.0.0 initial release
# 1.1.0 network reachability check now probes a server list first
# 1.2.0 added verify-only mode: leaving the new password blank now checks the current password (ValidateCredentials) and changes nothing, instead of cancelling
# 1.3.0 removed hard-coded domain name and probe IPs (public repo); now prompts for domain and server/IP, or accepts -Domain and -ProbeAddress
# 1.4.0 optional switches: -User (alias -SamAccountName), -Domain, and -Server (alias -ServerName, -ServerIP, -ProbeAddress; takes a name or IP, one or several); added help examples; any switch left off is prompted for

<#
.SYNOPSIS
Changes the password on your own admin.* account, or verifies the current password.

.DESCRIPTION
Lets a user change the password on their own admin.* account. Uses a real
password-change operation (requires the current password) so AD clears the
"must change password at next logon" flag correctly -- same effect as
changing it via an interactive logon, without needing RDP/console access.
Does not require the ActiveDirectory PowerShell module or any elevated rights.
Leave the new password blank to only verify the current password (nothing is changed).
Any switch not supplied is prompted for. No domain, server, or IP is stored in this script.

.PARAMETER User
The admin account name to use. Alias: SamAccountName. Prompted for if omitted.

.PARAMETER Domain
The domain name that holds the account. Prompted for if omitted.

.PARAMETER Server
A server name or IP used for the network reachability check. Accepts one or
several (comma-separated). Aliases: ServerName, ServerIP, ProbeAddress.
Prompted for if omitted.

.EXAMPLE
.\Reset-MyAdminPassword.ps1
Prompts for the user, domain, and server/IP, then the current and new passwords.

.EXAMPLE
.\Reset-MyAdminPassword.ps1 -User admin.jdoe -Domain corp.example.com -Server dc01.corp.example.com
Runs with the user, domain, and server supplied; only the passwords are prompted for.

.EXAMPLE
.\Reset-MyAdminPassword.ps1 -User admin.jdoe -Domain corp.example.com -ServerIP 192.0.2.10
Same as above, using an IP address for the reachability check (-ServerName and -ServerIP are aliases of -Server).

.EXAMPLE
.\Reset-MyAdminPassword.ps1 -Server dc01.corp.example.com,dc02.corp.example.com
Checks several servers; the check passes if any one answers.

.EXAMPLE
.\Reset-MyAdminPassword.ps1 -User admin.jdoe -Domain corp.example.com -Server dc01.corp.example.com
At the "New password" prompt press Enter with nothing typed to only verify the current password.
#>
[CmdletBinding()]
param(
    [Alias('SamAccountName')]
    [string]$User,

    [string]$Domain,

    [Alias('ServerName', 'ServerIP', 'ProbeAddress')]
    [string[]]$Server
)

$SamAccountName = $User

Add-Type -AssemblyName System.DirectoryServices.AccountManagement

function Open-Url {
    param([string]$Url)
    try {
        if ($IsLinux) {
            Start-Process 'xdg-open' $Url | Out-Null
        } elseif ($IsMacOS) {
            Start-Process 'open' $Url | Out-Null
        } else {
            Start-Process $Url | Out-Null
        }
    } catch {
        Write-Warning "Could not open the browser automatically: $($_.Exception.Message)"
    }
}

function ConvertFrom-SecureStringPlain {
    param([SecureString]$Secure)
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try {
        [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

function Test-DomainNetworkReachable {
    param([Parameter(Mandatory)][string[]]$ProbeAddresses)
    foreach ($addr in $ProbeAddresses) {
        if (Test-Connection -ComputerName $addr -Count 1 -Quiet -ErrorAction SilentlyContinue) {
            Write-Host "Network check passed (reached $addr)." -ForegroundColor Green
            return $true
        }
    }
    return $false
}

function Test-PasswordMeetsCriteria {
    param([string]$Password)
    $Password.Length -ge 12 -and
        $Password -cmatch '[A-Z]' -and
        $Password -cmatch '[a-z]' -and
        $Password -match '[0-9]' -and
        $Password -match '[^a-zA-Z0-9]'
}

function Read-NewPassword {
    param([int]$MaxAttempts = 5)

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $newPassword = Read-Host -Prompt 'New password (blank to only verify the current password)' -AsSecureString
        $newPlain = ConvertFrom-SecureStringPlain $newPassword
        # Empty string = verify-only mode; $null is reserved for "gave up / too many attempts"
        if ([string]::IsNullOrEmpty($newPlain)) { return '' }

        $confirmPassword = Read-Host -Prompt 'Confirm new password' -AsSecureString
        $confirmPlain = ConvertFrom-SecureStringPlain $confirmPassword

        if ($newPlain -ne $confirmPlain) {
            Write-Warning 'New password and confirmation do not match. Try again.'
            continue
        }
        if (-not (Test-PasswordMeetsCriteria $newPlain)) {
            Write-Warning 'New password does not meet the criteria above. Try again.'
            continue
        }
        return $newPlain
    }

    Write-Warning "Too many failed attempts ($MaxAttempts). Exiting without changing the password."
    Write-Host 'Opening a password generator so you can try again: https://jasr.me/pw' -ForegroundColor Red
    Open-Url 'https://jasr.me/pw'
    return $null
}

# Server/IP and domain are intentionally not stored in this script (public repo) -- supply by parameter or prompt
if (-not $Domain) {
    $Domain = Read-Host -Prompt 'Domain name, e.g. corp.example.com (blank to cancel)'
    if (-not $Domain) {
        Write-Host 'Cancelled. Password was not changed.' -ForegroundColor Red
        return
    }
}

if (-not $Server) {
    $probeInput = Read-Host -Prompt 'Server name or IP to test network reachability (separate several with commas, blank to cancel)'
    $Server = @($probeInput -split '[,;\s]+' | Where-Object { $_ })
    if (-not $Server) {
        Write-Host 'Cancelled. Password was not changed.' -ForegroundColor Red
        return
    }
}

if (-not (Test-DomainNetworkReachable -ProbeAddresses $Server)) {
    Write-Host 'Cannot reach the corporate network. Connect to VPN (or a Cooper network connection) and try again.' -ForegroundColor Red
    return
}

$context = New-Object System.DirectoryServices.AccountManagement.PrincipalContext(
    [System.DirectoryServices.AccountManagement.ContextType]::Domain, $Domain)

try {
    $user = $null
    while (-not $user) {
        if (-not $SamAccountName) {
            $SamAccountName = Read-Host -Prompt 'Admin account username (blank to cancel)'
            if (-not $SamAccountName) {
                Write-Host 'Cancelled. Password was not changed.' -ForegroundColor Red
                return
            }
        }

        $user = [System.DirectoryServices.AccountManagement.UserPrincipal]::FindByIdentity($context, $SamAccountName)

        if (-not $user) {
            Write-Warning "No account found for '$SamAccountName' in $Domain. Check for typos, or it may be a newly created account still replicating."
            $SamAccountName = $null
        }
    }

    Write-Host 'New password must be at least 12 characters and include at least 1 uppercase letter, 1 lowercase letter, 1 number, and 1 symbol.'

    $maxCurrentAttempts = 5
    $changed = $false
    $cancelled = $false
    $verified = $false

    :currentLoop for ($currentAttempt = 1; $currentAttempt -le $maxCurrentAttempts; $currentAttempt++) {
        $currentPassword = Read-Host -Prompt 'Current password' -AsSecureString
        $currentPlain = ConvertFrom-SecureStringPlain $currentPassword

        while ($true) {
            $newPlain = Read-NewPassword
            if ($null -eq $newPlain) {
                Write-Host 'Cancelled. Password was not changed.' -ForegroundColor Red
                $cancelled = $true
                break currentLoop
            }

            if ($newPlain -eq '') {
                # No new password entered: just verify the current password, change nothing
                if ($context.ValidateCredentials($SamAccountName, $currentPlain)) {
                    Write-Host "Current password is correct for $SamAccountName. Password was not changed." -ForegroundColor Green
                    $verified = $true
                    break currentLoop
                }
                Write-Host "Current password is incorrect for $SamAccountName (or the account is locked, disabled, or flagged to change password at next logon). ($currentAttempt/$maxCurrentAttempts)" -ForegroundColor Red
                break
            }

            try {
                $user.ChangePassword($currentPlain, $newPlain)
                Write-Host "Password changed successfully for $SamAccountName." -ForegroundColor Green
                $changed = $true
                break currentLoop
            } catch [System.DirectoryServices.AccountManagement.PasswordException] {
                $inner = $_.Exception
                while ($inner.InnerException) { $inner = $inner.InnerException }

                # 0x80070056 / 0x8007052E: the current password was wrong -- go back and re-enter it, not the new one
                if ($inner.HResult -in @(-2147024810, -2147023570)) {
                    Write-Host "Current password is incorrect for $SamAccountName. ($currentAttempt/$maxCurrentAttempts)" -ForegroundColor Red
                    break
                }

                Write-Warning "Password rejected by the domain: $($inner.Message)"
                Write-Host 'Pick a different password (it may have been used recently or blocked by policy).'
            }
        }
    }

    if (-not $changed -and -not $cancelled -and -not $verified) {
        Write-Host "Too many incorrect current-password attempts ($maxCurrentAttempts). Exiting without changing the password." -ForegroundColor Red
    }
} catch {
    Write-Error "Password change failed: $($_.Exception.Message)"
} finally {
    $currentPlain = $null
    $newPlain = $null
    $context.Dispose()
}
