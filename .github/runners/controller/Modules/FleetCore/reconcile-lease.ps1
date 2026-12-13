# Queue batch size limits each host. Two hosts can overlap during replacement,
# even at maximumInstanceCount 1. Only a lease holder may start a live pass.
function Invoke-FleetLeaseRequest {
    param(
        $Lease,
        [ValidateSet("acquire", "renew", "release")]
        [string]$Action
    )

    $headers = @{
        "x-ms-version"      = "2023-11-03"
        "x-ms-date"         = [DateTime]::UtcNow.ToString("R")
        "x-ms-lease-action" = $Action
    }
    if ($Lease.Authorization) {
        $headers.Authorization = $Lease.Authorization
    }
    if ($Action -eq "acquire") {
        $headers["x-ms-lease-duration"] = "60"
        $headers["x-ms-proposed-lease-id"] = $Lease.Id
    } else {
        $headers["x-ms-lease-id"] = $Lease.Id
    }
    $splatRequest = @{
        Method             = "Put"
        Uri                = $Lease.Uri
        Headers            = $headers
        TimeoutSec         = 10
        MaximumRedirection = 0
        SkipHttpErrorCheck = $true
        ErrorAction        = "Stop"
    }
    # Measure from before the request. Stop sending writes ten seconds early
    # even if the renewal thread stalls or the host was suspended.
    $deadline = [Environment]::TickCount64 + 50000
    $response = Invoke-WebRequest @splatRequest
    if ($Action -eq "acquire" -and $response.StatusCode -eq 409 -and
        $response.Headers["x-ms-error-code"] -contains "LeaseAlreadyPresent") {
        return $false
    }
    if ($response.StatusCode -notin 200, 201 -or
        ($Action -ne "release" -and $response.Headers["x-ms-lease-id"] -notcontains $Lease.Id)) {
        throw "Fleet lease $Action failed with HTTP $($response.StatusCode)"
    }
    if ($Action -ne "release") {
        $Lease.Deadline = $deadline
    }
    $true
}

function Enter-FleetLease {
    param([string]$Uri, [string]$Authorization)

    $lease = [hashtable]::Synchronized(@{
            Uri           = $Uri
            Authorization = $Authorization
            Id            = [guid]::NewGuid().ToString()
            Deadline      = 0
            Stop          = [System.Threading.ManualResetEventSlim]::new()
        })
    # Wait briefly for a finishing pass. Preserve the queue message on
    # prolonged contention, especially a direct push hint.
    $until = [Environment]::TickCount64 + 30000
    while (-not (Invoke-FleetLeaseRequest -Lease $lease -Action acquire)) {
        if ([Environment]::TickCount64 -ge $until) {
            throw "Fleet lease busy on another host. Retry this nudge later."
        }
        Start-Sleep -Seconds 3
    }

    # RunCommand polling alone can last 20 minutes. The renewal lifetime is
    # capped by the function timeout even if the invoking runspace disappears.
    $request = ${function:Invoke-FleetLeaseRequest}.ToString()
    $lease.Job = Start-ThreadJob -ArgumentList $lease, $request -ErrorAction Stop -ScriptBlock {
        param($Lease, $Request)
        ${function:Invoke-FleetLeaseRequest} = $Request
        $until = [Environment]::TickCount64 + 1800000
        try {
            while (-not $Lease.Stop.Wait(15000)) {
                if ([Environment]::TickCount64 -ge [math]::Min([long]$Lease.Deadline, [long]$until)) {
                    break
                }
                $null = Invoke-FleetLeaseRequest -Lease $Lease -Action renew
            }
        } finally {
            $Lease.Deadline = 0
        }
    }
    $lease
}

function Exit-FleetLease {
    param($Lease)

    $Lease.Stop.Set()
    try {
        $null = Wait-Job -Job $Lease.Job -Timeout 15
        Remove-Job -Job $Lease.Job -Force
        $null = Invoke-FleetLeaseRequest -Lease $Lease -Action release
    } catch {
        Write-Warning "Unable to release fleet lease. The finite lease will expire automatically."
    } finally {
        $Lease.Stop.Dispose()
    }
}

function New-FleetReconcileLease {
    if ($env:FLEET_LOCK_ACCOUNT -cnotmatch "^[a-z0-9]{3,24}$" -or -not $env:IDENTITY_ENDPOINT -or -not $env:IDENTITY_HEADER) {
        throw "Live reconciliation requires FLEET_LOCK_ACCOUNT and a managed identity"
    }
    $splatToken = @{
        Uri        = "$($env:IDENTITY_ENDPOINT)?resource=https://storage.azure.com/&api-version=2019-08-01"
        Headers    = @{ "X-IDENTITY-HEADER" = $env:IDENTITY_HEADER }
        TimeoutSec = 10
        ErrorAction = "Stop"
    }
    $token = Invoke-RestMethod @splatToken
    $uri = "https://$($env:FLEET_LOCK_ACCOUNT).blob.core.windows.net/fleet-reconcile?restype=container&comp=lease"
    Enter-FleetLease -Uri $uri -Authorization "Bearer $($token.access_token)"
}
