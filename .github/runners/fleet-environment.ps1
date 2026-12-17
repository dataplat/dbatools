function Get-FleetEnvironment {
    param(
        [Parameter(Mandatory)]
        [string]$Name,
        [string]$Path = "$PSScriptRoot/azure-environments.json"
    )

    $entries = (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json).environments
    $names = $entries.PSObject.Properties.Name
    if ($Name -notin $names) {
        throw "Unknown fleet '$Name'. Choose from $($names -join ", ")"
    }
    $entry = $entries.$Name
    if ($Name -eq "partner") {
        $subscription = $env:AZURE_SUBSCRIPTION_ID_PARTNER
        $group = $env:CI_AZURE_RG_PARTNER
        if (-not $subscription -or $group -notmatch "^[a-z0-9_-]{1,90}$") {
            throw "Missing partner subscription or invalid resource group"
        }
        $bytes = [Text.Encoding]::UTF8.GetBytes($subscription.ToLowerInvariant())
        $hash = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace("-", "")
        if ($entry.subscriptionId -ne "sha256:$hash") {
            throw "Wrong partner subscription"
        }
        $entry.subscriptionId = $subscription
        $entry.resourceGroup = $group
        $entry.galleryResourceGroup = $group
    }
    $entry | Add-Member -NotePropertyName Name -NotePropertyValue $Name
    $entry
}

function Assert-FleetAz {
    param([string]$Action)
    if ($LASTEXITCODE -ne 0) {
        throw "Azure CLI failed to $Action (exit $LASTEXITCODE)"
    }
}

# Only a recognized service error means absence. An empty successful lookup of
# a required id, or a failure to authorize the lookup, cannot authorize a create.
function Get-FleetResourceId {
    param([string]$SubscriptionId, [string[]]$Command)
    $response = az @Command --subscription $SubscriptionId --query id --output tsv --only-show-errors 2>&1
    if ($LASTEXITCODE -ne 0) {
        if ("$response" -match "\b(ResourceNotFound(Error)?|ResourceGroupNotFound|ParentResourceNotFound|VaultNotFound|GalleryImageNotFound)\b") {
            return
        }
        throw "Could not check $($Command[0]) in $SubscriptionId"
    }
    if (-not $response) {
        throw "Missing resource id in $($Command[0]) response"
    }
    $response
}

function Get-FleetOperatorRole {
    param([string]$SubscriptionId, [string]$Scope)
    $role = az role definition list --subscription $SubscriptionId --scope $Scope --name dbatools-ci-operator --query "[0].name" --output tsv --only-show-errors
    Assert-FleetAz "read dbatools-ci-operator"
    if (-not $role) {
        throw "Missing dbatools-ci-operator, run infra.ps1 first"
    }
    $role
}

function Grant-FleetRole {
    param([string]$SubscriptionId, [string]$Scope, [string]$Principal, [string]$Role)
    if (-not $Principal -or -not $Role) {
        throw "Missing principal or role"
    }
    $rows = az role assignment list --subscription $SubscriptionId --scope $Scope --fill-principal-name false --output json --only-show-errors
    Assert-FleetAz "list role assignments"
    if ($rows | ConvertFrom-Json | Where-Object {
            $PSItem.scope -eq $Scope -and $PSItem.principalId -eq $Principal -and $PSItem.roleDefinitionId -like "*/$Role"
        }) {
        return
    }
    $splatGrant = @(
        "role", "assignment", "create",
        "--subscription", $SubscriptionId,
        "--scope", $Scope,
        "--role", $Role,
        "--assignee-object-id", $Principal,
        "--assignee-principal-type", "ServicePrincipal",
        "--only-show-errors", "--output", "none"
    )
    az @splatGrant
    Assert-FleetAz "grant role $Role"
}
