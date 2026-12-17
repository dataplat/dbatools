#Requires -Version 7.0
param(
    [string]$Environment = "sponsorship",
    [switch]$RunbookOnly
)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot/fleet-environment.ps1"
. "$PSScriptRoot/fleet-request.ps1"
$target = Get-FleetEnvironment -Name $Environment
$scope = "/subscriptions/$($target.subscriptionId)/resourceGroups/$($target.resourceGroup)"
$account = "Microsoft.Automation/automationAccounts/dbatools-ci-janitor"
$api = "?api-version=2024-10-23"
$runbook = "Remove-RunawayRunner"
$path = "$account/runbooks/$runbook"
$interval = [int]$target.janitor.intervalHours
$schedule = "every-$interval-hours"

if (-not $RunbookOnly) {
    $splatAccount = @{
        Fleet        = $target
        Path         = "$account$api"
        AllowMissing = $true
    }
    $existing = Invoke-FleetRequest @splatAccount
    if (-not $existing) {
        $body = @{
            location   = $target.location
            identity   = @{ type = "SystemAssigned" }
            properties = @{ sku = @{ name = "Basic" } }
        }
        $existing = Invoke-FleetRequest @splatAccount -Method Put -Body $body
    }
    if (-not $existing.identity.principalId) {
        throw "Automation account has no principal"
    }
    $splatGrant = @{
        SubscriptionId = $target.subscriptionId
        Scope          = $scope
        Principal      = $existing.identity.principalId
        Role           = Get-FleetOperatorRole -SubscriptionId $target.subscriptionId -Scope $scope
    }
    Grant-FleetRole @splatGrant
}

$splatDraft = @{
    Fleet  = $target
    Path   = "$path$api"
    Method = "Put"
    Body   = @{
        location   = $target.location
        properties = @{
            runbookType = "PowerShell"
            draft       = @{ inEdit = $true }
        }
    }
}
$null = Invoke-FleetRequest @splatDraft
$splatContent = @{
    Fleet  = $target
    Method = "Put"
    Path   = "$path/draft/content$api"
    Text   = $true
    Body   = Get-Content -LiteralPath "$PSScriptRoot/janitor-runbook.ps1" -Raw
}
$null = Invoke-FleetRequest @splatContent
$splatPublish = @{
    Fleet  = $target
    Method = "Post"
    Path   = "$path/publish$api"
}
$null = Invoke-FleetRequest @splatPublish
foreach ($attempt in 1..30) {
    $published = Invoke-FleetRequest -Fleet $target -Path "$path$api"
    if ($published.properties.state -eq "Published") {
        break
    }
    Start-Sleep -Seconds 4
}
if ($published.properties.state -ne "Published") {
    throw "Publication did not complete"
}
if ($RunbookOnly) {
    return
}

$splatSchedule = @{
    Fleet        = $target
    Path         = "$account/schedules/$schedule$api"
    AllowMissing = $true
}
$timer = Invoke-FleetRequest @splatSchedule
if (-not $timer) {
    $properties = @{
        startTime = [datetime]::UtcNow.AddMinutes(10).ToString("o")
        timeZone  = "UTC"
        frequency = "Hour"
        interval  = $interval
    }
    $timer = Invoke-FleetRequest @splatSchedule -Method Put -Body @{ properties = $properties }
}
if (-not $timer.properties.isEnabled -or $timer.properties.interval -ne $interval -or $timer.properties.frequency -ne "Hour") {
    throw "Unexpected janitor schedule"
}
$jobs = Invoke-FleetRequest -Fleet $target -Path "$account/jobSchedules$api"
if ($jobs.nextLink -or $null -eq $jobs.value) {
    throw "Incomplete job schedule listing"
}
$links = @($jobs.value | Where-Object { $PSItem.properties.runbook.name -eq $runbook })
$cap = [int]$target.janitor.hardCapHours
if ($links.Count -gt 1) {
    throw "Unexpected existing janitor link"
}
if ($links) {
    $linkId = [guid]$links[0].properties.jobScheduleId
} else {
    $linkId = [guid]::NewGuid()
    $link = @{
        schedule   = @{ name = $schedule }
        runbook    = @{ name = $runbook }
        parameters = @{ HardCapHours = [string]$cap }
    }
    if ($target.Name -eq "partner") {
        $link.parameters.ResourceGroup = $target.resourceGroup
    }
    $splatLink = @{
        Fleet  = $target
        Path   = "$account/jobSchedules/$linkId$api"
        Method = "Put"
        Body   = @{ properties = $link }
    }
    $null = Invoke-FleetRequest @splatLink
}

# The schedule list omits parameters. Read the individual link even after creation.
$detail = Invoke-FleetRequest -Fleet $target -Path "$account/jobSchedules/$linkId$api"
$properties = $detail.properties
if ($properties.runbook.name -ne $runbook -or $properties.schedule.name -ne $schedule -or
    ($target.Name -eq "partner" -and $properties.parameters.ResourceGroup -ne $target.resourceGroup) -or
    [string]$properties.parameters.HardCapHours -ne [string]$cap) {
    throw "Unexpected existing janitor link"
}
