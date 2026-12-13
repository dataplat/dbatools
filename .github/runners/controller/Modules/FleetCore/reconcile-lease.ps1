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
        Method                   = "Put"
        Uri                      = $Lease.Uri
        Headers                  = $headers
        ConnectionTimeoutSeconds = 10
        OperationTimeoutSeconds  = 10
        MaximumRedirection       = 0
        SkipHttpErrorCheck       = $true
        ErrorAction              = "Stop"
    }
    # Measure from before the request. Stop sending writes ten seconds early
    # even if the renewal thread stalls or the host was suspended.
    $deadline = [Environment]::TickCount64 + 50000
    $Lease.Status = 0
    $response = Invoke-WebRequest @splatRequest
    $Lease.Status = [int]$response.StatusCode
    if ($Action -eq "acquire" -and $response.StatusCode -eq 409 -and
        $response.Headers["x-ms-error-code"] -contains "LeaseAlreadyPresent") {
        return $false
    }
    if ($response.StatusCode -notin 200, 201 -or
        ($Action -ne "release" -and $response.Headers["x-ms-lease-id"] -notcontains $Lease.Id)) {
        throw "Fleet lease $Action failed with HTTP $($Lease.Status)"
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
            Ready         = New-Object -TypeName System.Threading.ManualResetEventSlim
            Stop          = New-Object -TypeName System.Threading.ManualResetEventSlim
        })
    # A busy lease is retried by the queue until the nudge goes stale.
    # A fresh nudge or timer tick re-reads current demand.
    $until = [Environment]::TickCount64 + 30000
    while (-not (Invoke-FleetLeaseRequest -Lease $lease -Action acquire)) {
        if ([Environment]::TickCount64 -ge $until) {
            throw "Fleet lease busy on another host. Retry this nudge later."
        }
        Start-Sleep -Seconds 3
    }

    Write-Host "Acquired fleet lease"
    # RunCommand polling can last 20 minutes. Use a separate runspace so
    # renewal never depends on a thread-job module or the polling cadence.
    try {
        $lease.Worker = [powershell]::Create()
        $renew = {
            param($Lease, $Path)
            $ErrorActionPreference = "Stop"
            try {
                . $Path
                Update-FleetLease -Lease $Lease
            } finally {
                $Lease.Deadline = 0
            }
        }
        $null = $lease.Worker.AddScript($renew.ToString()).AddArgument($lease).AddArgument($PSCommandPath)
        $lease.Handle = $lease.Worker.BeginInvoke()
        if (-not $lease.Ready.Wait(5000) -or $lease.Handle.IsCompleted) {
            throw "Fleet lease renewal worker failed to start. Refusing to reconcile."
        }
        $lease
    } catch {
        Exit-FleetLease -Lease $lease
        throw
    }
}

function Update-FleetLease {
    param($Lease)

    $until = [Environment]::TickCount64 + 1800000
    $delay = 15000
    try {
        $Lease.Ready.Set()
        while (-not $Lease.Stop.Wait($delay)) {
            if ([Environment]::TickCount64 -ge [math]::Min([long]$Lease.Deadline, [long]$until)) {
                break
            }
            try {
                if ($Lease.Status -eq 401 -and $Lease.Authorization) {
                    $Lease.Authorization = Get-FleetStorageAuthorization
                    if ($Lease.Stop.IsSet -or [Environment]::TickCount64 -ge $Lease.Deadline) {
                        break
                    }
                }
                $null = Invoke-FleetLeaseRequest -Lease $Lease -Action renew
                $delay = 15000
            } catch {
                $Lease.LastFailure = "Fleet lease renewal failed (HTTP $($Lease.Status), $($PSItem.Exception.GetType().Name))"
                # A conflict, failed precondition or mismatched ID means we
                # cannot assume ownership. Retry transient errors only within
                # the deadline confirmed by the last successful request.
                if ($Lease.Status -in 200, 201, 409, 412) {
                    break
                }
                $delay = 5000
            }
        }
    } finally {
        $Lease.Deadline = 0
    }
}

function Exit-FleetLease {
    param($Lease)

    $Lease.Stop.Set()
    if ($Lease.Handle -and -not $Lease.Handle.AsyncWaitHandle.WaitOne(15000)) {
        # EndInvoke and Dispose can both block on a stalled request. The
        # worker will see Stop before its next renewal. Let the lease expire.
        Write-Warning "Fleet renewal worker did not stop in 15 seconds. Letting the lease expire."
        $null = $Lease.Worker.BeginStop($null, $null)
        return
    }
    try {
        if ($Lease.Handle) {
            $null = $Lease.Worker.EndInvoke($Lease.Handle)
        }
    } catch {
        Write-Warning "Fleet renewal worker failed: $($PSItem.Exception.GetType().Name)"
    } finally {
        if ($Lease.Worker) {
            $Lease.Worker.Dispose()
        }
        $Lease.Ready.Dispose()
        $Lease.Stop.Dispose()
    }
    if ($Lease.LastFailure) {
        Write-Warning $Lease.LastFailure
    }
    try {
        $null = Invoke-FleetLeaseRequest -Lease $Lease -Action release
        Write-Host "Released fleet lease"
    } catch {
        Write-Warning "Unable to release fleet lease (HTTP $($Lease.Status)). The finite lease will expire automatically."
    }
}

function Get-FleetStorageAuthorization {
    if ($env:FLEET_LOCK_ACCOUNT -cnotmatch "^[a-z0-9]{3,24}$" -or -not $env:IDENTITY_ENDPOINT -or -not $env:IDENTITY_HEADER) {
        throw "Live reconciliation requires FLEET_LOCK_ACCOUNT and a managed identity"
    }
    $splatToken = @{
        Uri                      = "$($env:IDENTITY_ENDPOINT)?resource=https://storage.azure.com/&api-version=2019-08-01"
        Headers                  = @{ "X-IDENTITY-HEADER" = $env:IDENTITY_HEADER }
        ConnectionTimeoutSeconds = 10
        OperationTimeoutSeconds  = 10
        ErrorAction              = "Stop"
    }
    $token = Invoke-RestMethod @splatToken
    if (-not $token.access_token) {
        throw "Managed identity returned no storage token"
    }
    "Bearer $($token.access_token)"
}

function New-FleetReconcileLease {
    $authorization = Get-FleetStorageAuthorization
    $uri = "https://$($env:FLEET_LOCK_ACCOUNT).blob.core.windows.net/fleet-reconcile?restype=container&comp=lease"
    Enter-FleetLease -Uri $uri -Authorization $authorization
}
