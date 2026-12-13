function Remove-DbaLocalDbInstance {
    <#
    .SYNOPSIS
        Removes SQL Server Express LocalDB instances of the current Windows user.

    .DESCRIPTION
        Deletes LocalDB instances that belong to the Windows user running the command. LocalDB
        removes the registration of the instance and its system databases (master, model, msdb
        and tempdb) under %LOCALAPPDATA%\Microsoft\Microsoft SQL Server Local DB\Instances\<Name>.

        User database files (.mdf, .ndf and .ldf) outside that folder are not deleted. They stay
        where they were created, by default in the profile folder of the owner (C:\Users\<user>),
        and are no longer attached to any instance. Files that were placed inside the instance
        folder can be deleted with it; LocalDB can also leave log files there. Before removing the instance, back up the databases you want
        to keep, or detach them and move any of their files that are stored in the instance folder
        to another folder. Detached files outside the instance folder can be attached to another
        instance later. Delete them yourself when you no longer need them.

        To guard against accidental removal, the command asks for confirmation and refuses to:
        - remove an instance through a shared name (.\Name), even one of the current user
        - remove an instance that is shared with other users, until its shared name is removed
          with SqlLocalDB.exe unshare "<Name>", which takes the private name of the instance
        - remove an instance that belongs to another Windows user
        - remove a running instance or the automatic instance (MSSQLLocalDB) without -Force

    .PARAMETER Name
        The private name of the instance to remove, such as ProjectTests.

    .PARAMETER InputObject
        Instances from the pipeline: reports of Get-DbaLocalDbInstance, or instance names. A report
        is only applied on the computer it was read on and to an instance of the owner it names,
        so a report of another Windows user never removes the current user's instance with the
        same name.

    .PARAMETER Force
        Stops a running instance with SHUTDOWN before removing it, and allows removing the
        automatic instance MSSQLLocalDB. LocalDB creates an empty automatic instance again the
        next time it is used, without the databases that were attached to the removed one.

    .PARAMETER WhatIf
        Shows what would happen if the command were to run. No actions are actually performed.

    .PARAMETER Confirm
        Prompts you for confirmation before executing any changing operations within the command.

    .PARAMETER EnableException
        Throws exceptions instead of writing warnings so that callers can handle failures
        with try and catch.

    .OUTPUTS
        PSCustomObject

        Returns one object for each instance removed.

        Properties:
        - ComputerName (String) - The local computer name
        - SqlInstance (String) - LocalDB connection name of the removed instance, such as (localdb)\ProjectTests
        - Name (String) - The name of the removed instance
        - Version (Version) - SQL Server engine version of the removed instance
        - Owner (String) - Windows account that owned the instance
        - OwnerSid (String) - Security identifier of the account that owned the instance
        - Status (String) - Removed

    .NOTES
        Tags: LocalDB, Instance
        Author: the dbatools team + Claude

        Website: https://dbatools.io
        Copyright: (c) 2026 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Remove-DbaLocalDbInstance

    .EXAMPLE
        PS C:\> Remove-DbaLocalDbInstance -Name "ProjectTests" -WhatIf

        Shows whether the instance ProjectTests would be removed, without removing it.

    .EXAMPLE
        PS C:\> Remove-DbaLocalDbInstance -Name "ProjectTests"

        Asks for confirmation and removes the stopped instance ProjectTests of the current user.

    .EXAMPLE
        PS C:\> Get-DbaLocalDbInstance -Name "ProjectTests" | Remove-DbaLocalDbInstance -Force -Confirm:$false

        Stops the instance ProjectTests if it is running and removes it without asking.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "High")]
    param (
        [ValidateNotNullOrEmpty()]
        [string[]]$Name,
        [Parameter(ValueFromPipeline)]
        [object[]]$InputObject,
        [switch]$Force,
        [switch]$EnableException
    )

    begin {
        # Instances come from -Name, or from -InputObject, given directly or through the pipeline.
        $hasInputObject = (Test-Bound -ParameterName InputObject) -or $PSCmdlet.MyInvocation.ExpectingInput
        if ((Test-Bound -ParameterName Name) -eq $hasInputObject) {
            Stop-Function -Message "Name the instances with -Name or pipe them from Get-DbaLocalDbInstance, not both and not neither."
            return
        }
        if (-not $script:isWindows) {
            Stop-Function -Message "Remove-DbaLocalDbInstance is only supported on Windows."
            return
        }

        try {
            $localDbApi = Initialize-LocalDbApi
        } catch {
            Stop-Function -Message "Could not load LocalDB. $($PSItem.Exception.Message)" -ErrorRecord $PSItem
            return
        }
    }

    process {
        if (Test-FunctionInterrupt) { return }

        foreach ($target in (ConvertTo-LocalDbTarget -Name $Name -InputObject $InputObject)) {
            if (-not $target.Name) {
                Stop-Function -Message "A piped object has no instance name." -Continue
            }
            # LocalDB ignores leading and trailing white space in instance names.
            $instanceName = $target.Name.Trim()
            if ($instanceName.StartsWith(".\")) {
                $splatSharedName = @{
                    Message  = "$instanceName is a shared name. Instances are removed by their owner through the private name, after the shared name has been removed."
                    Target   = $instanceName
                    Continue = $true
                }
                Stop-Function @splatSharedName
            }

            try {
                $state = Get-LocalDbInstanceState -Api $localDbApi -Name $instanceName
            } catch {
                $splatReadFailure = @{
                    Message     = "Could not read LocalDB instance $instanceName. $($PSItem.Exception.Message)"
                    ErrorRecord = $PSItem
                    Target      = $instanceName
                    Continue    = $true
                }
                Stop-Function @splatReadFailure
            }
            $mismatch = Get-LocalDbTargetMismatch -Target $target -State $state
            if ($mismatch) {
                $splatMismatch = @{
                    Message  = $mismatch
                    Target   = $instanceName
                    Continue = $true
                }
                Stop-Function @splatMismatch
            }

            # The first refusal that applies is reported.
            $refusal = Get-LocalDbRemovalRefusal -State $state -Force:$Force
            if ($refusal) {
                $splatRefusal = @{
                    Message  = $refusal
                    Target   = $instanceName
                    Continue = $true
                }
                Stop-Function @splatRefusal
            }

            try {
                $confirmedFileId = $localDbApi::GetMasterFileId($instanceName)
            } catch {
                $splatIdentityFailure = @{
                    Message     = "Could not identify master.mdf for LocalDB instance $instanceName. $($PSItem.Exception.Message)"
                    ErrorRecord = $PSItem
                    Target      = $instanceName
                    Continue    = $true
                }
                Stop-Function @splatIdentityFailure
            }
            $action = "Remove LocalDB instance and delete its system databases. Files stored in its instance folder can be deleted with it. Database files elsewhere stay on disk, detached"
            if ($state.IsRunning) {
                $action = "Stop and remove LocalDB instance and delete its system databases. Files stored in its instance folder can be deleted with it. Database files elsewhere stay on disk, detached"
            }
            if (-not $PSCmdlet.ShouldProcess($instanceName, $action)) {
                continue
            }

            # The confirmation prompt can wait for a long time, and the instance can be shared,
            # started or replaced meanwhile. Read it again and apply the same refusals before deleting.
            $confirmedState = $state
            try {
                $state = Get-LocalDbInstanceState -Api $localDbApi -Name $instanceName
            } catch {
                $splatRecheckFailure = @{
                    Message     = "Could not read LocalDB instance $instanceName. $($PSItem.Exception.Message)"
                    ErrorRecord = $PSItem
                    Target      = $instanceName
                    Continue    = $true
                }
                Stop-Function @splatRecheckFailure
            }
            $refusal = Get-LocalDbRemovalRefusal -State $state -Force:$Force
            # Only the owner can create an instance under its private name, so a replacement comes from
            # the same user. It is still not the instance that was confirmed when its version differs.
            if (-not $refusal -and "$($state.Version)" -ne "$($confirmedState.Version)") {
                $refusal = "LocalDB instance $instanceName changed from version $($confirmedState.Version) to $($state.Version) while waiting for confirmation. It was not removed."
            }
            # The confirmation did not mention a shutdown for an instance that was stopped then.
            if (-not $refusal -and $state.IsRunning -and -not $confirmedState.IsRunning) {
                $refusal = "LocalDB instance $instanceName was started while waiting for confirmation. It was not stopped or removed."
            }
            if ($refusal) {
                $splatLateRefusal = @{
                    Message  = $refusal
                    Target   = $instanceName
                    Continue = $true
                }
                Stop-Function @splatLateRefusal
            }

            try {
                if ($localDbApi::GetMasterFileId($instanceName) -ne $confirmedFileId) {
                    throw "It was replaced while waiting for confirmation and was not removed."
                }
                if ($state.IsRunning) {
                    if (-not $localDbApi::Stop($instanceName, 0, [uint32]60)) {
                        throw "It did not stop within 60 seconds, or LocalDB could not acquire its locks to stop it, and it was not removed. Stop it with Stop-DbaLocalDbInstance -NoWait or -Kill first."
                    }
                    # The shutdown can take up to a minute. Check sharing and ownership again before deleting.
                    $stoppedState = Get-LocalDbInstanceState -Api $localDbApi -Name $instanceName
                    $stoppedRefusal = Get-LocalDbRemovalRefusal -State $stoppedState -Force:$Force
                    if (-not $stoppedRefusal -and "$($stoppedState.Version)" -ne "$($confirmedState.Version)") {
                        $stoppedRefusal = "It changed from version $($confirmedState.Version) to $($stoppedState.Version) while it was stopped."
                    }
                    if ($stoppedRefusal) {
                        throw "$stoppedRefusal It was stopped, but not removed."
                    }
                    if ($localDbApi::GetMasterFileId($instanceName) -ne $confirmedFileId) {
                        throw "It was replaced during shutdown and was not removed."
                    }
                }
                $localDbApi::Delete($instanceName)
            } catch {
                $splatRemoveFailure = @{
                    Message     = "Could not remove LocalDB instance $instanceName. $($PSItem.Exception.Message)"
                    ErrorRecord = $PSItem
                    Target      = $instanceName
                    Continue    = $true
                }
                Stop-Function @splatRemoveFailure
            }

            [PSCustomObject]@{
                ComputerName = $env:COMPUTERNAME
                SqlInstance  = "(localdb)\$instanceName"
                Name         = $instanceName
                Version      = $state.Version
                Owner        = $state.Owner
                OwnerSid     = $state.OwnerSid
                Status       = "Removed"
            }
        }
    }
}
