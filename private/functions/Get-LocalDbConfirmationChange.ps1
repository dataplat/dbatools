function Get-LocalDbConfirmationChange {
    # A confirmation prompt can wait for a long time. Compares the state of a LocalDB instance
    # read after the confirmation with the state that was confirmed, and describes the change
    # when the name now selects another instance than the one in the prompt: a shared name that
    # now points to an instance of another user, a removed instance, or one of another version.
    # Returns nothing when the instance can still be the confirmed one.
    param (
        [Parameter(Mandatory)]
        [object]$Confirmed,
        [Parameter(Mandatory)]
        [object]$Current
    )

    $instanceName = $Current.Name
    if ($Confirmed.Exists -and -not $Current.Exists) {
        return "LocalDB instance $instanceName was removed while waiting for confirmation."
    }
    if ($Current.Exists -and -not $Current.IsOwned) {
        return "LocalDB instance $instanceName belongs to $($Current.Owner) since the confirmation, not to $([System.Security.Principal.WindowsIdentity]::GetCurrent().Name)."
    }
    if ($Confirmed.IsSharedName -and -not [string]::Equals($Confirmed.PrivateName, $Current.PrivateName, [System.StringComparison]::OrdinalIgnoreCase)) {
        return "Shared LocalDB name $instanceName changed from $($Confirmed.PrivateName) to $($Current.PrivateName) while waiting for confirmation."
    }
    if ($Confirmed.Exists -and "$($Current.Version)" -ne "$($Confirmed.Version)") {
        return "LocalDB instance $instanceName changed from version $($Confirmed.Version) to $($Current.Version) while waiting for confirmation."
    }
}
