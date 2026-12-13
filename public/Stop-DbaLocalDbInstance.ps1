function Stop-DbaLocalDbInstance {
    <#
    .SYNOPSIS
        Stops SQL Server Express LocalDB instances of the current Windows user.

    .DESCRIPTION
        Stops LocalDB instances that belong to the Windows user running the command. By default,
        LocalDB shuts the engine down with SHUTDOWN, which waits for running statements and
        checkpoints every database. An instance that is already stopped is reported unchanged.

        A shared name (.\Name) that belongs to another Windows user is never stopped, even when
        the current user has a private instance with the same name. Only its owner can stop it.

    .PARAMETER Name
        The name of the instance to stop, such as ProjectTests or MSSQLLocalDB. Accepts the
        output of Get-DbaLocalDbInstance from the pipeline.

    .PARAMETER Timeout
        The number of seconds to wait for the instance to stop. Defaults to 60. With 0, LocalDB
        starts the shutdown and returns without waiting, so the instance can still be reported
        as running.

    .PARAMETER NoWait
        Shuts the engine down with SHUTDOWN WITH NOWAIT: running transactions are rolled back
        without checkpointing the databases, so the next start takes longer to recover them.

    .PARAMETER Kill
        Terminates the engine process without contacting it. Use it only when the instance does
        not respond. Takes precedence over NoWait.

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
        after the stop.

        Default display properties:
        - SqlInstance (String) - LocalDB connection name, such as (localdb)\ProjectTests
        - State (String) - Stopped, or Running when -Timeout 0 returned before the engine stopped
        - Version (Version) - SQL Server engine version
        - Owner (String) - Windows account that owns the instance
        - SharedName (String) - Shared alias, if any

        The additional properties are described in Get-DbaLocalDbInstance.

    .NOTES
        Tags: LocalDB, Instance
        Author: the dbatools team + Claude

        Website: https://dbatools.io
        Copyright: (c) 2026 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Stop-DbaLocalDbInstance

    .EXAMPLE
        PS C:\> Stop-DbaLocalDbInstance -Name "ProjectTests"

        Stops the instance ProjectTests of the current user.

    .EXAMPLE
        PS C:\> Get-DbaLocalDbInstance | Where-Object State -eq "Running" | Stop-DbaLocalDbInstance

        Stops every running LocalDB instance of the current user. Running shared names of other
        users are reported with a warning and left running.

    .EXAMPLE
        PS C:\> Stop-DbaLocalDbInstance -Name "ProjectTests" -Kill

        Terminates the engine process of ProjectTests when it does not respond to a shutdown.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "Medium")]
    param (
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [ValidateNotNullOrEmpty()]
        [string[]]$Name,
        [ValidateRange(0, 86400)]
        [int]$Timeout = 60,
        [switch]$NoWait,
        [switch]$Kill,
        [switch]$EnableException
    )

    begin {
        if (-not $script:isWindows) {
            Stop-Function -Message "Stop-DbaLocalDbInstance is only supported on Windows."
            return
        }

        try {
            $localDbApi = Initialize-LocalDbApi
        } catch {
            Stop-Function -Message "Could not load LocalDB. $($PSItem.Exception.Message)" -ErrorRecord $PSItem
            return
        }

        # LOCALDB_SHUTDOWN_KILL_PROCESS is 1 and LOCALDB_SHUTDOWN_WITH_NOWAIT is 2.
        $shutdownFlags = 0
        $shutdownMode = "SHUTDOWN"
        if ($Kill) {
            $shutdownFlags = 1
            $shutdownMode = "terminating the process"
        } elseif ($NoWait) {
            $shutdownFlags = 2
            $shutdownMode = "SHUTDOWN WITH NOWAIT"
        }
    }

    process {
        if (Test-FunctionInterrupt) { return }

        foreach ($requestedName in $Name) {
            # LocalDB ignores leading and trailing white space in instance names.
            $instanceName = $requestedName.Trim()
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
            if (-not $state.Exists) {
                $splatMissing = @{
                    Message  = "LocalDB instance $instanceName does not exist for $([System.Security.Principal.WindowsIdentity]::GetCurrent().Name)."
                    Target   = $instanceName
                    Continue = $true
                }
                Stop-Function @splatMissing
            }
            if (-not $state.IsOwned) {
                $splatNotOwned = @{
                    Message  = "LocalDB instance $instanceName belongs to $($state.Owner). Only its owner can stop it."
                    Target   = $instanceName
                    Continue = $true
                }
                Stop-Function @splatNotOwned
            }

            if (-not $state.IsRunning) {
                Write-Message -Level Verbose -Message "LocalDB instance $instanceName is already stopped."
            } else {
                if (-not $PSCmdlet.ShouldProcess($instanceName, "Stop LocalDB instance by $shutdownMode")) {
                    continue
                }
                try {
                    $stopped = $localDbApi::Stop($instanceName, $shutdownFlags, [uint32]$Timeout)
                    if (-not $stopped -and $Timeout -eq 0) {
                        Write-Message -Level Verbose -Message "LocalDB started to stop instance $instanceName. The command did not wait for it."
                    } elseif (-not $stopped) {
                        $splatStopTimeout = @{
                            Message  = "LocalDB instance $instanceName did not stop within $Timeout seconds. It can still be stopping; use a longer -Timeout, -NoWait or -Kill."
                            Target   = $instanceName
                            Continue = $true
                        }
                        Stop-Function @splatStopTimeout
                    }
                } catch {
                    $splatStopFailure = @{
                        Message     = "Could not stop LocalDB instance $instanceName. $($PSItem.Exception.Message)"
                        ErrorRecord = $PSItem
                        Target      = $instanceName
                        Continue    = $true
                    }
                    Stop-Function @splatStopFailure
                }
            }

            Get-DbaLocalDbInstance -Name $instanceName -EnableException:$EnableException
        }
    }
}
