#Requires -Version 7.0
# Dot-source for tests. The workflow entry point is at the end of the file.
$script:fleetReadAttempts = 4

function Get-FleetUtcNow {
    [datetimeoffset]::UtcNow
}

function Get-FleetPeriod {
    param([datetimeoffset]$Now, [int]$StartDay)
    $today = $Now.UtcDateTime.Date
    $first = $today.AddDays($StartDay - $today.Day)
    if ($first -gt $today) {
        $first = $first.AddMonths(-1)
    }
    $window = $today.AddDays(-2)
    if ($window -lt $first) {
        $window = $first
    }
    @{
        Start   = $first
        Today   = $today
        Window  = $window
        History = $first.AddDays(-10)
    }
}

function Get-FleetVmHours {
    param(
        [datetimeoffset]$Now,
        [datetimeoffset]$Window,
        [object[]]$Events,
        [object[]]$Inventory
    )
    $hours = @{}
    $live = @{}
    $open = @{}
    $creationOps = @{}
    $last = @{}
    $intervals = New-Object -TypeName System.Collections.Queue
    foreach ($vm in $Inventory) {
        if (-not $vm.id -or -not $vm.created -or $live.ContainsKey($vm.id) -or [datetimeoffset]$vm.created -gt $Now) {
            throw "Invalid VM inventory"
        }
        $live[$vm.id] = [datetimeoffset]$vm.created
    }
    foreach ($change in $Events | Sort-Object { [datetimeoffset]$PSItem.ts }) {
        $id = $change.id
        $time = [datetimeoffset]$change.ts
        if (-not $id -or $time -lt $Window -or $time -gt $Now -or $change.change -notin @("Create", "Delete")) {
            throw "Unexpected VM change"
        }
        if ($change.change -eq "Create") {
            if ($open.ContainsKey($id)) {
                # Resource Graph can mark both a tag write and the VM write
                # as Create during provisioning. Count from the earlier event.
                $pair = @($creationOps[$id], $change.resourceOp)
                if ($pair -contains "Microsoft.Resources/tags/write" -and
                    $pair -contains "Microsoft.Compute/virtualMachines/write" -and
                    ($time - $open[$id]).TotalSeconds -le 2) {
                    $creationOps.Remove($id)
                    continue
                }
                throw "Repeated VM creation"
            }
            $open[$id] = $time
            $creationOps[$id] = $change.resourceOp
        } else {
            if ($open.ContainsKey($id)) {
                $start = $open[$id]
                $open.Remove($id)
                $creationOps.Remove($id)
            } elseif (-not $last.ContainsKey($id)) {
                $start = $Window
            } else {
                throw "Repeated VM deletion"
            }
            $intervals.Enqueue(@{ Start = $start; End = $time })
        }
        $last[$id] = $time
    }
    foreach ($id in $live.Keys) {
        $start = $live[$id]
        if ($open.ContainsKey($id)) {
            if ([math]::Abs(($start - $open[$id]).TotalMinutes) -gt 15) {
                throw "VM lifetime mismatch"
            }
            $start = $open[$id]
            $open.Remove($id)
        } elseif ($last.ContainsKey($id) -and $start -le $last[$id]) {
            throw "VM predates its last deletion"
        }
        if ($start -lt $Window) {
            $start = $Window
        }
        $intervals.Enqueue(@{ Start = $start; End = $Now })
    }
    if ($open.Count) {
        throw "Unconfirmed VM lifetime"
    }
    foreach ($interval in $intervals) {
        $cursor = $interval.Start.UtcDateTime
        while ($cursor -lt $interval.End.UtcDateTime) {
            $day = $cursor.ToString("yyyyMMdd")
            $until = $cursor.Date.AddDays(1)
            if ($until -gt $interval.End.UtcDateTime) {
                $until = $interval.End.UtcDateTime
            }
            $hours[$day] = [double]$hours[$day] + ($until - $cursor).TotalHours
            $cursor = $until
        }
    }
    $hours
}

function Get-FleetChoice {
    param(
        $Environments,
        $Period,
        [hashtable]$Readings,
        [string]$Pin,
        [string]$Name = "msdn"
    )
    $policy = $Environments.$Name.spendLimit
    $fallback = $Environments.sponsorship.runnerLabel
    $preferred = $Environments.$Name.runnerLabel
    $result = [ordered]@{
        Label             = $fallback
        Rule              = "Reader failure"
        Reported          = [decimal]0
        UnreportedFleet   = [decimal]0
        UnreportedOther   = [decimal]0
        Projected         = [decimal]0
        EstimateExpiresAt = $null
        Limit             = $policy.limitUsd
        Previous          = $Readings.Previous
    }
    if (-not $Readings.SignedIn -or $Readings.State -ne "Enabled" -or $null -eq $Readings.Cost -or
        $null -eq $Readings.Hours -or -not $Readings.ContainsKey("Previous")) {
        return $result
    }
    $fleet = @{}
    $other = @{}
    $currentBill = $false
    foreach ($row in $Readings.Cost) {
        if ($row.Currency -cne "USD" -or $null -eq $row.Cost -or $row.Day -notmatch "^[0-9]{8}$") {
            return $result
        }
        $day = [string]$row.Day
        if ($day -ge $Period.Start.ToString("yyyyMMdd")) {
            $currentBill = $true
            $result.Reported += [decimal]$row.Cost
        }
        if ($row.Group -eq $Environments.$Name.resourceGroup) {
            $fleet[$day] = [decimal]$fleet[$day] + $row.Cost
        } else {
            $other[$day] = [decimal]$other[$day] + $row.Cost
        }
    }
    if ($Name -eq "partner" -and -not $currentBill) {
        # One initial trial only. The entire lifetime of this new fleet must
        # fit in the VM history window. Neither a new month nor a preference
        # extension can reopen it. Leave an hour for cached decisions to drain.
        $deadline = [datetimeoffset]"2026-12-19T20:00:00Z"
        if ($Readings.ForRouting) {
            $deadline = $deadline.AddHours(-1)
        }
        $now = Get-FleetUtcNow
        if ($now -lt [datetimeoffset]"2026-12-17T22:07:38Z" -or $now -ge $deadline -or
            $Period.Window -gt [datetime]::new(2026, 12, 17, 0, 0, 0, [datetimekind]::Utc) -or
            $Readings.Cost.Count -ne 0 -or $Readings.BudgetSpend -isnot [decimal] -or $Readings.BudgetSpend -ne 0 -or
            -not $Readings.TrialHistory -or $Readings.Hours["20261217"] -lt 0.06) {
            return $result
        }
        $result.EstimateExpiresAt = $deadline
        $result.UnreportedOther = 10d
    }
    $typical = [decimal]0
    foreach ($offset in 1..7) {
        $day = $Period.Window.AddDays(-$offset).ToString("yyyyMMdd")
        $typical = [math]::Max($typical, [decimal]$other[$day])
    }
    for ($date = $Period.Window; $date -le $Period.Today; $date = $date.AddDays(1)) {
        $day = $date.ToString("yyyyMMdd")
        $estimate = [decimal]$Readings.Hours[$day] * [decimal]$policy.usdPerVmHour
        if ($Name -eq "partner") {
            # Group charges include supporting services whose meters can post before VM compute.
            $result.UnreportedFleet += $estimate
            continue
        }
        $result.UnreportedFleet += [math]::Max([decimal]0, $estimate - [decimal]$fleet[$day])
        $result.UnreportedOther += [math]::Max([decimal]0, $typical - [decimal]$other[$day])
    }
    $result.Projected = $result.Reported + $result.UnreportedFleet + $result.UnreportedOther
    if ($result.EstimateExpiresAt) {
        # Hold enough for a full five-VM pool through the next cleanup after
        # its hard cap, even when the chooser has not seen the job count yet.
        $entry = $Environments.partner
        $pool = [math]::Max(5, [int][math]::Ceiling($entry.quotaCeilingCores / 4))
        $machines = [math]::Max($pool, [int]$Readings.RequestedCapacity)
        $result.Projected += $machines * ($entry.janitor.hardCapHours + $entry.janitor.intervalHours) * [decimal]$policy.usdPerVmHour
    }
    if ($Name -eq "msdn" -and $Pin -cin @("sponsorship", "msdn")) {
        $result.Rule = "Pinned"
        $result.Label = $Environments.$Pin.runnerLabel
    } elseif ($result.Projected -ge $policy.limitUsd) {
        $result.Rule = "Spend limit"
    } elseif (($result.Previous -eq $fallback -or ($Name -eq "msdn" -and $result.Previous -eq $Environments.partner.runnerLabel)) -and $result.Projected -ge $policy.returnBelowUsd) {
        $result.Rule = "Waiting to return"
    } else {
        $result.Rule = "Below limit"
        $result.Label = $preferred
    }
    $result
}

function Protect-FleetToken {
    param([string]$Value)
    if (-not $Value -or $Value -match "[\r\n]") {
        throw "Missing token"
    }
    [Console]::WriteLine("::add-mask::$Value")
}

function Connect-FleetReader {
    param([string]$Tenant, [string]$Client)
    try {
        $splatRequest = @{
            Uri                = $env:ACTIONS_ID_TOKEN_REQUEST_URL + "&audience=api://AzureADTokenExchange"
            Headers            = @{ Authorization = "Bearer $env:ACTIONS_ID_TOKEN_REQUEST_TOKEN" }
            TimeoutSec         = 30
            MaximumRedirection = 0
            ErrorAction        = "Stop"
        }
        $assertion = (Invoke-RestMethod @splatRequest).value
        Protect-FleetToken -Value $assertion
        $splatExchange = @{
            Uri                = "https://login.microsoftonline.com/$Tenant/oauth2/v2.0/token"
            Method             = "Post"
            Body               = @{
                grant_type            = "client_credentials"
                client_id             = $Client
                client_assertion_type = "urn:ietf:params:oauth:client-assertion-type:jwt-bearer"
                client_assertion      = $assertion
                scope                 = "https://management.azure.com/.default"
            }
            TimeoutSec         = 30
            MaximumRedirection = 0
            ErrorAction        = "Stop"
        }
        $access = (Invoke-RestMethod @splatExchange).access_token
        Protect-FleetToken -Value $access
        $script:readerHeaders = @{ Authorization = "Bearer $access" }
    } catch {
        $status = [int]$PSItem.Exception.Response.StatusCode
        $reason = "unknown"
        $failureBody = $PSItem.ErrorDetails.Message
        try {
            $data = $failureBody | ConvertFrom-Json -ErrorAction Stop
        } catch {
            $data = $null
        }
        if ($data.error -cmatch "^[a-z_]{1,50}$") {
            $reason = $data.error
        }
        throw "Sign-in failed (HTTP $status, $reason)"
    }
}

function Read-FleetArm {
    param([uri]$Uri, [hashtable]$Body)
    if ($Uri.Scheme -ne "https" -or $Uri.Host -ne "management.azure.com" -or $Uri.Port -ne 443 -or $Uri.UserInfo) {
        throw "Unexpected ARM endpoint"
    }
    $splatRead = @{
        Uri                = $Uri
        Headers            = $script:readerHeaders
        MaximumRedirection = 0
        TimeoutSec         = 45
        ErrorAction        = "Stop"
    }
    if ($Body) {
        $splatRead.Method = "Post"
        $splatRead.ContentType = "application/json"
        $splatRead.Body = $Body | ConvertTo-Json -Depth 10 -Compress
    }
    foreach ($attempt in 1..$script:fleetReadAttempts) {
        try {
            return Invoke-RestMethod @splatRead
        } catch {
            $response = $PSItem.Exception.Response
            if ([int]$response.StatusCode -ne 429 -or $attempt -eq $script:fleetReadAttempts) {
                throw "ARM read failed"
            }
            $seconds = [int]$response.Headers.RetryAfter.Delta.TotalSeconds
            if ($seconds -le 0) {
                $seconds = 10 * $attempt
            }
            Start-Sleep -Seconds $seconds
        }
    }
}

function Read-FleetCost {
    param([string]$Subscription, $Period, [string]$ResourceGroup)
    $scope = "subscriptions/$Subscription"
    if ($ResourceGroup) {
        $scope += "/resourceGroups/$ResourceGroup"
    }
    $next = "https://management.azure.com/$scope/providers/Microsoft.CostManagement/query?api-version=2023-11-01"
    $body = @{
        type       = "ActualCost"
        timeframe  = "Custom"
        timePeriod = @{
            from = $Period.History.ToString("yyyy-MM-ddT00:00:00Z")
            to   = $Period.Today.ToString("yyyy-MM-ddT23:59:59Z")
        }
        dataset    = @{
            granularity = "Daily"
            aggregation = @{ totalCost = @{ name = "Cost"; function = "Sum" } }
            grouping    = @(@{ type = "Dimension"; name = "ResourceGroupName" })
        }
    }
    $pages = @{}
    while ($next) {
        if ($pages.ContainsKey($next)) {
            throw "Repeated cost page"
        }
        $pages[$next] = $true
        $page = (Read-FleetArm -Uri $next -Body $body).properties
        if (($page.columns.name -join ",") -cne "Cost,UsageDate,ResourceGroupName,Currency" -or $page.rows -isnot [array]) {
            throw "Incomplete cost page"
        }
        foreach ($row in $page.rows) {
            if ($row.Count -ne 4 -or $row[3] -cne "USD" -or $null -eq $row[0] -or $row[0] -is [string]) {
                throw "Invalid cost data"
            }
            if ($ResourceGroup -and ($row[2] -ne $ResourceGroup -or $row[0] -lt 0)) {
                throw "Unexpected partner charge"
            }
            $date = [datetime]::ParseExact([string]$row[1], "yyyyMMdd", [cultureinfo]::InvariantCulture)
            if ($date -lt $Period.History -or $date -gt $Period.Today) {
                throw "Cost date out of range"
            }
            @{
                Cost     = [decimal]$row[0]
                Day      = [string]$row[1]
                Group    = $row[2]
                Currency = $row[3]
            }
        }
        $next = $page.nextLink
    }
}

function Read-FleetGraph {
    param([string]$Subscription, [string]$Query)
    $uri = "https://management.azure.com/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01"
    $body = @{
        subscriptions = @($Subscription)
        query         = $Query
        options       = @{
            resultFormat = "objectArray"
            '$top'       = 1000
        }
    }
    $seen = @{}
    do {
        $page = Read-FleetArm -Uri $uri -Body $body
        if ([string]$page.resultTruncated -ne "false" -or $page.data -isnot [array] -or
            $null -eq $page.count -or $page.count -ne $page.data.Count) {
            throw "Incomplete Resource Graph page"
        }
        $page.data
        $next = $page.'$skipToken'
        if ($next) {
            if ($seen.ContainsKey($next)) {
                throw "Repeated Resource Graph page"
            }
            $seen[$next] = $true
            $body.options.'$skipToken' = $next
        }
    } while ($next)
}

function Read-FleetHours {
    param([string]$Subscription, $Period, [string]$ResourceGroup, [ref]$LiveCount, [ref]$TrialHistory)
    if ($ResourceGroup -notmatch "^[a-z0-9._-]+$") {
        throw "Unexpected fleet resource group"
    }
    $start = $Period.Window.ToString("yyyy-MM-ddTHH:mm:ssZ")
    $changes = @"
resourcechanges
| extend ts = todatetime(properties.changeAttributes.timestamp),
         change = tostring(properties.changeType),
         id = tolower(tostring(properties.targetResourceId))
| where properties.targetResourceType =~ 'microsoft.compute/virtualmachines'
| where change in ('Create', 'Delete') and id contains '/resourcegroups/$ResourceGroup/'
| where ts >= datetime($start)
| project ts, change, id, resourceOp = tostring(properties.changeAttributes.operation)
| order by ts asc
"@
    $inventory = @"
resources
| where type =~ 'microsoft.compute/virtualmachines' and resourceGroup =~ '$ResourceGroup'
| project id = tolower(id), created = todatetime(properties.timeCreated)
"@
    $splatHours = @{
        Events    = @(Read-FleetGraph -Subscription $Subscription -Query $changes)
        Inventory = @(Read-FleetGraph -Subscription $Subscription -Query $inventory)
        Window    = $Period.Window
        Now       = [datetimeoffset]::UtcNow
    }
    if ($LiveCount) {
        $LiveCount.Value = $splatHours.Inventory.Count
    }
    if ($TrialHistory) {
        # Confirm Resource Graph can still see both ends of the first smoke
        # VM's lifetime. Empty or filtered history must never mean free usage.
        $created = @($splatHours.Events | Where-Object {
            $PSItem.change -eq "Create" -and [datetimeoffset]$PSItem.ts -eq [datetimeoffset]"2026-12-17T22:03:46.256Z"
        })
        $deleted = @($splatHours.Events | Where-Object {
            $PSItem.change -eq "Delete" -and [datetimeoffset]$PSItem.ts -eq [datetimeoffset]"2026-12-17T22:07:38.319Z"
        })
        $TrialHistory.Value = $created.Count -eq 1 -and $deleted.Count -eq 1 -and $created[0].id -eq $deleted[0].id
    }
    Get-FleetVmHours @splatHours
}

function Assert-PartnerBudget {
    param($Budget, [decimal]$Amount)
    $now = [datetimeoffset]::UtcNow
    if ($Budget.amount -ne $Amount -or $Budget.timeGrain -ne "Monthly" -or $Budget.category -ne "Cost" -or
        $Budget.currentSpend.unit -cne "USD" -or $Budget.filter.PSObject.Properties.Name -or
        -not $Budget.timePeriod.startDate -or [datetimeoffset]$Budget.timePeriod.startDate -gt $now -or
        [datetimeoffset]$Budget.timePeriod.endDate -le $now) {
        throw "Missing or invalid partner group budget"
    }
    foreach ($dollars in 100, 125, 140, 150) {
        $alert = $Budget.notifications."actual$dollars"
        $required = if ($dollars -eq 150) { 2 } else { 1 }
        if ($alert.enabled -ne $true -or $alert.thresholdType -ne "Actual" -or $alert.operator -ne "GreaterThanOrEqualTo" -or
            [math]::Round($Amount * [decimal]$alert.threshold / 100, 2) -ne $dollars -or
            @($alert.contactEmails | Where-Object { $PSItem } | Sort-Object -Unique).Count -lt $required) {
            throw "Missing partner spending notification"
        }
    }
}

function Read-PartnerBudget {
    param([string]$Subscription, $Entry)
    $scope = "https://management.azure.com/subscriptions/$Subscription/resourceGroups/$($Entry.resourceGroup)"
    $uri = "$scope/providers/Microsoft.Consumption/budgets/dbatools-ci-spending-alerts?api-version=2024-08-01"
    $budget = (Read-FleetArm -Uri $uri).properties
    Assert-PartnerBudget -Budget $budget -Amount $Entry.budgetUsd
    $spend = $budget.currentSpend.amount
    if ($spend -isnot [long] -and $spend -isnot [int] -and $spend -isnot [double] -and $spend -isnot [decimal]) {
        throw "Missing or invalid partner budget spend"
    }
    [decimal]$spend
}

function Test-PartnerSpend {
    param([string]$Subscription, [string]$ResourceGroup, [int]$Additional, [int]$MinimumExisting = 0, [ref]$EstimateExpiresAt)
    $entries = (Get-Content "$PSScriptRoot/azure-environments.json" -Raw | ConvertFrom-Json).environments
    $entry = $entries.partner
    if ($ResourceGroup -notmatch "^[a-z0-9_-]{1,90}$" -or $Additional -lt 1) {
        return $false
    }
    $entry.resourceGroup = $ResourceGroup
    $budgetSpend = Read-PartnerBudget -Subscription $Subscription -Entry $entry
    $period = Get-FleetPeriod -Now (Get-FleetUtcNow) -StartDay $entry.spendLimit.billingPeriodStartDay
    $splatRead = @{
        Subscription  = $Subscription
        ResourceGroup = $ResourceGroup
        Period        = $period
    }
    $charges = @(Read-FleetCost @splatRead)
    $live = 0
    $trialHistory = $false
    $splatRead.LiveCount = [ref]$live
    $splatRead.TrialHistory = [ref]$trialHistory
    $vmHours = Read-FleetHours @splatRead
    $machines = [math]::Max($MinimumExisting, $live) + $Additional
    $splatChoice = @{
        Name         = "partner"
        Environments = $entries
        Period       = $period
        Readings     = @{
            SignedIn          = $true
            State             = "Enabled"
            Previous          = $entry.runnerLabel
            Cost              = $charges
            Hours             = $vmHours
            BudgetSpend       = $budgetSpend
            TrialHistory      = $trialHistory
            RequestedCapacity = $machines
        }
    }
    $choice = Get-FleetChoice @splatChoice
    if ($EstimateExpiresAt) {
        $EstimateExpiresAt.Value = $choice.EstimateExpiresAt
    }
    if ($choice.EstimateExpiresAt) {
        # The projection already includes the full reservation against $140.
        return $choice.Label -eq $entry.runnerLabel
    }
    # Reserve one extra janitor interval in case the cap falls between passes.
    $hours = $entry.janitor.hardCapHours + $entry.janitor.intervalHours
    $reserve = $machines * $hours * [decimal]$entry.spendLimit.usdPerVmHour
    return $choice.Label -eq $entry.runnerLabel -and ($choice.Projected + $reserve) -lt $entry.budgetUsd
}

function Read-PreviousFleet {
    param($Environments, $Period)
    $repo = $env:GITHUB_REPOSITORY
    $base = "https://api.github.com/repos/$repo/actions"
    $splatGitHub = @{
        Uri                = "$base/workflows/ci-azure-environment.yml/runs?branch=development&status=completed&per_page=1"
        Headers            = @{ Authorization = "Bearer $env:GH_TOKEN" }
        TimeoutSec         = 30
        MaximumRedirection = 0
        ErrorAction        = "Stop"
    }
    $runs = Invoke-RestMethod @splatGitHub
    if ($runs.workflow_runs -isnot [array]) {
        throw "Invalid check listing"
    }
    if ($runs.workflow_runs.Count -eq 0 -and $runs.total_count -eq 0) {
        return "none"
    }
    $run = $runs.workflow_runs[0]
    if ($run.conclusion -ne "success" -or $run.run_attempt -ne 1 -or $run.head_branch -cne "development" -or
        $run.event -notin @("schedule", "workflow_dispatch") -or $run.repository.full_name -ne $repo -or
        $run.head_repository.full_name -ne $repo -or [string]$run.id -notmatch "^[0-9]+$") {
        throw "Invalid previous decision"
    }
    $splatGitHub.Uri = "$base/runs/$($run.id)/attempts/1/jobs"
    $jobs = (Invoke-RestMethod @splatGitHub).jobs
    $decision = @($jobs | Where-Object name -CEQ "decide")
    $publish = @($jobs | Where-Object name -CLike "route *")
    if ($jobs.Count -ne 2 -or $decision.Count -ne 1 -or $publish.Count -ne 1 -or
        $decision[0].conclusion -ne "success" -or $publish[0].conclusion -ne "success" -or -not $decision[0].completed_at) {
        throw "Invalid previous jobs"
    }
    $label = $publish[0].name.Substring(6)
    if ($label -cnotin @($Environments.sponsorship.runnerLabel, $Environments.msdn.runnerLabel, $Environments.partner.runnerLabel)) {
        throw "Invalid previous route"
    }
    if ([datetimeoffset]$decision[0].completed_at -lt $Period.Start) {
        return "none"
    }
    $label
}

function Get-FleetAssessment {
    param($Entries, [string]$Name, [datetimeoffset]$Now)
    $entry = $Entries.$Name
    $period = Get-FleetPeriod -Now $Now -StartDay $entry.spendLimit.billingPeriodStartDay
    $suffix = $Name.ToUpperInvariant()
    $subscription = [Environment]::GetEnvironmentVariable("AZURE_SUBSCRIPTION_ID_$suffix")
    $client = [Environment]::GetEnvironmentVariable("AZURE_CLIENT_ID_$suffix")
    $tenant = [Environment]::GetEnvironmentVariable("AZURE_TENANT_ID_$suffix")
    $costGroup = $null
    if ($Name -eq "partner") {
        $costGroup = $entry.resourceGroup
    }
    $readings = @{}
    $status = [ordered]@{
        SignedIn = "failed"
        State    = "not read"
        Cost     = "not read"
        Hours    = "not read"
        Previous = "not read"
    }
    try {
        if ($subscription -ne $entry.subscriptionId -or $tenant -notmatch "^[a-f0-9-]{36}$" -or
            $client -notmatch "^[a-f0-9-]{36}$") {
            throw "Incomplete identity"
        }
        Connect-FleetReader -Tenant $tenant -Client $client
        if ($costGroup) {
            $readings.BudgetSpend = Read-PartnerBudget -Subscription $subscription -Entry $entry
            $readings.ForRouting = $true
        }
        $status.SignedIn = "ok"
        $readings.SignedIn = $true
    } catch {
        if ($PSItem.Exception.Message -match "^Sign-in failed \(HTTP [0-9]+, [a-z_]+\)$") {
            $status.SignedIn = $PSItem.Exception.Message
        }
    }
    if ($readings.SignedIn) {
        $splatGraphRead = @{
            Subscription  = $subscription
            Period        = $period
            ResourceGroup = $entry.resourceGroup
        }
        $trialHistory = $false
        if ($costGroup) {
            $splatGraphRead.TrialHistory = [ref]$trialHistory
        }
        $splatCost = @{
            Subscription  = $subscription
            Period        = $period
            ResourceGroup = $costGroup
        }
        $readers = @{
            State = { (Read-FleetArm -Uri ("https://management.azure.com/subscriptions/$subscription" + "?api-version=2022-12-01")).state }
            Cost  = { Read-FleetCost @splatCost }
            Hours = { Read-FleetHours @splatGraphRead }
        }
        foreach ($reader in $readers.Keys) {
            try {
                if ($reader -eq "Cost") {
                    $readings.Cost = @(& $readers.Cost)
                } else {
                    $readings[$reader] = & $readers[$reader]
                }
                $status[$reader] = "ok"
            } catch {
                $readings.Remove($reader)
                $status[$reader] = "failed"
            }
        }
        $readings.TrialHistory = $trialHistory
        if ($readings.State -ne "Enabled") {
            $status.State = "disabled or unknown"
        }
    }
    try {
        $readings.Previous = Read-PreviousFleet -Environments $entries -Period $period
        $status.Previous = "ok"
    } catch {
        $status.Previous = "failed"
    }
    $splatDecision = @{
        Name         = $Name
        Environments = $entries
        Period       = $period
        Readings     = $readings
        Pin          = $env:CI_AZURE_ENVIRONMENT_PIN
    }
    $choice = Get-FleetChoice @splatDecision
    if ($costGroup) {
        if ($choice.EstimateExpiresAt) {
            $status.Cost = "Temporary VM estimate"
        } elseif ($status.Cost -eq "ok" -and $readings.Cost.Count -eq 0) {
            $status.Cost = "Empty bill"
        }
        Write-Host "Partner checks - budget and sign-in $($status.SignedIn), subscription $($status.State), billing $($status.Cost), VM history $($status.Hours), previous route $($status.Previous)"
    }
    $summary = @(
        "## Azure fleet decision for $Name"
        "Billing period from $($period.Start.ToString("yyyy-MM-dd")) UTC through $($period.Start.AddMonths(1).AddDays(-1).ToString("yyyy-MM-dd"))"
        ""
        "| Reading | Result |"
        "|---|---|"
        foreach ($item in $status.GetEnumerator()) {
            "| $($item.Key) | $($item.Value) |"
        }
        foreach ($item in $choice.GetEnumerator()) {
            if ($Name -eq "partner" -and $item.Key -notin @("Label", "Rule")) {
                continue
            }
            $value = $item.Value
            if ($choice.Rule -eq "Reader failure" -and $item.Key -in @("Reported", "UnreportedFleet", "UnreportedOther", "Projected")) {
                $value = "unavailable"
            }
            "| $($item.Key) | $value |"
        }
        ""
        "All amounts are in USD."
    )
    $summary | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY
    $choice
}

function Invoke-FleetDecision {
    $ErrorActionPreference = "Stop"
    . "$PSScriptRoot/fleet-environment.ps1"
    $entries = (Get-Content "$PSScriptRoot/azure-environments.json" -Raw | ConvertFrom-Json).environments
    $splatAssessment = @{
        Entries = $entries
        Name    = "msdn"
        Now     = Get-FleetUtcNow
    }
    $order = @("msdn")
    if ($env:CI_AZURE_PARTNER_ENABLED -ceq "true" -and -not $env:CI_AZURE_ENVIRONMENT_PIN) {
        $until = [datetimeoffset]::MinValue
        $valid = [datetimeoffset]::TryParseExact(
            $env:CI_AZURE_PARTNER_FIRST_UNTIL, "yyyy-MM-ddTHH:mm:ssZ",
            [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$until
        )
        if ($valid -and $until -gt $splatAssessment.Now) {
            $order = @("partner", "msdn")
        } else {
            $order = @("msdn", "partner")
        }
    }

    $label = $entries.sponsorship.runnerLabel
    $estimateExpiresAt = $null
    foreach ($name in $order) {
        $splatAssessment.Name = $name
        if ($name -eq "msdn") {
            $choice = Get-FleetAssessment @splatAssessment
            # Only a verified spending decision can hand off from MSDN to the partner.
            if ($choice.Rule -notin @("Spend limit", "Waiting to return")) {
                $label = $choice.Label
                break
            }
            continue
        }
        try {
            $entries.partner = Get-FleetEnvironment -Name partner
            $choice = Get-FleetAssessment @splatAssessment
        } catch {
            Write-Warning "Partner configuration or assessment failed. Skipping partner."
            continue
        }
        if ($choice.Label -eq $entries.partner.runnerLabel) {
            $label = $choice.Label
            $estimateExpiresAt = $choice.EstimateExpiresAt
            break
        }
    }
    "label=$label" | Add-Content -LiteralPath $env:GITHUB_OUTPUT
    if ($estimateExpiresAt) {
        $expires = $estimateExpiresAt.UtcDateTime.ToString("yyyy-MM-ddTHH:mm:ssZ", [cultureinfo]::InvariantCulture)
        "estimate-expires-at=$expires" | Add-Content -LiteralPath $env:GITHUB_OUTPUT
    }
}

if ($MyInvocation.InvocationName -ne ".") {
    Invoke-FleetDecision
}
