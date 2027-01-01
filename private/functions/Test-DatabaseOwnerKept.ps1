function Test-DatabaseOwnerKept {
    <#
    .SYNOPSIS
        Internal function. Tests whether a copied or reattached database still has the owner it had before.

        What TRUSTWORTHY allows depends on the owner of the database. So it is only set again when the database did not
        get another owner, for example sa because the login does not exist on the instance. OwnerInfo is the result of Get-DatabaseOwnerInfo from before.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [object]$Server,
        [Parameter(Mandatory)]
        [string]$Database,
        [object]$OwnerInfo
    )

    $currentOwner = Get-DatabaseOwnerInfo -Server $Server -Database $Database
    if (-not $OwnerInfo -or -not $currentOwner) {
        return $false
    }
    # The owner was sa already, and sa can have another name on the other instance.
    if ($OwnerInfo.IsSa) {
        return $true
    }
    if (-not $OwnerInfo.Name -or -not $currentOwner.Name) {
        return $false
    }
    return ($Server.GetStringComparer().Compare($OwnerInfo.Name, $currentOwner.Name) -eq 0)
}