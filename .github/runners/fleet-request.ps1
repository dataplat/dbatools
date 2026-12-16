# Keep bodies and bearer tokens inside this PowerShell process. Do not follow
# redirects or surface exception details, which may contain a request body.
function Invoke-FleetRequest {
    param(
        [Parameter(Mandatory)]
        $Fleet,
        [Parameter(Mandatory)]
        [string]$Path,
        [string]$Method = "Get",
        $Body,
        [switch]$Vault,
        [switch]$AllowMissing,
        [switch]$Text
    )

    $status = 0
    try {
        $resource = "https://management.azure.com/"
        $root = "https://management.azure.com/subscriptions/$($Fleet.subscriptionId)/resourceGroups/$($Fleet.resourceGroup)/providers"
        if ($Vault) {
            $resource = "https://vault.azure.net"
            if ($Fleet.keyVault -notmatch "^[a-z][a-z0-9-]{2,23}$") {
                throw "Invalid vault"
            }
            $root = "https://$($Fleet.keyVault).vault.azure.net/secrets"
        }
        $token = az account get-access-token --subscription $Fleet.subscriptionId --resource $resource --query accessToken --output tsv --only-show-errors 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $token) {
            throw "Token unavailable"
        }
        $splatRequest = @{
            Uri                = "$root/$Path"
            Method             = $Method
            Headers            = @{ Authorization = "Bearer $token" }
            MaximumRedirection = 0
            TimeoutSec         = 90
            SkipHttpErrorCheck = $true
            ErrorAction        = "Stop"
            Verbose            = $false
            Debug              = $false
        }
        if ($null -ne $Body) {
            if ($Text) {
                $splatRequest.ContentType = "text/powershell"
                $splatRequest.Body = [Text.Encoding]::UTF8.GetBytes($Body)
            } else {
                $splatRequest.ContentType = "application/json"
                $splatRequest.Body = ConvertTo-Json -InputObject $Body -Depth 15 -Compress
            }
        }
        $response = Invoke-WebRequest @splatRequest
        $status = [int]$response.StatusCode
        if ($status -eq 404 -and $AllowMissing) {
            $problem = $response.Content | ConvertFrom-Json
            $code = $problem.error.code
            # The Automation schedule endpoint returns a top-level code on first provision.
            if (-not $Vault -and $Method -eq "Get" -and $Path -like "Microsoft.Automation/automationAccounts/*/schedules/*" -and -not $problem.error -and $problem.code -eq "NotFound") {
                return
            }
            if (($Vault -and $code -eq "SecretNotFound") -or (-not $Vault -and $code -in @("ResourceNotFound", "NotFound"))) {
                return
            }
        }
        if ($status -lt 200 -or $status -ge 300) {
            throw "Request rejected"
        }
        if ($response.Content -and -not $Text) {
            $response.Content | ConvertFrom-Json -ErrorAction Stop
        }
    } catch {
        throw "Fleet request failed (HTTP $status)"
    }
}
