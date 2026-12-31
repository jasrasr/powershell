# Revision : 1.4
# Description : Unified FedEx, UPS, USPS tracking function with updated regex detection. Rev 1.2 opens a new tab in the existing Chrome window. Rev 1.4 detects 22-digit USPS numbers correctly
# call with track-package ###
# the script should recognize the format of the 3 carriers tracking numbers
# Author : Jason Lamb
# Created Date : 2025-07-03
# Modified Date : 2026-12-31
#
# Examples (run from the folder that holds this script):
#   .\trackingnumber.ps1          # prompts for the tracking number
#   .\trackingnumber.ps1 1Z999AA10123456784
#   . .\trackingnumber.ps1        # load the function into your session, then:
#   Track-Package 1Z999AA10123456784
#   Track-Package                 # prompts for the tracking number
#
# See also: ups.ps1, fedex.ps1, usps.ps1 (one carrier each; not called by this script)

param([string]$TrackingNumber)

function Get-Carrier {
    param([string]$tn)
    switch -regex ($tn) {
        '^(1Z[0-9A-Z]{16})$'                                     { return 'UPS' }
        # USPS is checked before FedEx: a 22-digit number starting 92-95 matches both
        '^(?:(94|93|92|95)[0-9]{20,22}|[A-Z]{2}[0-9]{9}[A-Z]{2})$' { return 'USPS' }
        '^(?:\d{12}|\d{15}|\d{20}|\d{22})$'                       { return 'FedEx' }
        default                                                  { return $null }
    }
}

function Track-Package {
    param([Parameter(Mandatory)][string]$TrackingNumber)

    $carrier = Get-Carrier $TrackingNumber
    if (-not $carrier) {
        Write-Warning "Unrecognized tracking number format : $TrackingNumber"
        return
    }

    switch ($carrier) {
        'UPS'   { $url = "https://www.ups.com/track?track=yes&trackNums=$TrackingNumber" }
        'FedEx' { $url = "https://www.fedex.com/fedextrack/?trknbr=$TrackingNumber" }
        'USPS'  { $url = "https://tools.usps.com/go/TrackConfirmAction?qtc_tLabels1=$TrackingNumber" }
    }

    Write-Host "Carrier detected : $carrier"
    Write-Host "Tracking URL : $url"

    Start-Process chrome.exe $url
}

# Run directly: call the function (it prompts if no number was given).
# Dot-sourced: only load the function, so a profile is never blocked.
if ($MyInvocation.InvocationName -ne '.') {
    Track-Package @PSBoundParameters
} else {
    Write-Host 'Loaded Track-Package. Run: Track-Package <TrackingNumber>'
}
