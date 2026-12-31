# Filename: Get-OfficeSizeReport.ps1
# Revision : 1.0.0
# Description : Reports on-disk and unpacked size for every Office file in a folder and exports the results to CSV
# Author : Jason Lamb (with help from Claude Sonnet 5.6)
# Created Date : 2026-12-30
# Modified Date : 2026-12-30
# Changelog :
# 1.0.0 initial release

[CmdletBinding()]
param(
    # Folder to scan.
    [Parameter(Mandatory)]
    [string]$Path,

    # Include subfolders.
    [switch]$Recurse,

    # File names to ignore (wildcard). Use -Exclude '' to include everything.
    [string]$Exclude = '* - Copy*',

    # CSV output path. Default is $PSExports, or the current folder if $PSExports is not set.
    [string]$CsvPath
)

$ErrorActionPreference = 'Stop'

if (-not $CsvPath) {
    $exportFolder = if ($PSExports) { $PSExports } else { (Get-Location).Path }
    $CsvPath = Join-Path $exportFolder "OfficeSizeReport_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
}

$root = (Get-Item -LiteralPath $Path).FullName
$files = Get-ChildItem -LiteralPath $root -File -Recurse:$Recurse |
    Where-Object { $_.Extension -in '.xlsx', '.xlsm', '.docx', '.pptx' -and $_.Name -notlike '~$*' -and $_.Name -notlike $Exclude }

$results = @(foreach ($file in $files) {
        $unpacked = $null
        $note = ''
        $zip = $null
        try {
            $zip = [System.IO.Compression.ZipFile]::OpenRead($file.FullName)
            $unpacked = [math]::Round(($zip.Entries | Measure-Object -Property Length -Sum).Sum / 1MB, 2)
        }
        catch {
            $note = "Could not read: $($_.Exception.Message)"
        }
        finally {
            if ($zip) { $zip.Dispose() }
        }

        [pscustomobject]@{
            File       = [System.IO.Path]::GetRelativePath($root, $file.FullName)
            OnDiskMB   = [math]::Round($file.Length / 1MB, 2)
            UnpackedMB = $unpacked
            Note       = $note
        }
    })

if (-not $results) {
    Write-Warning "No Office files found in $root"
    return
}

$results = $results | Sort-Object -Property UnpackedMB -Descending
$results | Format-Table -AutoSize | Out-Host
$results | Export-Csv -LiteralPath $CsvPath
Write-Host "Exported $(@($results).Count) files to $CsvPath"

# Example usage:
# .\Get-OfficeSizeReport.ps1 -Path 'C:\Temp\GIB SS Updates' -Recurse
