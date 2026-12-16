#Requires -Version 7.0
# Dot-source for tests. The workflow entry point is at the end of the file.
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
                throw "Repeated VM creation"
            }
            $open[$id] = $time
        } else {
            if ($open.ContainsKey($id)) {
                $start = $open[$id]
                $open.Remove($id)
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
        [string]$Pin
    )
    $policy = $Environments.msdn.spendLimit
    $fallback = $Environments.sponsorship.runnerLabel
    $preferred = $Environments.msdn.runnerLabel
    $result = [ordered]@{
        Label            = $fallback
        Rule             = "Reader failure"
        Reported         = [decimal]0
        UnreportedFleet  = [decimal]0
        UnreportedOther  = [decimal]0
        Projected        = [decimal]0
        Limit            = $policy.limitUsd
        Previous         = $Readings.Previous
    }
    if (-not $Readings.SignedIn -or $Readings.State -ne "Enabled" -or $null -eq $Readings.Cost -or
        $null -eq $Readings.Hours -or -not $Readings.ContainsKey("Previous")) {
        return $result
    }
    $fleet = @{}
    $other = @{}
    foreach ($row in $Readings.Cost) {
        if ($row.Currency -cne "USD" -or $null -eq $row.Cost -or $row.Day -notmatch "^[0-9]{8}$") {
            return $result
        }
        $day = [string]$row.Day
        if ($day -ge $Period.Start.ToString("yyyyMMdd")) {
            $result.Reported += [decimal]$row.Cost
        }
        if ($row.Group -eq $Environments.msdn.resourceGroup) {
            $fleet[$day] = [decimal]$fleet[$day] + $row.Cost
        } else {
            $other[$day] = [decimal]$other[$day] + $row.Cost
        }
    }
    $typical = [decimal]0
    foreach ($offset in 1..7) {
        $day = $Period.Window.AddDays(-$offset).ToString("yyyyMMdd")
        $typical = [math]::Max($typical, [decimal]$other[$day])
    }
    for ($date = $Period.Window; $date -le $Period.Today; $date = $date.AddDays(1)) {
        $day = $date.ToString("yyyyMMdd")
        $estimate = [decimal]$Readings.Hours[$day] * [decimal]$policy.usdPerVmHour
        $result.UnreportedFleet += [math]::Max([decimal]0, $estimate - [decimal]$fleet[$day])
        $result.UnreportedOther += [math]::Max([decimal]0, $typical - [decimal]$other[$day])
    }
    $result.Projected = $result.Reported + $result.UnreportedFleet + $result.UnreportedOther
    if ($Pin -cin @("sponsorship", "msdn")) {
        $result.Rule = "Pinned"
        $result.Label = $Environments.$Pin.runnerLabel
    } elseif ($result.Projected -ge $policy.limitUsd) {
        $result.Rule = "Spend limit"
    } elseif ($result.Previous -eq $fallback -and $result.Projected -ge $policy.returnBelowUsd) {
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
    foreach ($attempt in 1..4) {
        try {
            return Invoke-RestMethod @splatRead
        } catch {
            $response = $PSItem.Exception.Response
            if ([int]$response.StatusCode -ne 429 -or $attempt -eq 4) {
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
    param([string]$Subscription, $Period)
    $next = "https://management.azure.com/subscriptions/$Subscription/providers/Microsoft.CostManagement/query?api-version=2023-11-01"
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
    param([string]$Subscription, $Period, [string]$ResourceGroup)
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
| project ts, change, id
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
    Get-FleetVmHours @splatHours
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
    if ($label -cnotin @($Environments.sponsorship.runnerLabel, $Environments.msdn.runnerLabel)) {
        throw "Invalid previous route"
    }
    if ([datetimeoffset]$decision[0].completed_at -lt $Period.Start) {
        return "none"
    }
    $label
}

function Invoke-FleetDecision {
    $ErrorActionPreference = "Stop"
    $entries = (Get-Content "$PSScriptRoot/azure-environments.json" -Raw | ConvertFrom-Json).environments
    $period = Get-FleetPeriod -Now ([datetimeoffset]::UtcNow) -StartDay $entries.msdn.spendLimit.billingPeriodStartDay
    $subscription = $env:AZURE_SUBSCRIPTION_ID_MSDN
    $readings = @{}
    $status = [ordered]@{
        SignedIn = "failed"
        State    = "not read"
        Cost     = "not read"
        Hours    = "not read"
        Previous = "not read"
    }
    try {
        if ($subscription -ne $entries.msdn.subscriptionId -or $env:AZURE_TENANT_ID_MSDN -notmatch "^[a-f0-9-]{36}$" -or
            $env:AZURE_CLIENT_ID_MSDN -notmatch "^[a-f0-9-]{36}$") {
            throw "Incomplete identity"
        }
        Connect-FleetReader -Tenant $env:AZURE_TENANT_ID_MSDN -Client $env:AZURE_CLIENT_ID_MSDN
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
            ResourceGroup = $entries.msdn.resourceGroup
        }
        $readers = @{
            State = { (Read-FleetArm -Uri ("https://management.azure.com/subscriptions/$subscription" + "?api-version=2022-12-01")).state }
            Cost  = { Read-FleetCost -Subscription $subscription -Period $period }
            Hours = { Read-FleetHours @splatGraphRead }
        }
        foreach ($name in $readers.Keys) {
            try {
                if ($name -eq "Cost") {
                    $readings.Cost = @(& $readers.Cost)
                } else {
                    $readings[$name] = & $readers[$name]
                }
                $status[$name] = "ok"
            } catch {
                $readings.Remove($name)
                $status[$name] = "failed"
            }
        }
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
        Environments = $entries
        Period       = $period
        Readings     = $readings
        Pin          = $env:CI_AZURE_ENVIRONMENT_PIN
    }
    $choice = Get-FleetChoice @splatDecision
    "label=$($choice.Label)" | Add-Content -LiteralPath $env:GITHUB_OUTPUT
    $summary = @(
        "## Azure fleet decision"
        "Billing period from $($period.Start.ToString("yyyy-MM-dd")) UTC through $($period.Start.AddMonths(1).AddDays(-1).ToString("yyyy-MM-dd"))"
        ""
        "| Reading | Result |"
        "|---|---|"
        foreach ($item in $status.GetEnumerator()) {
            "| $($item.Key) | $($item.Value) |"
        }
        foreach ($item in $choice.GetEnumerator()) {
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
}

if ($MyInvocation.InvocationName -ne ".") {
    Invoke-FleetDecision
}
