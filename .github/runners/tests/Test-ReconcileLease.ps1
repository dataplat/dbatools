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

# Simulate a lost lease. The old owner must stop and its cleanup must not
# release the replacement owner's lease.
$lease = Enter-FleetLease -Uri $uri
try {
    $null = Invoke-FleetLeaseRequest -Lease $lease -Action release
    if (-not (Invoke-FleetLeaseRequest -Lease $other -Action acquire)) {
        throw "The replacement host did not acquire the lease."
    }
    $until = [Environment]::TickCount64 + 30000
    while ($lease.Deadline -gt 0 -and [Environment]::TickCount64 -lt $until) {
        Start-Sleep -Seconds 1
    }
    if ($lease.Deadline -ne 0 -or $lease.Status -notin 409, 412) {
        throw "The prior owner did not stop after losing its lease."
    }
} finally {
    Exit-FleetLease -Lease $lease
}
$null = Invoke-FleetLeaseRequest -Lease $other -Action renew
$null = Invoke-FleetLeaseRequest -Lease $other -Action release
Write-Host "Verified a stale owner cannot release the replacement lease."
