<#
.SYNOPSIS
    Provisions (idempotently) the Azure fleet infrastructure for self-hosted CI runners.

.DESCRIPTION
    Creates everything the runner fleet needs, safe to rerun any time:

      - Resource group dbatools-ci (eastus)
      - VNet + subnet with a default-deny-inbound NSG (runners only need outbound)
      - VMSS dbatools-runners: Flexible orchestration, D4ds_v5, ephemeral OS disk on
        the local SSD (zero disk cost, factory-fresh on every reimage), instance-level
        public IPs (outbound to GitHub), capacity 0 -- the scale-up/reconcile workflows
        own capacity from then on
      - Entra app dbatools-ci-github + GitHub OIDC federated credential for the default
        branch (no client secrets anywhere) + least-privilege custom role on the RG,
        Reader on the image gallery RG, Cost Management Reader for spend reports
      - Monthly budget on the RG with 50/80/100 percent email alerts

    GitHub-side configuration (repo variables, CI_RUNNER_PAT secret) is documented in
    .github/runners/README.md -- this script touches only Azure.

.PARAMETER ImageId
    Resource ID of the gallery image version (or image definition for latest) the VMSS
    boots from. Omit together with -SkipVmss before the modern image exists.

.NOTES
    Author: the dbatools team + Claude
    Requires: az CLI logged in with Owner rights on the subscription.

.EXAMPLE
    ./.github/runners/infra.ps1 -SkipVmss -BudgetEmail clemaire@gmail.com

.EXAMPLE
    ./.github/runners/infra.ps1 -ImageId "/subscriptions/.../galleries/dbatoolsGallery/images/dbatools-modern-image" -BudgetEmail clemaire@gmail.com
#>
param(
    [string]$ResourceGroup = "dbatools-ci",
    [string]$Location = "eastus",
    [string]$VmssName = "dbatools-runners",
    [string]$VnetName = "dbatools-ci-vnet",
    [string]$SubnetName = "runners",
    [string]$NsgName = "dbatools-ci-nsg",
    [string]$VmSku = "Standard_D4ds_v5",
    [int]$MaxInstances = 10,
    [string]$AppName = "dbatools-ci-github",
    [string]$Repo = "dataplat/dbatools",
    [string]$DefaultBranch = "development",
    [string]$GalleryResourceGroup = "DBATOOLS-CI-IMAGES",
    [string]$ImageId,
    [int]$BudgetAmount = 600,
    [string]$BudgetEmail = "clemaire@gmail.com",
    [switch]$SkipVmss,
    [switch]$OutageAlert,
    [string]$Environment = "sponsorship"
)

$ErrorActionPreference = "Stop"

. "$PSScriptRoot/fleet-environment.ps1"
$fleetEnvironment = Get-FleetEnvironment -Name $Environment
if (-not $PSBoundParameters.ContainsKey("ResourceGroup")) {
    $ResourceGroup = $fleetEnvironment.resourceGroup
}
if (-not $PSBoundParameters.ContainsKey("Location")) {
    $Location = $fleetEnvironment.location
}
if (-not $PSBoundParameters.ContainsKey("VmssName")) {
    $VmssName = $fleetEnvironment.vmss
}
if (-not $PSBoundParameters.ContainsKey("GalleryResourceGroup")) {
    $GalleryResourceGroup = $fleetEnvironment.galleryResourceGroup
}
if (-not $PSBoundParameters.ContainsKey("BudgetAmount")) {
    $BudgetAmount = $fleetEnvironment.budgetUsd
}
if ($Environment -eq "partner" -and ($ResourceGroup -ne $fleetEnvironment.resourceGroup -or
        $GalleryResourceGroup -ne $ResourceGroup -or $BudgetAmount -ne $fleetEnvironment.budgetUsd)) {
    throw "Partner resources must share the configured group and budget"
}
$subscriptionId = $fleetEnvironment.subscriptionId
if ($OutageAlert -and $SkipVmss) {
    throw "OutageAlert requires the scale set"
}
$tenantId = az account show --subscription $subscriptionId --query tenantId --output tsv --only-show-errors
Assert-FleetAz "read target tenant"
if (-not $tenantId) {
    throw "Missing target tenant"
}
$rgScope = "/subscriptions/$subscriptionId/resourceGroups/$ResourceGroup"
if ($Environment -eq "partner") {
    # Operators manage the recipients separately. Never replace their alerts.
    . "$PSScriptRoot/Get-AzureEnvironmentChoice.ps1"
    $uri = "https://management.azure.com$rgScope/providers/Microsoft.Consumption/budgets/dbatools-ci-spending-alerts?api-version=2024-08-01"
    $details = az rest --subscription $subscriptionId --method get --uri $uri --query properties --output json --only-show-errors
    Assert-FleetAz "read partner budget"
    Assert-PartnerBudget -Budget ($details | ConvertFrom-Json) -Amount $BudgetAmount
}
if ($fleetEnvironment.oidcIdentity -eq "entraApp") {
    # Directory commands reject --subscription. Graph via az rest uses the CLI
    # default tenant too, so require a match before entering the Entra branch.
    $defaultTenant = az rest --subscription $subscriptionId --method get --uri "https://graph.microsoft.com/v1.0/organization" --query "value[0].id" --output tsv --only-show-errors
    Assert-FleetAz "verify default tenant"
    if ($tenantId -ne $defaultTenant) {
        throw "The CLI default tenant must match the Entra application tenant"
    }
}

Write-Host "== resource group $ResourceGroup" -ForegroundColor Cyan
$groupExists = az group exists --subscription $subscriptionId --name $ResourceGroup --output tsv --only-show-errors
Assert-FleetAz "read resource group"
if ($groupExists -eq "false") {
    az group create --subscription $subscriptionId --name $ResourceGroup --location $Location --tags project=dbatools purpose=ci-runners --output none --only-show-errors
    Assert-FleetAz "create resource group"
} elseif ($groupExists -ne "true") {
    throw "Unknown resource group state"
}

Write-Host "== NSG $NsgName (default deny inbound, no allow rules)" -ForegroundColor Cyan
$nsgExists = Get-FleetResourceId -SubscriptionId $subscriptionId -Command @("network", "nsg", "show", "--resource-group", $ResourceGroup, "--name", $NsgName)
if (-not $nsgExists) {
    $null = az network nsg create --resource-group $ResourceGroup --name $NsgName --output none --subscription $subscriptionId --only-show-errors
    Assert-FleetAz "create NSG"
}

Write-Host "== VNet $VnetName / subnet $SubnetName" -ForegroundColor Cyan
$vnetExists = Get-FleetResourceId -SubscriptionId $subscriptionId -Command @("network", "vnet", "show", "--resource-group", $ResourceGroup, "--name", $VnetName)
if (-not $vnetExists) {
    $splatVnetArgs = @(
        "network", "vnet", "create",
        "--resource-group", $ResourceGroup,
        "--name", $VnetName,
        "--address-prefixes", "10.10.0.0/16",
        "--subnet-name", $SubnetName,
        "--subnet-prefixes", "10.10.0.0/24",
        "--network-security-group", $NsgName,
        "--output", "none"
    )
    az @splatVnetArgs --subscription $subscriptionId --only-show-errors
    Assert-FleetAz "create VNet"
}

if (-not $SkipVmss) {
    if (-not $ImageId) {
        throw "provide -ImageId (gallery image resource id) or use -SkipVmss"
    }
    Write-Host "== VMSS $VmssName (Flexible, capacity 0, ephemeral OS)" -ForegroundColor Cyan
    $vmssExists = Get-FleetResourceId -SubscriptionId $subscriptionId -Command @("vmss", "show", "--resource-group", $ResourceGroup, "--name", $VmssName)
    if (-not $vmssExists) {
        $password = "Db" + (-join ((65..90) + (97..122) + (48..57) | Get-Random -Count 16 | ForEach-Object { [char]$_ })) + "!3z"
        $splatVmssArgs = @(
            "vmss", "create",
            "--resource-group", $ResourceGroup,
            "--name", $VmssName,
            "--orchestration-mode", "Flexible",
            "--platform-fault-domain-count", "1",
            "--image", $ImageId,
            "--vm-sku", $VmSku,
            "--instance-count", "0",
            "--admin-username", "dbatools",
            "--admin-password", "@-",
            "--vnet-name", $VnetName,
            "--subnet", $SubnetName,
            "--public-ip-per-vm",
            "--load-balancer", "",
            "--ephemeral-os-disk", "true",
            "--ephemeral-os-disk-placement", "ResourceDisk",
            "--os-disk-caching", "ReadOnly",
            "--output", "none"
        )
        $password | az @splatVmssArgs --subscription $subscriptionId --only-show-errors 2>$null
        Assert-FleetAz "create scale set"
    }
}

$fedName = "github-$DefaultBranch"
$issuer = "https://token.actions.githubusercontent.com"
$subject = "repo:${Repo}:ref:refs/heads/$DefaultBranch"
$audience = "api://AzureADTokenExchange"
if ($fleetEnvironment.oidcIdentity -eq "managedIdentity") {
    $identityScope = "$rgScope/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$AppName"
    $identity = Get-FleetResourceId -SubscriptionId $subscriptionId -Command @("identity", "show", "--resource-group", $ResourceGroup, "--name", $AppName)
    if (-not $identity) {
        az identity create --subscription $subscriptionId --resource-group $ResourceGroup --name $AppName --location $Location --output none --only-show-errors
        Assert-FleetAz "create managed identity"
    }
    $details = az identity show --subscription $subscriptionId --resource-group $ResourceGroup --name $AppName --output json --only-show-errors | ConvertFrom-Json
    Assert-FleetAz "read managed identity"
    $appId = $details.clientId
    $spId = $details.principalId
    $credential = @{
        issuer    = $issuer
        subject   = $subject
        audiences = @($audience)
    }
    $uri = "https://management.azure.com$identityScope/federatedIdentityCredentials/$fedName" + "?api-version=2023-01-31"
    @{ properties = $credential } | ConvertTo-Json -Depth 5 -Compress | az rest --subscription $subscriptionId --method put --uri $uri --body "@-" --output none --only-show-errors
    Assert-FleetAz "configure managed identity federation"
} elseif ($fleetEnvironment.oidcIdentity -eq "entraApp") {
    $appId = az ad app list --display-name $AppName --query "[0].appId" --output tsv --only-show-errors
    Assert-FleetAz "find application"
    if (-not $appId) {
        $appId = az ad app create --display-name $AppName --query appId --output tsv --only-show-errors
        Assert-FleetAz "create application"
    }
    $spId = az ad sp list --filter "appId eq '$appId'" --query "[0].id" --output tsv --only-show-errors
    Assert-FleetAz "find principal"
    if (-not $spId) {
        $spId = az ad sp create --id $appId --query id --output tsv --only-show-errors
        Assert-FleetAz "create principal"
    }
    $fedNames = az ad app federated-credential list --id $appId --query "[].name" --output tsv --only-show-errors
    Assert-FleetAz "read federation"
    if ($fedNames -notcontains $fedName) {
        $credential = @{
            name      = $fedName
            issuer    = $issuer
            subject   = $subject
            audiences = @($audience)
        }
        $credential | ConvertTo-Json -Compress | az ad app federated-credential create --id $appId --parameters "@-" --output none --only-show-errors
        Assert-FleetAz "configure federation"
    }
} else {
    throw "Unknown identity type"
}
if (-not $appId -or -not $spId) {
    throw "Incomplete CI identity"
}

Write-Host "== custom role dbatools-ci-operator" -ForegroundColor Cyan
$roleName = "dbatools-ci-operator"
$roleExists = az role definition list --subscription $subscriptionId --scope $rgScope --name $roleName --query "[0].roleName" --output tsv --only-show-errors
Assert-FleetAz "read operator role"
if (-not $roleExists) {
    $roleJson = @"
{
  "Name": "$roleName",
  "Description": "Scale and manage dbatools CI runner VMs: capacity, instance lifecycle, run-command.",
  "Actions": [
    "Microsoft.Compute/virtualMachineScaleSets/read",
    "Microsoft.Compute/virtualMachineScaleSets/write",
    "Microsoft.Compute/virtualMachineScaleSets/scale/action",
    "Microsoft.Compute/virtualMachineScaleSets/virtualMachines/read",
    "Microsoft.Compute/virtualMachineScaleSets/virtualMachines/write",
    "Microsoft.Compute/virtualMachineScaleSets/virtualMachines/delete",
    "Microsoft.Compute/virtualMachines/read",
    "Microsoft.Compute/virtualMachines/write",
    "Microsoft.Compute/virtualMachines/delete",
    "Microsoft.Compute/virtualMachines/start/action",
    "Microsoft.Compute/virtualMachines/restart/action",
    "Microsoft.Compute/virtualMachines/deallocate/action",
    "Microsoft.Compute/virtualMachines/runCommand/action",
    "Microsoft.Compute/virtualMachines/runCommands/read",
    "Microsoft.Compute/virtualMachines/runCommands/write",
    "Microsoft.Compute/virtualMachines/runCommands/delete",
    "Microsoft.Compute/virtualMachines/instanceView/read",
    "Microsoft.Compute/disks/read",
    "Microsoft.Compute/disks/write",
    "Microsoft.Compute/disks/delete",
    "Microsoft.Network/networkInterfaces/read",
    "Microsoft.Network/networkInterfaces/write",
    "Microsoft.Network/networkInterfaces/delete",
    "Microsoft.Network/networkInterfaces/join/action",
    "Microsoft.Network/publicIPAddresses/read",
    "Microsoft.Network/publicIPAddresses/write",
    "Microsoft.Network/publicIPAddresses/delete",
    "Microsoft.Network/publicIPAddresses/join/action",
    "Microsoft.Network/virtualNetworks/read",
    "Microsoft.Network/virtualNetworks/subnets/read",
    "Microsoft.Network/virtualNetworks/subnets/join/action",
    "Microsoft.Network/networkSecurityGroups/read",
    "Microsoft.Network/networkSecurityGroups/join/action",
    "Microsoft.Resources/subscriptions/resourceGroups/read",
    "Microsoft.Resources/deployments/read",
    "Microsoft.Resources/deployments/write",
    "Microsoft.Resources/deployments/operationStatuses/read"
  ],
  "AssignableScopes": ["/subscriptions/$subscriptionId/resourceGroups/$ResourceGroup"]
}
"@
    $roleJson | az role definition create --subscription $subscriptionId --role-definition "@-" --output none --only-show-errors
    Assert-FleetAz "create operator role"
    Start-Sleep -Seconds 15
}

Write-Host "== role assignments" -ForegroundColor Cyan
$operator = Get-FleetOperatorRole -SubscriptionId $subscriptionId -Scope $rgScope
$galleryScope = "/subscriptions/$subscriptionId/resourceGroups/$GalleryResourceGroup"
$subscriptionScope = "/subscriptions/$subscriptionId"
$costScope = $subscriptionScope
$assignments = @(
    @{ Role = $operator; Scope = $rgScope }
    @{ Role = "acdd72a7-3385-48ef-bd42-f606fba81ae7"; Scope = $galleryScope }
)
if ($Environment -eq "partner") {
    $costScope = $rgScope
    $stateRoleName = "dbatools-ci-partner-subscription-state-reader"
    $stateAction = "Microsoft.Resources/subscriptions/read"
    $stateRole = az role definition list --subscription $subscriptionId --scope $subscriptionScope --name $stateRoleName --query "[0]" --output json --only-show-errors | ConvertFrom-Json
    Assert-FleetAz "read partner subscription-state role"
    if (-not $stateRole) {
        $definition = @{
            Name             = $stateRoleName
            Description      = "Read the partner subscription state for dbatools runner routing."
            Actions          = @($stateAction)
            AssignableScopes = @($subscriptionScope)
        }
        $stateRole = $definition | ConvertTo-Json -Compress | az role definition create --subscription $subscriptionId --role-definition "@-" --output json --only-show-errors | ConvertFrom-Json
        Assert-FleetAz "create partner subscription-state role"
        Start-Sleep -Seconds 15
    }
    if (-not $stateRole.name -or $stateRole.roleType -ne "CustomRole" -or
        ($stateRole.assignableScopes -join ",") -ne $subscriptionScope -or
        ($stateRole.permissions.actions -join ",") -ne $stateAction -or
        $stateRole.permissions.notActions -or $stateRole.permissions.dataActions -or $stateRole.permissions.notDataActions) {
        throw "Unexpected permissions on the partner subscription-state role"
    }
    $assignments += @{ Role = $stateRole.name; Scope = $subscriptionScope }
}
$assignments += @{ Role = "72fafb9e-0641-4937-9268-a91bfd8191a3"; Scope = $costScope }
foreach ($assignment in $assignments) {
    $splatGrant = @{
        SubscriptionId = $subscriptionId
        Principal      = $spId
        Role           = $assignment.Role
        Scope          = $assignment.Scope
    }
    Grant-FleetRole @splatGrant
}

function Set-FleetAlertResource {
    param([string]$Path, [hashtable]$Body)
    $uri = "https://management.azure.com$rgScope/providers/$Path"
    $Body | ConvertTo-Json -Depth 12 -Compress | az rest --subscription $subscriptionId --method put --uri $uri --body "@-" --output none --only-show-errors
    Assert-FleetAz "configure $Path"
}

$owner = $fleetEnvironment.notify -eq "ownerRole" -and -not $PSBoundParameters.ContainsKey("BudgetEmail")
$groupPath = "Microsoft.Insights/actionGroups/dbatools-ci-outage"
$groupId = "$rgScope/providers/$groupPath"
if ($owner -or $OutageAlert) {
    $receiver = @{
        name                 = "CI"
        useCommonAlertSchema = $true
    }
    $group = @{
        groupShortName = "dbatools-ci"
        enabled        = $true
    }
    if ($owner) {
        $receiver.roleId = "8e3af657-a8ff-443c-a75c-2fe8c4bcb635"
        $group.armRoleReceivers = @($receiver)
    } else {
        $receiver.emailAddress = $BudgetEmail
        $group.emailReceivers = @($receiver)
    }
    $path = $groupPath + "?api-version=2023-01-01"
    if ($owner -or -not (Get-FleetResourceId -SubscriptionId $subscriptionId -Command @("rest", "--method", "get", "--uri", "https://management.azure.com$rgScope/providers/$path"))) {
        Set-FleetAlertResource -Path $path -Body @{ location = "global"; properties = $group }
    }
}

if ($Environment -ne "partner") {
    $budgetPath = "Microsoft.Consumption/budgets/dbatools-ci-budget?api-version=2023-05-01"
    $budgetUri = "https://management.azure.com$rgScope/providers/$budgetPath"
    $period = az rest --subscription $subscriptionId --method get --uri $budgetUri --query properties.timePeriod --output json --only-show-errors 2>&1
    if ($LASTEXITCODE -ne 0) {
        # Consumption returns a numeric code for an absent resource-group budget.
        $missingBudget = "$period" -match """code""\s*:\s*""404""" -and "$period" -match "No budget found matching budgetName: dbatools-ci-budget\b"
        if (-not $missingBudget -and "$period" -notmatch "\b(BudgetNotFound|ResourceNotFound|NotFound)\b") {
            throw "Cannot verify the budget period"
        }
        $start = [datetime]::UtcNow
        $period = @{
            startDate = $start.ToString("yyyy-MM-01")
            endDate   = $start.AddYears(5).ToString("yyyy-MM-01")
        }
    } else {
        $period = $period | ConvertFrom-Json
        if (-not $period.startDate) {
            throw "Existing budget has no start date"
        }
    }
    $notifications = @{}
    foreach ($threshold in 50, 80, 100) {
        $notification = @{
            enabled       = $true
            operator      = "GreaterThan"
            threshold     = $threshold
            thresholdType = "Actual"
            contactEmails = @()
        }
        if ($owner) {
            $notification.contactGroups = @($groupId)
        } else {
            $notification.contactEmails = @($BudgetEmail)
        }
        $notifications["actual$threshold"] = $notification
    }
    $budget = @{
        category      = "Cost"
        amount        = $BudgetAmount
        timeGrain     = "Monthly"
        timePeriod    = $period
        notifications = $notifications
    }
    Set-FleetAlertResource -Path $budgetPath -Body @{ properties = $budget }
}

if ($OutageAlert) {
    $conditions = foreach ($aggregation in "Count", "Average") {
        $count = $aggregation -eq "Count"
        @{
            name            = "Cpu$aggregation"
            criterionType   = "StaticThresholdCriterion"
            metricName      = "Percentage CPU"
            metricNamespace = "Microsoft.Compute/virtualMachineScaleSets"
            timeAggregation = $aggregation
            operator        = if ($count) { "GreaterThan" } else { "LessThan" }
            threshold       = if ($count) { 2880 } else { 2 }
        }
    }
    $alert = @{
        severity            = 2
        enabled             = $true
        scopes              = @("$rgScope/providers/Microsoft.Compute/virtualMachineScaleSets/$VmssName")
        evaluationFrequency = "PT1H"
        windowSize          = "PT6H"
        criteria            = @{
            "odata.type" = "Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria"
            allOf        = @($conditions)
        }
        actions             = @(@{ actionGroupId = $groupId })
    }
    $path = "Microsoft.Insights/metricAlerts/Probably%20an%20outage%20-%20CI%20runners%20idle%20for%206%20hours?api-version=2018-03-01"
    Set-FleetAlertResource -Path $path -Body @{ location = "global"; properties = $alert }
}

Write-Host ""
Write-Host "== done. GitHub OIDC values for repo variables:" -ForegroundColor Green
Write-Host "AZURE_CLIENT_ID       = $appId"
Write-Host "AZURE_TENANT_ID       = $tenantId"
Write-Host "AZURE_SUBSCRIPTION_ID = $subscriptionId"
