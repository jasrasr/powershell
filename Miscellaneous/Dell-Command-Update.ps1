<#
EVALUATION CODE

# update 10/24/24 moved logs to 'C:\Temp\Automox-Exports\DCU'
# update 10/24/24 - check if dcu-cli.exe file exist

# Define the file path to check
$filePath = "C:\Program Files (x86)\Dell\CommandUpdate\dcu-cli.exe"

# Check if the file exists
if (Test-Path -Path $filePath) {
    Write-Host "File exists: $filePath"
    exit 1  # File exists, exit with code 1
} else {
    Write-Host "File does not exist: $filePath"
    exit 0  # File does not exist, exit with code 0
}

#>

# Check that Dell Command Update is installed (32-bit or 64-bit install path)
$dcuCli = @(
    "C:\Program Files (x86)\Dell\CommandUpdate\dcu-cli.exe",
    "C:\Program Files\Dell\CommandUpdate\dcu-cli.exe"
) | Where-Object { Test-Path -Path $_ } | Select-Object -First 1

if (-not $dcuCli) {
    $dcuInstallUrl = "https://www.dell.com/support/kbdoc/en-us/000177325/dell-command-update"
    Write-Host "Dell Command Update is not installed. Download and install it from: $dcuInstallUrl"

    # Only prompt in an interactive session so unattended runs (Automox, scheduled tasks) do not hang
    if ([Environment]::UserInteractive -and -not ([Environment]::GetCommandLineArgs() -match '-NonInteractive')) {
        Write-Host "  [W] Install with winget (Dell.CommandUpdate.Universal)"
        Write-Host "  [B] Open the install page in your browser (default)"
        Write-Host "  [N] Do nothing"
        $choice = Read-Host "Choose W, B, or N"

        if ($choice -match '^[Ww]') {
            if (Get-Command winget -ErrorAction SilentlyContinue) {
                winget install -e --id Dell.CommandUpdate.Universal --accept-package-agreements --accept-source-agreements
                # Look again for dcu-cli.exe after the install
                $dcuCli = @(
                    "C:\Program Files (x86)\Dell\CommandUpdate\dcu-cli.exe",
                    "C:\Program Files\Dell\CommandUpdate\dcu-cli.exe"
                ) | Where-Object { Test-Path -Path $_ } | Select-Object -First 1
            } else {
                Write-Host "winget was not found. Opening the install page instead."
                Start-Process $dcuInstallUrl
            }
        } elseif ([string]::IsNullOrWhiteSpace($choice) -or $choice -match '^[Bb]') {
            Start-Process $dcuInstallUrl
        }
    }

    if (-not $dcuCli) {
        Write-Host "dcu-cli.exe was not found. Install Dell Command Update and run this script again."
        exit 1
    }
}

# Create a timestamp for the log file
$timestamp = Get-Date -Format "yyyy-MM-dd-HH-mm-ss"
$logPath = "$psexports\DCU\DellCommandUpdate-$timestamp.log"

# Define the source and destination directories
$sourceDirectory = "C:\Temp"
$destinationDirectory = "$psexports\DCU"

# Ensure the destination directory exists, if not create it
if (-not (Test-Path -Path $destinationDirectory)) {
    New-Item -ItemType Directory -Path $destinationDirectory -Force
    Write-Host "Created directory: $destinationDirectory"
}

# Get all files in the source directory that match the pattern
Get-ChildItem -Path $sourceDirectory -Filter "DellCommandUpdate*" | ForEach-Object {
    # Move the file to the destination directory
    $sourcePath = $_.FullName
    $destinationPath = Join-Path $destinationDirectory $_.Name

    Move-Item -Path $sourcePath -Destination $destinationPath
    Write-Host "Moved file: $($_.Name) to $destinationDirectory"
}

# Start the process for Dell Command Update and wait for it to finish
Start-Process -FilePath $dcuCli -ArgumentList "/applyUpdates", "-silent", "-outputLog=$logPath" -Wait

# Output the contents of the log file for review
Get-Content -Path $logPath | Write-Host
