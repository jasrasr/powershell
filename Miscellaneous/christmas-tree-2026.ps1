# Revision : 2
# Description : Animated Christmas tree with blinking star, alternating green/ornament lights,
#               brown trunk, extended greeting, and press-to-stop animation.
# Author : Jason Lamb (with help from ChatGPT)
# Created Date : 2025-12-05

# After publishing this file to GitHub, run this from a PowerShell terminal:
# & ([scriptblock]::Create((irm 'https://raw.githubusercontent.com/jasrasr/powershell/main/Miscellaneous/christmas-tree-2026-rev2.ps1')))

[CmdletBinding()]
param(
    [ValidateRange(1, 2147483647)]
    [int]$RepeatCount = 10,

    [ValidateRange(1, 2147483647)]
    [int]$FrameDelayMS = 100,

    # Stop after RepeatCount frames, even in an interactive terminal.
    [switch]$FixedFrames
)
# Windows PowerShell 5.1 does not recognize the PowerShell 7 escape literal.
$escape = [char]27
$interactiveConsole = $Host.Name -eq 'ConsoleHost' -and
    -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected
$useAnsi = $interactiveConsole -and $Host.UI.SupportsVirtualTerminal
$RunUntilKey = $interactiveConsole -and -not $FixedFrames

$starCounts = @(
0,
1,3,5,7,9,13,
7,11,15,19,
11,15,19,23,
13,17,19,23,
5,5,5
)

# Updated greeting with your extra lines
$greet = @(
    ""
    "A"
    "VERY"
    "MERRY"
    "CHRISTMAS"
    ""
    "AND"
    ""
    "OUR BEST WISHES"
    "FOR THE"
    "NEW YEAR"
    ""
    "Sincerely,"
    "Cooper/Altronic"
    "IT Department"
    ""
)

if ($RunUntilKey) {
    $greet += 'Press any key', 'to stop.'
}

# Allowed ornament colors (no black)
$ornamentColors = @(
    34,32,36,31,35,33,37,90,
    94,92,96,91,95,93,97
)

$maxStars = ($starCounts | Measure-Object -Maximum).Maximum
$compactLayout = $interactiveConsole -and [Console]::WindowWidth -lt 81
$treeMargin = 10
$greetingColumn = 58
if ($compactLayout) {
    $treeMargin = 1
    $greetingColumn = $maxStars + 2
}

# Build tree rows once
$treeRows = foreach ($count in $starCounts) {
    $spaces = " " * [math]::Floor(($maxStars - $count) / 2 + $treeMargin)
    $spaces + ("*" * $count)
}

$maxLines = [math]::Max($treeRows.Count, $greet.Count)

# -------- FRAME GENERATION FUNCTION --------
function New-TreeFrame {
    param([int]$FrameIndex)

    $lines = New-Object System.Collections.Generic.List[string]
    $blinkColor = if ($FrameIndex % 2 -eq 0) { 97 } else { 93 }   # White or light yellow

    for ($lineIndex = 0; $lineIndex -lt $maxLines; $lineIndex++) {

        $left  = if ($lineIndex -lt $treeRows.Count) { $treeRows[$lineIndex] } else { "" }
        $right = if ($lineIndex -lt $greet.Count)    { $greet[$lineIndex] }    else { "" }

        $paddedLeft = $left.PadRight($greetingColumn)
        $out = ""
        $charPos = 0

        foreach ($char in $paddedLeft.ToCharArray()) {

            # Blinking top star
            if ($lineIndex -eq 1 -and $char -eq "*") {
                $out += "${escape}[${blinkColor}m*${escape}[0m"
            }
            # Trunk (last 3 lines)
            elseif ($lineIndex -ge ($treeRows.Count - 3) -and $char -eq "*") {
                $out += "${escape}[33m*${escape}[0m"   # DarkYellow
            }
            # Tree foliage
            elseif ($char -eq "*") {
                if ($charPos % 2 -eq 0) {
                    $out += "${escape}[32m*${escape}[0m"      # dark green
                } else {
                    $rnd = Get-Random $ornamentColors
                    $out += "${escape}[${rnd}m*${escape}[0m" # ornament
                }
            }
            else {
                $out += $char
            }

            $charPos++
        }

        # Greeting text (steady bright green)
        if ($right -ne "") {
            $out += "   ${escape}[92m$right${escape}[0m"
        }

        $lines.Add($out)
    }

    return ,$lines
}

function Show-Frame {
    param($Frame)

    if ($useAnsi -and [Console]::WindowHeight -gt $Frame.Count) {
        $frameText = $Frame -join "`n"
        Write-Host -NoNewline "${escape}[H$frameText${escape}[J"
        return
    }

    if ($interactiveConsole) {
        Clear-Host
    }

    foreach ($line in $Frame) {
        if (-not $useAnsi) {
            $line = $line -replace "${escape}\[[0-9]+m", ''
        }
        Write-Host $line.TrimEnd()
    }
}

try {
    if ($useAnsi) {
        Write-Host -NoNewline "${escape}[?25l${escape}[2J"
    }

    for ($frameIndex = 1; $RunUntilKey -or $frameIndex -le $RepeatCount; $frameIndex++) {
        if ($RunUntilKey -and [Console]::KeyAvailable) {
            $null = [Console]::ReadKey($true)
            break
        }

        Show-Frame (New-TreeFrame -FrameIndex $frameIndex)
        Start-Sleep -Milliseconds $FrameDelayMS
    }
}
finally {
    if ($useAnsi) {
        Write-Host "${escape}[?25h"
    }
}
