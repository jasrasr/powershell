# Filename: Remove-ExcelSapIcons.ps1
# Revision : 1.0.0
# Description : Removes SAP export icon pictures from xlsx/xlsm files and saves copies with a -noicons suffix in a NoIcons folder
# Author : Jason Lamb (with help from Claude Sonnet 5.6)
# Created Date : 2026-12-30
# Modified Date : 2026-12-30
# Changelog :
# 1.0.0 initial release

[CmdletBinding()]
param(
    # A single workbook or a folder of workbooks.
    [Parameter(Mandatory)]
    [string]$Path,

    # Include subfolders when Path is a folder.
    [switch]$Recurse,

    # File names to ignore (wildcard). Use -Exclude '' to include everything.
    [string]$Exclude = '* - Copy*',

    # Where to write the copies. Default is a NoIcons folder beside each source file.
    [string]$OutputFolder,

    # Overwrite existing -noicons files.
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

function Resolve-PartName {
    param([string]$BasePart, [string]$Target)
    $base = [uri]::new("http://part/$BasePart")
    [uri]::UnescapeDataString([uri]::new($base, $Target).AbsolutePath).TrimStart('/')
}

function Get-RelsName {
    param([string]$Part)
    $slash = $Part.LastIndexOf('/')
    '{0}/_rels/{1}.rels' -f $Part.Substring(0, $slash), $Part.Substring($slash + 1)
}

function Read-PartXml {
    param($Zip, [string]$Name)
    $doc = [System.Xml.XmlDocument]::new()
    $doc.PreserveWhitespace = $true
    $stream = $Zip.GetEntry($Name).Open()
    try { $doc.Load($stream) } finally { $stream.Dispose() }
    $doc
}

function Save-PartXml {
    param($Zip, [string]$Name, [System.Xml.XmlDocument]$Doc)
    $Zip.GetEntry($Name).Delete()
    $stream = $Zip.CreateEntry($Name, [System.IO.Compression.CompressionLevel]::Optimal).Open()
    try { $Doc.Save($stream) } finally { $stream.Dispose() }
}

function ConvertTo-ColumnNumber {
    param([string]$CellRef)
    $number = 0
    foreach ($char in ($CellRef -replace '\d').ToCharArray()) { $number = $number * 26 + ([int]$char - 64) }
    $number
}

function ConvertTo-ColumnName {
    param([int]$Number)
    $name = ''
    while ($Number -gt 0) {
        $remainder = ($Number - 1) % 26
        $name = [string][char](65 + $remainder) + $name
        $Number = [math]::Floor(($Number - 1) / 26)
    }
    $name
}

# Writes text into the cells where removed icons carried information.
function Set-IconText {
    param([System.Xml.XmlDocument]$Sheet, [hashtable]$Icons, [hashtable]$BlankStrings)

    $ns = $Sheet.DocumentElement.NamespaceURI
    $rows = @($Sheet.DocumentElement['sheetData'].ChildNodes | Where-Object LocalName -EQ 'row')
    $dataRows = @($rows | Where-Object { [int]$_.GetAttribute('r') -gt 1 }).Count
    $textByRow = @{}

    foreach ($column in $Icons.Keys) {
        $found = @($Icons[$column].GetEnumerator() | Where-Object Key -GT 1)
        $kinds = @($found.Value | Sort-Object -Unique)

        # The same icon on every data row tells you nothing, so leave the column blank.
        if ($kinds.Count -le 1 -and $found.Count -ge $dataRows) { continue }

        foreach ($item in $found) {
            if (-not $textByRow.ContainsKey($item.Key)) { $textByRow[$item.Key] = @{} }
            $textByRow[$item.Key][$column] = if ($kinds.Count -eq 1) { 'Yes' } else { $item.Value }
        }
    }

    foreach ($row in $rows) {
        $rowNumber = [int]$row.GetAttribute('r')
        if (-not $textByRow.ContainsKey($rowNumber)) { continue }

        $cells = @{}
        foreach ($cell in $row.ChildNodes) {
            if ($cell.LocalName -eq 'c') { $cells[(ConvertTo-ColumnNumber $cell.GetAttribute('r'))] = $cell }
        }

        foreach ($column in ($textByRow[$rowNumber].Keys | Sort-Object)) {
            $cell = $cells[$column]
            if (-not $cell) {
                $cell = $Sheet.CreateElement('c', $ns)
                $cell.SetAttribute('r', "$(ConvertTo-ColumnName $column)$rowNumber")
                $next = $cells.Keys | Where-Object { $_ -gt $column } | Sort-Object | Select-Object -First 1
                if ($next) { [void]$row.InsertBefore($cell, $cells[$next]) } else { [void]$row.AppendChild($cell) }
                $cells[$column] = $cell
            }
            else {
                # A shared string cell holds an index number, so look up whether that string is blank.
                $isBlank = if ($cell['f']) { $false }
                elseif ($cell.GetAttribute('t') -eq 's') { $BlankStrings.ContainsKey($cell['v'].InnerText) }
                else { [string]::IsNullOrWhiteSpace($cell.InnerText) }

                if (-not $isBlank) { continue }   # never overwrite existing content
            }

            while ($cell.HasChildNodes) { [void]$cell.RemoveChild($cell.FirstChild) }
            $cell.SetAttribute('t', 'inlineStr')
            $inline = $Sheet.CreateElement('is', $ns)
            $text = $Sheet.CreateElement('t', $ns)
            $text.InnerText = $textByRow[$rowNumber][$column]
            [void]$inline.AppendChild($text)
            [void]$cell.AppendChild($inline)
        }
    }
}

# Removes SAP icons from the workbook copy and returns how many were removed.
function Remove-IconFromWorkbook {
    param([string]$File)

    $removed = 0
    $zip = [System.IO.Compression.ZipFile]::Open($File, [System.IO.Compression.ZipArchiveMode]::Update)
    try {
        $blankStrings = @{}
        if ($zip.GetEntry('xl/sharedStrings.xml')) {
            $strings = Read-PartXml $zip 'xl/sharedStrings.xml'
            $index = 0
            foreach ($si in $strings.DocumentElement.ChildNodes) {
                if ($si.LocalName -ne 'si') { continue }
                if ([string]::IsNullOrWhiteSpace($si.InnerText)) { $blankStrings["$index"] = $true }
                $index++
            }
        }

        $sheetNames = @($zip.Entries.FullName | Where-Object { $_ -match '^xl/worksheets/[^/]+\.xml$' })
        foreach ($sheetName in $sheetNames) {
            $sheetRelsName = Get-RelsName $sheetName
            if (-not $zip.GetEntry($sheetRelsName)) { continue }

            $sheetRels = Read-PartXml $zip $sheetRelsName
            $drawingRel = $sheetRels.DocumentElement.ChildNodes | Where-Object { $_.Type -like '*/drawing' } | Select-Object -First 1
            if (-not $drawingRel) { continue }

            $drawingName = Resolve-PartName $sheetName $drawingRel.Target
            $drawing = Read-PartXml $zip $drawingName
            $icons = @{}
            $count = 0

            foreach ($anchor in @($drawing.DocumentElement.ChildNodes)) {
                if ($anchor.LocalName -notin 'twoCellAnchor', 'oneCellAnchor' -or -not $anchor['xdr:pic']) { continue }

                # SAP icons are described as @XX@ or @XX\QTooltip@. Other pictures are kept.
                $descr = $anchor['xdr:pic']['xdr:nvPicPr']['xdr:cNvPr'].GetAttribute('descr')
                if ($descr -notmatch '^@([^\\@]+)(?:\\Q([^@]*))?@$') { continue }

                $label = if ($Matches[2]) { $Matches[2] } else { $Matches[1] }
                $column = [int]$anchor['xdr:from']['xdr:col'].InnerText + 1
                $rowNumber = [int]$anchor['xdr:from']['xdr:row'].InnerText + 1
                if (-not $icons.ContainsKey($column)) { $icons[$column] = @{} }
                $icons[$column][$rowNumber] = $label

                [void]$drawing.DocumentElement.RemoveChild($anchor)
                $count++
            }

            if ($count -eq 0) { continue }
            $removed += $count

            $sheet = Read-PartXml $zip $sheetName
            Set-IconText -Sheet $sheet -Icons $icons -BlankStrings $blankStrings

            $anchorsLeft = @($drawing.DocumentElement.ChildNodes | Where-Object NodeType -EQ 'Element').Count
            if ($anchorsLeft -gt 0) {
                Save-PartXml $zip $drawingName $drawing
            }
            else {
                # Nothing else on the drawing layer, so remove the layer completely.
                $node = $sheet.DocumentElement['drawing']
                if ($node) { [void]$sheet.DocumentElement.RemoveChild($node) }
                [void]$sheetRels.DocumentElement.RemoveChild($drawingRel)
                Save-PartXml $zip $sheetRelsName $sheetRels

                $drawingRelsName = Get-RelsName $drawingName
                $media = @()
                if ($zip.GetEntry($drawingRelsName)) {
                    $drawingRels = Read-PartXml $zip $drawingRelsName
                    $media = @($drawingRels.DocumentElement.ChildNodes |
                        Where-Object { $_.Type -like '*/image' -and $_.TargetMode -ne 'External' } |
                        ForEach-Object { Resolve-PartName $drawingName $_.Target })
                    $zip.GetEntry($drawingRelsName).Delete()
                }
                $zip.GetEntry($drawingName).Delete()

                # Delete images that no other part still points to.
                $stillUsed = foreach ($relsName in @($zip.Entries.FullName -like '*.rels')) {
                    $rels = Read-PartXml $zip $relsName
                    $owner = $relsName -replace '_rels/', '' -replace '\.rels$', ''
                    foreach ($rel in $rels.DocumentElement.ChildNodes) {
                        if ($rel.Type -like '*/image' -and $rel.TargetMode -ne 'External') { Resolve-PartName $owner $rel.Target }
                    }
                }
                foreach ($image in ($media | Sort-Object -Unique)) {
                    if ($image -notin $stillUsed -and $zip.GetEntry($image)) { $zip.GetEntry($image).Delete() }
                }

                $types = Read-PartXml $zip '[Content_Types].xml'
                foreach ($override in @($types.DocumentElement.ChildNodes)) {
                    if ($override.PartName -eq "/$drawingName") { [void]$types.DocumentElement.RemoveChild($override) }
                }
                Save-PartXml $zip '[Content_Types].xml' $types
            }

            Save-PartXml $zip $sheetName $sheet
        }
    }
    finally {
        $zip.Dispose()
    }
    $removed
}

$item = Get-Item -LiteralPath $Path
$files = if ($item.PSIsContainer) {
    Get-ChildItem -LiteralPath $item.FullName -File -Recurse:$Recurse
}
else {
    $item
}

$files = @($files | Where-Object {
        $_.Extension -in '.xlsx', '.xlsm' -and
        $_.Name -notlike '~$*' -and $_.Name -notlike $Exclude -and
        $_.BaseName -notlike '*-noicons' -and
        $_.Directory.Name -ne 'NoIcons'
    })

$results = foreach ($file in $files) {
    $folder = if ($OutputFolder) { $OutputFolder } else { Join-Path $file.DirectoryName 'NoIcons' }
    $target = Join-Path $folder "$($file.BaseName)-noicons$($file.Extension)"
    $temp = Join-Path ([System.IO.Path]::GetTempPath()) "$([guid]::NewGuid())$($file.Extension)"
    $count = 0
    $newSize = $null

    try {
        if ((Test-Path -LiteralPath $target) -and -not $Force) {
            $status = 'Skipped, output already exists'
        }
        else {
            Write-Host "Processing $($file.Name)..."
            Copy-Item -LiteralPath $file.FullName -Destination $temp
            Set-ItemProperty -LiteralPath $temp -Name IsReadOnly -Value $false
            $count = Remove-IconFromWorkbook -File $temp

            if ($count -gt 0) {
                [void][System.IO.Directory]::CreateDirectory($PSCmdlet.GetUnresolvedProviderPathFromPSPath($folder))
                Move-Item -LiteralPath $temp -Destination $target -Force
                $newSize = [math]::Round((Get-Item -LiteralPath $target).Length / 1MB, 2)
                $status = 'Created'
            }
            else {
                $status = 'No SAP icons found'
            }
        }
    }
    catch {
        $status = "Failed: $($_.Exception.Message)"
    }
    finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
    }

    [pscustomobject]@{
        File         = $file.Name
        IconsRemoved = $count
        OriginalMB   = [math]::Round($file.Length / 1MB, 2)
        NewMB        = $newSize
        Status       = $status
    }
}

$results | Format-Table -AutoSize -Wrap | Out-Host

# Example usage:
# .\Remove-ExcelSapIcons.ps1 -Path 'C:\Temp\C parts 11162026.xlsx'
# .\Remove-ExcelSapIcons.ps1 -Path 'C:\Temp\GIB SS Updates' -Recurse
