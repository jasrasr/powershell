# Filename: Get-OfficeUnpackedSize.ps1
# Revision : 1.0.0
# Description : Shows the packed and unpacked size of xlsx, docx, and pptx files and their largest internal parts
# Author : Jason Lamb (with help from Claude Sonnet 5.6)
# Created Date : 2026-12-30
# Modified Date : 2026-12-30
# Changelog :
# 1.0.0 initial release

[CmdletBinding()]
param(
    # File to inspect (xlsx, xlsm, docx, pptx, or any other zip-based file).
    [Parameter(Mandatory)]
    [string]$Path,

    # Number of largest internal parts to list.
    [int]$Top = 10
)

$ErrorActionPreference = 'Stop'

$file = Get-Item -LiteralPath $Path
$zip = [System.IO.Compression.ZipFile]::OpenRead($file.FullName)

try {
    $unpacked = ($zip.Entries | Measure-Object -Property Length -Sum).Sum

    [pscustomobject]@{
        File       = $file.Name
        OnDiskMB   = [math]::Round($file.Length / 1MB, 2)
        UnpackedMB = [math]::Round($unpacked / 1MB, 2)
        Parts      = $zip.Entries.Count
    } | Format-List | Out-Host

    $zip.Entries |
        Sort-Object -Property Length -Descending |
        Select-Object -First $Top -Property FullName,
            @{ Name = 'UnpackedMB'; Expression = { [math]::Round($_.Length / 1MB, 2) } },
            @{ Name = 'PackedMB'; Expression = { [math]::Round($_.CompressedLength / 1MB, 2) } } |
        Format-Table -AutoSize |
        Out-Host
}
finally {
    $zip.Dispose()
}

# Example usage:
# .\Get-OfficeUnpackedSize.ps1 -Path 'C:\Temp\C_parts_11162026 - Copy.xlsx'
# .\Get-OfficeUnpackedSize.ps1 -Path '.\Report.docx' -Top 5