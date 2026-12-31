# Revision : 1.2
# Description : Launches a FedEx tracking URL in a new Chrome tab and returns the URL for logging or further use
# Author : Jason Lamb (with help from ChatGPT)
# Created Date : 2025-07-03
# Modified Date : 2026-12-31
#
# Examples (run from the folder that holds this script):
#   .\fedex.ps1                   # prompts for the tracking number
#   .\fedex.ps1 881234567890
#   . .\fedex.ps1                 # load the function into your session, then:
#   fedex 881234567890
#   fedex                         # prompts for the tracking number
#
# See also: trackingnumber.ps1 (detects the carrier from the tracking number)

param([string]$TrackingNumber)

function fedex {
    param(
        [Parameter(Mandatory)][string]$TrackingNumber
    )

    # Construct the FedEx tracking URL
    $url = "https://www.fedex.com/fedextrack/?trknbr=$TrackingNumber"

    # Open the tracking URL in a new tab of the existing Chrome window
    Start-Process chrome.exe $url

    # Return the URL for logging or further use
    return $url
}

# Run directly: call the function (it prompts if no number was given).
# Dot-sourced: only load the function, so a profile is never blocked.
if ($MyInvocation.InvocationName -ne '.') {
    fedex @PSBoundParameters
} else {
    Write-Host 'Loaded fedex. Run: fedex <TrackingNumber>'
}
