#Requires -Version 7.0
param(
    [Parameter(Mandatory)]
    [string]$Environment,
    [switch]$SecretOnly,
    [switch]$Rotate
)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot/fleet-environment.ps1"
. "$PSScriptRoot/fleet-request.ps1"

function New-HookValue {
    $bytes = New-Object -TypeName byte[] -ArgumentList 32
    [Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
    [BitConverter]::ToString($bytes).Replace("-", "").ToLowerInvariant()
}

function Get-HookId {
    $filter = ".[] | select(.config.url | startswith(""https://$hostname/"")) | .id"
    $ids = @(gh api ($hooks + "?per_page=100") --paginate --jq $filter 2>$null)
    if ($LASTEXITCODE -ne 0 -or $ids.Count -gt 1 -or ($ids.Count -and $ids[0] -notmatch "^[0-9]+$")) {
        throw "Hook lookup failed"
    }
    $ids[0]
}

try {
    $target = Get-FleetEnvironment -Name $Environment
    if ($target.Name -notin @("msdn", "partner") -or ($SecretOnly -and $Rotate)) {
        throw "Invalid target"
    }
    $splatVault = @{
        Fleet = $target
        Vault = $true
        Path  = "github-webhook-secret?api-version=7.4"
    }
    $secret = Invoke-FleetRequest @splatVault -AllowMissing
    if ($Rotate -or -not $secret) {
        $secret = Invoke-FleetRequest @splatVault -Method Put -Body @{ value = New-HookValue }
    }
    if (-not $secret.value) {
        throw "Missing webhook secret"
    }
    if ($SecretOnly) {
        return
    }

    $site = "Microsoft.Web/sites/$($target.functionApp)"
    $api = "?api-version=2024-11-01"
    $hostname = (Invoke-FleetRequest -Fleet $target -Path "$site$api").properties.defaultHostName
    if ($hostname -notmatch "^[a-z0-9.-]+\.azurewebsites\.net$") {
        throw "Missing host"
    }
    $hooks = "repos/dataplat/dbatools/hooks"
    $id = Get-HookId
    $function = "$site/functions/GithubWebhook"
    $keyName = "github-repo-hook"
    $key = $null
    if (-not $Rotate) {
        # az.cmd removes quotes from JMESPath identifiers containing hyphens.
        $key = (ConvertTo-Json -InputObject $keyName -Compress) | az functionapp function keys list --subscription $target.subscriptionId --resource-group $target.resourceGroup --name $target.functionApp --function-name GithubWebhook --query "@-" --output tsv --only-show-errors 2>$null
        if ($LASTEXITCODE -ne 0) {
            throw "Key lookup failed"
        }
    }
    if (-not $key) {
        $key = New-HookValue
        $splatKey = @{
            Fleet  = $target
            Path   = "$function/keys/$keyName$api"
            Method = "Put"
            Body   = @{ properties = @{ name = $keyName; value = $key } }
        }
        $stored = Invoke-FleetRequest @splatKey
        if ($stored.properties) {
            $stored = $stored.properties
        }
        if ($stored.value -cne $key) {
            throw "Key write was not confirmed"
        }
        $key = $stored.value
    }
    $uri = New-Object -TypeName System.UriBuilder -ArgumentList "https://$hostname/api/github-webhook"
    $uri.Query = "code=" + [uri]::EscapeDataString($key)
    $payload = @{
        name   = "web"
        active = $true
        events = @("push", "workflow_job", "workflow_run")
        config = @{
            url          = $uri.Uri.AbsoluteUri
            content_type = "json"
            secret       = $secret.value
        }
    }
    $method = "POST"
    $endpoint = $hooks
    if ($id) {
        $method = "PATCH"
        $endpoint = "$hooks/$id"
    }
    $failure = $payload | ConvertTo-Json -Depth 5 -Compress | gh api $endpoint --method $method --input - --silent 2>&1
    if ($LASTEXITCODE -ne 0) {
        if ("$failure" -match "HTTP ([0-9]{3})") {
            throw "Fleet request failed (HTTP $($Matches[1]))"
        }
        throw "Hook write failed"
    }
    if ($Rotate) {
        $splatRestart = @{
            Fleet  = $target
            Path   = "$site/restart$api"
            Method = "Post"
        }
        $null = Invoke-FleetRequest @splatRestart
    }
    $id = Get-HookId
    if (-not $id) {
        throw "Hook missing"
    }
    $id
} catch {
    $status = 0
    if ($PSItem.Exception.Message -match "^Fleet request failed \(HTTP ([0-9]{3})\)$") {
        $status = $Matches[1]
    }
    throw "Webhook registration failed (HTTP $status)"
}
