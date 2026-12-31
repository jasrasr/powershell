# Revision : 1.2
# Description : Launches a USPS tracking URL in a new Chrome tab and returns the URL for logging or further use
# Author : Jason Lamb (with help from ChatGPT)
# Created Date : 2025-07-03
# Modified Date : 2026-12-31
#
# Examples (run from the folder that holds this script):
#   .\usps.ps1                    # prompts for the tracking number
#   .\usps.ps1 9361289698021234567890
#   . .\usps.ps1                  # load the function into your session, then:
#   usps 9361289698021234567890
#   usps                          # prompts for the tracking number
#
# See also: trackingnumber.ps1 (detects the carrier from the tracking number)

param([string]$TrackingNumber)

function usps {
    param(
        [Parameter(Mandatory)][string]$TrackingNumber
    )

    # Construct the USPS tracking URL using the qtc_tLabels1 parameter
    $url = "https://tools.usps.com/go/TrackConfirmAction?qtc_tLabels1=$TrackingNumber"

    # Open the constructed URL in a new tab of the existing Chrome window
    Start-Process chrome.exe $url

    # Return the URL for logging or future use
    return $url
}

# Run directly: call the function (it prompts if no number was given).
# Dot-sourced: only load the function, so a profile is never blocked.
if ($MyInvocation.InvocationName -ne '.') {
    usps @PSBoundParameters
} else {
    Write-Host 'Loaded usps. Run: usps <TrackingNumber>'
}
