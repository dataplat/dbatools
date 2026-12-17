#Requires -Version 7.0
<#
.SYNOPSIS
    Packages and deploys the fleet controller Function App.

.DESCRIPTION
    Stages controller/ into a ready-to-run .zip and pushes it with one deploy, which is
    the only deployment technology a Flex Consumption plan supports.

    Staging is not a straight copy. runner-policy.ps1, bootstrap-runner.ps1 and
    fleet-config.psd1 live at .github/runners/ in the repo, where the mirror tests and
    runner-scale-up.yml expect them, but FleetCore resolves all three from its own
    $PSScriptRoot. They are copied into Modules/FleetCore/ here so the module stays
    self-contained at runtime and the repo keeps one copy of each file.

.PARAMETER DryRun
    Sets the DRY_RUN app setting as part of the deployment. Left alone when not passed,
    so a routine redeploy cannot silently arm a shadowing controller.

.PARAMETER ShowWebhookUrl
    Prints the webhook URL, function key and all, for pasting into the GitHub App. The key
    is a credential, so a routine deploy does not print it.

.EXAMPLE
    PS C:\> ./deploy-controller.ps1

    Packages and deploys, leaving DRY_RUN as it is.

.EXAMPLE
    PS C:\> ./deploy-controller.ps1 -DryRun false

    Deploys and takes the controller live.

.EXAMPLE
    PS C:\> ./deploy-controller.ps1 -ShowWebhookUrl

    Deploys and prints the URL the GitHub App should post to.

.NOTES
    Author: the dbatools team + Claude
#>
[CmdletBinding()]
param(
    [string]$SubscriptionId = "fda988ac-f308-440e-ad06-ad1c3f026218",
    [string]$ResourceGroup = "dbatools-ci",
    [string]$FunctionAppName = "dbatools-fleet-controller",
    [ValidateSet("true", "false")]
    [string]$DryRun,
    [switch]$ShowWebhookUrl,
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
if (-not $PSBoundParameters.ContainsKey("FunctionAppName")) {
    $FunctionAppName = $fleetEnvironment.functionApp
}

$runnerRoot = $PSScriptRoot
$controllerRoot = Join-Path -Path $runnerRoot -ChildPath "controller"
if (-not (Test-Path -Path $controllerRoot)) {
    throw "No controller directory beside this script at $controllerRoot"
}

# An explicit dry run disarms the controller even if lease setup is broken.
if ($DryRun -ne "true") {
    # Check before changing DRY_RUN or publishing a package that requires the
    # lease. An app setting alone does not establish access to the container.
    $splatLockArgs = @(
        "functionapp", "config", "appsettings", "list",
        "--subscription", $SubscriptionId, "--resource-group", $ResourceGroup,
        "--name", $FunctionAppName, "--only-show-errors", "--output", "tsv",
        "--query", "[?name=='FLEET_LOCK_ACCOUNT'].value | [0]"
    )
    $lockAccount = az @splatLockArgs
    if ($LASTEXITCODE -ne 0 -or -not $lockAccount -or $lockAccount -cnotmatch "^[a-z0-9]{3,24}$") {
        throw "Provision FLEET_LOCK_ACCOUNT with controller-infra.ps1 before deployment."
    }
    $lockScope = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.Storage/storageAccounts/$lockAccount/blobServices/default/containers/fleet-reconcile"
    $lockUri = "https://management.azure.com$lockScope" + "?api-version=2023-05-01"
    $container = az rest --subscription $SubscriptionId --method get --uri $lockUri --query id --output tsv --only-show-errors
    if ($LASTEXITCODE -ne 0 -or $container -ne $lockScope) {
        throw "Cannot verify the fleet-reconcile container. Deployment stopped."
    }
    $splatIdentity = @(
        "functionapp", "identity", "show", "--subscription", $SubscriptionId,
        "--resource-group", $ResourceGroup, "--name", $FunctionAppName,
        "--query", "principalId", "--output", "tsv", "--only-show-errors"
    )
    $principal = az @splatIdentity
    if ($LASTEXITCODE -ne 0 -or -not $principal) {
        throw "Cannot verify the Function identity. Deployment stopped."
    }
    $splatGrants = @(
        "role", "assignment", "list", "--subscription", $SubscriptionId,
        "--scope", $lockScope, "--query", "[].{principal:principalId,role:roleDefinitionId,scope:scope}",
        "--output", "json", "--only-show-errors"
    )
    $grants = az @splatGrants
    $roleId = "ba92f5b4-2d11-453d-a403-e96b0029c9fe"
    if ($LASTEXITCODE -ne 0 -or -not ($grants | ConvertFrom-Json | Where-Object {
                $PSItem.principal -eq $principal -and $PSItem.scope -eq $lockScope -and $PSItem.role -like "*/$roleId"
            })) {
        throw "Cannot verify the controller's container-scoped lease role. Deployment stopped."
    }
}

# Unique per run rather than a fixed name in the shared temp directory. A predictable path
# that this script then deletes -Recurse -Force is one a concurrent deploy clobbers halfway
# through, and one anyone on the box can pre-create as a link pointing somewhere else.
$runId = [System.Guid]::NewGuid().ToString("N")
$staging = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "dbatools-fleet-controller-$runId"
$zipPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "dbatools-fleet-controller-$runId.zip"
$null = New-Item -Path $staging -ItemType Directory

try {
    $build = git -C $runnerRoot rev-parse HEAD
    if ($LASTEXITCODE -ne 0 -or -not $build) {
        throw "Cannot identify controller commit"
    }
    $changes = git -C $runnerRoot status --porcelain -- .
    if ($LASTEXITCODE -ne 0) {
        throw "Cannot check runner tree"
    }
    if ($changes) {
        $build += "+dirty"
    }
    Set-Content -LiteralPath (Join-Path -Path $staging -ChildPath "build.txt") -Value $build

    $expected = @(
        "build.txt",
        "host.json",
        "profile.ps1",
        "GithubWebhook/function.json",
        "GithubWebhook/run.ps1",
        "ReconcileQueue/function.json",
        "ReconcileQueue/run.ps1",
        "SafetyTick/function.json",
        "SafetyTick/run.ps1",
        "RunnerVersionCheck/function.json",
        "RunnerVersionCheck/run.ps1",
        "SpendReport/function.json",
        "SpendReport/run.ps1",
        "Modules/GitHubAppAuth/GitHubAppAuth.psm1",
        "Modules/FleetCore/FleetCore.psm1",
        "Modules/FleetCore/reconcile-lease.ps1",
        "Modules/FleetCore/fleet-config.psd1",
        "Modules/FleetCore/Get-AzureEnvironmentChoice.ps1",
        "Modules/FleetCore/azure-environments.json",
        "Modules/FleetCore/runner-policy.ps1",
        "Modules/FleetCore/bootstrap-runner.ps1"
    )
    foreach ($relative in $expected) {
        if ($relative -eq "build.txt") {
            continue
        }
        $source = switch ($relative) {
            "Modules/FleetCore/fleet-config.psd1" { Join-Path $controllerRoot "fleet-config.psd1" }
            "Modules/FleetCore/bootstrap-runner.ps1" { Join-Path $runnerRoot "bootstrap-runner.ps1" }
            "Modules/FleetCore/Get-AzureEnvironmentChoice.ps1" { Join-Path $runnerRoot "Get-AzureEnvironmentChoice.ps1" }
            "Modules/FleetCore/azure-environments.json" { Join-Path $runnerRoot "azure-environments.json" }
            "Modules/FleetCore/runner-policy.ps1" { Join-Path $runnerRoot "runner-policy.ps1" }
            default { Join-Path $controllerRoot $relative }
        }
        $destination = Join-Path $staging $relative
        $splatDirectory = @{
            Path     = Split-Path $destination
            ItemType = "Directory"
            Force    = $true
        }
        $null = New-Item @splatDirectory
        Copy-Item -LiteralPath $source -Destination $destination
    }
    foreach ($file in Get-ChildItem -LiteralPath $staging -File -Recurse -Force) {
        if ([IO.Path]::GetRelativePath($staging, $file.FullName).Replace("\", "/") -cnotin $expected) {
            throw "Unexpected file in controller package"
        }
    }
    $missing = @($expected | Where-Object { -not (Test-Path -Path (Join-Path -Path $staging -ChildPath $PSItem)) })
    if ($missing) {
        throw "Package is incomplete: $($missing -join ", ")"
    }

    # Not Compress-Archive: it has written Windows path separators into entry names, and a
    # Linux Functions host then unpacks the whole tree as flat files with backslashes in
    # their names. ZipFile always writes forward slashes.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory($staging, $zipPath)
    Write-Host "packaged $([math]::Round((Get-Item -Path $zipPath).Length / 1KB)) KB from $staging"

    if ($PSBoundParameters.ContainsKey("DryRun")) {
        $splatDryRun = @(
            "functionapp", "config", "appsettings", "set",
            "--subscription", $SubscriptionId,
            "--resource-group", $ResourceGroup,
            "--name", $FunctionAppName,
            "--settings", "DRY_RUN=$DryRun",
            "--only-show-errors", "--output", "none"
        )
        az @splatDryRun
        if ($LASTEXITCODE -ne 0) {
            throw "failed to set DRY_RUN=$DryRun"
        }
        Write-Host "DRY_RUN=$DryRun"
    }

    $splatDeploy = @(
        "functionapp", "deployment", "source", "config-zip",
        "--subscription", $SubscriptionId,
        "--resource-group", $ResourceGroup,
        "--name", $FunctionAppName,
        "--src", $zipPath,
        "--only-show-errors", "--output", "none"
    )
    az @splatDeploy
    if ($LASTEXITCODE -ne 0) {
        throw "one deploy failed for $FunctionAppName"
    }
    Write-Host "deployed $FunctionAppName"
} finally {
    Remove-Item -Path $staging -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path $zipPath -Force -ErrorAction SilentlyContinue
}

# The function key is a credential: anyone holding it can post to the webhook. Printed only
# when asked for, so it does not land in the scrollback of every routine redeploy.
if (-not $ShowWebhookUrl) {
    Write-Host "Webhook URL not printed. Rerun with -ShowWebhookUrl when you need it."
    return
}

$splatHostName = @(
    "functionapp", "show",
    "--subscription", $SubscriptionId,
    "--resource-group", $ResourceGroup,
    "--name", $FunctionAppName,
    "--query", "properties.defaultHostName || defaultHostName",
    "--output", "tsv", "--only-show-errors"
)
$hostName = az @splatHostName
Assert-FleetAz "read function hostname"

# Trigger sync is asynchronous, so the webhook function may not be listed for a few
# seconds after the deploy returns.
$webhookKey = $null
foreach ($attempt in 1..6) {
    $splatKey = @(
        "functionapp", "function", "keys", "list",
        "--subscription", $SubscriptionId,
        "--resource-group", $ResourceGroup,
        "--name", $FunctionAppName,
        "--function-name", "GithubWebhook",
        "--query", "default",
        "--output", "tsv", "--only-show-errors"
    )
    $webhookKey = az @splatKey 2>$null
    if ($LASTEXITCODE -eq 0 -and $webhookKey) {
        break
    }
    Start-Sleep -Seconds 10
}

if ($webhookKey) {
    Write-Host ""
    Write-Host "Webhook URL for the GitHub App:"
    Write-Host "  https://$hostName/api/github-webhook?code=$webhookKey"
} else {
    Write-Warning "The GithubWebhook function is not listed yet. Once it is, read its URL with: az functionapp function keys list --subscription $SubscriptionId --resource-group $ResourceGroup --name $FunctionAppName --function-name GithubWebhook --query default --output tsv"
}
