function Get-LocalDbRemovalRefusal {
    # Returns why Remove-DbaLocalDbInstance must not remove an instance, or nothing when it may.
    # Remove-DbaLocalDbInstance asks before the confirmation prompt and again right before it
    # deletes, because the instance can be shared or started while the prompt waits.
    param (
        [Parameter(Mandatory)]
        [object]$State,
        [switch]$Force
    )

    $instanceName = $State.Name
    if (-not $State.Exists) {
        "LocalDB instance $instanceName does not exist for $([System.Security.Principal.WindowsIdentity]::GetCurrent().Name)."
    } elseif (-not $State.IsOwned) {
        "LocalDB instance $instanceName belongs to $($State.Owner). Only its owner can remove it."
    } elseif ($State.SharedName) {
        "LocalDB instance $instanceName is shared as .\$($State.SharedName) and other users may connect to it. Remove the shared name first with SqlLocalDB.exe unshare `"$($State.SharedName)`" in an elevated session."
    } elseif ($State.IsAutomatic -and -not $Force) {
        "$instanceName is the automatic LocalDB instance. Removing it detaches all of its databases. Use -Force to remove it."
    } elseif ($State.IsRunning -and -not $Force) {
        "LocalDB instance $instanceName is running. Stop it with Stop-DbaLocalDbInstance or use -Force."
    }
}
