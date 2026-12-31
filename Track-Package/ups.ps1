# Revision : 1.2
# Description : Launches a UPS tracking URL in a new Chrome tab and returns the URL for logging or further use
# Author : Jason Lamb (with help from ChatGPT)
# Created Date : 2025-07-03
# Modified Date : 2026-12-31
#
# Examples (run from the folder that holds this script):
#   .\ups.ps1                     # prompts for the tracking number
#   .\ups.ps1 1Z999AA10123456784
#   . .\ups.ps1                   # load the function into your session, then:
#   ups 1Z999AA10123456784
#   ups                           # prompts for the tracking number
#
# See also: trackingnumber.ps1 (detects the carrier from the tracking number)

param([string]$TrackingNumber)

function ups {
    param(
        [Parameter(Mandatory)][string]$TrackingNumber
    )

    # Construct the UPS tracking URL
    $url = "https://www.ups.com/track?track=yes&trackNums=$TrackingNumber"

    # Open the tracking page in a new tab of the existing Chrome window
    Start-Process chrome.exe $url

    # Return the URL for logging or further use
    return $url
}

# Run directly: call the function (it prompts if no number was given).
# Dot-sourced: only load the function, so a profile is never blocked.
if ($MyInvocation.InvocationName -ne '.') {
    ups @PSBoundParameters
} else {
    Write-Host 'Loaded ups. Run: ups <TrackingNumber>'
}
