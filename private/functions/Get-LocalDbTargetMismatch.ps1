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
    $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    if ($Target.ReportComputer -and $Target.ReportComputer -ne $env:COMPUTERNAME) {
        "The piped report of LocalDB instance $instanceName was read on $($Target.ReportComputer), not on $($env:COMPUTERNAME). LocalDB instances can only be managed on their own computer."
    } elseif ($Target.ReportOwner -and $State.Exists -and $Target.ReportOwner -ne $State.Owner) {
        "The piped report describes LocalDB instance $instanceName of $($Target.ReportOwner), but $instanceName here belongs to $($State.Owner). Nothing was changed."
    } elseif ($Target.ReportOwner -and -not $State.Exists -and -not $State.IsSharedName -and $Target.ReportOwner -ne $currentUser) {
        "The piped report describes LocalDB instance $instanceName of $($Target.ReportOwner), but this session runs as $currentUser. Nothing was changed."
    }
}
