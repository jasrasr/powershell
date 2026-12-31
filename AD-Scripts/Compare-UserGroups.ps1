# Filename: Compare-UserGroups.ps1
# Revision : 1.3.0
# Description : Compare group memberships of two users (on-prem AD, optionally Entra cloud-only groups)
# Author : Jason Lamb (with help from Claude)
# Created Date : 2026-12-30
# Modified Date : 2026-12-30
# Changelog :
#   1.0.0 - Initial version
#   1.1.0 - Prompt for both users instead of hardcoded defaults
#   1.2.0 - Include group Description and Notes
#   1.3.0 - Prompt to select the domain controller to query

[CmdletBinding()]
param(
    [string]$User1,
    [string]$User2,
    [string]$Server,
    [switch]$IncludeEntra,
    [string]$OutputFolder = $(if ($PSExports) { $PSExports } else { $PWD.Path })
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory

# Prompt for any user not passed on the command line
while ([string]::IsNullOrWhiteSpace($User1)) { $User1 = Read-Host 'First username (first.last)' }
while ([string]::IsNullOrWhiteSpace($User2)) { $User2 = Read-Host 'Second username (first.last)' }
$User1 = $User1.Trim()
$User2 = $User2.Trim()

# Pick a domain controller if -Server was not passed
if (-not $Server) {
    $dcs = @(Get-ADDomainController -Filter * | Sort-Object -Property Site, HostName)

    for ($i = 0; $i -lt $dcs.Count; $i++) {
        Write-Host ('{0,3}. {1}  (site {2})' -f ($i + 1), $dcs[$i].HostName, $dcs[$i].Site)
    }

    while (-not $Server) {
        $choice = "$(Read-Host 'Select a number or type a server name (Enter = automatic)')".Trim()
        $number = 0

        if (-not $choice) {
            $Server = "$((Get-ADDomainController -Discover).HostName)"
        }
        elseif ([int]::TryParse($choice, [ref]$number)) {
            if ($number -ge 1 -and $number -le $dcs.Count) { $Server = "$($dcs[$number - 1].HostName)" }
            else { Write-Warning "Enter a number from 1 to $($dcs.Count)" }
        }
        else {
            $Server = $choice
        }
    }
}
Write-Host "Querying ${Server}"

function Get-UserGroupList {
    param([string]$SamAccountName)

    $user = Get-ADUser -Server $Server -Identity $SamAccountName -Properties MemberOf, PrimaryGroup

    # Direct AD memberships, plus the primary group (not listed in MemberOf)
    foreach ($dn in @($user.MemberOf) + $user.PrimaryGroup) {
        $group = Get-ADGroup -Server $Server -Identity $dn -Properties Description, info
        [pscustomobject]@{ Source = 'AD'; Id = $group.DistinguishedName; Name = $group.Name; Description = $group.Description; Notes = $group.info }
    }

    if ($IncludeEntra) {
        # Cloud-only groups; synced groups are already covered by the AD list
        Get-MgUserMemberOf -UserId $user.UserPrincipalName -All |
            Where-Object {
                $_.AdditionalProperties['@odata.type'] -eq '#microsoft.graph.group' -and
                -not $_.AdditionalProperties['onPremisesSyncEnabled']
            } |
            ForEach-Object {
                [pscustomobject]@{ Source = 'Entra'; Id = $_.Id; Name = $_.AdditionalProperties['displayName']; Description = $_.AdditionalProperties['description']; Notes = $null }
            }
    }
}

if ($IncludeEntra) {
    # Sign in with the admin account when prompted
    Connect-MgGraph -Scopes 'User.Read.All', 'GroupMember.Read.All' -NoWelcome
}

$groups1 = @(Get-UserGroupList -SamAccountName $User1)
$groups2 = @(Get-UserGroupList -SamAccountName $User2)

$results = @($groups1) + @($groups2) |
    Group-Object -Property Source, Id |
    ForEach-Object {
        $item = $_.Group[0]
        $in1 = $item.Id -in $groups1.Id
        $in2 = $item.Id -in $groups2.Id
        [pscustomobject]@{
            Status      = if ($in1 -and $in2) { 'Both' } elseif ($in1) { "Only $User1" } else { "Only $User2" }
            Source      = $item.Source
            Group       = $item.Name
            Description = $item.Description
            Notes       = $item.Notes
        }
    } |
    Sort-Object -Property Status, Source, Group

$results | Format-Table -AutoSize -Wrap

$csv = Join-Path $OutputFolder "GroupCompare_${User1}_${User2}_$(Get-Date -Format yyyyMMdd-HHmmss).csv"
$results | Export-Csv -Path $csv
Write-Host "Saved to ${csv}"

# Example usage:
#   .\Compare-UserGroups.ps1
#   .\Compare-UserGroups.ps1 -IncludeEntra
#   .\Compare-UserGroups.ps1 -Server dc01.contoso.com
#   .\Compare-UserGroups.ps1 -User1 first.last -User2 other.person