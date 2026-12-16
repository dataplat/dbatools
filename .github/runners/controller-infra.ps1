<#
.SYNOPSIS
    Provisions (idempotently) the Azure-native fleet controller that replaces the
    GitHub-Actions-hosted reconcile workflow.

.DESCRIPTION
    Creates everything the Function App controller needs, safe to rerun any time:

      - Storage account dbatoolsfleetsa (Functions host storage + the fleet-nudge queue)
      - Log Analytics workspace + Application Insights (structured pass logs, alerts)
      - Key Vault dbatools-fleet-kv (RBAC mode) holding the GitHub App private key and
        the webhook secret -- the two values the controller cannot run without
      - Function App dbatools-fleet-controller on Flex Consumption (FC1, PowerShell 7.6)
        with a system-assigned identity and a dedicated lease container
        for serializing reconcile passes across overlapping hosts
      - Role assignments for that identity: dbatools-ci-operator on the RG (the same
        least-privilege role the OIDC app and the janitor already hold) and Key Vault
        Secrets User on the vault
      - App settings, including Key Vault references once the secrets exist

    Order of operations: run this first so the Function App exists, hand the operator the
    GitHub App checklist in .github/runners/README.md, then rerun with -GitHubAppId and
    -GitHubInstallationId to finish the wiring. Both runs are safe.

    This script touches only the NEW controller resources. It never modifies the VMSS,
    the janitor, the OIDC app, or anything the existing fleet path depends on.

.PARAMETER GitHubAppId
    App ID of the dbatools-fleet-controller GitHub App. Supply on the second run.

.PARAMETER GitHubInstallationId
    Installation ID of that App on dataplat/dbatools. Supply on the second run.

.PARAMETER DryRun
    Preserve DRY_RUN on an existing controller unless explicitly supplied.
    New apps default to true and log decisions without changing the fleet.

.NOTES
    Author: the dbatools team + Claude
    Requires: az CLI logged in with Owner rights on the subscription.

.EXAMPLE
    ./.github/runners/controller-infra.ps1

    First run. Creates all resources; the GitHub App can then point at the webhook.

.EXAMPLE
    ./.github/runners/controller-infra.ps1 -GitHubAppId 1234567 -GitHubInstallationId 87654321

    Second run, after the App exists and its secrets are in Key Vault. Completes the
    app settings so the controller can authenticate.
#>
param(
    [string]$SubscriptionId = "fda988ac-f308-440e-ad06-ad1c3f026218",
    [string]$ResourceGroup = "dbatools-ci",
    [string]$Location = "eastus",
    [string]$FunctionAppName = "dbatools-fleet-controller",
    [string]$StorageAccount = "dbatoolsfleetsa",
    [string]$KeyVaultName = "dbatools-fleet-kv",
    [string]$InsightsName = "dbatools-fleet-insights",
    [string]$WorkspaceName = "dbatools-fleet-logs",
    [string]$QueueName = "fleet-nudge",
    [string]$Repo = "dataplat/dbatools",
    [string]$VmssName = "dbatools-runners",
    [string]$GitHubAppId,
    [string]$GitHubInstallationId,
    [ValidateSet("true", "false")]
    [string]$DryRun = "true",
    [switch]$LeaseOnly,
    [ValidateScript({ $PSItem -eq 0 -or $PSItem -ge 4 })]
    [int]$QuotaCeilingCores,
    [string]$Environment = "sponsorship"
)

$ErrorActionPreference = "Stop"

. "$PSScriptRoot/fleet-environment.ps1"
$fleetEnvironment = Get-FleetEnvironment -Name $Environment
if (-not $PSBoundParameters.ContainsKey("SubscriptionId")) {
    $SubscriptionId = $fleetEnvironment.subscriptionId
}
if (-not $PSBoundParameters.ContainsKey("ResourceGroup")) {
    $ResourceGroup = $fleetEnvironment.resourceGroup
}
if (-not $PSBoundParameters.ContainsKey("Location")) {
    $Location = $fleetEnvironment.location
}
if (-not $PSBoundParameters.ContainsKey("VmssName")) {
    $VmssName = $fleetEnvironment.vmss
}
if (-not $PSBoundParameters.ContainsKey("StorageAccount")) {
    $StorageAccount = $fleetEnvironment.storageAccount
}
if (-not $PSBoundParameters.ContainsKey("FunctionAppName")) {
    $FunctionAppName = $fleetEnvironment.functionApp
}
if (-not $PSBoundParameters.ContainsKey("KeyVaultName")) {
    $KeyVaultName = $fleetEnvironment.keyVault
}
if ($fleetEnvironment.quotaCeilingCores -and -not $PSBoundParameters.ContainsKey("QuotaCeilingCores")) {
    $QuotaCeilingCores = $fleetEnvironment.quotaCeilingCores
}
# Built-in role: Key Vault Secrets User. Referenced by ID because the display name is
# localized in some tenants and az matches it literally.
$keyVaultSecretsUserRoleId = "4633458b-17de-408a-b874-0445c86b69e6"
$keyVaultSecretsOfficerRoleId = "b86a8fe4-44ce-4948-aee5-eccb2c155cd7"
$functionLocation = $fleetEnvironment.functionLocation
if ($PSBoundParameters.ContainsKey("Location")) {
    $functionLocation = $Location
}
# Built-in role: Cost Management Reader. dbatools-ci-operator carries no cost actions, so
# without this the weekly spend report gets a 403 and posts "unavailable" forever. The
# GitHub Actions identity never needed it declared here because it happens to hold the
# same role at subscription scope; the controller identity holds nothing but the two
# below, so the grant has to be explicit -- and resource-group scope is enough, because
# the query itself is scoped to the resource group.
$costManagementReaderRoleId = "72fafb9e-0641-4937-9268-a91bfd8191a3"
$rgScope = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup"

$lockScope = "$rgScope/providers/Microsoft.Storage/storageAccounts/$StorageAccount/blobServices/default/containers/fleet-reconcile"
if ($LeaseOnly) {
    $principal = az functionapp identity show --subscription $SubscriptionId --resource-group $ResourceGroup --name $FunctionAppName --query principalId --output tsv --only-show-errors
    Assert-FleetAz "read function identity"
    if (-not $principal) {
        throw "Function identity missing"
    }
    $uri = "https://management.azure.com$lockScope" + "?api-version=2023-05-01"
    az rest --subscription $SubscriptionId --method put --uri $uri --body "{}" --output none --only-show-errors
    Assert-FleetAz "create lease container"
    $splatLease = @{
        SubscriptionId = $SubscriptionId
        Scope          = $lockScope
        Principal      = $principal
        Role           = "ba92f5b4-2d11-453d-a403-e96b0029c9fe"
    }
    Grant-FleetRole @splatLease
    az functionapp config appsettings set --subscription $SubscriptionId --resource-group $ResourceGroup --name $FunctionAppName --settings "FLEET_LOCK_ACCOUNT=$StorageAccount" --output none --only-show-errors
    Assert-FleetAz "set lease account"
    return
}

$operatorRoleId = Get-FleetOperatorRole -SubscriptionId $SubscriptionId -Scope $rgScope
Write-Host "== storage account $StorageAccount" -ForegroundColor Cyan
$storageExists = Get-FleetResourceId -SubscriptionId $subscriptionId -Command @("storage", "account", "show", "--resource-group", $ResourceGroup, "--name", $StorageAccount)
if (-not $storageExists) {
    $splatStorageArgs = @(
        "storage", "account", "create",
        "--name", $StorageAccount,
        "--resource-group", $ResourceGroup,
        "--location", $Location,
        "--sku", "Standard_LRS",
        "--min-tls-version", "TLS1_2",
        "--allow-blob-public-access", "false",
        "--subscription", $SubscriptionId,
        "--output", "none"
    )
    az @splatStorageArgs --only-show-errors
    Assert-FleetAz "complete Storage operation"
}

Write-Host "== queue $QueueName" -ForegroundColor Cyan
# Created through ARM rather than `az storage queue create`, which wants either the account
# master key or a data-plane role the operator's Owner rights do not imply. Handing the key
# to the CLI would put it in this process's argv, where anything that can list processes can
# read it. The control-plane PUT needs no key at all and is idempotent.
$queueUri = "https://management.azure.com$rgScope/providers/Microsoft.Storage/storageAccounts/$StorageAccount/queueServices/default/queues/$QueueName" + "?api-version=2023-05-01"
$null = az rest --subscription $SubscriptionId --method put --uri $queueUri --body "{}" --only-show-errors
if ($LASTEXITCODE -ne 0) {
    throw "could not create queue $QueueName on $StorageAccount"
}

# An empty container is the lock. The identity has no need for data access
# to the Function host containers, app package or queues.
$lockScope = "$rgScope/providers/Microsoft.Storage/storageAccounts/$StorageAccount/blobServices/default/containers/fleet-reconcile"
$lockUri = "https://management.azure.com$lockScope" + "?api-version=2023-05-01"
$null = az rest --subscription $SubscriptionId --method put --uri $lockUri --body "{}" --only-show-errors
if ($LASTEXITCODE -ne 0) {
    throw "could not provision the fleet-reconcile lock container"
}

Write-Host "== Log Analytics workspace $WorkspaceName" -ForegroundColor Cyan
$workspaceUri = "https://management.azure.com$rgScope/providers/Microsoft.OperationalInsights/workspaces/$WorkspaceName" + "?api-version=2023-09-01"
$workspaceId = Get-FleetResourceId -SubscriptionId $SubscriptionId -Command @("rest", "--method", "get", "--uri", $workspaceUri)
if (-not $workspaceId) {
    $workspace = @{
        location   = $Location
        properties = @{ sku = @{ name = "PerGB2018" } }
    }
    $workspaceId = $workspace | ConvertTo-Json -Compress | az rest --subscription $SubscriptionId --method put --uri $workspaceUri --body "@-" --query id --output tsv --only-show-errors
    Assert-FleetAz "create workspace"
}
if (-not $workspaceId) {
    throw "No Log Analytics workspace id"
}

Write-Host "== Application Insights $InsightsName" -ForegroundColor Cyan
# Deliberately ARM rather than `az monitor app-insights component create`: that command
# lives in the application-insights CLI extension, which is not installed by default and
# was found corrupt on a maintainer workstation. The PUT is idempotent.
$insightsUri = "https://management.azure.com$rgScope/providers/Microsoft.Insights/components/$InsightsName" + "?api-version=2020-02-02"
$insightsJson = @"
{
  "location": "$Location",
  "kind": "web",
  "properties": {
    "Application_Type": "web",
    "WorkspaceResourceId": "$workspaceId",
    "IngestionMode": "LogAnalytics"
  }
}
"@
# Unique per run and removed in finally: a fixed name in the shared temp directory is one
# a concurrent run clobbers and anyone can pre-create as a link to somewhere else
$insightsPath = Join-Path ([System.IO.Path]::GetTempPath()) "dbatools-fleet-insights-$([System.Guid]::NewGuid().ToString("N")).json"
try {
    Set-Content -Path $insightsPath -Value $insightsJson
    $null = az rest --subscription $SubscriptionId --method put --uri $insightsUri --body "@$insightsPath" --only-show-errors
    Assert-FleetAz "create Application Insights"
} finally {
    Remove-Item -Path $insightsPath -Force -ErrorAction SilentlyContinue
}
$splatConnectionArgs = @(
    "rest", "--method", "get",
    "--subscription", $SubscriptionId,
    "--uri", $insightsUri,
    "--query", "properties.ConnectionString",
    "--output", "tsv"
)
$insightsConnection = az @splatConnectionArgs --only-show-errors 2>$null
Assert-FleetAz "complete Connection operation"
if (-not $insightsConnection) {
    throw "Application Insights $InsightsName has no connection string"
}

Write-Host "== Key Vault $KeyVaultName (RBAC authorization)" -ForegroundColor Cyan
$vaultExists = Get-FleetResourceId -SubscriptionId $subscriptionId -Command @("keyvault", "show", "--resource-group", $ResourceGroup, "--name", $KeyVaultName)
if (-not $vaultExists) {
    $splatVaultArgs = @(
        "keyvault", "create",
        "--name", $KeyVaultName,
        "--resource-group", $ResourceGroup,
        "--location", $Location,
        "--enable-rbac-authorization", "true",
        "--subscription", $SubscriptionId,
        "--output", "none"
    )
    az @splatVaultArgs --only-show-errors
    Assert-FleetAz "complete Vault operation"
}

Write-Host "== Function App $FunctionAppName (Flex Consumption, PowerShell 7.6)" -ForegroundColor Cyan
$functionUri = "https://management.azure.com$rgScope/providers/Microsoft.Web/sites/$FunctionAppName" + "?api-version=2024-11-01"
$functionExists = Get-FleetResourceId -SubscriptionId $SubscriptionId -Command @("rest", "--method", "get", "--uri", $functionUri)
if (-not $functionExists) {
    # Limit routine scale-out. A lease also covers overlapping host replacements.
    $splatFunctionArgs = @(
        "functionapp", "create",
        "--name", $FunctionAppName,
        "--resource-group", $ResourceGroup,
        "--flexconsumption-location", $functionLocation,
        "--runtime", "powershell",
        "--runtime-version", "7.6",
        "--instance-memory", "2048",
        "--maximum-instance-count", "1",
        "--storage-account", $StorageAccount,
        "--disable-app-insights", "true",
        "--assign-identity", "[system]",
        "--subscription", $SubscriptionId,
        "--output", "none"
    )
    az @splatFunctionArgs --only-show-errors
    Assert-FleetAz "complete Function operation"
}

$splatIdentityArgs = @(
    "functionapp", "identity", "show",
    "--name", $FunctionAppName,
    "--resource-group", $ResourceGroup,
    "--subscription", $SubscriptionId,
    "--query", "principalId",
    "--output", "tsv"
)
$principalId = az @splatIdentityArgs --only-show-errors
Assert-FleetAz "complete Identity operation"
if (-not $principalId) {
    throw "Function App $FunctionAppName has no system-assigned identity"
}
Write-Host "   identity principalId = $principalId"

Write-Host "== role assignments" -ForegroundColor Cyan
$vaultScope = "$rgScope/providers/Microsoft.KeyVault/vaults/$KeyVaultName"
$assignments = @(
    @{
        Principal = $principalId
        Type      = "ServicePrincipal"
        Role      = "ba92f5b4-2d11-453d-a403-e96b0029c9fe"
        Scope     = $lockScope
        Label     = "controller identity: Storage Blob Data Contributor on fleet-reconcile only"
    },
    @{
        Principal = $principalId
        Type      = "ServicePrincipal"
        Role      = $operatorRoleId
        Scope     = $rgScope
        Label     = "controller identity: dbatools-ci-operator on $ResourceGroup"
    },
    @{
        Principal = $principalId
        Type      = "ServicePrincipal"
        Role      = $keyVaultSecretsUserRoleId
        Scope     = $vaultScope
        Label     = "controller identity: Key Vault Secrets User on $KeyVaultName"
    },
    @{
        Principal = $principalId
        Type      = "ServicePrincipal"
        Role      = $costManagementReaderRoleId
        Scope     = $rgScope
        Label     = "controller identity: Cost Management Reader on $ResourceGroup"
    }
)

if ($fleetEnvironment.quotaReader) {
    $scope = "/subscriptions/$SubscriptionId"
    $roleName = "dbatools-ci-quota-reader"
    $action = "Microsoft.Compute/locations/usages/read"
    $role = az role definition list --subscription $SubscriptionId --scope $scope --name $roleName --query "[0]" --output json --only-show-errors | ConvertFrom-Json
    Assert-FleetAz "read quota role"
    if (-not $role) {
        $definition = @{
            Name             = $roleName
            Description      = "Read compute usage for runner capacity planning"
            Actions          = @($action)
            AssignableScopes = @($scope)
        }
        $role = $definition | ConvertTo-Json -Compress | az role definition create --subscription $SubscriptionId --role-definition "@-" --output json --only-show-errors | ConvertFrom-Json
        Assert-FleetAz "create quota role"
    }
    if (-not $role.name -or ($role.permissions.actions -join ",") -ne $action -or $role.permissions.dataActions) {
        throw "Unexpected permissions in quota role"
    }
    $assignments += @{
        Principal = $principalId
        Type      = "ServicePrincipal"
        Role      = $role.name
        Scope     = $scope
        Label     = "controller identity: subscription compute usage"
    }
}

# The vault is RBAC-authorized, and subscription Owner carries no data-plane rights, so
# the human who has to put the App private key in the vault needs an explicit grant.
#
# Graph is queried with a token minted for THIS subscription rather than through
# `az ad signed-in-user show`. That command follows the CLI's default subscription, and
# on a workstation whose default lives in another tenant it returns a guest object ID
# that this directory has never heard of -- the role assignment then fails with
# PrincipalNotFound naming an ID that looks perfectly valid.
$graphToken = az account get-access-token --subscription $SubscriptionId --resource "https://graph.microsoft.com" --query accessToken --output tsv --only-show-errors 2>$null
Assert-FleetAz "resolve directory access"
$signedInUserId = $null
if ($graphToken) {
    $splatGraph = @{
        Uri        = "https://graph.microsoft.com/v1.0/me?%24select=id"
        Headers    = @{ Authorization = "Bearer $graphToken" }
        TimeoutSec = 30
    }
    try {
        $signedInUserId = (Invoke-RestMethod @splatGraph -MaximumRedirection 0).id
    } catch {
        throw "Cannot resolve operator for the vault role"
    }
}
if ($signedInUserId) {
    $assignments += @{
        Principal = $signedInUserId
        Type      = "User"
        Role      = $keyVaultSecretsOfficerRoleId
        Scope     = $vaultScope
        Label     = "operator: Key Vault Secrets Officer on $KeyVaultName"
    }
} else {
    Write-Warning "could not resolve the signed-in user; grant yourself Key Vault Secrets Officer on $KeyVaultName before setting secrets"
}

foreach ($assignment in $assignments) {
    # Filtered client-side rather than with --assignee: that flag makes az resolve the
    # principal through Graph, which fails for a managed identity the CLI's default
    # tenant cannot see even though the assignment itself is pure ARM.
    $splatExistingArgs = @(
        "role", "assignment", "list",
        "--scope", $assignment.Scope,
        "--subscription", $SubscriptionId,
        "--query", "[].{principal:principalId,role:roleDefinitionId}",
        "--output", "tsv"
    )
    $existingRows = @(az @splatExistingArgs --fill-principal-name false --only-show-errors)
    Assert-FleetAz "read existing roles"
    $existing = @($existingRows | Where-Object { $PSItem -match [regex]::Escape($assignment.Principal) -and $PSItem -match [regex]::Escape($assignment.Role) })
    if ($existing) {
        Write-Host "   have $($assignment.Label)"
        continue
    }
    $splatAssignArgs = @(
        "role", "assignment", "create",
        "--assignee-object-id", $assignment.Principal,
        "--assignee-principal-type", $assignment.Type,
        "--role", $assignment.Role,
        "--scope", $assignment.Scope,
        "--subscription", $SubscriptionId,
        "--output", "none"
    )
    az @splatAssignArgs --only-show-errors
    if ($LASTEXITCODE -ne 0) {
        throw "role assignment failed -- $($assignment.Label)"
    }
    Write-Host "   added $($assignment.Label)"
}

Write-Host "== app settings" -ForegroundColor Cyan
# Deliberately no pool policy numbers here. Those live in controller/fleet-config.psd1,
# where the mirror tests can read them; an app setting of the same name overrides one at
# runtime and is the emergency lever, so setting any of them up front would quietly
# disconnect the committed file from the running fleet.
$settings = @(
    "REPO=$Repo",
    "RG=$ResourceGroup",
    "VMSS=$VmssName",
    "SUBSCRIPTION_ID=$SubscriptionId",
    "FLEET_QUEUE=$QueueName",
    "FLEET_LOCK_ACCOUNT=$StorageAccount",
    "APPLICATIONINSIGHTS_CONNECTION_STRING=$insightsConnection",
    # A reconcile pass runs for minutes. The HTTP webhook must still answer inside
    # GitHub's 10 second delivery timeout while one is running, so worker concurrency
    # stays above one even though the instance count does not.
    "PSWorkerInProcConcurrencyUpperBound=10"
)

# What the app already carries. `appsettings set` only touches the names it is given, so a
# rerun without -GitHubAppId leaves a previously wired ID in place -- and the safety tick
# below has to judge the app's real state, not just this invocation's parameters, or a
# routine rerun would switch off a tick that was working fine.
$splatExistingArgs = @(
    "functionapp", "config", "appsettings", "list",
    "--name", $FunctionAppName,
    "--resource-group", $ResourceGroup,
    "--subscription", $SubscriptionId,
    "--query", "[?name=='DRY_RUN' || name=='GITHUB_APP_ID' || name=='GITHUB_INSTALLATION_ID']",
    "--output", "json"
)
$existingJson = az @splatExistingArgs --only-show-errors 2>$null
if ($LASTEXITCODE -ne 0) {
    throw "Unable to verify current controller settings"
}
$existingSettings = @{ }
if ($existingJson) {
    foreach ($existing in ($existingJson | ConvertFrom-Json)) {
        $existingSettings[[string]$existing.name] = [string]$existing.value
    }
}

if (-not $existingJson) {
    throw "Unable to verify current controller settings"
}
if ($PSBoundParameters.ContainsKey("DryRun") -or -not $existingSettings.ContainsKey("DRY_RUN")) {
    $settings += "DRY_RUN=$DryRun"
}

if ($GitHubAppId) {
    $settings += "GITHUB_APP_ID=$GitHubAppId"
} else {
    $GitHubAppId = $existingSettings["GITHUB_APP_ID"]
}
if ($GitHubInstallationId) {
    $settings += "GITHUB_INSTALLATION_ID=$GitHubInstallationId"
} else {
    $GitHubInstallationId = $existingSettings["GITHUB_INSTALLATION_ID"]
}

# Key Vault references are wired only once the secrets exist. Pointing a reference at a
# missing secret leaves the literal @Microsoft.KeyVault(...) string in the environment,
# which fails HMAC validation silently rather than loudly.
$settingBySecret = @{
    "github-app-private-key" = "GITHUB_APP_PRIVATE_KEY"
    "github-webhook-secret"  = "GITHUB_WEBHOOK_SECRET"
}
$wiredSecrets = @()
foreach ($secretName in @("github-app-private-key", "github-webhook-secret")) {
    $splatSecretArgs = @(
        "keyvault", "secret", "show",
        "--vault-name", $KeyVaultName,
        "--name", $secretName,
        "--subscription", $SubscriptionId,
        "--query", "id",
        "--output", "tsv"
    )
    $secretId = az @splatSecretArgs --only-show-errors 2>&1
    if ($LASTEXITCODE -ne 0) {
        if ("$secretId" -notmatch "\bSecretNotFound\b") {
            throw "Could not check secret $secretName"
        }
        $secretId = $null
    } elseif (-not $secretId) {
        throw "Empty id for secret $secretName"
    }
    if (-not $secretId) {
        Write-Warning "secret $secretName is not in $KeyVaultName yet; $($settingBySecret[$secretName]) left unset. Rerun after the GitHub App exists."
        continue
    }
    # Version-less SecretUri so a rotated secret is picked up without a redeploy.
    $secretUri = $secretId -replace "/[^/]+$", ""
    $settings += "$($settingBySecret[$secretName])=@Microsoft.KeyVault(SecretUri=$secretUri/)"
    $wiredSecrets += $secretName
}

# The timer is the one trigger that fires without being asked, so it is the one that can
# poison the queue unattended: every five minutes it would enqueue a pass that fails
# initialization, burn its five dequeues and give up. The test is every credential
# Initialize-FleetContext demands, not just the two IDs -- an App ID with its private key
# still sitting outside Key Vault fails exactly the same way, which is how this gate read
# before. Re-running this script therefore always leaves the tick in the state the app
# can actually support.
$tickBlockers = @()
if (-not $GitHubAppId) {
    $tickBlockers += "GitHubAppId"
}
if (-not $GitHubInstallationId) {
    $tickBlockers += "GitHubInstallationId"
}
$tickBlockers += @($settingBySecret.Keys | Where-Object { $PSItem -notin $wiredSecrets } | Sort-Object)
if ($tickBlockers) {
    Write-Warning "safety tick stays disabled so it cannot poison the queue -- still missing: $($tickBlockers -join ", ")"
    $settings += "AzureWebJobs.SafetyTick.Disabled=1"
} else {
    $settings += "AzureWebJobs.SafetyTick.Disabled=0"
}

$primaryLabel = ((Import-PowerShellDataFile "$PSScriptRoot/controller/fleet-config.psd1").FLEETS -split "\s+")[0].Split("=")[1]
if ($fleetEnvironment.runnerLabel -ne $primaryLabel) {
    $settings += "RUNNER_LABEL=$($fleetEnvironment.runnerLabel)"
}
$overrides = @{
    FLEET_NAME           = $fleetEnvironment.fleetName
    DEMAND_POOLS         = $fleetEnvironment.demandPools
    QUOTA_FALLBACK_CORES = $fleetEnvironment.quotaFallbackCores
    QUOTA_CEILING_CORES  = $QuotaCeilingCores
}
foreach ($key in $overrides.Keys) {
    if ($overrides[$key] -or ($key -eq "QUOTA_CEILING_CORES" -and $PSBoundParameters.ContainsKey("QuotaCeilingCores"))) {
        $settings += "$key=$($overrides[$key])"
    }
}

# Historical file workaround, now handled by piping JSON on stdin.
# Handed to az in a file rather than on the command line. az is az.cmd on Windows, so
# every argument is re-parsed by cmd.exe, and a Key Vault reference contains parentheses,
# which cmd reads as grouping -- it rejects the whole line with "was unexpected at this
# time". Nothing caught it for two runs because the references only appear once the
# secrets exist, and the exit code was never read. Microsoft's own guidance for these
# commands is the same: use a file on Windows to avoid the escaping.
$settingsForFile = foreach ($setting in $settings) {
    # Split once: values carry their own = signs, in connection strings and SecretUris alike
    $settingParts = $setting -split "=", 2
    [pscustomobject]@{
        name  = $settingParts[0]
        value = $settingParts[1]
    }
}
$splatSettingsArgs = @(
    "functionapp", "config", "appsettings", "set",
    "--name", $FunctionAppName,
    "--resource-group", $ResourceGroup,
    "--subscription", $SubscriptionId,
    "--settings", "@-",
    "--output", "none"
)
ConvertTo-Json -InputObject @($settingsForFile) -Compress | az @splatSettingsArgs --only-show-errors 2>$null
Assert-FleetAz "write app settings"

$splatHostArgs = @(
    "functionapp", "show",
    "--name", $FunctionAppName,
    "--resource-group", $ResourceGroup,
    "--subscription", $SubscriptionId,
    # az 2.80 returns the ARM-shaped body for Flex apps, older builds flatten it
    "--query", "properties.defaultHostName || defaultHostName",
    "--output", "tsv"
)
$hostName = az @splatHostArgs --only-show-errors
Assert-FleetAz "complete Host operation"

Write-Host ""
Write-Host "== done" -ForegroundColor Green
Write-Host "Function App : https://$hostName"
Write-Host "Identity     : $principalId"
Write-Host "Key Vault    : $KeyVaultName"
Write-Host "Nudge queue  : $QueueName on $StorageAccount"
Write-Host ""
Write-Host "Next, verify settings before deploying to $Environment."
Write-Host "Register the secondary webhook only after dry-run verification."
