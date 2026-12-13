function Get-LocalDbInstanceState {
    # Reads one LocalDB instance through the native API and decides whether the current
    # Windows user owns it. A plain name always names an instance of the caller, while a
    # name in the shared namespace (.\Name) can belong to any user on the computer, even
    # when another user has an instance with the same private name.
    param (
        [Parameter(Mandatory)]
        [type]$Api,
        [Parameter(Mandatory)]
        [string]$Name
    )

    # LocalDB ignores everything after a null character, so such a name would select another
    # instance than the one shown in a confirmation prompt.
    if ($Name.IndexOf([char]0) -ge 0) {
        throw "The instance name contains a null character."
    }

    $info = $Api::GetInfo($Name)
    $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $isSharedName = $Name.StartsWith(".\")

    $owner = $null
    $ownerSid = $null
    if ($info.OwnerSid) {
        $ownerSid = $info.OwnerSid
        try {
            $sid = New-Object System.Security.Principal.SecurityIdentifier $info.OwnerSid
            $owner = $sid.Translate([System.Security.Principal.NTAccount]).Value
        } catch {
            $owner = $info.OwnerSid
        }
    } elseif (-not $isSharedName) {
        $owner = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        $ownerSid = $currentSid
    }

    $isOwned = $false
    if ($info.Exists) {
        if ($info.OwnerSid) {
            $isOwned = $info.OwnerSid -eq $currentSid
        } else {
            # Without an owner SID only the private namespace proves ownership.
            $isOwned = -not $isSharedName
        }
    }

    $version = $null
    if ($info.Exists) {
        $version = [version]"$($info.Major).$($info.Minor).$($info.Build).$($info.Revision)"
    }

    [PSCustomObject]@{
        Name         = $Name
        Exists       = [bool]$info.Exists
        IsSharedName = $isSharedName
        IsOwned      = $isOwned
        Owner        = $owner
        OwnerSid     = $ownerSid
        IsRunning    = [bool]$info.IsRunning
        SharedName   = $info.SharedName
        IsAutomatic  = [bool]$info.IsAutomatic
        Version      = $version
    }
}
