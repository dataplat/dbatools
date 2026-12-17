<#
.SYNOPSIS
    Reconciles the AppVeyor-style GitHub Actions worker pools on the Azure VMSS.

.DESCRIPTION
    Maintains four logical pools on one Flexible VMSS. Individual VMs retain their
    pool assignment in the runnerPool tag and register with a matching GitHub runner
    label. Runner agents are ephemeral; a VM is deleted after its single job and its
    pool slot is replaced from the golden image.

    External control-plane calls are retried three times. Exhausted control-plane
    failures throw TransientFleetException so the pass can bail out green without
    making scaling decisions from incomplete state. Logic errors still fail normally.

    This is the port of reconcile-runner-fleet.ps1 from the gh/az CLIs to raw REST so
    it can run inside an Azure Function, which has neither binary. The pool logic is
    unchanged and still lives in runner-policy.ps1, dot-sourced beside this file by
    deploy-controller.ps1.

.NOTES
    Author: the dbatools team + Claude
#>

class TransientFleetException : System.Exception {
    TransientFleetException([string]$message) : base($message) { }
}

$script:Fleet = $null
$script:QuotaReadDeniedUntil = @{}

function Resolve-FleetFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    # Deployed, deploy-controller.ps1 stages everything beside this module. In the repo
    # the same files stay at .github/runners/ and .github/runners/controller/, where the
    # mirror tests and runner-scale-up.yml expect them. Searching both layouts is what
    # lets the tests import this module straight from a checkout with no staging step.
    $roots = @(
        $PSScriptRoot,
        (Join-Path -Path $PSScriptRoot -ChildPath "../.."),
        (Join-Path -Path $PSScriptRoot -ChildPath "../../..")
    )
    foreach ($root in $roots) {
        $candidate = Join-Path -Path $root -ChildPath $Name
        if (Test-Path -Path $candidate) {
            return (Resolve-Path -Path $candidate).Path
        }
    }
    throw "Cannot find $Name beside FleetCore or in the repo layout above it"
}

. (Resolve-FleetFile -Name "runner-policy.ps1")
. (Resolve-FleetFile -Name "Get-AzureEnvironmentChoice.ps1")
# Defer throttled scale-outs to the next pass so cleanup can proceed.
$script:fleetReadAttempts = 1
$script:PartnerPolicy = (Get-Content (Resolve-FleetFile -Name "azure-environments.json") -Raw | ConvertFrom-Json).environments.partner
. "$PSScriptRoot/reconcile-lease.ps1"

function New-TransientFleetException {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Message
    )

    New-Object -TypeName TransientFleetException -ArgumentList $Message
}

function Get-FleetSetting {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config,
        [Parameter(Mandatory)]
        [string]$Name
    )

    # An app setting of the same name wins over the committed default. That is the
    # emergency lever -- change one number in the portal, no redeploy, no PR.
    $override = [Environment]::GetEnvironmentVariable($Name)
    if ($override) {
        return $override
    }
    $Config[$Name]
}

function Get-FleetConfig {
    [CmdletBinding()]
    param(
        [string]$ConfigPath
    )

    if (-not $ConfigPath) {
        $ConfigPath = Resolve-FleetFile -Name "fleet-config.psd1"
    }
    $config = Import-PowerShellDataFile -Path $ConfigPath
    $resolved = @{ }
    foreach ($key in $config.Keys) {
        if ($key -eq "FLEETS") {
            $resolved[$key] = $config[$key]
        } else {
            $resolved[$key] = Get-FleetSetting -Config $config -Name $key
        }
    }
    $resolved
}

function Initialize-FleetContext {
    [CmdletBinding()]
    param(
        [string]$ConfigPath,
        [switch]$Reconcile
    )

    $config = Get-FleetConfig -ConfigPath $ConfigPath
    $requiredSettings = @(
        "REPO",
        "RG",
        "VMSS",
        "SUBSCRIPTION_ID",
        "GITHUB_APP_ID",
        "GITHUB_INSTALLATION_ID",
        "GITHUB_APP_PRIVATE_KEY"
    )
    $missingSettings = @($requiredSettings | Where-Object { -not [Environment]::GetEnvironmentVariable($PSItem) })
    if ($missingSettings) {
        throw "Missing required fleet settings: $($missingSettings -join ", ")"
    }

    # Fails closed, and refuses anything but the two words. A missing or misspelled DRY_RUN
    # would otherwise read as "not dry" and let a controller that was only supposed to be
    # shadowing delete real runners. In the old workflow this arrived from a dispatch input
    # that could not be absent; here it is an app setting one typo away from armed.
    $dryRunSetting = [string]$env:DRY_RUN
    if ($dryRunSetting -notin @("true", "false")) {
        throw "DRY_RUN must be exactly `"true`" or `"false`"; got `"$dryRunSetting`""
    }

    $bootstrapPath = Resolve-FleetFile -Name "bootstrap-runner.ps1"

    $maintainers = @([string]$config["BOOST_USERS"] -split "\s+" | Where-Object { $PSItem })
    $demandPools = @([string]$config["DEMAND_POOLS"] -split "\s+" | Where-Object { $PSItem } | Sort-Object -Unique)
    foreach ($pool in $demandPools) {
        if ($pool -notin $maintainers -and $pool -ne "community") {
            throw "Unknown DEMAND_POOLS entry '$pool'"
        }
    }

    $runnerLabel = [string]$config["RUNNER_LABEL"]
    $bindings = @{}
    $runnerLabels = @(
        foreach ($entry in ([string]$config["FLEETS"] -split "\s+")) {
            if (-not $entry) {
                continue
            }
            if ($entry -notmatch "^([^=]+)=([^=]+)$" -or $bindings.ContainsKey($Matches[1]) -or $bindings.ContainsValue($Matches[2].ToLowerInvariant())) {
                throw "Invalid or duplicate FLEETS entry '$entry'"
            }
            $bindings[$Matches[1]] = $Matches[2].ToLowerInvariant()
            $Matches[2]
        }
    )
    $binding = $env:SUBSCRIPTION_ID
    if ($runnerLabel -eq $script:PartnerPolicy.runnerLabel) {
        $bytes = [Text.Encoding]::UTF8.GetBytes($binding.ToLowerInvariant())
        $hash = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace("-", "")
        $binding = "sha256:$hash"
    }
    if (-not $runnerLabels) {
        $runnerLabels = @($runnerLabel)
    } elseif (-not $bindings.ContainsKey($binding) -or $bindings[$binding] -ne $runnerLabel) {
        throw "FLEETS does not bind subscription $env:SUBSCRIPTION_ID to RUNNER_LABEL '$runnerLabel'"
    }
    $primary = $runnerLabel -eq $runnerLabels[0]
    $missingPools = @(($maintainers + "community") | Where-Object { $PSItem -notin $demandPools })
    if ($runnerLabels.Count -gt 1 -and $missingPools) {
        $message = "DEMAND_POOLS missing lanes: $($missingPools -join ", ")"
        if (-not $primary) {
            throw $message
        }
        Write-Warning $message
    }
    $fallback = 65
    $ceiling = 0
    if ($config.ContainsKey("QUOTA_FALLBACK_CORES") -and
        (-not [int]::TryParse($config.QUOTA_FALLBACK_CORES, [ref]$fallback) -or $fallback -lt 4)) {
        throw "QUOTA_FALLBACK_CORES must be an integer of at least 4"
    }
    if ($config.ContainsKey("QUOTA_CEILING_CORES") -and
        (-not [int]::TryParse($config.QUOTA_CEILING_CORES, [ref]$ceiling) -or ($ceiling -ne 0 -and $ceiling -lt 4))) {
        throw "QUOTA_CEILING_CORES must be zero or an integer of at least 4"
    }
    $stamp = Join-Path -Path $PSScriptRoot -ChildPath "../../build.txt"
    $build = if (Test-Path -LiteralPath $stamp) { (Get-Content -LiteralPath $stamp -Raw).Trim() } else { "unknown" }
    Write-Host "fleets: own=$runnerLabel primary=$primary known=$($runnerLabels -join ",") build=$build"

    $script:Fleet = @{
        RunnerLabels            = $runnerLabels
        SingletonDuties         = $primary
        FleetName               = [string]$config.FLEET_NAME
        QuotaFallbackCores      = $fallback
        QuotaCeilingCores       = $ceiling
        Repo                    = $env:REPO
        ResourceGroup           = $env:RG
        Vmss                    = $env:VMSS
        SubscriptionId          = $env:SUBSCRIPTION_ID
        RunnerLabel             = [string]$config["RUNNER_LABEL"]
        PoolLabelPrefix         = [string]$config["POOL_LABEL_PREFIX"]
        CiWorkflow              = [string]$config["CI_WORKFLOW"]
        CommunityCount          = [int]$config["COMMUNITY_COUNT"]
        MaintainerCount         = [int]$config["BOOST_COUNT"]
        MaintainerWindowMinutes = [int]$config["BOOST_HOURS"] * 60
        GhostRunMinutes         = [int]$config["GHOST_RUN_MINUTES"]
        CommunityGraceMinutes   = [int]$config["COMMUNITY_GRACE_MINUTES"]
        MaxRunners              = [int]$config["MAX_RUNNERS"]
        WarmFloor               = [int]$config["WARM_FLOOR"]
        Maintainers             = $maintainers
        DemandPools             = $demandPools
        OptInPushUsers          = @([string]$config["OPT_IN_PUSH_USERS"] -split "\s+" | Where-Object { $PSItem })
        CiMarker                = [string]$config["CI_MARKER"]
        BotLogin                = [string]$config["BOT_LOGIN"]
        BootstrapPath           = $bootstrapPath
        DryRun                  = $dryRunSetting -eq "true"
        DeletedVms              = New-Object -TypeName "System.Collections.Generic.HashSet[string]" -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
        PendingDeletes          = New-Object -TypeName System.Collections.Queue
        ServedVms               = @{}
        ArmToken                = $null
        ArmTokenExpiry          = [DateTimeOffset]::MinValue
        GitHubToken             = $null
    }
    if ($Reconcile -and -not $script:Fleet.DryRun) {
        $script:Fleet.Lease = New-FleetReconcileLease
    }
    $script:Fleet
}

function Test-FleetDryRun {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Decision
    )

    if (-not $script:Fleet.DryRun) {
        return $false
    }
    Write-Host "DECISION $Decision"
    $true
}

function Invoke-WithRetry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Operation,
        [Parameter(Mandatory)]
        [scriptblock]$Action,
        [switch]$ScaleOut
    )

    foreach ($attempt in 1..3) {
        if ($script:Fleet.Lease -and [Environment]::TickCount64 -ge $script:Fleet.Lease.Deadline) {
            throw (New-TransientFleetException -Message "Fleet lease lost. Aborting reconciliation before $Operation.")
        }
        try {
            return & $Action
        } catch {
            # Repeating the same scale request cannot free cores. Keep the pass
            # alive for registration and cleanup, then price the next pass afresh.
            if ($ScaleOut -and $PSItem.Exception.Message -match "OperationNotAllowed" -and $PSItem.Exception.Message -match "quota") {
                Write-Warning "$Operation rejected by Azure quota. Deferring growth until the next pass."
                return
            }
            if ($attempt -eq 3) {
                throw (New-TransientFleetException -Message "$Operation failed after 3 attempts. $($PSItem.Exception.Message)")
            }
            Write-Warning "$Operation attempt $attempt of 3 failed; retrying. $($PSItem.Exception.Message)"
            Start-Sleep -Seconds (3 * $attempt)
        }
    }
}

function Get-HttpErrorText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ErrorRecord
    )

    # The retry wrapper's message is what Remove-FleetVm pattern-matches on to spot a
    # runner that took a job mid-delete, so the response body has to survive into it.
    # Invoke-RestMethod keeps the body in ErrorDetails, not in the exception message.
    $detail = [string]$ErrorRecord.ErrorDetails.Message
    if ($detail) {
        return "$($ErrorRecord.Exception.Message) $detail"
    }
    [string]$ErrorRecord.Exception.Message
}

function Get-ArmToken {
    [CmdletBinding()]
    param()

    if ($script:Fleet.ArmToken -and [DateTimeOffset]::UtcNow -lt $script:Fleet.ArmTokenExpiry) {
        return $script:Fleet.ArmToken
    }
    # Straight to the managed identity endpoint rather than Connect-AzAccount: Flex
    # Consumption caps app init at 30 seconds and has no managed dependencies, so
    # importing Az.Accounts would be both slow and an extra thing to ship. Token
    # strings are also safe to hand to ForEach-Object -Parallel; an Az context is not.
    $endpoint = $env:IDENTITY_ENDPOINT
    $identityHeader = $env:IDENTITY_HEADER
    if (-not $endpoint -or -not $identityHeader) {
        throw "No managed identity endpoint; the Function App needs a system-assigned identity"
    }
    $splatToken = @{
        Uri        = "$($endpoint)?resource=https://management.azure.com/&api-version=2019-08-01"
        Headers    = @{ "X-IDENTITY-HEADER" = $identityHeader }
        TimeoutSec = 30
    }
    $response = Invoke-WithRetry -Operation "acquire ARM token" -Action {
        Invoke-RestMethod @splatToken
    }
    $script:Fleet.ArmToken = $response.access_token
    $expiry = [DateTimeOffset]::UtcNow.AddMinutes(45)
    if ($response.expires_on) {
        $expiresOn = [string]$response.expires_on
        [long]$parsedSeconds = 0
        if ([long]::TryParse($expiresOn, [ref]$parsedSeconds)) {
            $expiry = [DateTimeOffset]::FromUnixTimeSeconds($parsedSeconds)
        } else {
            $expiry = [DateTimeOffset]::Parse($expiresOn)
        }
    }
    $script:Fleet.ArmTokenExpiry = $expiry.AddMinutes(-5)
    $script:Fleet.ArmToken
}

function Get-GitHubToken {
    [CmdletBinding()]
    param()

    if (-not $script:Fleet.GitHubToken) {
        $splatInstallation = @{
            AppId          = $env:GITHUB_APP_ID
            InstallationId = $env:GITHUB_INSTALLATION_ID
            PrivateKeyPem  = $env:GITHUB_APP_PRIVATE_KEY
        }
        $script:Fleet.GitHubToken = Invoke-WithRetry -Operation "mint GitHub installation token" -Action {
            Get-GitHubInstallationToken @splatInstallation
        }
    }
    $script:Fleet.GitHubToken
}

function Invoke-GhJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [string]$Method = "Get",
        $Body,
        [Parameter(Mandatory)]
        [string]$Operation,
        [switch]$QuickRead
    )

    $uri = $Path
    if ($uri -notmatch "^https://") {
        $uri = "https://api.github.com/$($Path.TrimStart("/"))"
    }
    $splatRequest = @{
        Method     = $Method
        Uri        = $uri
        Headers    = @{
            Accept                 = "application/vnd.github+json"
            Authorization          = "Bearer $(Get-GitHubToken)"
            "X-GitHub-Api-Version" = "2022-11-28"
            "User-Agent"           = "dbatools-fleet-controller"
        }
        TimeoutSec = if ($QuickRead) { 2 } else { 60 }
    }
    if ($null -ne $Body) {
        $splatRequest["Body"] = ($Body | ConvertTo-Json -Depth 6)
        $splatRequest["ContentType"] = "application/json"
    }
    # Optional handoff evidence must not block registration and cleanup on retries.
    if ($QuickRead) {
        $splatRequest["OperationTimeoutSeconds"] = 2
        return Invoke-RestMethod @splatRequest -ErrorAction Stop
    }
    Invoke-WithRetry -Operation $Operation -Action {
        try {
            Invoke-RestMethod @splatRequest
        } catch {
            throw (Get-HttpErrorText -ErrorRecord $PSItem)
        }
    }
}

function Invoke-ArmWeb {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [string]$Method = "Get",
        $Body,
        [Parameter(Mandatory)]
        [string]$Operation,
        [switch]$ScaleOut,
        [Nullable[datetimeoffset]]$ExpiresAt
    )

    $uri = $Path
    if ($uri -notmatch "^https://") {
        $uri = "https://management.azure.com$Path"
    }
    $splatRequest = @{
        Method     = $Method
        Uri        = $uri
        Headers    = @{ Authorization = "Bearer $(Get-ArmToken)" }
        TimeoutSec = 120
    }
    if ($null -ne $Body) {
        $splatRequest["Body"] = ($Body | ConvertTo-Json -Depth 10)
        $splatRequest["ContentType"] = "application/json"
    }
    $splatRetry = @{
        Operation = $Operation
        ScaleOut  = $ScaleOut
        Action    = {
            # Growth authorized by an estimate can expire during token acquisition or retry backoff.
            if ($ExpiresAt -and (Get-FleetUtcNow) -ge $ExpiresAt) {
                Write-Warning "Partner VM estimate expired. Skipping growth."
                return
            }
            try {
                Invoke-WebRequest @splatRequest -UseBasicParsing
            } catch {
                throw (Get-HttpErrorText -ErrorRecord $PSItem)
            }
        }
    }
    Invoke-WithRetry @splatRetry
}

function Invoke-ArmJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [string]$Method = "Get",
        $Body,
        [Parameter(Mandatory)]
        [string]$Operation
    )

    $splatArm = @{
        Path      = $Path
        Method    = $Method
        Body      = $Body
        Operation = $Operation
    }
    $response = Invoke-ArmWeb @splatArm
    if (-not $response.Content) {
        return $null
    }
    $response.Content | ConvertFrom-Json -Depth 20
}

function Invoke-ArmList {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [Parameter(Mandatory)]
        [string]$Operation,
        [scriptblock]$ReadPage
    )

    # ARM list operations paginate at the service's discretion, and reading only the
    # first page silently shrinks the fleet inventory -- VMs past the boundary would
    # never be counted or reaped. The az CLI followed nextLink for us; raw REST does
    # not, so every list call in this module has to come through here.
    $next = $Path
    while ($next) {
        $splatPage = @{
            Path      = $next
            Operation = $Operation
        }
        $page = if ($ReadPage) {
            & $ReadPage $next
        } else {
            Invoke-ArmJson @splatPage
        }
        if ($null -eq $page -or $page.value -isnot [array]) {
            # A list page without a value array is a garbled read, not an empty
            # result -- ARM always ships value as an array, empty or not, so a
            # missing value and a value of any other shape are the same garble.
            # Emitting nothing here would flatten it into a clean empty inventory
            # downstream, which is exactly the shape a destructive scale decision
            # trusts.
            throw (New-TransientFleetException -Message "$Operation returned a page without a value array; failing the pass rather than treating a garbled read as an empty list")
        }
        $page.value
        $next = [string]$page.nextLink
    }
}

function Get-ResponseHeader {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Response,
        [Parameter(Mandatory)]
        [string]$Name
    )

    $value = $Response.Headers[$Name]
    if (-not $value) {
        return $null
    }
    # PowerShell 7 gives every response header as a collection, even single-valued ones.
    @($value)[0]
}

function Get-ArmPollDelay {
    param(
        [DateTimeOffset]$SubmittedAt,
        [int]$PollSeconds,
        [int]$TimeoutMinutes,
        [string]$Operation,
        $LastStatus
    )

    # Even a late item in a batch gets one status check.
    if (-not $PSBoundParameters.ContainsKey("LastStatus")) {
        $remaining = ($SubmittedAt.AddSeconds($PollSeconds) - [DateTimeOffset]::UtcNow).TotalSeconds
        return [math]::Max(0.0, [math]::Ceiling($remaining))
    }
    if ($LastStatus.status -in @("Failed", "Canceled")) {
        throw (New-TransientFleetException -Message "$Operation ended $($LastStatus.status). $($LastStatus.error.message)")
    }
    if ($LastStatus.status -eq "Succeeded") {
        return
    }
    if ([DateTimeOffset]::UtcNow -ge $SubmittedAt.AddMinutes($TimeoutMinutes)) {
        throw (New-TransientFleetException -Message "$Operation did not finish within $TimeoutMinutes minutes")
    }
    $PollSeconds
}

function Wait-ArmOperation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Response,
        [Parameter(Mandatory)]
        [string]$Operation,
        [int]$TimeoutMinutes = 20,
        [DateTimeOffset]$SubmittedAt = [DateTimeOffset]::UtcNow
    )

    if ([int]$Response.StatusCode -ne 202) {
        if ($Response.Content) {
            return ($Response.Content | ConvertFrom-Json -Depth 20)
        }
        return $null
    }

    $asyncUri = Get-ResponseHeader -Response $Response -Name "Azure-AsyncOperation"
    $locationUri = Get-ResponseHeader -Response $Response -Name "Location"
    if (-not $asyncUri -and -not $locationUri) {
        throw (New-TransientFleetException -Message "$Operation was accepted without a polling URL, completion unknown")
    }
    $pollSeconds = 5
    $retryAfter = Get-ResponseHeader -Response $Response -Name "Retry-After"
    if ($retryAfter -and [int]$retryAfter -gt 0) {
        $pollSeconds = [int]$retryAfter
    }

    # Other deletes in this batch may already have consumed the first
    # Retry-After interval. Subsequent polls still wait the full interval.
    $splatPollDelay = @{
        SubmittedAt    = $SubmittedAt
        PollSeconds    = $pollSeconds
        TimeoutMinutes = $TimeoutMinutes
        Operation      = $Operation
    }
    $delay = Get-ArmPollDelay @splatPollDelay
    while ($null -ne $delay) {
        if ($delay -gt 0) {
            Start-Sleep -Seconds $delay
        }
        if ($asyncUri) {
            $status = Invoke-ArmJson -Path $asyncUri -Operation "poll $Operation"
        } else {
            $poll = Invoke-ArmWeb -Path $locationUri -Operation "poll $Operation"
            if ([int]$poll.StatusCode -ne 202) {
                if ($poll.Content) {
                    return ($poll.Content | ConvertFrom-Json -Depth 20)
                }
                return $null
            }
            $status = $null
        }
        $delay = Get-ArmPollDelay @splatPollDelay -LastStatus $status
    }
    if ($locationUri) {
        return (Invoke-ArmJson -Path $locationUri -Operation "read result of $Operation")
    }
}

function Invoke-ArmOperation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [Parameter(Mandatory)]
        [string]$Method,
        $Body,
        [Parameter(Mandatory)]
        [string]$Operation,
        [int]$TimeoutMinutes = 20
    )

    $splatArm = @{
        Path      = $Path
        Method    = $Method
        Body      = $Body
        Operation = $Operation
    }
    $response = Invoke-ArmWeb @splatArm
    $splatWait = @{
        Response       = $response
        Operation      = $Operation
        TimeoutMinutes = $TimeoutMinutes
    }
    Wait-ArmOperation @splatWait
}

function Get-RunnerPool {
    param($Runner)
    if (-not $Runner) {
        return $null
    }
    $label = @($Runner.labels.name | Where-Object { $PSItem -like "$($script:Fleet.PoolLabelPrefix)*" } | Select-Object -First 1)
    if (-not $label) {
        return $null
    }
    $label[0].Substring($script:Fleet.PoolLabelPrefix.Length)
}

function Get-VmPool {
    param($Vm)
    if ($Vm.tags -and $Vm.tags.runnerPool) {
        return [string]$Vm.tags.runnerPool
    }
    return $null
}

function Get-VmAgeMinutes {
    param($Vm)
    if (-not $Vm.created) {
        return 0
    }
    [int](([DateTimeOffset]::UtcNow - [DateTimeOffset]::Parse($Vm.created)).TotalMinutes)
}

function Get-FleetState {
    $splatRunners = @{
        Path      = "repos/$($script:Fleet.Repo)/actions/runners?per_page=100"
        Operation = "list GitHub runners"
    }
    if ($script:Fleet.DemandPools) {
        $runnerResponse = @{
            runners = @(Get-FleetGitHubItem -Path "repos/$($script:Fleet.Repo)/actions/runners" -Collection "runners")
        }
    } else {
        $runnerResponse = Invoke-GhJson @splatRunners
    }
    if ($runnerResponse.runners -isnot [array]) {
        # The runners endpoint always ships a runners array, even when it is empty,
        # so a response without one -- or with one of any other shape -- is a
        # garbled read. Flattening it into an empty list would erase every runner
        # from the fleet's view in a single pass.
        throw (New-TransientFleetException -Message "list GitHub runners returned no runners array; failing the pass rather than treating a garbled read as an empty fleet")
    }
    $runners = @($runnerResponse.runners | Where-Object { $PSItem.labels.name -contains $script:Fleet.RunnerLabel })
    # One list call, not the CLI's --show-details fan-out: the projection below is
    # everything the fleet logic reads, and powerState was only ever projected, never
    # used. Skipping the per-VM instanceView removes N round trips from every pass.
    $splatVms = @{
        Path      = "/subscriptions/$($script:Fleet.SubscriptionId)/resourceGroups/$($script:Fleet.ResourceGroup)/providers/Microsoft.Compute/virtualMachines?api-version=2024-07-01"
        Operation = "list Azure runner VMs"
    }
    $vmResponse = @(Invoke-ArmList @splatVms)
    $vms = @(
        $vmResponse |
            Where-Object { [string]$PSItem.name -like "$($script:Fleet.Vmss)_*" } |
            ForEach-Object {
                # ConvertFrom-Json can already have parsed Azure's UTC stamp.
                # Preserve the offset when comparing it to GitHub job starts.
                $created = $PSItem.properties.timeCreated
                if ($created -is [DateTime] -or $created -is [DateTimeOffset]) {
                    $created = $created.ToString("o")
                }
                [pscustomobject]@{
                    name         = [string]$PSItem.name
                    id           = [string]$PSItem.id
                    created      = [string]$created
                    provisioning = [string]$PSItem.properties.provisioningState
                    tags         = $PSItem.tags
                }
            }
    )
    [pscustomobject]@{ Runners = $runners; Vms = $vms }
}

function Get-RunnerForVm {
    param($State, [string]$VmName)
    @($State.Runners | Where-Object name -EQ $VmName | Select-Object -First 1)[0]
}

function Set-VmTag {
    param([string]$VmId, [string]$VmName, [hashtable]$Tags, [string]$Operation)
    # Use the dedicated tag API. `az vm update --set tags.*` can invoke Azure's
    # unrelated zone-movement validation and reject otherwise valid VM tag changes.
    $body = @{
        operation  = "Merge"
        properties = @{ tags = $Tags }
    }
    $splatTag = @{
        Path      = "$VmId/providers/Microsoft.Resources/tags/default?api-version=2024-03-01"
        Method    = "Patch"
        Body      = $body
        Operation = $Operation
    }
    $null = Invoke-ArmJson @splatTag
}

function Set-VmPool {
    param($Vm, [string]$Pool)
    if (Test-FleetDryRun -Decision "tag vm=$($Vm.name) pool=$Pool") {
        return
    }
    $splatPoolTag = @{
        VmId      = $Vm.id
        VmName    = $Vm.name
        Tags      = @{ runnerPool = $Pool }
        Operation = "tag $($Vm.name) for pool $Pool"
    }
    Set-VmTag @splatPoolTag
    Write-Host "assigned $($Vm.name) to pool $Pool"
}

function Set-VmTimestampTag {
    param(
        $Vm,
        [string]$TagName
    )
    $stamp = [DateTimeOffset]::UtcNow.ToString("o")
    if (Test-FleetDryRun -Decision "stamp vm=$($Vm.name) tag=$TagName") {
        return
    }
    $splatStampTag = @{
        VmId      = $Vm.id
        VmName    = $Vm.name
        Tags      = @{ $TagName = $stamp }
        Operation = "stamp $($Vm.name) $TagName"
    }
    Set-VmTag @splatStampTag
}

function Set-VmRegisteredAt {
    param($Vm)
    # Records when bootstrap finished registering the runner. Paired with the VM's
    # creation time in Remove-FleetVm, this separates boot overhead from hot-idle
    # time -- the two are indistinguishable in Azure cost data alone.
    Set-VmTimestampTag -Vm $Vm -TagName "registeredAt"
}

function Set-VmOnlineObservedAt {
    param($State, $Vms)
    # Records when the controller first observes a runner online. This is an upper bound
    # on listener startup, not its exact timestamp: observation is delayed by up to the
    # gap between passes. It still separates startup from longer hot-idle waiting
    # without granting the runner an Azure identity.
    #
    # The controller does this rather than the VM because runner VMs hold no Azure
    # identity and must not gain one. Resolution is therefore the reconcile interval.
    foreach ($vm in $Vms) {
        if (-not $vm.tags -or -not $vm.tags.registeredAt -or $vm.tags.onlineObservedAt) {
            continue
        }
        $runner = Get-RunnerForVm -State $State -VmName $vm.name
        if (-not $runner -or $runner.status -ne "online") {
            continue
        }
        Set-VmTimestampTag -Vm $vm -TagName "onlineObservedAt"
    }
}

function Remove-FleetVm {
    param($State, $Vm, [string]$Reason)
    if ($script:Fleet.DeletedVms.Contains($Vm.name)) {
        return
    }
    $runner = Get-RunnerForVm -State $State -VmName $Vm.name
    if (-not $runner -and $script:Fleet.DemandPools) {
        # The job scan and earlier deletions can outlive registration. Without
        # a runner ID there is no GitHub DELETE to refuse a newly claimed job.
        $path = "repos/$($script:Fleet.Repo)/actions/runners"
        $fresh = @{ Runners = @(Get-FleetGitHubItem -Path $path -Collection "runners") }
        if (Get-RunnerForVm -State $fresh -VmName $Vm.name) {
            Write-Host "preserving $($Vm.name) because it registered during cleanup"
            return
        }
    }
    if ($runner -and $runner.busy) {
        Write-Host "preserving busy $($Vm.name) despite: $Reason"
        return
    }
    $null = $script:Fleet.DeletedVms.Add($Vm.name)
    Write-Host "deleting $($Vm.name) -- $Reason"
    if (-not $script:Fleet.DryRun) {
        if ($runner) {
            try {
                $splatRunnerDelete = @{
                    Path      = "repos/$($script:Fleet.Repo)/actions/runners/$($runner.id)"
                    Method    = "Delete"
                    Operation = "remove runner record $($runner.name)"
                }
                $null = Invoke-GhJson @splatRunnerDelete
            } catch [TransientFleetException] {
                if ($PSItem.Exception.Message -notmatch "currently running a job") {
                    throw
                }
                $null = $script:Fleet.DeletedVms.Remove($Vm.name)
                Write-Host "preserving $($Vm.name); it accepted a job during the deletion check"
                return
            }
        }
        # The CLI waited for the delete; so does this, because FLEETSTAT is emitted
        # after it and the pass re-reads inventory expecting the VM to be gone.
        $splatVmDelete = @{
            Path      = "$($Vm.id)?api-version=2024-07-01"
            Method    = "Delete"
            Operation = "delete VM $($Vm.name)"
        }
        if ($script:Fleet.DemandPools) {
            # Only the Azure wait overlaps. GitHub still gets the final say on
            # every runner, and the next inventory waits for all these deletes.
            $response = Invoke-ArmWeb @splatVmDelete
            $script:Fleet.PendingDeletes.Enqueue(@{
                    Response    = $response
                    SubmittedAt = [DateTimeOffset]::UtcNow
                    Operation   = $splatVmDelete.Operation
                    Vm          = $Vm
                    Runner      = $runner
                    Reason      = $Reason
                })
            if ($script:Fleet.PendingDeletes.Count -ge 10) {
                Wait-FleetVmRemoval
            }
            return
        }
        $null = Invoke-ArmOperation @splatVmDelete
    } else {
        Write-Host "DECISION delete vm=$($Vm.name) reason=$Reason"
    }
    $splatReport = @{
        Vm     = $Vm
        Runner = $runner
        Reason = $Reason
    }
    Write-FleetVmRemoval @splatReport
}

function Wait-FleetVmRemoval {
    # All requests are already in flight. One failed poll must not abandon
    # the rest or allow the pass to proceed using an incomplete inventory.
    $failure = $null
    while ($script:Fleet.PendingDeletes.Count -gt 0) {
        $item = $script:Fleet.PendingDeletes.Dequeue()
        $splatWait = @{
            Response    = $item.Response
            Operation   = $item.Operation
            SubmittedAt = $item.SubmittedAt
        }
        try {
            $null = Wait-ArmOperation @splatWait
            $splatReport = @{
                Vm     = $item.Vm
                Runner = $item.Runner
                Reason = $item.Reason
            }
            Write-FleetVmRemoval @splatReport
        } catch {
            if (-not $failure) {
                $failure = $PSItem
            } else {
                Write-Warning $PSItem.Exception.Message
            }
        }
    }
    if ($failure) {
        throw $failure
    }
}

function Write-FleetVmRemoval {
    param($Vm, $Runner, $Reason)

    # bootMin is creation to runner registration. onlineObservedMin is registration to
    # the controller's first online observation, so it is a reconcile-resolution upper
    # bound on listener startup rather than an exact reboot duration.
    $bootMin = "unknown"
    $onlineObservedMin = "unknown"
    if ($Vm.tags -and $Vm.tags.registeredAt) {
        $registered = [DateTimeOffset]::Parse([string]$Vm.tags.registeredAt)
        $created = [DateTimeOffset]::Parse([string]$Vm.created)
        $bootMin = [int]($registered - $created).TotalMinutes
        if ($Vm.tags.onlineObservedAt) {
            $onlineObserved = [DateTimeOffset]::Parse([string]$Vm.tags.onlineObservedAt)
            $onlineObservedMin = [int]($onlineObserved - $registered).TotalMinutes
        }
    }
    # The registration tag can be absent even after a successful job.
    # Keep missing evidence distinct from a runner still registered at removal.
    # A completed assignment from this lifetime survives later inventory reads.
    # A dry run never confirms deregistration, and offline records can be stale.
    $servedJob = if ($Vm.created -and $script:Fleet.ServedVms -and $script:Fleet.ServedVms[$Vm.name] -eq $Vm.created) {
        $true
    } elseif ($Vm.tags.registeredAt -and -not $Runner) {
        $true
    } elseif ($Vm.tags.registeredAt -and $Runner.status -eq "online" -and $Runner.busy -eq $false -and $script:Fleet.DryRun -eq $false) {
        $false
    } else {
        "Unknown"
    }
    Write-Host "FLEETSTAT vm=$($Vm.name) pool=$(Get-VmPool -Vm $Vm) createdAt=$($Vm.created) ageMin=$(Get-VmAgeMinutes -Vm $Vm) bootMin=$bootMin onlineObservedMin=$onlineObservedMin servedJob=$servedJob reason=$Reason"
}

function Get-OrphanedNetworking {
    # Unattached NICs and instance public IPs matching the CI naming convention. The
    # filters mirror the janitor's own patterns (janitor-runbook.ps1:255, :265) so both
    # sweepers agree on what counts as garbage.
    $splatNics = @{
        Path      = "/subscriptions/$($script:Fleet.SubscriptionId)/resourceGroups/$($script:Fleet.ResourceGroup)/providers/Microsoft.Network/networkInterfaces?api-version=2024-05-01"
        Operation = "list orphaned NICs"
    }
    $nicResponse = @(Invoke-ArmList @splatNics)
    $nics = @(
        $nicResponse |
            Where-Object { -not $PSItem.properties.virtualMachine -and [string]$PSItem.name -like "*Nic-*" } |
            ForEach-Object { [string]$PSItem.name }
    )
    $splatPips = @{
        Path      = "/subscriptions/$($script:Fleet.SubscriptionId)/resourceGroups/$($script:Fleet.ResourceGroup)/providers/Microsoft.Network/publicIPAddresses?api-version=2024-05-01"
        Operation = "list orphaned public IPs"
    }
    $pipResponse = @(Invoke-ArmList @splatPips)
    $pips = @(
        $pipResponse |
            Where-Object { -not $PSItem.properties.ipConfiguration -and [string]$PSItem.name -like "instancepublicip-*" } |
            ForEach-Object { [string]$PSItem.name }
    )
    [pscustomobject]@{
        Nics = $nics
        Pips = $pips
    }
}

function Remove-OrphanedNetworking {
    param($Snapshot)
    # The VM delete leaves its NIC and instance public IP behind; the 6-hourly janitor
    # was the only thing reaping them, and they bill the whole time. July: 1661 IP-hours
    # against 949 VM-hours.
    #
    # Only resources orphaned BOTH at the start of this run and now are deleted. A NIC
    # created by this run's vmss scale reads virtualMachine==null for a moment before
    # its VM attaches, and deleting it would break that VM's creation.
    $current = Get-OrphanedNetworking
    $staleNics = @($current.Nics | Where-Object { $PSItem -in $Snapshot.Nics })
    $stalePips = @($current.Pips | Where-Object { $PSItem -in $Snapshot.Pips })
    $resourceBase = "/subscriptions/$($script:Fleet.SubscriptionId)/resourceGroups/$($script:Fleet.ResourceGroup)/providers/Microsoft.Network"
    foreach ($nicName in $staleNics) {
        if (Test-FleetDryRun -Decision "reap nic=$nicName") {
            continue
        }
        $splatDeleteNic = @{
            Path      = "$resourceBase/networkInterfaces/$nicName`?api-version=2024-05-01"
            Method    = "Delete"
            Operation = "delete orphaned NIC $nicName"
        }
        $null = Invoke-ArmOperation @splatDeleteNic
    }
    # NICs first: a public IP still bound to a NIC cannot be deleted.
    foreach ($pipName in $stalePips) {
        if (Test-FleetDryRun -Decision "reap pip=$pipName") {
            continue
        }
        $splatDeletePip = @{
            Path      = "$resourceBase/publicIPAddresses/$pipName`?api-version=2024-05-01"
            Method    = "Delete"
            Operation = "delete orphaned public IP $pipName"
        }
        $null = Invoke-ArmOperation @splatDeletePip
    }
    Write-Host "reaped orphans: nics=$($staleNics.Count) pips=$($stalePips.Count)"
}

function Add-FleetGitHubPage {
    param($Listing, $Response)

    $collection = $Listing.Collection
    $items = $Response.$collection
    $count = 0
    if ($items -isnot [array] -or
        -not [int]::TryParse([string]$Response.total_count, [ref]$count) -or $count -lt 0 -or $count -gt 1000 -or
        ($null -ne $Listing.Total -and $Listing.Total -ne $count)) {
        throw (New-TransientFleetException -Message "Incomplete $collection listing")
    }
    $Listing.Total = $count
    foreach ($item in $items) {
        $key = [string]$item.id
        if (-not $key -or $Listing.Items.Contains($key)) {
            throw (New-TransientFleetException -Message "Missing or duplicate ID in $collection")
        }
        $Listing.Items[$key] = $item
    }
    if ($Listing.Items.Count -gt $count -or ($Listing.Items.Count -lt $count -and $items.Count -lt $Listing.PageSize)) {
        throw (New-TransientFleetException -Message "Incomplete $collection listing")
    }
}

function Get-FleetGitHubItem {
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [Parameter(Mandatory)]
        [ValidateSet("workflow_runs", "jobs", "runners")]
        [string]$Collection,
        [ValidateRange(1, 100)]
        [int]$PageSize = 100,
        [switch]$QuickRead
    )

    # A missing page must never look like an empty queue. Refuse moving or
    # truncated listings, including GitHub's 1,000-result filtered search limit.
    $separator = if ($Path.Contains("?")) { "&" } else { "?" }
    # The page reader uses this invocation's path and query separator.
    $splatListing = @{
        Collection = $Collection
        PageSize   = $PageSize
        ReadPage   = {
            param($Page)
            if ($QuickRead -and $Page -gt 1) {
                throw (New-TransientFleetException -Message "Optional $Collection read exceeds one page")
            }
            $pagePath = "$Path${separator}per_page=$PageSize&page=$Page"
            $splatPage = @{
                Path      = $pagePath
                Operation = "read $Collection page $Page"
                QuickRead = $QuickRead
            }
            Invoke-GhJson @splatPage
        }
    }
    Read-FleetGitHubListing @splatListing
}

function Read-FleetGitHubListing {
    param($Collection, $PageSize, [scriptblock]$ReadPage)

    $listing = @{
        Collection = $Collection
        PageSize   = $PageSize
        Total      = $null
        Items      = [ordered]@{}
    }
    $page = 1
    do {
        # Transport failures already have their own retry budget.
        $response = & $ReadPage $page
        try {
            Add-FleetGitHubPage -Listing $listing -Response $response
        } catch [TransientFleetException] {
            if ($Collection -eq "workflow_runs") {
                $PSItem.Exception.Data["WorkflowPage"] = "page=$page listed=$($listing.Items.Count) reported=$($response.total_count)"
            }
            throw
        }
        $page++
    } while ($listing.Items.Count -lt $listing.Total)
    $listing.Items.Values
}

function Get-ReleasedCiRun {
    param([scriptblock]$ReadStatus)

    # Query by status so that retries of old runs outside the most recent 100
    # builds are visible. A run can change status between reads.
    # A burst of superseded runs can outlast the first one-second retry.
    # Limit the backoff to four seconds, only on incomplete workflow pages.
    $delays = @(1, 3)
    for ($attempt = 0; $attempt -le $delays.Count; $attempt++) {
        $runs = @{}
        try {
            foreach ($status in @("pending", "waiting", "queued", "in_progress")) {
                foreach ($run in & $ReadStatus $status) {
                    if (-not $run.run_attempt) {
                        throw (New-TransientFleetException -Message "Missing attempt for run $($run.id)")
                    }
                    $runs[[string]$run.id] = $run
                }
            }
            if ($attempt -gt 0) {
                Write-Host "Recovered complete workflow listings on scan $($attempt + 1)"
            }
            return $runs.Values
        } catch [TransientFleetException] {
            $pageDetail = $PSItem.Exception.Data["WorkflowPage"]
            if (-not $pageDetail -or $attempt -eq $delays.Count) {
                throw
            }
            # Status counts can change while GitHub builds the response.
            # Discard every page, including any items added before the error.
            # A run could now be queued under a status we read earlier.
            $delay = $delays[$attempt]
            Write-Warning "$($PSItem.Exception.Message) status=$status $pageDetail. Retrying all workflow statuses in ${delay}s."
            Start-Sleep -Seconds $delay
        }
    }
}

function Get-ReleasedCiJob {
    $foreign = @{}
    $base = "repos/$($script:Fleet.Repo)/actions"
    $runs = Get-ReleasedCiRun -ReadStatus {
        param($Status)
        $path = "$base/workflows/$($script:Fleet.CiWorkflow)/runs?status=$Status"
        Get-FleetGitHubItem -Path $path -Collection "workflow_runs"
    }
    foreach ($run in $runs) {
        $jobPath = "$base/runs/$($run.id)/attempts/$($run.run_attempt)/jobs"
        foreach ($job in Get-FleetGitHubItem -Path $jobPath -Collection "jobs") {
            if ($job.run_id -ne $run.id -or $job.run_attempt -ne $run.run_attempt) {
                throw (New-TransientFleetException -Message "Inconsistent attempt for run $($run.id)")
            }
            $splatOwner = @{
                Labels       = $job.labels
                RunnerLabel  = $script:Fleet.RunnerLabel
                RunnerLabels = $script:Fleet.RunnerLabels
            }
            if ((Get-FleetJobOwner @splatOwner) -eq "foreign") {
                $label = $job.labels | Where-Object { $PSItem -in $script:Fleet.RunnerLabels }
                $foreign[$label]++
                continue
            }
            $job
        }
    }
    if ($foreign.Count -and -not $script:Fleet.ForeignLogged) {
        $counts = foreach ($label in $foreign.Keys) {
            "$label=$($foreign[$label])"
        }
        Write-Host "foreign fleet jobs skipped: $($counts -join ", ")"
        $script:Fleet.ForeignLogged = $true
    }
}

function Get-RemainingFleetVm {
    param($State)

    # ARM can still list a VM after this pass has submitted its deletion.
    # Exclude it from pool decisions, but leave the original inventory intact
    # for physical headroom and the VMSS empty-fleet check.
    foreach ($vm in $State.Vms) {
        if (-not ($script:Fleet.DeletedVms -and $script:Fleet.DeletedVms.Contains($vm.name))) {
            $vm
        }
    }
}

function Get-FleetPoolPlan {
    param($Desired, $State, [object[]]$Jobs, [hashtable]$ServedVms)

    $targets = [ordered]@{}
    foreach ($pool in $Desired.Keys) {
        $targets[$pool] = $Desired[$pool]
    }
    # A runner that completed this attempt's job cannot serve another one.
    # Require positive job evidence for the current VM lifetime. Merely missing
    # a runner from GitHub could mean it is still booting or registering.
    $completed = @{}
    foreach ($job in $Jobs) {
        if ($job.status -eq "completed" -and $job.runner_name -and $job.runner_id -and $job.started_at) {
            $completed[$job.runner_name] = $job
        }
    }
    $spent = @{}
    $uncertain = @()
    $remaining = @(Get-RemainingFleetVm -State $State)
    foreach ($lane in $script:Fleet.DemandPools) {
        $limit = if ($lane -eq "community") { $script:Fleet.CommunityCount } else { $script:Fleet.MaintainerCount }
        $members = @($remaining | Where-Object { (Get-VmPool -Vm $PSItem) -eq $lane })
        $busy = @($State.Runners | Where-Object { $PSItem.busy -and (Get-RunnerPool -Runner $PSItem) -eq $lane })
        $splatReleased = @{
            Jobs            = $Jobs
            Pool            = $lane
            Limit           = $limit
            RunnerLabels    = $script:Fleet.RunnerLabels
            RunnerLabel     = $script:Fleet.RunnerLabel
            PoolLabelPrefix = $script:Fleet.PoolLabelPrefix
            BusyRunnerId    = @($busy | ForEach-Object { $PSItem.id })
        }
        $target = Get-ReleasedRunnerCount @splatReleased
        if ($null -eq $target -or ($busy | Where-Object { $PSItem.name -notin $members.name })) {
            Write-Warning "Uncertain job assignments for $lane, holding current membership this pass"
            $uncertain += $lane
            $target = $members.Count
        } else {
            foreach ($member in $members) {
                $served = $completed[$member.name]
                if ($served -and $member.created -and $served.labels -contains "$($script:Fleet.PoolLabelPrefix)$lane" -and
                    [DateTimeOffset]$served.started_at -ge [DateTimeOffset]$member.created) {
                    # Usage evidence is for telemetry only. A matching runner
                    # still prevents the planner from replacing this machine.
                    if ($null -ne $ServedVms) {
                        $ServedVms[$member.name] = $member.created
                    }
                    if (-not (Get-RunnerForVm -State $State -VmName $member.name)) {
                        $spent[$member.name] = $true
                    }
                }
            }
        }
        Write-Host "released pool=$lane target=$target busy=$($busy.Count) members=$($members.Count)"
        $targets[$lane] = $target
    }
    Assert-RunnerPoolLimit -Desired $targets -MaxRunners $script:Fleet.MaxRunners
    [pscustomobject]@{
        Desired        = $targets
        UncertainPools = $uncertain
        Spent          = $spent
    }
}

function Repair-BusyRunnerPool {
    param($State)

    # A tag can disappear between the initial migration and a later inventory.
    # Only repair a missing tag from one busy runner with one configured pool.
    # Keep the assignment hold until Azure itself reports the repaired tag.
    foreach ($vm in Get-RemainingFleetVm -State $State) {
        if ($vm.tags.runnerPool) {
            continue
        }
        $runners = @($State.Runners | Where-Object name -EQ $vm.name)
        if ($runners.Count -ne 1 -or -not $runners[0].busy) {
            continue
        }
        $labels = @($runners[0].labels.name | Where-Object { $PSItem -like "$($script:Fleet.PoolLabelPrefix)*" })
        if ($labels.Count -ne 1) {
            continue
        }
        $pool = Get-RunnerPool -Runner $runners[0]
        if ($pool -in $script:Fleet.DemandPools) {
            try {
                Set-VmPool -Vm $vm -Pool $pool
            } catch [TransientFleetException] {
                Write-Warning "Could not restore the pool tag on $($vm.name). Holding $pool until the next inventory."
            }
        }
    }
}

function Read-FleetPoolPlan {
    param($Desired, $State)

    if (-not $script:Fleet.DemandPools) {
        return [pscustomobject]@{
            Desired        = $Desired
            UncertainPools = @()
        }
    }
    $splatPlan = @{
        Desired   = $Desired
        State     = $State
        Jobs      = @(Get-ReleasedCiJob)
        ServedVms = $script:Fleet.ServedVms
    }
    Repair-BusyRunnerPool -State $State
    Get-FleetPoolPlan @splatPlan
}

function Get-RecentlySpentFleetVm {
    param($State, $Plan, [object[]]$WorkflowRuns, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)

    if (-not $WorkflowRuns) {
        return
    }

    # The current-attempt scan loses completed assignments when a run ends.
    # Look back only in pools that need more runners and have a VM whose use
    # the active job scan could not prove. Missing registration alone is insufficient.
    $candidates = @{}
    foreach ($pool in $script:Fleet.DemandPools) {
        $registered = @($state.Runners | Where-Object { (Get-RunnerPool -Runner $PSItem) -eq $pool })
        if ($pool -in $Plan.UncertainPools -or $Plan.Desired[$pool] -le $registered.Count) {
            continue
        }
        foreach ($vm in Get-RemainingFleetVm -State $state) {
            if ((Get-VmPool -Vm $vm) -eq $pool -and $vm.name -notin $state.Runners.name -and
                $vm.provisioning -notin @("Creating", "Deleting") -and -not $Plan.Spent[$vm.name]) {
                $created = ConvertTo-FleetTimestamp -Value $vm.created
                if ($created) {
                    $candidates[$vm.name] = @{ Created = $created; Pool = $pool }
                }
            }
        }
    }
    if (-not $candidates.Count) {
        return
    }

    # Reuse the workflow listing already read by Get-RunnerDemand. Never scan
    # arbitrary history or stall this serialized pass on optional evidence.
    $cutoff = $Now.AddMinutes(-20)
    $oldestCandidate = $candidates.Values | ForEach-Object { $PSItem.Created } | Sort-Object | Select-Object -First 1
    if ($cutoff -lt $oldestCandidate) {
        $cutoff = $oldestCandidate
    }
    $recentRuns = $WorkflowRuns | Where-Object {
        $PSItem.status -eq "completed" -and $PSItem.id -and $PSItem.run_attempt -and
        (ConvertTo-FleetTimestamp -Value $PSItem.updated_at) -ge $cutoff
    } | Sort-Object updated_at -Descending | Select-Object -First 4
    foreach ($run in $recentRuns) {
        $splatJobs = @{
            Path       = "repos/$($script:Fleet.Repo)/actions/runs/$($run.id)/attempts/$($run.run_attempt)/jobs"
            Collection = "jobs"
            QuickRead  = $true
        }
        try {
            $jobs = @(Get-FleetGitHubItem @splatJobs)
        } catch {
            Write-Warning "Recent completed jobs could not be verified for run $($run.id). Continuing the reconcile with available evidence."
            break
        }
        foreach ($job in $jobs) {
            if ($job.status -ne "completed" -or $job.run_id -ne $run.id -or $job.run_attempt -ne $run.run_attempt -or
                -not $job.runner_name -or -not $job.runner_id) {
                continue
            }
            $candidate = $candidates[$job.runner_name]
            if (-not $candidate -or $job.labels -notcontains "self-hosted" -or $job.labels -notcontains $script:Fleet.RunnerLabel) {
                continue
            }
            $labels = @($job.labels | Where-Object { $PSItem -like "$($script:Fleet.PoolLabelPrefix)*" })
            $started = ConvertTo-FleetTimestamp -Value $job.started_at
            $finished = ConvertTo-FleetTimestamp -Value $job.completed_at
            if ($labels.Count -eq 1 -and $labels[0] -eq "$($script:Fleet.PoolLabelPrefix)$($candidate.Pool)" -and
                $started -and $finished -and $started -ge $candidate.Created -and $finished -ge $started -and $finished -ge $cutoff) {
                $job.runner_name
                $candidates.Remove($job.runner_name)
            }
        }
        if (-not $candidates.Count) {
            break
        }
    }
}

function Read-CiRunJob {
    param(
        [Parameter(Mandatory)]
        $Run,
        [Parameter(Mandatory)]
        [hashtable]$JobsByRun
    )
    # I/O only. Adds the jobs of one run to JobsByRun. A response without a jobs list, with a
    # null one, or with an empty one that its own total_count contradicts is left out, so the
    # policy treats that run as unread rather than as job-less.
    $splatJobs = @{
        Path      = "repos/$($script:Fleet.Repo)/actions/runs/$($Run.id)/jobs?per_page=100"
        Operation = "read jobs for run $($Run.id)"
    }
    $jobResponse = Invoke-GhJson @splatJobs
    if ($null -eq $jobResponse -or $null -eq $jobResponse.PSObject.Properties["jobs"] -or $null -eq $jobResponse.jobs) {
        Write-Warning "jobs for run $($Run.id) arrived without a jobs list; treating the run as unread"
        return
    }
    $runJobs = @($jobResponse.jobs | Where-Object { $null -ne $PSItem })
    $reportedJobCount = 0
    $jobCountProperty = $jobResponse.PSObject.Properties["total_count"]
    if ($runJobs.Count -eq 0 -and $null -ne $jobCountProperty -and [int]::TryParse([string]$jobCountProperty.Value, [ref]$reportedJobCount) -and $reportedJobCount -gt 0) {
        Write-Warning "jobs for run $($Run.id) arrived empty although GitHub counts $reportedJobCount; treating the run as unread"
        return
    }
    $JobsByRun[[string]$Run.id] = $runJobs
}

function Get-LiveCiRunJob {
    param([object[]]$WorkflowRuns)
    # I/O only. Reads the jobs of every eligible run that is not completed, once per pass,
    # for both the ghost check and the pending demand. Rejected runs are filtered first so
    # an unmarked push cannot spend an API call.
    $eligibleLiveRuns = @($WorkflowRuns | Where-Object {
            $splatEligibility = @{
                Run            = $PSItem
                OptInPushUsers = $script:Fleet.OptInPushUsers
                Marker         = $script:Fleet.CiMarker
            }
            [string]$PSItem.status -ne "completed" -and (Test-CiRunEligible @splatEligibility)
        })
    $jobsByRun = @{ }
    foreach ($run in $eligibleLiveRuns) {
        Read-CiRunJob -Run $run -JobsByRun $jobsByRun
    }
    $jobsByRun
}

function Test-CiRunListing {
    param(
        $Response,
        [Parameter(Mandatory)]
        [string]$Description
    )
    # A status listing for the ghost check counts only when it carries its run list and holds
    # every run GitHub counts for it, because a run is a ghost only when nothing of its lane
    # can be running.
    if ($null -eq $Response -or $null -eq $Response.PSObject.Properties["workflow_runs"] -or $null -eq $Response.workflow_runs) {
        Write-Warning "$Description arrived without a run list; no run is treated as a ghost this pass"
        return $false
    }
    $listedCount = @($Response.workflow_runs | Where-Object { $null -ne $PSItem }).Count
    $reportedCount = 0
    $countProperty = $Response.PSObject.Properties["total_count"]
    if ($null -ne $countProperty -and [int]::TryParse([string]$countProperty.Value, [ref]$reportedCount) -and $reportedCount -gt $listedCount) {
        Write-Warning "$Description arrived with $listedCount of the $reportedCount runs GitHub counts; no run is treated as a ghost this pass"
        return $false
    }
    $true
}

function Get-PoolJobDemand {
    param(
        [object[]]$WorkflowRuns,
        [Parameter(Mandatory)]
        [hashtable]$JobsByRun
    )
    # I/O only -- eligibility, matrix-state detection and the demand transform live in
    # runner-policy.ps1, where they are unit tested. Rejected runs are filtered before
    # I/O so an unmarked push cannot spend an API call or inflate an already-hot lane.
    $eligibleLiveRuns = @($WorkflowRuns | Where-Object {
            $splatEligibility = @{
                Run            = $PSItem
                OptInPushUsers = $script:Fleet.OptInPushUsers
                Marker         = $script:Fleet.CiMarker
            }
            [string]$PSItem.status -ne "completed" -and (Test-CiRunEligible @splatEligibility)
        })

    $splatDemand = @{
        WorkflowRuns    = $eligibleLiveRuns
        JobsByRun       = $JobsByRun
        Maintainers     = $script:Fleet.Maintainers
        OptInPushUsers  = $script:Fleet.OptInPushUsers
        Marker          = $script:Fleet.CiMarker
        MaintainerCount = $script:Fleet.MaintainerCount
        CommunityCount  = $script:Fleet.CommunityCount
    }
    Get-PoolJobDemandFromRuns @splatDemand
}

function Confirm-DirectTrigger {
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$Actor = "",
        [AllowEmptyString()]
        [string]$Sha = "",
        [AllowEmptyString()]
        [string]$Ref = ""
    )

    $empty = [pscustomobject]@{ Actor = ""; Message = ""; Sha = ""; Ref = "" }
    if (-not $Actor -or -not $Sha -or -not $Ref) {
        return $empty
    }
    # The all-zeros sha is git's null object -- a branch deletion's "after". Get-FleetNudge
    # already drops those deliveries; this catches one arriving any other way before it
    # burns three corroboration retries on a guaranteed 422.
    if ($Sha -match "^0+$") {
        Write-Warning "Trigger sha $Sha is the null object; converging from repository activity instead"
        return $empty
    }

    # A webhook body is a hint about where to look, never the fact itself. The HMAC
    # proves a delivery is authentic but not that it is current, so a captured delivery
    # replayed later would otherwise heat a pool or dispatch an old commit. Asking
    # GitHub for the ref's head settles that: a replay names a SHA that is no longer
    # the head and gets dropped, and the sha and message handed downstream come from
    # the API response rather than from the request body.
    # Branches only. A push webhook fires for tags too, and both the commits endpoint below
    # and workflow dispatch accept a tag ref, so without this a maintainer cutting a release
    # tag would heat a lane and dispatch CI at the tag. Stripping the prefix without first
    # requiring it also let refs/tags/x through as the "branch" refs/tags/x.
    if ($Ref -notlike "refs/heads/*") {
        Write-Warning "Trigger ref $Ref is not a branch; converging from repository activity instead"
        return $empty
    }
    $branch = $Ref -replace "^refs/heads/", ""
    # Conservative because this value reaches a REST path. Real branch names here are
    # well inside it, and anything stranger is dropped rather than escaped. The explicit
    # ".." check is the point of the whole test: a plain character class still admits
    # refs/heads/../../etc, which .NET collapses into a request to a different endpoint.
    if ($branch -notmatch "^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$" -or $branch -match "\.\.") {
        Write-Warning "Trigger ref $Ref is not a plain branch name; converging from repository activity instead"
        return $empty
    }
    $splatHead = @{
        Path      = "repos/$($script:Fleet.Repo)/commits/$branch"
        Operation = "corroborate the trigger commit on $branch"
    }
    try {
        $head = Invoke-GhJson @splatHead
    } catch {
        Write-Warning "Could not corroborate the trigger on $branch; converging from repository activity instead. $($PSItem.Exception.Message)"
        return $empty
    }
    if ([string]$head.sha -ne $Sha) {
        Write-Host "trigger hint for $branch is stale (head is $([string]$head.sha)); converging from repository activity instead"
        return $empty
    }
    # The actor stays the one the signed delivery named. What the HMAC could not prove was
    # freshness, and the sha check above settles that; who pushed was never in doubt, because
    # the body is GitHub's own statement of it. head.author.login is a different person --
    # the commit AUTHOR -- whenever someone pushes work they did not write, and the
    # maintainer and opt-in lists are about the pusher. Attributing to the author would both
    # miss a maintainer pushing a contributor's commit and hand a maintainer lane to anyone
    # who pushes a maintainer-authored one.
    $headAuthor = [string]$head.author.login
    if ($headAuthor -and $headAuthor -ne $Actor) {
        Write-Host "trigger $Sha was authored by $headAuthor and pushed by $Actor; attributing to the pusher"
    }
    [pscustomobject]@{
        Actor   = $Actor
        Message = [string]$head.commit.message
        Sha     = [string]$head.sha
        Ref     = $Ref
    }
}

function Get-RunnerDemand {
    param(
        [AllowEmptyString()]
        [string]$DirectTriggerActor = "",
        [AllowEmptyString()]
        [string]$DirectTriggerSha = "",
        [AllowEmptyString()]
        [string]$DirectTriggerRef = ""
    )

    # No DirectTriggerMessage parameter on purpose: the marker test downstream decides
    # whether CI runs, so the message it reads has to be the one GitHub holds, not the
    # one the caller was handed.
    $DirectTriggerMessage = ""

    $splatConfirm = @{
        Actor = $DirectTriggerActor
        Sha   = $DirectTriggerSha
        Ref   = $DirectTriggerRef
    }
    $trigger = Confirm-DirectTrigger @splatConfirm
    $DirectTriggerActor = $trigger.Actor
    $DirectTriggerMessage = $trigger.Message
    $DirectTriggerSha = $trigger.Sha
    $DirectTriggerRef = $trigger.Ref

    $splatEvents = @{
        Path      = "repos/$($script:Fleet.Repo)/events?per_page=100"
        Operation = "read repository activity"
    }
    $events = @(Invoke-GhJson @splatEvents)
    $splatRuns = @{
        Path      = "repos/$($script:Fleet.Repo)/actions/workflows/$($script:Fleet.CiWorkflow)/runs?per_page=100"
        Operation = "read CI build queue"
    }
    $runResponse = Invoke-GhJson @splatRuns
    $workflowRuns = @($runResponse.workflow_runs)
    $now = [DateTimeOffset]::UtcNow
    $jobsByRun = Get-LiveCiRunJob -WorkflowRuns $workflowRuns
    $ghostRunIds = @()
    if ($script:Fleet.GhostRunMinutes -gt 0) {
        # The build a waiting build sits behind can be older than every run of the page
        # above, so the ghost check also gets the running and the queued builds on their
        # own. GitHub reports a run's status from its least advanced job, so a started build
        # whose jobs wait for runners reads "queued"; the queued builds therefore bring their
        # jobs too. A listing that arrives without its run list, or with fewer runs than it
        # counts, calls no run a ghost this pass.
        $splatRunning = @{
            Path      = "repos/$($script:Fleet.Repo)/actions/workflows/$($script:Fleet.CiWorkflow)/runs?status=in_progress&per_page=100"
            Operation = "read running CI builds"
        }
        $runningResponse = Invoke-GhJson @splatRunning
        $splatQueued = @{
            Path      = "repos/$($script:Fleet.Repo)/actions/workflows/$($script:Fleet.CiWorkflow)/runs?status=queued&per_page=100"
            Operation = "read queued CI builds"
        }
        $queuedResponse = Invoke-GhJson @splatQueued
        $runningUsable = Test-CiRunListing -Response $runningResponse -Description "running CI builds"
        $queuedUsable = Test-CiRunListing -Response $queuedResponse -Description "queued CI builds"
        if ($runningUsable -and $queuedUsable) {
            $queuedRuns = @($queuedResponse.workflow_runs | Where-Object { $null -ne $PSItem })
            # Ineligible and off-page queued builds were not read above. Their jobs serve the
            # ghost check only; pending demand keeps reading the page's eligible runs.
            $ghostJobsByRun = $jobsByRun.Clone()
            foreach ($queuedRun in $queuedRuns) {
                if (-not $ghostJobsByRun.ContainsKey([string]$queuedRun.id)) {
                    Read-CiRunJob -Run $queuedRun -JobsByRun $ghostJobsByRun
                }
            }
            $splatGhost = @{
                WorkflowRuns   = $workflowRuns
                JobsByRun      = $ghostJobsByRun
                InProgressRuns = @($runningResponse.workflow_runs)
                QueuedRuns     = $queuedRuns
                Maintainers    = $script:Fleet.Maintainers
                OptInPushUsers = $script:Fleet.OptInPushUsers
                Marker         = $script:Fleet.CiMarker
                Now            = $now
                GhostMinutes   = $script:Fleet.GhostRunMinutes
            }
            $ghostRunIds = @(Get-GhostCiRunId @splatGhost)
        }
    }
    if ($ghostRunIds) {
        Write-Host "ignoring ghost CI runs (live, no jobs, idle over $($script:Fleet.GhostRunMinutes) minutes, nothing ahead in their lane): $($ghostRunIds -join ", ")"
    }
    # Ghosts leave pending demand and pool sizing only. Marked-push dispatch below still
    # sees every run: a ghost is GitHub's record that the commit's run was accepted, and
    # dispatching that commit again is a different decision than this filter makes.
    $demandRuns = @($workflowRuns | Where-Object { [string]$PSItem.id -notin $ghostRunIds })
    $poolJobDemand = Get-PoolJobDemand -WorkflowRuns $demandRuns -JobsByRun $jobsByRun
    Write-Host "pending jobs: $(($poolJobDemand.GetEnumerator() | ForEach-Object { "$($PSItem.Key)=$($PSItem.Value)" }) -join ", ")"
    $splatPolicy = @{
        Events                  = $events
        WorkflowRuns            = $demandRuns
        Maintainers             = $script:Fleet.Maintainers
        OptInPushUsers          = $script:Fleet.OptInPushUsers
        MaintainerCount         = $script:Fleet.MaintainerCount
        MaintainerWindowMinutes = $script:Fleet.MaintainerWindowMinutes
        CommunityCount          = $script:Fleet.CommunityCount
        CommunityGraceMinutes   = $script:Fleet.CommunityGraceMinutes
        MaxRunners              = $script:Fleet.MaxRunners
        Marker                  = $script:Fleet.CiMarker
        Now                     = $now
        DirectTriggerActor      = $DirectTriggerActor
        DirectTriggerMessage    = $DirectTriggerMessage
        PoolJobDemand           = $poolJobDemand
        WarmFloor               = $script:Fleet.WarmFloor
        DemandPools             = $script:Fleet.DemandPools
    }
    $desired = Get-DesiredRunnerPools @splatPolicy
    $splatDispatch = @{
        Events               = $events
        WorkflowRuns         = $workflowRuns
        OptInPushUsers       = $script:Fleet.OptInPushUsers
        Marker               = $script:Fleet.CiMarker
        Cutoff               = $now.AddMinutes(-$script:Fleet.MaintainerWindowMinutes)
        DirectTriggerActor   = $DirectTriggerActor
        DirectTriggerMessage = $DirectTriggerMessage
        DirectTriggerSha     = $DirectTriggerSha
        DirectTriggerRef     = $DirectTriggerRef
    }
    [pscustomobject]@{
        Desired      = $desired
        Dispatch     = Get-MarkedPushDispatch @splatDispatch
        WorkflowRuns = $workflowRuns
    }
}

function Invoke-MarkedCiDispatch {
    param(
        [Parameter(Mandatory)]
        $Request
    )

    if (Test-FleetDryRun -Decision "dispatch ci ref=$($Request.Ref) sha=$($Request.Sha) actor=$($Request.Actor)") {
        return
    }
    $body = @{
        ref    = $Request.Ref
        inputs = @{ message = $Request.Message; pool_user = $Request.Actor }
    }
    $splatDispatch = @{
        Path      = "repos/$($script:Fleet.Repo)/actions/workflows/$($script:Fleet.CiWorkflow)/dispatches"
        Method    = "Post"
        Body      = $body
        Operation = "dispatch marked CI for $($Request.Sha)"
    }
    $null = Invoke-GhJson @splatDispatch
    Write-Host "dispatched marked CI ref=$($Request.Ref) sha=$($Request.Sha)"
}

function Test-FleetAllocationNeeded {
    param($State)

    # With no VMs or only online runners there is nothing to assign or
    # bootstrap. Save the job scan for the trim and capacity decision.
    if (-not $script:Fleet.DemandPools) {
        return $true
    }
    $online = @($State.Runners | Where-Object status -EQ "online" | ForEach-Object { $PSItem.name })
    foreach ($vm in $State.Vms) {
        if ($vm.name -notin $online) {
            return $true
        }
    }
    return $false
}

function Test-FleetVmRetained {
    param($Vm, $Runner)

    # A missing or offline listener on a provisioned VM still needs the
    # bootstrap check. Only a live runner or ongoing startup rules out a
    # drain when deciding whether to spend the last nominal slots.
    # Updating can also be RunCommand on an already spent VM.
    ($Runner -and ($Runner.busy -or $Runner.status -eq "online")) -or $Vm.provisioning -eq "Creating"
}

function Get-UnallocatedVmPlan {
    param($State, $Plan, [string[]]$PreviouslySpentVm)

    $assignments = @()
    $missing = 0
    $unverifiedSlots = 0
    $canDrain = -not ($State.Runners | Where-Object busy)
    $registeredNames = $State.Runners.name
    $available = New-Object -TypeName "System.Collections.Generic.Queue[object]"
    $remaining = @(Get-RemainingFleetVm -State $State)
    foreach ($vm in $remaining | Sort-Object created) {
        $runner = Get-RunnerForVm -State $State -VmName $vm.name
        $pool = Get-VmPool -Vm $vm
        if (-not $pool -and -not $runner) {
            $available.Enqueue($vm)
        } elseif ($pool -and $Plan.Desired[$pool] -gt 0 -and $vm.name -notin $PreviouslySpentVm -and -not ($Plan.Spent -and $Plan.Spent[$vm.name])) {
            # Count a booting VM toward its target. A registration probe can
            # still identify it as spent after the run leaves the job scan.
            if (Test-FleetVmRetained -Vm $vm -Runner $runner) {
                $canDrain = $false
            }
        }
    }

    foreach ($pool in $Plan.Desired.Keys) {
        if ($pool -in $Plan.UncertainPools) {
            continue
        }
        $members = @($remaining | Where-Object {
                (Get-VmPool -Vm $PSItem) -eq $pool -and $PSItem.name -notin $PreviouslySpentVm -and -not ($Plan.Spent -and $Plan.Spent[$PSItem.name])
            })
        if ($pool -in $script:Fleet.DemandPools -and $Plan.Desired[$pool] -gt 0) {
            $unregistered = @($members | Where-Object { $PSItem.name -notin $registeredNames }).Count
            $confirmed = $members.Count - $unregistered
            # The pool's apparent supply includes VMs that still need a probe.
            # Hold one possible replacement for each slot they supply.
            $unverifiedSlots += [math]::Min($unregistered, [math]::Max(0, $Plan.Desired[$pool] - $confirmed))
        }
        $deficit = $Plan.Desired[$pool] - $members.Count
        while ($deficit -gt 0 -and $available.Count -gt 0) {
            $vm = $available.Dequeue()
            if (Test-FleetVmRetained -Vm $vm -Runner $null) {
                $canDrain = $false
            }
            $assignments += [pscustomobject]@{
                Vm   = $vm
                Pool = $pool
            }
            $deficit--
        }
        $missing += [math]::Max(0, $deficit)
    }

    # An untagged VM may be the last member of an earlier scale-out. Only a
    # reliable snapshot can identify which unassigned VMs are genuinely excess.
    $surplus = @()
    if (-not $Plan.UncertainPools) {
        $surplus = @($available | Select-Object -Skip $unverifiedSlots | ForEach-Object { $PSItem.name })
    }
    # When every slot is still missing, no usable member or new assignment
    # will keep the fleet alive. A busy runner outside its target still stays.
    $total = ($Plan.Desired.Values | Measure-Object -Sum).Sum
    [pscustomobject]@{
        Assignments = $assignments
        Surplus     = $surplus
        Missing     = $missing
        Total       = $total
        CanDrain    = $canDrain
    }
}

function Get-FleetComputeUsage {
    # This read is optional. The controller's resource-group role does not
    # grant subscription usage access. Avoid delaying the serialized queue
    # with transport retries or probing a known denial on every nudge.
    $region = if ($script:Fleet.RunnerLabel -eq $script:PartnerPolicy.runnerLabel) { $script:PartnerPolicy.location } else { "eastus" }
    $endpoint = "https://management.azure.com/subscriptions/$($script:Fleet.SubscriptionId)/providers/Microsoft.Compute/locations/$region/usages"
    if ($script:QuotaReadDeniedUntil[$endpoint] -gt [DateTimeOffset]::UtcNow) {
        return
    }
    $splatUsage = @{
        Path      = "${endpoint}?api-version=2024-07-01"
        Operation = "read $region compute usage"
        ReadPage  = {
            param($Uri)
            if (-not $Uri.StartsWith("${endpoint}?", [StringComparison]::OrdinalIgnoreCase)) {
                throw "Unexpected compute usage page"
            }
            $splatRequest = @{
                Uri         = $Uri
                Headers     = @{ Authorization = "Bearer $(Get-ArmToken)" }
                TimeoutSec  = 5
                ErrorAction = "Stop"
            }
            Invoke-RestMethod @splatRequest
        }
    }
    try {
        # Only publish the rows if every page was readable.
        $rows = @(Invoke-ArmList @splatUsage)
        if (-not $rows) {
            throw "Empty compute usage response"
        }
        $rows
    } catch {
        if ($PSItem.Exception.Response.StatusCode -eq 403) {
            $script:QuotaReadDeniedUntil[$endpoint] = [DateTimeOffset]::UtcNow.AddHours(1)
        }
        Write-Warning "East US compute usage unavailable. Using the fleet-only quota estimate."
    }
}

function Get-FleetQuotaSlots {
    param([int]$Actual, [object[]]$Usage)

    # Standard_D4ds_v5 costs four cores in both buckets. A stale usage
    # sample cannot erase machines already present in the ARM inventory.
    $coresPerVm = 4
    $fallbackLimit = if ($script:Fleet.QuotaFallbackCores) { $script:Fleet.QuotaFallbackCores } else { 65 }
    $slots = 35
    $estimated = $false
    foreach ($bucket in @("cores", "standardDDSv5Family")) {
        $rows = @($Usage | Where-Object { $PSItem.name.value -eq $bucket })
        $limit = 0
        $used = 0
        if ($rows.Count -ne 1 -or $rows[0].unit -ne "Count" -or
            -not [int]::TryParse([string]$rows[0].limit, [ref]$limit) -or $limit -lt 0 -or
            -not [int]::TryParse([string]$rows[0].currentValue, [ref]$used) -or $used -lt 0) {
            if ($Usage) {
                Write-Warning "Incomplete East US quota data for $bucket. Using the fleet-only estimate for this limit."
            }
            $estimated = $true
            $limit = $fallbackLimit
            $used = 0
        }
        $used = [math]::Max($used, $Actual * $coresPerVm)
        $free = [int][math]::Floor(([math]::Max(0, $limit - $used)) / $coresPerVm)
        $slots = [math]::Min($slots, $free)
    }
    $ceiling = [int]$script:Fleet.QuotaCeilingCores
    if ($ceiling -gt 0) {
        $remaining = [math]::Max(0, $ceiling - $Actual * $coresPerVm)
        $slots = [math]::Min($slots, [int][math]::Floor($remaining / $coresPerVm))
    }
    if ($estimated) {
        Write-Host "quota source=fleet-estimate fallbackCores=$fallbackLimit actual=$Actual freeSlots=$slots ceilingCores=$ceiling"
    } else {
        Write-Host "quota source=subscription actual=$Actual freeSlots=$slots ceilingCores=$ceiling"
    }
    $slots
}

function Limit-FleetGrowth {
    param($Snapshot, $Capacity)

    # The policy already decided whether growth is safe. Clip only the
    # positive increment. Never use quota to lower the target or reclaim.
    $partner = $script:Fleet.RunnerLabel -eq $script:PartnerPolicy.runnerLabel
    # A null step suppresses both capacity PATCH paths, just like zero free slots.
    if ($partner -and ($Snapshot.Location -ne $script:PartnerPolicy.location -or $Snapshot.Sku -ne "Standard_D4ds_v5" -or
            $script:Fleet.Vmss -ne $script:PartnerPolicy.vmss) -and $Capacity -gt $Snapshot.Nominal) {
        return
    }
    if ($null -eq $Capacity -or $Capacity -le $Snapshot.Nominal -or
        (-not $partner -and ($Snapshot.Location -ne "eastus" -or $Snapshot.Sku -ne "Standard_D4ds_v5" -or
            $script:Fleet.ResourceGroup -ne "dbatools-ci")) -or $script:Fleet.Vmss -ne "dbatools-runners") {
        return $Capacity
    }
    $actual = @($Snapshot.State.Vms).Count
    $slots = Get-FleetQuotaSlots -Actual $actual -Usage @(Get-FleetComputeUsage)
    $requested = $Capacity - $Snapshot.Nominal
    if ($slots -lt $requested) {
        Write-Host "quota constrained growth: nominal=$($Snapshot.Nominal) actual=$actual requested=$requested available=$slots"
    }
    if ($slots -gt 0) {
        $Snapshot.Nominal + [math]::Min($slots, $requested)
    }
}

function Get-FleetGrowthStep {
    param($Snapshot, $Allocation)

    # Count usable slots within each pool. Physical VMs, including spent
    # machines, still consume headroom until Azure reports their removal.
    # The normal end-of-pass step owns empty-fleet reclaim and cold start.
    $actual = @($Snapshot.State.Vms).Count
    if ($actual -eq 0 -or $Allocation.Missing -le 0) {
        return
    }
    $limit = [math]::Min(35, $script:Fleet.MaxRunners)
    $room = $limit - $actual
    if ($room -le 0) {
        return
    }
    if ($Snapshot.Nominal -ge 35 -and $Snapshot.ProvisioningState -in @("Succeeded", "Failed", "Canceled")) {
        Write-Warning "Nominal VMSS capacity is at the hard limit. Growth must wait for empty-fleet reclaim."
    }
    # A partial purchase would keep the fleet nonempty at the nominal
    # ceiling. Let cleanup finish and the verified empty-fleet path reset
    # capacity instead. Never assume that the planned trim actually succeeded.
    # Compare against the entire target. If every credited VM fails its
    # probe, even a purchase covering today's deficit could pin the fleet.
    if ($Allocation.CanDrain -and $Allocation.Total -gt (35 - $Snapshot.Nominal)) {
        return
    }
    $splatGrowth = @{
        ProvisioningState = $Snapshot.ProvisioningState
        NominalCapacity   = $Snapshot.Nominal
        ActualCapacity    = $actual
        TargetCapacity    = $actual + [math]::Min($room, $Allocation.Missing)
    }
    $step = Get-FleetCapacityStep @splatGrowth
    Limit-FleetGrowth -Snapshot $Snapshot -Capacity $step
}

function Get-FleetTrimCandidate {
    param($State, $Plan)

    $remaining = @(Get-RemainingFleetVm -State $State)
    foreach ($pool in $Plan.Desired.Keys) {
        if ($pool -in $Plan.UncertainPools) {
            continue
        }
        $members = @($remaining | Where-Object { (Get-VmPool -Vm $PSItem) -eq $pool })
        $excess = $members.Count - $Plan.Desired[$pool]
        if ($excess -le 0) {
            continue
        }
        # A failed bootstrap probe can leave a spent member in the inventory.
        # Keep a usable runner over that VM even if the runner is older.
        $priority = @{
            Expression = {
                if ($Plan.Spent -and $Plan.Spent[$PSItem.name]) {
                    0
                } elseif ($pool -in $script:Fleet.DemandPools -and (Get-RunnerForVm -State $State -VmName $PSItem.name)) {
                    2
                } else {
                    1
                }
            }
        }
        foreach ($vm in $members | Sort-Object -Property $priority, created) {
            if ($excess -le 0) {
                break
            }
            $runner = Get-RunnerForVm -State $State -VmName $vm.name
            if ($runner -and $runner.busy) {
                continue
            }
            [pscustomobject]@{
                Vm     = $vm
                Reason = "pool $pool is $excess above desired capacity"
            }
            $excess--
        }
    }
}

function Set-UnallocatedVmPool {
    param($Allocation)

    foreach ($assignment in $Allocation.Assignments) {
        Set-VmPool -Vm $assignment.Vm -Pool $assignment.Pool
    }
    $Allocation.Surplus
}

function Invoke-VmRunCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ArmToken,
        [Parameter(Mandatory)]
        [string]$VmResourceId,
        [Parameter(Mandatory)]
        # Mandatory on a [string[]] rejects the whole array when any element is an empty
        # string, and this one is a PowerShell file read line by line -- bootstrap-runner.ps1
        # has 16 blank lines. Every registration failed with "because it is an empty string"
        # until this attribute went on. An empty array and a null still fail, which is what
        # a missing or truncated bootstrap should do.
        [AllowEmptyString()]
        [string[]]$ScriptLines,
        [Parameter(Mandatory)]
        [object[]]$Parameters,
        [int]$TimeoutMinutes = 20
    )

    # Deliberately self-contained -- no module state, no helper calls. Register-PoolVms
    # injects this whole function into ForEach-Object -Parallel runspaces, which cannot
    # see anything from the module scope.
    $headers = @{ Authorization = "Bearer $ArmToken" }
    $body = @{
        commandId  = "RunPowerShellScript"
        script     = $ScriptLines
        parameters = $Parameters
    } | ConvertTo-Json -Depth 6
    $splatInvoke = @{
        Method      = "Post"
        Uri         = "https://management.azure.com$VmResourceId/runCommand?api-version=2024-07-01"
        Headers     = $headers
        Body        = $body
        ContentType = "application/json"
        TimeoutSec  = 120
    }
    $response = Invoke-WebRequest @splatInvoke -UseBasicParsing

    $result = $null
    if ([int]$response.StatusCode -ne 202) {
        if ($response.Content) {
            $result = $response.Content | ConvertFrom-Json -Depth 20
        }
    } else {
        $asyncUri = @($response.Headers["Azure-AsyncOperation"])[0]
        $locationUri = @($response.Headers["Location"])[0]
        $deadline = [DateTimeOffset]::UtcNow.AddMinutes($TimeoutMinutes)
        while ([DateTimeOffset]::UtcNow -lt $deadline) {
            Start-Sleep -Seconds 5
            if ($asyncUri) {
                $splatStatus = @{
                    Uri        = $asyncUri
                    Headers    = $headers
                    TimeoutSec = 60
                }
                $status = Invoke-RestMethod @splatStatus
                if ([string]$status.status -in @("Failed", "Canceled")) {
                    throw "run-command ended $($status.status). $($status.error.message)"
                }
                if ([string]$status.status -ne "Succeeded") {
                    continue
                }
            }
            if (-not $locationUri) {
                break
            }
            $splatPoll = @{
                Method     = "Get"
                Uri        = $locationUri
                Headers    = $headers
                TimeoutSec = 60
            }
            $poll = Invoke-WebRequest @splatPoll -UseBasicParsing
            if ([int]$poll.StatusCode -eq 202) {
                continue
            }
            if ($poll.Content) {
                $result = $poll.Content | ConvertFrom-Json -Depth 20
            }
            break
        }
        if (-not $result -and [DateTimeOffset]::UtcNow -ge $deadline) {
            throw "run-command did not finish within $TimeoutMinutes minutes"
        }
    }
    [string]@($result.value)[0].message
}

function Get-PoolRegistration {
    param($State, $Desired)

    foreach ($vm in Get-RemainingFleetVm -State $State) {
        $pool = Get-VmPool -Vm $vm
        $runner = Get-RunnerForVm -State $State -VmName $vm.name
        if (-not $pool -or $Desired[$pool] -le 0 -or ($runner -and $runner.status -ne "offline")) {
            continue
        }
        # A VM that has not finished provisioning cannot take a RunCommand yet. Scale-out
        # no longer waits for readiness in-pass, so fresh instances land here mid-build;
        # they keep their pool tag and register on a later pass once Succeeded.
        if ($vm.provisioning -ne "Succeeded") {
            continue
        }
        [pscustomobject]@{
            Vm     = $vm
            Labels = "$($script:Fleet.RunnerLabel),$($script:Fleet.PoolLabelPrefix)$pool"
        }
    }
}

function Register-PoolVms {
    param($State, $Desired)
    $tasks = @()
    foreach ($registration in Get-PoolRegistration -State $State -Desired $Desired) {
        $vm = $registration.Vm
        $labels = $registration.Labels
        if (Test-FleetDryRun -Decision "register vm=$($vm.name) labels=$labels") {
            continue
        }
        # Probe offline ephemeral runners too. The bootstrap distinguishes a VM that
        # is still starting from one whose runner already served its single job.
        $splatToken = @{
            Path      = "repos/$($script:Fleet.Repo)/actions/runners/registration-token"
            Method    = "Post"
            Operation = "mint registration token for $($vm.name)"
        }
        $tokenResponse = Invoke-GhJson @splatToken
        $tasks += [pscustomobject]@{
            Vm     = $vm
            VmName = $vm.name
            Token  = $tokenResponse.token
            Labels = $labels
        }
    }
    if (-not $tasks) {
        return
    }

    Write-Host "registering $($tasks.Count) pool runner(s)"
    $armToken = Get-ArmToken
    $bootstrapLines = @(Get-Content -Path $script:Fleet.BootstrapPath)
    $runCommandDefinition = ${function:Invoke-VmRunCommand}.ToString()
    $lease = $script:Fleet.Lease
    $results = $tasks | ForEach-Object -Parallel {
        $activeLease = $using:lease
        ${function:Invoke-VmRunCommand} = $using:runCommandDefinition
        # Bind the task to its own name before the try. Inside catch, $PSItem is the
        # ErrorRecord, not the pipeline item, so reading $PSItem.VmName there yields
        # $null -- which silently strips the identity off every failed registration
        # and, on SPENT-VM, hands Remove-FleetVm a null VM. The CLI original had no
        # try/catch (it read $LASTEXITCODE) and so never hit this.
        $task = $PSItem
        $parameters = @(
            @{ name = "Token"; value = $task.Token },
            @{ name = "RunnerName"; value = $task.VmName },
            @{ name = "Labels"; value = $task.Labels }
        )
        $splatRunCommand = @{
            ArmToken     = $using:armToken
            VmResourceId = $task.Vm.id
            ScriptLines  = $using:bootstrapLines
            Parameters   = $parameters
        }
        $result = $null
        foreach ($attempt in 1..3) {
            try {
                if ($activeLease -and [Environment]::TickCount64 -ge $activeLease.Deadline) {
                    throw "Fleet lease lost before registration"
                }
                $outputText = Invoke-VmRunCommand @splatRunCommand
                $result = [pscustomobject]@{ VmName = $task.VmName; Vm = $task.Vm; Succeeded = $true; Output = $outputText }
                break
            } catch {
                $outputText = $PSItem.Exception.Message
                # A bootstrap that reports SPENT-VM has done its job even if the
                # transport around it stumbled; the caller still needs to see it.
                if ($outputText -match "SPENT-VM") {
                    $result = [pscustomobject]@{ VmName = $task.VmName; Vm = $task.Vm; Succeeded = $true; Output = $outputText }
                    break
                }
                if ($attempt -lt 3) {
                    Start-Sleep -Seconds (3 * $attempt)
                } else {
                    $result = [pscustomobject]@{ VmName = $task.VmName; Vm = $task.Vm; Succeeded = $false; Output = $outputText }
                }
            }
        }
        $result
    } -ThrottleLimit 25

    foreach ($result in $results) {
        if (-not $result.Succeeded) {
            Write-Warning "Registration for $($result.VmName) exhausted retries; leaving it for the next reconcile. $($result.Output)"
            continue
        }
        Write-Host (($result.Output -split "`r?`n" | Select-Object -Last 3) -join [Environment]::NewLine)
        # Only the first successful registration is stamped. Register-PoolVms re-probes
        # any VM whose runner is still offline (:462), and bootstrap short-circuits with
        # "runner already configured" (:33-36) -- which is also exit 0. Re-stamping there
        # would overwrite the real registration time for exactly the VMs still inside the
        # boot window, i.e. the whole population bootMin is meant to measure.
        if ($result.Output -notmatch "already configured" -and $result.Output -notmatch "SPENT-VM") {
            Set-VmRegisteredAt -Vm $result.Vm
        }
        if ($result.Output -match "SPENT-VM") {
            $vm = @($State.Vms | Where-Object name -EQ $result.VmName | Select-Object -First 1)[0]
            $splatSpent = @{
                State  = $State
                Vm     = $vm
                Reason = "ephemeral runner already served a job or failed bootstrap"
            }
            Remove-FleetVm @splatSpent
        }
    }
    Wait-FleetVmRemoval
}

function Set-FleetHeartbeat {
    [CmdletBinding()]
    param()

    # The janitor reads this tag to decide whether the controller is alive. Stamped as
    # the last act of a live pass so a half-finished pass never looks healthy.
    $stamp = [DateTimeOffset]::UtcNow.ToString("o")
    if (Test-FleetDryRun -Decision "heartbeat vmss=$($script:Fleet.Vmss) at=$stamp") {
        return
    }
    $vmssId = "/subscriptions/$($script:Fleet.SubscriptionId)/resourceGroups/$($script:Fleet.ResourceGroup)/providers/Microsoft.Compute/virtualMachineScaleSets/$($script:Fleet.Vmss)"
    $splatHeartbeat = @{
        VmId      = $vmssId
        VmName    = $script:Fleet.Vmss
        Tags      = @{ fleetHeartbeat = $stamp }
        Operation = "stamp fleet heartbeat"
    }
    Set-VmTag @splatHeartbeat
    Write-Host "heartbeat=$stamp"
}

function Get-FleetVmssCapacity {
    $vmssPath = "/subscriptions/$($script:Fleet.SubscriptionId)/resourceGroups/$($script:Fleet.ResourceGroup)/providers/Microsoft.Compute/virtualMachineScaleSets/$($script:Fleet.Vmss)"
    $splatCapacity = @{
        Path      = "$vmssPath`?api-version=2024-07-01"
        Operation = "read VMSS capacity"
    }
    $capacityResponse = Invoke-ArmJson @splatCapacity
    $capacity = 0
    if (-not [int]::TryParse([string]$capacityResponse.sku.capacity, [ref]$capacity)) {
        # A missing sku block coerced through [int] reads as capacity 0, and a
        # falsely-zero nominal turns the compensated scale-out into a down-PATCH
        # from Azure's real figure -- the delete-live-instances mutation this
        # controller exists to avoid. No number is safer than a wrong one.
        # TryParse also refuses non-integral garble and digit strings past
        # Int32.MaxValue: casting either through [int] would throw past the
        # TransientFleetException catch and crash the invocation instead of
        # skipping the pass. A parsed negative rides through to the policy,
        # whose negative-telemetry guard skips the pass -- out-of-domain
        # numbers are its call, unparseable ones are refused here.
        throw (New-TransientFleetException -Message "read VMSS capacity returned no usable sku.capacity; skipping the pass rather than PATCHing from a guessed nominal")
    }
    [pscustomobject]@{
        Path              = $vmssPath
        Location          = [string]$capacityResponse.location
        Sku               = [string]$capacityResponse.sku.name
        Nominal           = $capacity
        ProvisioningState = [string]$capacityResponse.properties.provisioningState
    }
}

function Get-FleetCapacitySnapshot {
    param([switch]$Optional)

    try {
        $vmss = Get-FleetVmssCapacity
    } catch [TransientFleetException] {
        if (-not $Optional) {
            throw
        }
        Write-Warning "Deferring early scale-out. $($PSItem.Exception.Message)"
        return
    }
    # The inventory list has to come after the provisioning-state read: a settled
    # state proves any prior scale-out already finished, so a list taken now cannot
    # be missing just-created members. Listed first, a stale-low count could send
    # the normalization PATCH below the real membership and delete live instances.
    $state = Get-FleetState
    if ($null -eq $state.Vms -or $null -eq $state.Runners) {
        # A null inventory is a garbled read, not an empty fleet: @($null).Count
        # is 1, which would masquerade as one live VM, and a null runner list
        # would sail through the reclaim corroboration below as zero online.
        # Neither figure may price a capacity step.
        throw (New-TransientFleetException -Message "fleet inventory read returned no VM or runner list; skipping the pass rather than pricing a step from a guessed inventory")
    }
    [pscustomobject]@{
        Path              = $vmss.Path
        Location          = $vmss.Location
        Sku               = $vmss.Sku
        Nominal           = $vmss.Nominal
        ProvisioningState = $vmss.ProvisioningState
        State             = $state
    }
}

function Get-FleetFinalCapacityStep {
    param($Snapshot, [int]$Target, $EarlyGrowth)

    # A newly submitted PATCH may not be visible in either ARM listing yet.
    # Never charge for the same shortfall twice in one invocation.
    if ($null -ne $EarlyGrowth) {
        return
    }
    # ARM can still list a VM after its deletion completed. When those are
    # the only names left, wait for a truly empty read before using the last
    # nominal slots. Never subtract these names to authorize a down-PATCH.
    # A probe can also exhaust its retries. Require a surviving member
    # before making a clipped purchase, even after the cleanup pass.
    if ($script:Fleet.DemandPools -and $Target -gt (35 - $Snapshot.Nominal) -and $Snapshot.State.Vms.Count -gt 0) {
        $retained = $false
        foreach ($vm in $Snapshot.State.Vms) {
            if ($script:Fleet.DeletedVms -and $script:Fleet.DeletedVms.Contains($vm.name)) {
                continue
            }
            $runner = Get-RunnerForVm -State $Snapshot.State -VmName $vm.name
            if (Test-FleetVmRetained -Vm $vm -Runner $runner) {
                $retained = $true
                break
            }
        }
        if (-not $retained) {
            Write-Warning "Deferring growth near the VMSS ceiling until a runner is confirmed or the fleet drains. nominal=$($Snapshot.Nominal) target=$Target"
            return
        }
    }
    $splatCapacityStep = @{
        ProvisioningState = $Snapshot.ProvisioningState
        NominalCapacity   = $Snapshot.Nominal
        ActualCapacity    = @($Snapshot.State.Vms).Count
        TargetCapacity    = $Target
    }
    $step = Get-FleetCapacityStep @splatCapacityStep
    Limit-FleetGrowth -Snapshot $Snapshot -Capacity $step
}

function Get-ConfirmedEmptyFleetCapacity {
    param($Snapshot, $Confirmation, [int]$NewCapacity)

    # The last VM disappeared from the list two seconds before its deletion
    # finished. Adding demand to its old nominal count bought an extra VM.
    if ($null -eq $Confirmation.State.Vms -or $Confirmation.State.Vms.Count -ne 0 -or
        $null -eq $Confirmation.State.Runners -or ($Confirmation.State.Runners | Where-Object status -EQ "online") -or
        $Confirmation.ProvisioningState -notin @("Succeeded", "Failed", "Canceled") -or
        $Confirmation.ProvisioningState -ne $Snapshot.ProvisioningState) {
        return
    }
    if ($Confirmation.Nominal -eq $Snapshot.Nominal) {
        return $NewCapacity
    }
    if ($Confirmation.Nominal -eq 0) {
        # The deletion settled. Keep only the already quota-limited increase.
        return $NewCapacity - $Snapshot.Nominal
    }
}

function Test-PartnerGrowth {
    param([int]$Additional, [int]$MinimumExisting, [ref]$EstimateExpiresAt)
    # Recheck independently with the Function identity. A failed read must
    # never prevent the rest of the pass from cleaning up existing machines.
    try {
        $script:readerHeaders = @{ Authorization = "Bearer $(Get-ArmToken)" }
        $splatCheck = @{
            Subscription    = $script:Fleet.SubscriptionId
            ResourceGroup   = $script:Fleet.ResourceGroup
            Additional      = $Additional
            MinimumExisting = $MinimumExisting
        }
        if ($EstimateExpiresAt) {
            $splatCheck.EstimateExpiresAt = $EstimateExpiresAt
        }
        Test-PartnerSpend @splatCheck
    } catch {
        return $false
    } finally {
        $script:readerHeaders = $null
    }
}

function Set-FleetCapacity {
    param($Snapshot, [int]$NewCapacity)

    $capacity = $Snapshot.Nominal
    $vmssPath = $Snapshot.Path
    if (Test-FleetDryRun -Decision "scale vmss=$($script:Fleet.Vmss) from=$capacity to=$newCapacity") {
        return
    }
    $estimateExpiresAt = $null
    if ($NewCapacity -gt $capacity -and $script:Fleet.RunnerLabel -eq $script:PartnerPolicy.runnerLabel) {
        # Reserve at least the full nominal target, even during inventory
        # drift, and count any extra machines still visible in either read.
        $existing = [math]::Max([int]$capacity, @($Snapshot.State.Vms).Count)
        $splatGrowth = @{
            Additional        = $NewCapacity - $capacity
            MinimumExisting   = $existing
            EstimateExpiresAt = [ref]$estimateExpiresAt
        }
        if (-not (Test-PartnerGrowth @splatGrowth)) {
            Write-Warning "Partner spend unavailable or projected over the limit. Skipping growth."
            return
        }
    }
    if ($NewCapacity -gt $capacity -and $capacity -gt 0 -and $Snapshot.State.Vms.Count -eq 0) {
        # Only a cold start with apparent nominal drift pays for this check.
        Start-Sleep -Seconds 3
        $confirmation = Get-FleetCapacitySnapshot
        $splatConfirm = @{
            Snapshot     = $Snapshot
            Confirmation = $confirmation
            NewCapacity  = $NewCapacity
        }
        $confirmed = Get-ConfirmedEmptyFleetCapacity @splatConfirm
        if ($null -eq $confirmed -or $confirmed -le $confirmation.Nominal) {
            Write-Warning "Could not confirm empty fleet growth from $capacity to $NewCapacity. Deferring to the next pass."
            return
        }
        Write-Host "Confirmed empty fleet growth from $($confirmation.Nominal) to $confirmed"
        $capacity = $confirmation.Nominal
        $NewCapacity = $confirmed
    }
    # Fire and forget, matching the CLI's --no-wait. Deliberately no in-line
    # readiness poll: the queue is serialized, so a pass that sleeps on
    # provisioning holds up every queued nudge behind it, and a burst of runs
    # put the fleet 3.3 hours behind demand that way (2026-08-08). New
    # instances register on a later pass once they report Succeeded, which a
    # queued nudge or the five-minute safety tick reaches soon enough.
    $splatScale = @{
        Path      = "$vmssPath`?api-version=2024-07-01"
        Method    = "Patch"
        Body      = @{ sku = @{ capacity = $newCapacity } }
        Operation = "scale VMSS to $newCapacity"
        ScaleOut  = $newCapacity -gt $capacity
        ExpiresAt = $estimateExpiresAt
    }
    $null = Invoke-ArmWeb @splatScale
}

function Invoke-FleetReconcile {
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$DirectTriggerActor = "",
        [AllowEmptyString()]
        [string]$DirectTriggerMessage = "",
        [AllowEmptyString()]
        [string]$DirectTriggerSha = "",
        [AllowEmptyString()]
        [string]$DirectTriggerRef = ""
    )

    $null = Initialize-FleetContext -Reconcile
    if ($script:Fleet.DryRun) {
        Write-Host "DRY_RUN is on: decisions are logged, nothing is mutated"
    }

    if ($DirectTriggerActor -or $DirectTriggerSha) {
        # Logged as the hint it is. The message is deliberately not passed on; the
        # reconcile re-reads it from GitHub so a stale or replayed delivery cannot
        # carry its own marker text into the dispatch decision.
        Write-Host "trigger hint: actor=$DirectTriggerActor ref=$DirectTriggerRef sha=$DirectTriggerSha message=$($DirectTriggerMessage -replace "`r?`n", " ")"
    }

    try {
        $splatDemand = @{
            DirectTriggerActor = $DirectTriggerActor
            DirectTriggerSha   = $DirectTriggerSha
            DirectTriggerRef   = $DirectTriggerRef
        }
        $demand = Get-RunnerDemand @splatDemand
        $orphanSnapshot = Get-OrphanedNetworking
        if ($false -eq $script:Fleet.SingletonDuties) {
            Write-Host "Marked push dispatch belongs to the primary fleet"
        } elseif ($demand.Dispatch) {
            Invoke-MarkedCiDispatch -Request $demand.Dispatch
        }
        $state = Get-FleetState

        # Migrate or remove generic pre-pool runners without interrupting active jobs.
        foreach ($vm in $state.Vms) {
            $runner = Get-RunnerForVm -State $state -VmName $vm.name
            $vmPool = Get-VmPool -Vm $vm
            $runnerPool = Get-RunnerPool -Runner $runner
            if (-not $vmPool -and $runnerPool) {
                # Read-FleetPoolPlan repairs busy demand runners after checking
                # label ambiguity and holds their pool if the tag write fails.
                if ($runner.busy -and $runnerPool -in $script:Fleet.DemandPools) {
                    continue
                }
                Set-VmPool -Vm $vm -Pool $runnerPool
            } elseif ($runner -and -not $runnerPool -and -not $runner.busy) {
                Remove-FleetVm -State $state -Vm $vm -Reason "legacy runner lacks a pool label"
            }
        }

        Wait-FleetVmRemoval
        $growth = $null
        $allocation = $null
        $initial = if ($script:Fleet.DemandPools -and $state.Vms.Count -gt 0) {
            # Start missing machines before registration probes or VM deletes
            # block the queue. Price from a fresh inventory after the VMSS read.
            Get-FleetCapacitySnapshot -Optional
        }
        if ($initial) {
            $state = $initial.State
            $plan = Read-FleetPoolPlan -Desired $demand.Desired -State $state
            $splatRecent = @{
                State        = $state
                Plan         = $plan
                WorkflowRuns = $demand.WorkflowRuns
            }
            $splatAllocation = @{
                State             = $state
                Plan              = $plan
                PreviouslySpentVm = @(Get-RecentlySpentFleetVm @splatRecent)
            }
            # Use the same allocation for growth and tagging. A replacement
            # that appears before its predecessor leaves is part of this plan.
            $allocation = Get-UnallocatedVmPlan @splatAllocation
            $growth = Get-FleetGrowthStep -Snapshot $initial -Allocation $allocation
            if ($null -ne $growth) {
                Write-Host "starting runners before cleanup: missing=$($allocation.Missing) nominal=$($initial.Nominal) next=$growth"
                try {
                    Set-FleetCapacity -Snapshot $initial -NewCapacity $growth
                } catch [TransientFleetException] {
                    # Spent VMs can hold the very cores needed to lift a quota
                    # failure. Let registration and cleanup release them.
                    Write-Warning "Early scale-out failed. Continuing cleanup. $($PSItem.Exception.Message)"
                }
            }
        } else {
            $state = Get-FleetState
            $plan = $null
        }

        $surplus = @()
        if (Test-FleetAllocationNeeded -State $state) {
            if (-not $plan) {
                $plan = Read-FleetPoolPlan -Desired $demand.Desired -State $state
            }
            if (-not $allocation) {
                $allocation = Get-UnallocatedVmPlan -State $state -Plan $plan
            }
            $surplus = @(Set-UnallocatedVmPool -Allocation $allocation)
            $state = Get-FleetState
            Register-PoolVms -State $state -Desired $plan.Desired
            $state = Get-FleetState
        }
        Set-VmOnlineObservedAt -State $state -Vms $state.Vms

        # Remove dead runners and trim pools whose hot window has ended.
        foreach ($vm in $state.Vms) {
            $pool = Get-VmPool -Vm $vm
            $runner = Get-RunnerForVm -State $state -VmName $vm.name
            $ageMinutes = Get-VmAgeMinutes -Vm $vm
            if (-not $pool -and -not $runner) {
                if (-not $script:Fleet.DemandPools -or $vm.name -in $surplus) {
                    Remove-FleetVm -State $state -Vm $vm -Reason "unallocated capacity exceeds all active pool targets"
                }
            } elseif ($runner -and $runner.status -eq "offline" -and $ageMinutes -gt 15) {
                Remove-FleetVm -State $state -Vm $vm -Reason "runner offline after bootstrap grace period"
            } elseif (-not $runner -and $pool -and $ageMinutes -gt 45) {
                Remove-FleetVm -State $state -Vm $vm -Reason "never registered after 45 minutes"
            }
        }

        Wait-FleetVmRemoval

        # VM registration and cleanup can outlive a short job. Refresh the
        # assignments before trimming or buying replacement machines.
        $state = Get-FleetState
        $plan = Read-FleetPoolPlan -Desired $demand.Desired -State $state
        $desired = $plan.Desired
        $beforeTrim = $script:Fleet.DeletedVms.Count
        foreach ($candidate in Get-FleetTrimCandidate -State $state -Plan $plan) {
            $splatTrim = @{
                State  = $state
                Vm     = $candidate.Vm
                Reason = $candidate.Reason
            }
            Remove-FleetVm @splatTrim
        }

        Wait-FleetVmRemoval
        $snapshot = Get-FleetCapacitySnapshot
        $capacity = $snapshot.Nominal
        $provisioningState = $snapshot.ProvisioningState
        $state = $snapshot.State
        # Individual ARM deletions wait for completion. Jobs in other pools may
        # have finished or disappeared during that wait.
        if ($script:Fleet.DemandPools -and $script:Fleet.DeletedVms.Count -gt $beforeTrim) {
            $plan = Read-FleetPoolPlan -Desired $demand.Desired -State $state
            $desired = $plan.Desired
        }
        $desiredTotal = ($desired.Values | Measure-Object -Sum).Sum
        Write-Host "desired pools: $(($desired.GetEnumerator() | ForEach-Object { "$($PSItem.Key)=$($PSItem.Value)" }) -join ", ") total=$desiredTotal"
        $transitionBusy = @($state.Vms | Where-Object {
                $runner = Get-RunnerForVm -State $state -VmName $PSItem.name
                $pool = Get-VmPool -Vm $PSItem
                $outsideDesiredPool = -not $pool -or -not $desired.Contains($pool) -or $desired[$pool] -eq 0
                $outsideDesiredPool -and $runner -and $runner.busy
            }).Count
        $target = [math]::Min($script:Fleet.MaxRunners, $desiredTotal + $transitionBusy)
        $actualCapacity = @($state.Vms).Count
        Write-Host "capacity=$capacity actual_capacity=$actualCapacity target=$target transition_busy=$transitionBusy provisioning_state=$provisioningState"
        # On Flexible orchestration, deleting spent VMs one at a time leaves sku.capacity
        # above the number of instances that really exist, and a PATCH computed from the
        # nominal figure alone creates target-minus-nominal VMs instead of
        # target-minus-actual; that gap held a ten-runner lane at six VMs (2026-08-08).
        # Get-FleetCapacityStep emits at most one mutation per settled pass -- a scale-out
        # compensated for the drift, or the reclaim to zero once the fleet stands empty --
        # so an in-flight scale-out is never mistaken for phantom capacity, dependent
        # PATCHes never overlap, and churn-minted drift can never starve creation.
        $splatFinal = @{
            Snapshot    = $snapshot
            Target      = $target
            EarlyGrowth = $growth
        }
        $newCapacity = Get-FleetFinalCapacityStep @splatFinal
        if ($null -ne $newCapacity) {
            $reclaimBlocked = $null
            if ($newCapacity -lt $capacity) {
                # The only down-step the policy emits is the reclaim to zero, and it
                # hangs entirely on an empty ARM list, which a single read can still
                # fake: the shape guards in Get-FleetState make a garbled payload
                # throw, but list endpoints are eventually consistent, so a
                # well-shaped stale page can report empty while members exist. So
                # emptiness needs two independent witnesses before capacity may
                # cross below nominal --
                # GitHub first, because a runner cannot be online without a live VM
                # behind it, then a second inventory read that must come back empty
                # again. The extra ARM call is paid only on this rare empty-fleet
                # path, never on the hot scale-out path.
                $onlineRunners = @($state.Runners | Where-Object status -EQ "online").Count
                if ($onlineRunners -gt 0) {
                    $reclaimBlocked = "$onlineRunners runner(s) are online"
                } else {
                    $confirmState = Get-FleetState
                    $confirmVms = @($confirmState.Vms).Count
                    $confirmOnline = @($confirmState.Runners | Where-Object status -EQ "online").Count
                    if ($confirmVms -gt 0 -or $confirmOnline -gt 0) {
                        $reclaimBlocked = "a confirming re-read found $confirmVms VM(s) and $confirmOnline online runner(s)"
                    }
                }
            }
            if ($reclaimBlocked) {
                Write-Warning "Skipping capacity reclaim to ${newCapacity}: $reclaimBlocked, so the empty inventory is not trusted."
            } else {
                Set-FleetCapacity -Snapshot $snapshot -NewCapacity $newCapacity
            }
        }

        $state = Get-FleetState
        $allocation = Get-UnallocatedVmPlan -State $state -Plan $plan
        $null = Set-UnallocatedVmPool -Allocation $allocation
        $state = Get-FleetState
        Register-PoolVms -State $state -Desired $desired
        $state = Get-FleetState
        Set-VmOnlineObservedAt -State $state -Vms $state.Vms
        foreach ($pool in $desired.Keys) {
            $poolVms = @($state.Vms | Where-Object { (Get-VmPool -Vm $PSItem) -eq $pool })
            $poolRunners = @($state.Runners | Where-Object { (Get-RunnerPool -Runner $PSItem) -eq $pool })
            $online = @($poolRunners | Where-Object status -EQ "online").Count
            $busy = @($poolRunners | Where-Object busy).Count
            Write-Host "pool=$pool desired=$($desired[$pool]) vms=$($poolVms.Count) online=$online busy=$busy"
        }

        Remove-OrphanedNetworking -Snapshot $orphanSnapshot
        Set-FleetHeartbeat
    } catch [TransientFleetException] {
        Write-Warning "$($PSItem.Exception.Message) No further fleet changes will be attempted; a job-completion nudge or scheduled reconcile will retry."
    } finally {
        # A failed submission can leave earlier requests outstanding.
        if ($script:Fleet.PendingDeletes.Count -gt 0) {
            try {
                Wait-FleetVmRemoval
            } catch {
                Write-Warning $PSItem.Exception.Message
            }
        }
        if ($script:Fleet.Lease) {
            Exit-FleetLease -Lease $script:Fleet.Lease
            $script:Fleet.Lease = $null
        }
    }
}

function Invoke-FleetSpendReport {
    [CmdletBinding()]
    param()

    $null = Initialize-FleetContext
    if ($script:Fleet.RunnerLabel -eq $script:PartnerPolicy.runnerLabel) {
        # Keep the partner group name and billing details out of public issues.
        return
    }
    $from = [DateTime]::UtcNow.ToString("yyyy-MM-01")
    $to = [DateTime]::UtcNow.ToString("yyyy-MM-dd")
    $cost = "unavailable"
    try {
        $body = @{
            type       = "ActualCost"
            timeframe  = "Custom"
            timePeriod = @{ from = $from; to = $to }
            dataset    = @{
                granularity = "None"
                aggregation = @{ totalCost = @{ name = "Cost"; function = "Sum" } }
            }
        }
        $splatCost = @{
            Path      = "/subscriptions/$($script:Fleet.SubscriptionId)/resourceGroups/$($script:Fleet.ResourceGroup)/providers/Microsoft.CostManagement/query?api-version=2023-11-01"
            Method    = "Post"
            Body      = $body
            Operation = "query month-to-date spend"
        }
        $costResponse = Invoke-ArmJson @splatCost
        $amount = @($costResponse.properties.rows)[0][0]
        $cost = "{0:N2}" -f [double]$amount
    } catch {
        Write-Warning "Cost Management query failed; reporting unavailable. $($PSItem.Exception.Message)"
    }

    $titleFilter = "`"CI cost tracker`""
    $issueQuery = [uri]::EscapeDataString("repo:$($script:Fleet.Repo) is:issue is:open in:title $titleFilter")
    $splatIssues = @{
        Path      = "search/issues?q=$issueQuery"
        Operation = "find the CI cost tracker issue"
    }
    $search = Invoke-GhJson @splatIssues
    $issueNumber = @($search.items | Select-Object -First 1).number
    if (-not $issueNumber) {
        if ($script:Fleet.DryRun -or $false -eq $script:Fleet.SingletonDuties) {
            Write-Host "Only the live primary fleet creates the CI cost tracker"
            return
        }
        $splatCreate = @{
            Path      = "repos/$($script:Fleet.Repo)/issues"
            Method    = "Post"
            Body      = @{
                title = "CI cost tracker"
                body  = "Automated month-to-date Azure spend for the self-hosted runner fleet."
            }
            Operation = "open the CI cost tracker issue"
        }
        $issueNumber = (Invoke-GhJson @splatCreate).number
    }
    $suffix = if ($script:Fleet.FleetName) { " ($($script:Fleet.FleetName))" }
    $comment = "Month-to-date spend for ``$($script:Fleet.ResourceGroup)``$suffix as of $($to): **`$$cost**"
    if (Test-FleetDryRun -Decision "comment issue=$issueNumber body=$comment") {
        return
    }
    $splatComment = @{
        Path      = "repos/$($script:Fleet.Repo)/issues/$issueNumber/comments"
        Method    = "Post"
        Body      = @{ body = $comment }
        Operation = "comment month-to-date spend"
    }
    $null = Invoke-GhJson @splatComment
    Write-Host "posted month-to-date spend $cost to issue $issueNumber"
}

function Get-PinnedRunnerVersion {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$BootstrapPath
    )

    # The fleet runs whatever version this bootstrap installs, so the check reads the copy
    # deployed beside this module rather than a setting that could drift away from it.
    $bootstrapText = Get-Content -Path $BootstrapPath -Raw
    $versionMatch = [regex]::Match($bootstrapText, "(?m)^\`$runnerVersion = `"(\d+\.\d+\.\d+)`"")
    if (-not $versionMatch.Success) {
        throw "Cannot read `$runnerVersion from $BootstrapPath; the runner deprecation check has no version to check"
    }
    $versionMatch.Groups[1].Value
}

function Invoke-RunnerVersionCheck {
    [CmdletBinding()]
    param(
        [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow
    )

    # bootstrap-runner.ps1 registers with --disableupdate, so nothing on a VM moves the
    # runner forward when GitHub retires its version. 2.335.1 stopped CI that way on
    # 2026-11-15, seven weeks after the date GitHub had published for it. This reads the
    # same schedule every day and keeps one issue open per retiring version.
    $null = Initialize-FleetContext
    if ($false -eq $script:Fleet.SingletonDuties) {
        Write-Host "Runner version checks belong to the primary fleet"
        return
    }
    $version = Get-PinnedRunnerVersion -BootstrapPath $script:Fleet.BootstrapPath
    $splatDeprecation = @{
        Path      = "repos/$($script:Fleet.Repo)/actions/runners/deprecations/$version"
        Operation = "read the deprecation schedule of runner $version"
    }
    $deprecation = Invoke-GhJson @splatDeprecation

    $latestRelease = $null
    try {
        $latestRelease = Invoke-GhJson -Path "repos/actions/runner/releases/latest" -Operation "read the latest actions runner release"
    } catch {
        Write-Warning "Cannot read the latest actions runner release; an issue would point at the releases page instead. $($PSItem.Exception.Message)"
    }

    $splatNotice = @{
        Version       = $version
        Deprecation   = $deprecation
        LatestRelease = $latestRelease
        Now           = $Now
    }
    $notice = Get-RunnerDeprecationNotice @splatNotice
    $currentTitle = Get-RunnerDeprecationTitle -Version $version
    if ($notice) {
        Write-Warning "runner ${version}: GitHub retires it at $($notice.Deadline.UtcDateTime.ToString("yyyy-MM-dd HH:mm")) UTC, $($notice.DaysLeft) day(s) from now"
    } else {
        Write-Host "runner ${version}: GitHub has not scheduled its deprecation"
    }

    # Only issues the controller opened: a title match alone could be a person, or another
    # bot, quoting it. The issue list rather than search, because search can answer
    # incomplete results and an issue it leaves out would be opened a second time.
    $botLogin = [string]$script:Fleet.BotLogin
    if (-not $botLogin) {
        throw "BOT_LOGIN is empty; the runner deprecation check cannot tell its own issues apart"
    }
    $titlePattern = Get-RunnerDeprecationTitle -Version "*"
    $ownIssues = @()
    $page = 1
    do {
        $splatList = @{
            Path      = "repos/$($script:Fleet.Repo)/issues?state=open&creator=$([uri]::EscapeDataString($botLogin))&per_page=100&page=$page"
            Operation = "list the open issues of $botLogin"
        }
        # ForEach-Object unrolls the array Invoke-RestMethod may hand over as one object
        $pageItems = @(Invoke-GhJson @splatList | ForEach-Object { $PSItem })
        $ownIssues += @($pageItems | Where-Object {
                -not $PSItem.pull_request -and [string]$PSItem.user.login -eq $botLogin -and [string]$PSItem.title -like $titlePattern
            })
        $page++
    } while ($pageItems.Count -eq 100)

    foreach ($staleIssue in @($ownIssues | Where-Object { [string]$PSItem.title -ne $currentTitle })) {
        $staleVersion = ([string]$staleIssue.title).Substring($titlePattern.Length - 1)
        $closeComment = "The deployed fleet controller now installs actions runner $version, so the retirement of $staleVersion no longer affects CI."
        if (Test-FleetDryRun -Decision "close issue=$($staleIssue.number) comment=$closeComment") {
            continue
        }
        $splatCloseComment = @{
            Path      = "repos/$($script:Fleet.Repo)/issues/$($staleIssue.number)/comments"
            Method    = "Post"
            Body      = @{ body = $closeComment }
            Operation = "comment on runner deprecation issue $($staleIssue.number)"
        }
        $null = Invoke-GhJson @splatCloseComment
        $splatClose = @{
            Path      = "repos/$($script:Fleet.Repo)/issues/$($staleIssue.number)"
            Method    = "Patch"
            Body      = @{
                state        = "closed"
                state_reason = "completed"
            }
            Operation = "close runner deprecation issue $($staleIssue.number)"
        }
        $null = Invoke-GhJson @splatClose
        Write-Host "closed issue $($staleIssue.number) about runner $staleVersion"
    }

    if (-not $notice) {
        return
    }
    $openIssue = @($ownIssues | Where-Object { [string]$PSItem.title -eq $currentTitle }) | Select-Object -First 1
    if ($openIssue) {
        Write-Host "issue $($openIssue.number) already reports the retirement of runner $version"
        return
    }
    if (Test-FleetDryRun -Decision "open issue title=$($notice.Title)") {
        return
    }
    $splatOpen = @{
        Path      = "repos/$($script:Fleet.Repo)/issues"
        Method    = "Post"
        Body      = @{
            title = $notice.Title
            body  = $notice.Body
        }
        Operation = "open the runner deprecation issue"
    }
    $issue = Invoke-GhJson @splatOpen
    Write-Host "opened issue $($issue.number): $($notice.Title)"
}

function Get-FleetNudge {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$EventName,
        [Parameter(Mandatory)]
        $Payload,
        [Parameter(Mandatory)]
        [string[]]$BoostUsers,
        [Parameter(Mandatory)]
        [string]$RunnerLabel,
        [Parameter(Mandatory)]
        [string]$CiWorkflow
    )

    # Webhook bodies are hints, never decision inputs. All this decides is whether a
    # pass is worth waking; the pass itself re-reads the whole GitHub queue and the
    # whole Azure inventory, so a forged nudge buys an attacker one read-and-converge.
    switch ($EventName) {
        "workflow_job" {
            if ([string]$Payload.action -notin @("queued", "completed")) {
                return $null
            }
            # ci-azure's authorize job runs on ubuntu-latest and emits these events
            # too. Only fleet-labelled jobs mean anything to the controller.
            if (@($Payload.workflow_job.labels) -notcontains $RunnerLabel) {
                return $null
            }
            return @{
                reason = "workflow_job.$([string]$Payload.action)"
            }
        }
        "workflow_run" {
            if ([string]$Payload.action -notin @("requested", "completed")) {
                return $null
            }
            $workflowPath = [string]$Payload.workflow_run.path
            if ($workflowPath -and -not $workflowPath.EndsWith($CiWorkflow)) {
                return $null
            }
            return @{
                reason = "workflow_run.$([string]$Payload.action)"
            }
        }
        "push" {
            $actor = [string]$Payload.sender.login
            if ($actor -notin $BoostUsers) {
                return $null
            }
            # A branch deletion is a push whose after is the all-zeros sha: nothing to
            # corroborate, nothing to dispatch, and the commits endpoint answers 422 to
            # every retry. Squash-merge cleanup fires one of these right behind the
            # merge push, which wakes a pass on its own.
            if ($Payload.deleted -eq $true) {
                return $null
            }
            # The [do ci] gate for opt-in users lives in the policy, not here: it also
            # has to hold for pushes that arrive as repository events rather than as a
            # webhook, and one implementation cannot drift from itself.
            return @{
                reason  = "push"
                actor   = $actor
                message = [string]$Payload.head_commit.message
                sha     = [string]$Payload.after
                ref     = [string]$Payload.ref
            }
        }
    }
    return $null
}

$splatExport = @{
    Function = @(
        "Invoke-FleetReconcile",
        "Invoke-FleetSpendReport",
        "Invoke-RunnerVersionCheck",
        "Get-FleetNudge",
        "Initialize-FleetContext",
        "Get-FleetConfig",
        "Get-FleetSetting",
        "Invoke-VmRunCommand"
    )
}
Export-ModuleMember @splatExport
