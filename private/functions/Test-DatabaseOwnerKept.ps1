function Test-DatabaseOwnerKept {
    <#
    .SYNOPSIS
        Internal function. Tests whether a copied or reattached database still has the owner it had before.

        What TRUSTWORTHY allows depends on the owner of the database. So it is only set again when the database did not
        get another owner, for example sa because the login does not exist on the instance. The SID decides: a login of the
        same name can be another one, and sa can have another name. OwnerInfo is the result of Get-DatabaseOwnerInfo from before.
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
    if (-not $OwnerInfo.Sid -or -not $currentOwner.Sid) {
        return $false
    }
    return $OwnerInfo.Sid -eq $currentOwner.Sid
}