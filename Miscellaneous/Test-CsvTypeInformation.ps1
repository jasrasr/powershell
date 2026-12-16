# Filename      : Test-CsvTypeInformation.ps1
# Revision      : 1.0.0
# Description   : Exports the same objects to CSV with and without type information, then compares the files
# Author        : Jason Lamb (with help from Claude)
# Created Date  : 2026-12-16
# Modified Date : 2026-12-16
# Changelog     : 1.0.0 - Initial version

[CmdletBinding()]
param(
    [string]$OutputPath = $(if ($PSExports) { $PSExports } else { $env:TEMP })
)

$ErrorActionPreference = 'Stop'

$default  = Join-Path $OutputPath 'csv-default.csv'
$withType = Join-Path $OutputPath 'csv-includetype.csv'
$legacy   = Join-Path $OutputPath 'csv-notypeinfo-legacy.csv'

# Same sample data for every export
$data = Get-Process | Select-Object -First 5 -Property Name, Id

# 1. PS7 default (no type line)
$data | Export-Csv -Path $default -Force

# 2. Explicitly include the #TYPE line
$data | Export-Csv -Path $withType -IncludeTypeInformation -Force

# 3. Legacy switch (triggers the obsolete warning on recent 7.x, no effect on output)
$data | Export-Csv -Path $legacy -NoTypeInformation -Force

# Show the first 3 lines of each file
foreach ($file in $default, $withType, $legacy) {
    Write-Host ("`n--- " + (Split-Path $file -Leaf) + " ---") -ForegroundColor Cyan
    Get-Content -Path $file -TotalCount 3
}

# Compare default vs IncludeTypeInformation (=> means only in the second file)
Write-Host "`n--- Compare default vs IncludeTypeInformation ---" -ForegroundColor Yellow
Compare-Object -ReferenceObject (Get-Content $default) -DifferenceObject (Get-Content $withType)

# Compare default vs legacy switch (expect no differences)
Write-Host "`n--- Compare default vs legacy -NoTypeInformation ---" -ForegroundColor Yellow
$legacyDiff = Compare-Object -ReferenceObject (Get-Content $default) -DifferenceObject (Get-Content $legacy)
if ($legacyDiff) { $legacyDiff } else { Write-Host 'Identical. The legacy switch did nothing.' -ForegroundColor Green }

# Example usage:
#   .\Test-CsvTypeInformation.ps1
#   .\Test-CsvTypeInformation.ps1 -OutputPath C:\Temp