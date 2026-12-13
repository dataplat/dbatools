# Run separately against Azurite. Set AZURITE_LEASE_URL to the loopback
# fleet-reconcile container URL with a short-lived emulator account SAS.
# The container must already exist and be reserved for this test.
$ErrorActionPreference = "Stop"
. "$PSScriptRoot/../controller/Modules/FleetCore/reconcile-lease.ps1"
$container = [uri]$env:AZURITE_LEASE_URL
if (-not $container.IsLoopback -or $container.AbsolutePath -ne "/devstoreaccount1/fleet-reconcile" -or -not $container.Query) {
    throw "Provide a signed Azurite fleet-reconcile container URL on loopback."
}
$uri = "$($container.AbsoluteUri)&restype=container&comp=lease"
$other = @{ Uri = $uri; Id = [guid]::NewGuid().ToString() }
$lease = Enter-FleetLease -Uri $uri
try {
    if (Invoke-FleetLeaseRequest -Lease $other -Action acquire) {
        throw "Two hosts acquired the same lease."
    }
    $firstDeadline = $lease.Deadline
    Start-Sleep -Seconds 65
    if ($lease.Deadline -le $firstDeadline -or (Invoke-FleetLeaseRequest -Lease $other -Action acquire)) {
        throw "Renewal failed to keep the second host out."
    }
} finally {
    Exit-FleetLease -Lease $lease
}
if (-not (Invoke-FleetLeaseRequest -Lease $other -Action acquire)) {
    throw "A new host could not acquire after release."
}
$null = Invoke-FleetLeaseRequest -Lease $other -Action release
Write-Host "Verified exclusive acquisition, renewal and handoff."
