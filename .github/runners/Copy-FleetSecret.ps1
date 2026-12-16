#Requires -Version 7.0
param(
    [Parameter(Mandatory)]
    [string]$From,
    [Parameter(Mandatory)]
    [string]$To,
    [Parameter(Mandatory)]
    [ValidatePattern("^[a-zA-Z0-9-]{1,127}$")]
    [string]$Name,
    [switch]$Force
)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot/fleet-environment.ps1"
. "$PSScriptRoot/fleet-request.ps1"

$source = Get-FleetEnvironment -Name $From
$target = Get-FleetEnvironment -Name $To
if ($source.keyVault -eq $target.keyVault) {
    throw "Source and target must differ"
}
$splatSecret = @{
    Path  = $Name + "?api-version=7.4"
    Vault = $true
}
$role = "Key Vault Secrets Officer on the target"
try {
    if (-not $Force) {
        $existing = Invoke-FleetRequest @splatSecret -Fleet $target -AllowMissing
        if ($existing) {
            throw "Already exists"
        }
    }
    $role = "Key Vault Secrets User on the source"
    $secret = Invoke-FleetRequest @splatSecret -Fleet $source
    if (-not $secret.value) {
        throw "Missing value"
    }
    $role = "Key Vault Secrets Officer on the target"
    $body = @{ value = $secret.value }
    if ($secret.contentType) {
        $body.contentType = $secret.contentType
    }
    $written = Invoke-FleetRequest @splatSecret -Fleet $target -Method Put -Body $body
    if ($written.id -notmatch "/([a-f0-9]{32})$") {
        throw "Missing version"
    }
    "$Name $($Matches[1])"
} catch {
    if ($PSItem.Exception.Message -eq "Missing version") {
        throw "Write accepted for $Name but version could not be verified"
    }
    if ($PSItem.Exception.Message -eq "Already exists") {
        throw "Secret $Name already exists. Use -Force to replace it."
    }
    if ($PSItem.Exception.Message -eq "Fleet request failed (HTTP 403)") {
        throw "Copy failed (HTTP 403). Requires $role."
    }
    throw "Could not copy $Name"
}
