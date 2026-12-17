<#
.SYNOPSIS
    Azure-side dead man's switch for the dbatools CI runner fleet.

.DESCRIPTION
    Runs every 6 hours from Azure Automation (account: dbatools-ci-janitor,
    runbook: Remove-RunawayRunner), entirely independent of GitHub Actions.
    This is the LAST-DITCH kill switch: the GitHub-side janitor
    (runner-reconcile.yml) owns normal fleet lifecycle; this backstop exists so
    hot capacity cannot idle all day on a wedged dispatch chain.

    The kill rule is keyed to maintainer activity, not the clock:

      - STALE (no eligible activity, checked through anonymous GitHub APIs):
        no runner capacity is preserved; runners older than 1 hour
        are deleted.
      - ACTIVE: ten runners are preserved for every active maintainer -- a LIVE
        ci-azure run or an eligible completed run updated within 20 minutes.
        Community is five while its CI is live, the warm floor within the
        20-minute grace period. Excess runners older than 4 hours die: VM age
        runs from creation, so 45m to register + 20m completion grace + a 90m job
        timeout is ~2.6h of legitimate life, and a tighter cap kills busy VMs.
      - GITHUB UNREACHABLE: we cannot know activity, so conservative age caps
        apply to all capacity -- 3 hours on nights and weekends, 13 hours on
        weekday daytime (06-17 UTC).
      - ACTIVITY UNKNOWN: no lane is proven active, but a push whose commit
        could not be read, or an eligible event or completed run whose timestamp
        could not be read, may be recent; the conservative caps of GITHUB
        UNREACHABLE apply instead of the 1-hour stale cap.

    Always, regardless of mode:
      - ps3smoke-* VMs older than 2 hours are deleted (nightly job caps at 55m).
      - Unattached ps3smoke/instance NICs and public IPs are deleted; they
        survive workflows that died mid-teardown and leak money slowly.

    Identity: system-assigned managed identity holding the dbatools-ci-operator
    custom role scoped to the dbatools-ci resource group ONLY. It cannot see
    storage accounts, other resource groups, or role assignments.

    Deployed by hand (see .github/runners/README.md); this file is the
    versioned source of truth for the runbook content.

.NOTES
    Author: the dbatools team + Claude
#>

param(
    [ValidateRange(0, 2147483647)]
    [int]$HardCapHours = 0,
    [string]$ResourceGroup = "dbatools-ci"
)

$ErrorActionPreference = "Continue"
Connect-AzAccount -Identity -WarningAction SilentlyContinue | Out-Null
$rg = $ResourceGroup
$repo = "dataplat/dbatools"
$maintainers = @("potatoqualitee", "andreasjordan", "niphlod")
$maintainerWindowMinutes = 20
$communityGraceMinutes = 20
$ciMarker = "[do ci]"
$communityPoolSize = 5
$maintainerPoolSize = 10
# Mirrors WARM_FLOOR in runner-reconcile.yml -- kept aligned by a test in
# tests/runner-policy.Tests.ps1. Held only for the community lane while it is hot without a live run.
$warmFloor = 3
$orphanGraceMinutes = 15
$utcNow = (Get-Date).ToUniversalTime()
$vmss = Get-AzVmss -ResourceGroupName $rg -VMScaleSetName "dbatools-runners" -ErrorAction SilentlyContinue
# The existing manual override belongs to the sponsorship only. This runbook
# runs standalone in Automation. The tests check the scope against the fleet file.
$sponsorshipId = "fda988ac-f308-440e-ad06-ad1c3f026218"
$sponsorshipScope = "/subscriptions/$sponsorshipId/resourceGroups/$rg/providers/Microsoft.Compute"
$sponsorshipVmss = "$sponsorshipScope/virtualMachineScaleSets/dbatools-runners"
$circuitOpen = $vmss -and $vmss.Id -eq $sponsorshipVmss -and $vmss.Tags -and $vmss.Tags.fleetCircuitOpenAt

# ---- recent pool activity (anonymous API, public repo) -------------------------
$mode = "github-unreachable"
$lastActivityAgeHours = $null
$activeMaintainers = @( )
$liveMaintainers = @( )
$communityActive = $false
$communityLive = $false
$activityUnknown = $false

# PowerShell 7 hands the GitHub timestamps over as DateTime, PowerShell 5.1 as ISO
# strings. Reparsing a DateTime goes through its culture-formatted string, which a
# day-first culture rejects after the 12th of a month, so neither form is reparsed
# with the culture of the worker. An unreadable timestamp returns $null: the activity
# behind it is unknown, which must neither fail the whole check (dropping the lanes a
# live run proves) nor count as expired (the 1h stale cap). Only a complete ISO 8601
# timestamp with an explicit zone is read: a bare date would parse as midnight, and a
# time without a zone is local as a DateTime but UTC as a string, so either can make
# recent activity look expired.
function ConvertTo-JanitorUtc {
    param($Value)

    if ($Value -is [datetime]) {
        if ($Value.Kind -eq [DateTimeKind]::Unspecified) {
            Write-Warning "GitHub timestamp '$($Value.ToString("o"))' carries no zone; the activity behind it is unknown"
            return $null
        }
        return $Value.ToUniversalTime()
    }
    $formats = [string[]]@(
        "yyyy-MM-ddTHH:mm:ss'Z'",
        "yyyy-MM-ddTHH:mm:ss.FFFFFFF'Z'",
        "yyyy-MM-ddTHH:mm:sszzz",
        "yyyy-MM-ddTHH:mm:ss.FFFFFFFzzz"
    )
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    $parsed = [datetime]::MinValue
    if ([datetime]::TryParseExact([string]$Value, $formats, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) {
        return $parsed
    }
    Write-Warning "unreadable GitHub timestamp '$Value'; the activity behind it is unknown"
    return $null
}

function Invoke-GitHubGet {
    param([Parameter(Mandatory)][string]$Uri)

    $headers = @{ "User-Agent" = "dbatools-ci-janitor" }
    # Automation calls anonymously; a GitHub Actions run of the tests passes its token
    # so the shared runner IP does not hit the anonymous rate limit.
    if ($env:GITHUB_TOKEN) {
        $headers["Authorization"] = "Bearer $env:GITHUB_TOKEN"
    }
    $splatRequest = @{
        Uri        = $Uri
        Headers    = $headers
        TimeoutSec = 30
    }
    foreach ($attempt in 1..3) {
        try {
            # Invoke-RestMethod emits a top-level JSON array (the events feed) as a
            # single Object[]; returning it from a variable unrolls it into its items.
            $response = Invoke-RestMethod @splatRequest
            return $response
        } catch {
            if ($attempt -eq 3) {
                throw
            }
            Write-Warning "GitHub activity attempt $attempt of 3 failed; retrying. $($PSItem.Exception.Message)"
            Start-Sleep -Seconds (3 * $attempt)
        }
    }
}

function Get-JanitorPushMessage {
    param([Parameter(Mandatory)]$ActivityEvent)

    # A push that cannot be read returns $null: its activity is unknown, which must
    # neither fail the whole check (dropping the protection of every other lane) nor
    # count as no activity (the 1h stale cap).
    $head = [string]$ActivityEvent.payload.head
    if (-not $head) {
        Write-Warning "push event without a head SHA; its activity is unknown"
        return $null
    }
    $headCommit = @($ActivityEvent.payload.commits | Where-Object { [string]$PSItem.sha -eq $head } | Select-Object -First 1)
    if ($headCommit -and $null -ne $headCommit[0].message) {
        return [string]$headCommit[0].message
    }
    # The events API no longer lists the commits of a push, only its head SHA, and a
    # listed head commit may lack its message, so the message comes from the commit.
    try {
        $commit = Invoke-GitHubGet -Uri "https://api.github.com/repos/$repo/commits/$head"
    } catch {
        Write-Warning "commit lookup for push $head failed; its activity is unknown. $($PSItem.Exception.Message)"
        return $null
    }
    $message = $commit.commit.message
    if ($null -eq $message) {
        Write-Warning "commit $head came back without a message; its activity is unknown"
        return $null
    }
    return [string]$message
}

function Get-JanitorRunActor {
    param([Parameter(Mandatory)]$Run)

    if ([string]$Run.display_title -match "\[pool:([^\]]+)\]") {
        return [string]$Matches[1]
    }
    return [string]$Run.actor.login
}

function Test-JanitorRunEligible {
    param([Parameter(Mandatory)]$Run)

    $actor = Get-JanitorRunActor -Run $Run
    if ($actor -ne "potatoqualitee" -or [string]$Run.event -eq "pull_request") {
        return $true
    }
    # Keep development pushes aligned with Test-CiRunEligible in runner-policy.ps1.
    if ($Run.event -eq "push" -and $Run.head_branch -ceq "development") {
        return $true
    }
    if ($Run.event -eq "workflow_dispatch" -and $Run.actor.login -eq $actor) {
        return $true
    }
    $message = "$([string]$Run.head_commit.message) $([string]$Run.display_title)"
    return $message.IndexOf($ciMarker, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
}

function Test-JanitorMaintainerEvent {
    param(
        [Parameter(Mandatory)]$ActivityEvent,
        [Parameter(Mandatory)][string]$Maintainer,
        [Parameter(Mandatory)][datetime]$Cutoff
    )

    if ([string]$ActivityEvent.actor.login -ne $Maintainer) {
        return $false
    }
    $createdAt = ConvertTo-JanitorUtc -Value $ActivityEvent.created_at
    if ($null -ne $createdAt -and $createdAt -le $Cutoff) {
        return $false
    }
    if ([string]$ActivityEvent.type -eq "PullRequestEvent") {
        $qualifies = [string]$ActivityEvent.payload.action -in @("opened", "reopened", "synchronize")
    } elseif ([string]$ActivityEvent.type -ne "PushEvent") {
        return $false
    } elseif ($Maintainer -ne "potatoqualitee") {
        $qualifies = $true
    } else {
        $message = Get-JanitorPushMessage -ActivityEvent $ActivityEvent
        if ($null -eq $message) {
            # unknown: the caller tells this $null apart from $false
            return $null
        }
        $qualifies = $message.IndexOf($ciMarker, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
    }
    if ($qualifies -and $null -eq $createdAt) {
        # an eligible event that cannot be dated may be recent
        return $null
    }
    return $qualifies
}

try {
    $events = @(Invoke-GitHubGet -Uri "https://api.github.com/repos/$repo/events?per_page=100")
    $runResponse = Invoke-GitHubGet -Uri "https://api.github.com/repos/$repo/actions/workflows/ci-azure.yml/runs?per_page=100"
    $runs = @($runResponse.workflow_runs | Where-Object { Test-JanitorRunEligible -Run $PSItem })
    $liveRuns = @($runs | Where-Object { [string]$PSItem.status -ne "completed" })
    $maintainerCutoff = $utcNow.AddMinutes(-$maintainerWindowMinutes)
    $communityCutoff = $utcNow.AddMinutes(-$communityGraceMinutes)

    foreach ($maintainer in $maintainers) {
        $liveCi = @($liveRuns | Where-Object { (Get-JanitorRunActor -Run $PSItem) -eq $maintainer }).Count -gt 0
        $recentlyCompletedCi = $false
        foreach ($run in $runs) {
            if ((Get-JanitorRunActor -Run $run) -ne $maintainer -or [string]$run.status -ne "completed") {
                continue
            }
            $updatedAt = ConvertTo-JanitorUtc -Value $run.updated_at
            if ($null -eq $updatedAt) {
                $activityUnknown = $true
            } elseif ($updatedAt -gt $maintainerCutoff) {
                $recentlyCompletedCi = $true
            }
        }
        # Pushes only matter when no run proves the lane active, and the first one that
        # qualifies is enough: each push of the marker maintainer costs a commit lookup.
        $recentActivity = $false
        if (-not ($liveCi -or $recentlyCompletedCi)) {
            foreach ($activityEvent in $events) {
                $splatMaintainerEvent = @{
                    ActivityEvent = $activityEvent
                    Maintainer    = $maintainer
                    Cutoff        = $maintainerCutoff
                }
                $qualifies = Test-JanitorMaintainerEvent @splatMaintainerEvent
                if ($qualifies) {
                    $recentActivity = $true
                    break
                }
                if ($null -eq $qualifies) {
                    $activityUnknown = $true
                }
            }
        }
        if ($liveCi) {
            $liveMaintainers += $maintainer
        }
        if ($recentActivity -or $liveCi -or $recentlyCompletedCi) {
            $activeMaintainers += $maintainer
        }
    }

    $communityLive = @($liveRuns | Where-Object {
            (Get-JanitorRunActor -Run $PSItem) -notin $maintainers
        }).Count -gt 0
    $communityRecent = $false
    foreach ($run in $runs) {
        if ((Get-JanitorRunActor -Run $run) -in $maintainers -or [string]$run.status -ne "completed") {
            continue
        }
        $updatedAt = ConvertTo-JanitorUtc -Value $run.updated_at
        if ($null -eq $updatedAt) {
            $activityUnknown = $true
        } elseif ($updatedAt -gt $communityCutoff) {
            $communityRecent = $true
        }
    }
    $communityActive = $communityLive -or $communityRecent

    if ($activeMaintainers.Count -gt 0 -or $communityActive) {
        $mode = "active"
    } elseif ($activityUnknown) {
        # a push, event or run that may be recent could not be read; with no lane
        # proven active, the conservative caps apply instead of the 1h stale cap
        $mode = "activity-unknown"
    } else {
        $mode = "stale"
    }
} catch {
    Write-Warning "GitHub activity check failed ($($PSItem.Exception.Message)) -- falling back to age caps"
    # A check that failed partway has already filled in some lanes. Protecting them
    # would exempt every runner from the age caps, the opposite of this fallback.
    # The caps outlast the longest legitimate runner life (~2.6h), so a runner that
    # still serves a job survives them.
    $mode = "github-unreachable"
    $activeMaintainers = @( )
    $liveMaintainers = @( )
    $communityActive = $false
    $communityLive = $false
}

# An active maintainer lane has a fixed ten-runner pool through the 20-minute completion
# grace period. Protection stays per lane; preserving only the fleet-wide total can keep
# another lane's newer VMs instead.
$desiredPools = @{ }
foreach ($maintainer in $activeMaintainers) {
    $desiredPools[$maintainer] = $maintainerPoolSize
}
if ($communityLive) {
    $desiredPools["community"] = $communityPoolSize
} elseif ($communityActive) {
    $desiredPools["community"] = $warmFloor
}
$desiredPoolSize = ($desiredPools.Values | Measure-Object -Sum).Sum
if ($null -eq $desiredPoolSize) {
    $desiredPoolSize = 0
}

if ($circuitOpen) {
    $mode = "circuit-open"
    $desiredPools = @{ }
    $desiredPoolSize = 0
}

switch ($mode) {
    "circuit-open" {
        $runnerMaxHours = 0
        Write-Warning "mode=circuit-open: deleting every runner VM and forcing capacity to zero"
    }
    "active" {
        # 4h clears the worst legitimate VM lifetime: 45m to register (:403-404) + 20m
        # completion grace + 90m job timeout (ci-azure.yml) = ~2.6h. Age is
        # measured from VM creation, not from job start, so a cap merely above the job
        # timeout would delete VMs mid-job.
        $runnerMaxHours = 4
        Write-Output "mode=active: maintainers=[$($activeMaintainers -join ", ")] live=[$($liveMaintainers -join ", ")] community=$communityActive -- preserving $desiredPoolSize runners; excess runners past ${runnerMaxHours}h die"
    }
    "stale" {
        $runnerMaxHours = 1
        $ageText = "not in the latest activity window"
        # Only for the log line, so a failure here must not reach the activity check;
        # an unreadable timestamp is left out.
        try {
            $activityTimes = @(
                $events | ForEach-Object { ConvertTo-JanitorUtc -Value $PSItem.created_at } | Where-Object { $null -ne $PSItem }
                $runs | ForEach-Object { ConvertTo-JanitorUtc -Value $PSItem.updated_at } | Where-Object { $null -ne $PSItem }
            )
            if ($activityTimes) {
                $lastActivity = @($activityTimes | Sort-Object -Descending)[0]
                $lastActivityAgeHours = ($utcNow - $lastActivity).TotalHours
                $ageText = "$([math]::Round($lastActivityAgeHours, 1))h ago"
            }
        } catch {
            Write-Warning "could not date the last activity for the log: $($PSItem.Exception.Message)"
        }
        Write-Output "mode=stale: last activity $ageText -- no capacity preserved; runners past ${runnerMaxHours}h die"
    }
    default {
        $isWeekend = $utcNow.DayOfWeek -in @([DayOfWeek]::Saturday, [DayOfWeek]::Sunday)
        $isWeekdayDaytime = (-not $isWeekend) -and $utcNow.Hour -ge 6 -and $utcNow.Hour -lt 17
        if ($isWeekdayDaytime) {
            $runnerMaxHours = 13
        } else {
            $runnerMaxHours = 3
        }
        Write-Output "mode=${mode}: conservative age cap ${runnerMaxHours}h"
    }
}

# Only a complete, matching lease can supply missing creation evidence.
# A malformed lease preserves networking for inspection. Untagged resources
# continue to follow the original age and attachment checks.
function Get-SmokeExpiry {
    param($Tags, [string]$Number)

    if (-not $Tags -or -not ($Tags.smokeRunId -or $Tags.smokeRunNumber -or $Tags.smokeExpiresAt)) {
        return
    }
    if ($Tags.smokeRunId -match "^[1-9][0-9]*$" -and $Tags.smokeRunNumber -eq $Number -and
        $Tags.smokeExpiresAt -match "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$") {
        $expires = ConvertTo-JanitorUtc -Value $Tags.smokeExpiresAt
        if ($expires) {
            return $expires
        }
    }
    Write-Warning "Inconsistent smoke tags for ps3smoke-$Number"
    [datetime]::MaxValue
}

$deleted = 0
$vms = Get-AzVM -ResourceGroupName $rg
# A smoke VM can be created during the GitHub activity checks.
$latestSmokeExpiry = (Get-Date).ToUniversalTime().AddHours(2)
$protectedRunners = @()
foreach ($pool in $desiredPools.Keys) {
    $protectedRunners += @(
        $vms |
            Where-Object {
                $PSItem.Name -like "dbatools-runners_*" -and
                $PSItem.Tags -and
                [string]$PSItem.Tags.runnerPool -eq $pool
            } |
            Sort-Object TimeCreated -Descending |
            Select-Object -First $desiredPools[$pool] -ExpandProperty Name
    )
}
Write-Output "found $(@($vms).Count) VM(s) in $rg"
foreach ($vm in $vms) {
    $cap = $null
    if ($vm.Name -like "dbatools-runners_*") {
        if ($circuitOpen) {
            Write-Warning "CIRCUIT OPEN: deleting runner $($vm.Name) regardless of age or active CI"
            $null = Remove-AzVM -ResourceGroupName $rg -Name $vm.Name -Force
            $deleted++
            continue
        }
        $pastCap = $HardCapHours -gt 0 -and $vm.TimeCreated -and ($utcNow - $vm.TimeCreated.ToUniversalTime()).TotalHours -gt $HardCapHours
        if ($pastCap) {
            Write-Output "Hard cap exceeded on $($vm.Name), even active lanes expire after $HardCapHours hours"
        }
        if ($vm.Name -in $protectedRunners -and -not $pastCap) {
            Write-Output "preserving desired-pool runner $($vm.Name)"
            continue
        }
        $cap = $runnerMaxHours
        if ($HardCapHours -gt 0) {
            $cap = [math]::Min($cap, $HardCapHours)
        }
    } elseif ($vm.Name -like "ps3smoke*") {
        $cap = 2
        if (-not $vm.TimeCreated -and $vm.Name -match "^ps3smoke-([1-9][0-9]*)$") {
            $expires = Get-SmokeExpiry -Tags $vm.Tags -Number $Matches[1]
            if ($expires -gt $utcNow -and $expires -le $latestSmokeExpiry) {
                Write-Output "Preserving $($vm.Name) without a creation time until $expires UTC"
                continue
            }
        }
    }
    if (-not $cap) {
        Write-Output "skipping unmanaged VM $($vm.Name)"
        continue
    }

    # a VM with no readable creation time is treated as ancient: every VM in
    # this resource group is throwaway by design, so failing open deletes it
    $ageHours = 999
    if ($vm.TimeCreated) {
        $ageHours = ($utcNow - $vm.TimeCreated.ToUniversalTime()).TotalHours
    }
    if ($ageHours -gt $cap) {
        Write-Warning "RUNAWAY: $($vm.Name) is $([math]::Round($ageHours, 1))h old (cap ${cap}h, mode $mode) -- deleting"
        $null = Remove-AzVM -ResourceGroupName $rg -Name $vm.Name -Force
        $deleted++
    } else {
        Write-Output "ok: $($vm.Name) age $([math]::Round($ageHours, 1))h"
    }
}

# Orphaned NICs and public IPs survive a workflow that died between VM delete and
# network teardown. A newly provisioning VM can also leave its networking unattached
# briefly, so only matching resources older than the grace period are garbage.
function Test-JanitorOrphanOldEnough {
    param([Parameter(Mandatory)]$Resource)

    if (-not $Resource.Id) {
        Write-Warning "preserving orphan candidate $($Resource.Name); resource ID is unavailable"
        return $false
    }
    try {
        $splatResource = @{
            ResourceId       = $Resource.Id
            ExpandProperties = $true
            ErrorAction      = "Stop"
        }
        $resourceDetails = Get-AzResource @splatResource
    } catch {
        Write-Warning "preserving orphan candidate $($Resource.Name); creation time lookup failed: $($PSItem.Exception.Message)"
        return $false
    }
    if ($Resource.Name -match "^ps3smoke-([1-9][0-9]*)(VMNic|PublicIP)$") {
        $expires = Get-SmokeExpiry -Tags $resourceDetails.Tags -Number $Matches[1]
        if ($expires -gt $utcNow) {
            if ($expires -ne [datetime]::MaxValue -and $expires -gt (Get-Date).ToUniversalTime().AddHours(2)) {
                Write-Warning "Preserving $($Resource.Name) for inspection because its smoke expiry is over two hours away"
            }
            return $false
        }
        if ($expires -and -not $resourceDetails.CreatedTime) {
            Write-Verbose "Expired smoke run $($resourceDetails.Tags.smokeRunId) owns $($Resource.Name)"
            return $true
        }
    }
    if (-not $resourceDetails.CreatedTime) {
        Write-Warning "preserving orphan candidate $($Resource.Name); creation time is unavailable"
        return $false
    }
    $ageMinutes = ($utcNow - ([datetime]$resourceDetails.CreatedTime).ToUniversalTime()).TotalMinutes
    return $ageMinutes -ge $orphanGraceMinutes
}

foreach ($nic in Get-AzNetworkInterface -ResourceGroupName $rg) {
    if ($nic.VirtualMachine) {
        continue
    }
    if (($nic.Name -like "ps3smoke*" -or $nic.Name -like "*Nic-*") -and
        (Test-JanitorOrphanOldEnough -Resource $nic)) {
        Write-Warning "orphaned NIC $($nic.Name) -- deleting"
        $null = Remove-AzNetworkInterface -ResourceGroupName $rg -Name $nic.Name -Force
        $deleted++
    }
}
foreach ($pip in Get-AzPublicIpAddress -ResourceGroupName $rg) {
    if ($pip.IpConfiguration) {
        continue
    }
    if (($pip.Name -like "ps3smoke*" -or $pip.Name -like "instancepublicip-*") -and
        (Test-JanitorOrphanOldEnough -Resource $pip)) {
        Write-Warning "orphaned public IP $($pip.Name) -- deleting"
        $null = Remove-AzPublicIpAddress -ResourceGroupName $rg -Name $pip.Name -Force
        $deleted++
    }
}

# Refresh capacity after cleanup and respect a tag cleared during the run.
$vmss = Get-AzVmss -ResourceGroupName $rg -VMScaleSetName "dbatools-runners" -ErrorAction SilentlyContinue
if ($circuitOpen -and $vmss.Id -eq $sponsorshipVmss -and $vmss.Tags.fleetCircuitOpenAt -and $vmss.Sku.Capacity -gt 0) {
    $vmss.Sku.Capacity = 0
    $splatVmssUpdate = @{
        ResourceGroupName      = $rg
        Name                   = $vmss.Name
        VirtualMachineScaleSet = $vmss
    }
    $null = Update-AzVmss @splatVmssUpdate
    Write-Warning "CIRCUIT OPEN: requested zero VMSS capacity"
} elseif ($vmss -and $vmss.Sku.Capacity -gt 35) {
    Write-Warning "VMSS capacity is $($vmss.Sku.Capacity) -- above the hard fleet limit (MAX_RUNNERS is 35)"
}

if ($deleted -gt 0) {
    Write-Warning "janitor deleted $deleted resource(s) -- check whether the GitHub-side reconcile machinery is dead"
} else {
    Write-Output "nothing runaway; bill is safe"
}
