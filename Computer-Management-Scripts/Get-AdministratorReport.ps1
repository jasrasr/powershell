# Filename: Get-AdministratorReport.ps1
# Revision : 1.2.0
# Description : Lists a server's local Administrators and the domain admin groups, with nested groups expanded
# Created Date : 2026-12-22
# Modified Date : 2026-12-22
# Changelog :
#   1.0.0 - Initial release
#   1.1.0 - Made generic: -Server is now required; output defaults to the current folder
#   1.2.0 - Output defaults to $PSExports again, with a warning and fallback if it is not set or not found

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Server,
    [string[]]$DomainGroup = @('Domain Admins', 'Administrators', 'Enterprise Admins'),
    [string]$OutputDirectory = $(if ($PSExports) { $PSExports } else { $env:PSExports })
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory

if (-not $OutputDirectory -or -not (Test-Path -LiteralPath $OutputDirectory -PathType Container)) {
    $fallback = 'C:\temp\psexports'
    $reason = if ($OutputDirectory) { "Output folder '$OutputDirectory' was not found" } else { '$PSExports is not set' }
    Write-Warning "$reason. Saving to $fallback instead."
    $null = New-Item -ItemType Directory -Path $fallback -Force
    $OutputDirectory = $fallback
}

$netbios = (Get-ADDomain).NetBIOSName

function New-Row {
    param($Source, $Via, $Account, $Name, $Type, $Enabled)
    [pscustomobject]@{
        Source  = $Source
        Via     = $Via
        Account = $Account
        Name    = $Name
        Type    = $Type
        Enabled = $Enabled
    }
}

function Get-GroupRow {
    param($Source, $Group)
    try {
        $members = @(Get-ADGroupMember -Identity $Group -Recursive)
    }
    catch {
        Write-Warning "Could not expand ${Group} - $($_.Exception.Message)"
        return New-Row $Source $Group '(expansion failed)' $null 'error' $null
    }
    if (-not $members) {
        return New-Row $Source $Group '(no members)' $null $null $null
    }
    foreach ($m in $members) {
        $enabled = switch ($m.objectClass) {
            'user'     { (Get-ADUser -Identity $m.distinguishedName).Enabled }
            'computer' { (Get-ADComputer -Identity $m.distinguishedName).Enabled }
            default    { $null }
        }
        New-Row $Source $Group $m.SamAccountName $m.name $m.objectClass $enabled
    }
}

# Local Administrators on the server
$lines = @(Invoke-Command -ComputerName $Server -ScriptBlock { net localgroup Administrators })
$separator = $lines | Where-Object { $_ -match '^-{5,}' } | Select-Object -First 1
if (-not $separator) { throw "Could not read the local Administrators group on ${Server}" }

$localMembers = $lines |
    Select-Object -Skip ($lines.IndexOf($separator) + 1) |
    Where-Object { $_ -and $_ -notmatch '^The command completed' }

$report = @(
    foreach ($entry in $localMembers) {
        $prefix, $sam = $entry -split '\\', 2
        $adObject = $null
        if ($sam -and $prefix -eq $netbios) {
            $adObject = Get-ADObject -LDAPFilter "(sAMAccountName=$sam)"
        }

        if ($adObject.ObjectClass -eq 'group') {
            Get-GroupRow "$Server local Administrators" $sam
        }
        elseif ($adObject.ObjectClass -eq 'user') {
            $user = Get-ADUser -Identity $adObject.DistinguishedName
            New-Row "$Server local Administrators" '(direct)' $sam $user.Name 'user' $user.Enabled
        }
        else {
            # Local accounts and anything outside this domain are listed as-is
            New-Row "$Server local Administrators" '(direct)' $entry $null 'not expanded' $null
        }
    }

    foreach ($group in $DomainGroup) {
        Get-GroupRow 'Domain' $group
    }
)

$path = Join-Path $OutputDirectory "AdministratorReport_${Server}_$(Get-Date -Format 'yyyyMMdd-HHmmss').csv"
$report | Export-Csv -Path $path
$report | Sort-Object Source, Via, Account | Format-Table -AutoSize
Write-Host "Saved to $path"

# Example usage:
#   .\Get-AdministratorReport.ps1 -Server 'SERVER01'
#   .\Get-AdministratorReport.ps1 -Server 'SERVER01' -OutputDirectory 'C:\Temp'