function Get-LocalDbTargetMismatch {
    # Returns why a piped report must not be applied to the instance found under its name, or
    # nothing when it may. Two users can each have a private instance with the same name, and a
    # report can be serialized and piped in another session, so the name alone does not prove
    # that the local instance is the one the report describes.
    param (
        [Parameter(Mandatory)]
        [object]$Target,
        [Parameter(Mandatory)]
        [object]$State
    )

    $instanceName = $State.Name
    $currentIdentity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $reportAccount = $Target.ReportOwner
    $instanceAccount = $State.Owner
    $sessionAccount = $currentIdentity.Name

    # The SID identifies the account even when an account with the same name was created again.
    # Only objects without a SID fall back to the account name.
    $differsFromInstance = $false
    $differsFromSession = $false
    if ($Target.ReportOwnerSid) {
        # Account names can be equal while the SIDs differ, so the messages show both.
        $reportAccount = "$($Target.ReportOwner) ($($Target.ReportOwnerSid))".TrimStart()
        $instanceAccount = "$($State.Owner) ($($State.OwnerSid))"
        $sessionAccount = "$($currentIdentity.Name) ($($currentIdentity.User.Value))"
        $differsFromInstance = [bool]($State.OwnerSid -and $Target.ReportOwnerSid -ne $State.OwnerSid)
        $differsFromSession = $Target.ReportOwnerSid -ne $currentIdentity.User.Value
    } elseif ($Target.ReportOwner) {
        $differsFromInstance = [bool]($State.Owner -and $Target.ReportOwner -ne $State.Owner)
        $differsFromSession = $Target.ReportOwner -ne $currentIdentity.Name
    }

    if ($Target.ReportComputer -and $Target.ReportComputer -ne $env:COMPUTERNAME) {
        "The piped report of LocalDB instance $instanceName was read on $($Target.ReportComputer), not on $($env:COMPUTERNAME). LocalDB instances can only be managed on their own computer."
    } elseif ($State.Exists -and $differsFromInstance) {
        "The piped report describes LocalDB instance $instanceName of $reportAccount, but $instanceName here belongs to $instanceAccount. Nothing was changed."
    } elseif (-not $State.Exists -and -not $State.IsSharedName -and $differsFromSession) {
        "The piped report describes LocalDB instance $instanceName of $reportAccount, but this session runs as $sessionAccount. Nothing was changed."
    }
}
