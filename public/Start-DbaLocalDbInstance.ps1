function Start-DbaLocalDbInstance {
    <#
    .SYNOPSIS
        Starts SQL Server Express LocalDB instances of the current Windows user.

    .DESCRIPTION
        Starts LocalDB instances that belong to the Windows user running the command. The engine
        runs as a process of that user, not as a Windows service, and listens on a named pipe
        that changes with every start. An instance that is already running is reported unchanged.
        Starting the automatic instance (MSSQLLocalDB, or v11.0 for LocalDB 2012) creates it first
        if the user has none yet.

        A shared name (.\Name) that belongs to another Windows user is never started, even when
        the current user has a private instance with the same name. Only its owner can start it.

    .PARAMETER Name
        The name of the instance to start, such as ProjectTests or MSSQLLocalDB.

    .PARAMETER InputObject
        Instances from the pipeline: reports of Get-DbaLocalDbInstance, or instance names. A report
        is only applied on the computer it was read on and to an instance of the owner it names,
        so a report of another Windows user never starts the current user's instance with the
        same name.

    .PARAMETER WhatIf
        Shows what would happen if the command were to run. No actions are actually performed.

    .PARAMETER Confirm
        Prompts you for confirmation before executing any changing operations within the command.

    .PARAMETER EnableException
        Throws exceptions instead of writing warnings so that callers can handle failures
        with try and catch.

    .OUTPUTS
        Dataplat.Dbatools.Discovery.DbaInstanceReport

        Returns the LocalDB instance report of Get-DbaLocalDbInstance for each instance, read
        after the start. For an owned shared name, the report identifies the private instance
        that the shared name resolved to.

        Default display properties:
        - SqlInstance (String) - LocalDB connection name, such as (localdb)\ProjectTests
        - State (String) - Running
        - Version (Version) - SQL Server engine version
        - Owner (String) - Windows account that owns the instance
        - SharedName (String) - Shared alias, if any

        The additional properties, including NamedPipe, are described in Get-DbaLocalDbInstance.

    .NOTES
        Tags: LocalDB, Instance
        Author: the dbatools team + Claude

        Website: https://dbatools.io
        Copyright: (c) 2026 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Start-DbaLocalDbInstance

    .EXAMPLE
        PS C:\> Start-DbaLocalDbInstance -Name "ProjectTests"

        Starts the instance ProjectTests of the current user.

    .EXAMPLE
        PS C:\> Get-DbaLocalDbInstance -Name "ProjectTests" | Start-DbaLocalDbInstance | Connect-DbaInstance

        Starts the instance ProjectTests and connects to it.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "Low")]
    param (
        [ValidateNotNullOrEmpty()]
        [string[]]$Name,
        [Parameter(ValueFromPipeline)]
        [object[]]$InputObject,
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
            Stop-Function -Message "Start-DbaLocalDbInstance is only supported on Windows."
            return
        }

        try {
            $localDbApi = Initialize-LocalDbApi
            $installedMajors = @(Get-LocalDbInstalledVersion | Where-Object IsValid | ForEach-Object { $PSItem.Version.Major })
        } catch {
            Stop-Function -Message "Could not load LocalDB. $($PSItem.Exception.Message)" -ErrorRecord $PSItem
            return
        }

        # LocalDB 2012 (11.0) names its automatic instance v11.0, later versions MSSQLLocalDB.
        $automaticNames = @()
        if ($installedMajors | Where-Object { $PSItem -ge 12 }) {
            $automaticNames += "MSSQLLocalDB"
        }
        if ($installedMajors -contains 11) {
            $automaticNames += "v11.0"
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
            # LocalDB creates the automatic instance of the current user on its first start.
            $isAutomaticName = $instanceName -in $automaticNames
            if (-not $state.Exists -and -not $isAutomaticName) {
                $splatMissing = @{
                    Message  = "LocalDB instance $instanceName does not exist for $([System.Security.Principal.WindowsIdentity]::GetCurrent().Name)."
                    Target   = $instanceName
                    Continue = $true
                }
                Stop-Function @splatMissing
            }
            if ($state.Exists -and -not $state.IsOwned) {
                $splatNotOwned = @{
                    Message  = "LocalDB instance $instanceName belongs to $($state.Owner). Only its owner can start it."
                    Target   = $instanceName
                    Continue = $true
                }
                Stop-Function @splatNotOwned
            }

            if ($state.IsRunning) {
                Write-Message -Level Verbose -Message "LocalDB instance $instanceName is already running."
            } else {
                $confirmationTarget = $instanceName
                if ($state.IsSharedName) {
                    $confirmationTarget = "$instanceName ($($state.PrivateName))"
                }
                if (-not $PSCmdlet.ShouldProcess($confirmationTarget, "Start LocalDB instance")) {
                    continue
                }
                # The confirmation prompt can wait for a long time, and a shared name can point to
                # another instance meanwhile. Read the instance again before starting it.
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
                $change = Get-LocalDbConfirmationChange -Confirmed $confirmedState -Current $state
                if ($change) {
                    $splatChanged = @{
                        Message  = "$change It was not started."
                        Target   = $instanceName
                        Continue = $true
                    }
                    Stop-Function @splatChanged
                }
                try {
                    $null = $localDbApi::Start($confirmedState.PrivateName)
                } catch {
                    $splatStartFailure = @{
                        Message     = "Could not start LocalDB instance $instanceName. $($PSItem.Exception.Message)"
                        ErrorRecord = $PSItem
                        Target      = $instanceName
                        Continue    = $true
                    }
                    Stop-Function @splatStartFailure
                }
            }

            Get-DbaLocalDbInstance -Name $state.PrivateName -EnableException:$EnableException
        }
    }
}
