function Sync-DbaAvailabilityGroup {
    <#
    .SYNOPSIS
        Synchronizes server-level objects from primary to secondary replicas in availability groups

    .DESCRIPTION
        Copies server-level objects from the primary replica to all secondary replicas in an availability group. Availability groups only synchronize databases, not the server-level dependencies that applications need to function properly after failover.

        This command ensures that logins, SQL Agent jobs, linked servers, and other critical server objects exist on all replicas so your applications work seamlessly regardless of which replica becomes primary. By default, it synchronizes these object types:

        SpConfigure
        CustomErrors
        Credentials
        DatabaseMail
        LinkedServers
        Logins
        LoginPermissions
        SystemTriggers
        DatabaseOwner
        AgentCategory
        AgentOperator
        AgentAlert
        AgentProxy
        AgentSchedule
        AgentJob

        Any of these object types can be excluded using the -Exclude parameter. For granular control over specific objects (like excluding individual jobs or logins), use the -ExcludeJob, -ExcludeLogin parameters or the underlying Copy-Dba* commands directly.

        The command copies ALL objects of each enabled type - it doesn't filter based on which objects are actually used by the availability group databases. Use the exclusion parameters to limit scope when needed.

        Copying credentials, database mail accounts and linked servers includes the stored passwords, and decrypting those requires a dedicated admin connection (DAC) to the primary plus Windows administrator access to its host. As SQL Server only allows one DAC per instance, this command opens a single DAC and hands it to all three of those copy operations instead of letting each of them open its own. Use -ExcludePassword if no DAC should be opened at all.

        The DAC is opened from the machine you run this command on. When that machine is different from the host of the primary, the primary needs remote admin connections enabled, its DAC TCP port reachable, and the service master key is read over PowerShell remoting. See Copy-DbaCredential, Copy-DbaDbMail and Copy-DbaLinkedServer for the details and prerequisites. With the configuration commands.passworddecryption.dac set to Local, this command opens no DAC, and the three copy operations read the passwords over a DAC on the host of the primary instead; see Copy-DbaCredential.

    .PARAMETER Primary
        The primary replica SQL Server instance for the availability group. This is the source server from which all server-level objects will be copied.
        Required when not using InputObject parameter. Server version must be SQL Server 2012 or higher.

    .PARAMETER PrimarySqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Secondary
        The secondary replica SQL Server instances where server-level objects will be copied to. Can specify multiple instances.
        If not specified, the function will automatically discover all secondary replicas in the availability group. Server version must be SQL Server 2012 or higher.

    .PARAMETER SecondarySqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Credential
        Login to the target OS using alternative credentials. Accepts credential objects (Get-Credential)

        Only used when passwords are being exported, as it requires access to the Windows OS via PowerShell remoting to decrypt the passwords.

    .PARAMETER AvailabilityGroup
        The name of the specific availability group to synchronize server objects for.
        When specified, the function will identify all replicas in this AG and sync objects from primary to all secondaries.

    .PARAMETER Exclude
        Excludes specific object types from being synchronized to avoid conflicts or reduce sync time.
        Useful when you need to manually manage certain objects or when some object types cause issues in your environment. Valid values:

        SpConfigure, CustomErrors, Credentials, DatabaseMail, LinkedServers, Logins, LoginPermissions,
        SystemTriggers, DatabaseOwner, AgentCategory, AgentOperator, AgentAlert, AgentProxy, AgentSchedule, AgentJob

    .PARAMETER Login
        Specifies which login accounts to synchronize to secondary replicas. Accepts an array of login names.
        Use this when you only need to sync specific service accounts or application logins rather than all logins on the server.

    .PARAMETER ExcludeLogin
        Specifies login accounts to skip during synchronization. Accepts an array of login names.
        Commonly used to exclude system accounts, sa, or logins that should remain unique per replica for monitoring or maintenance purposes.

    .PARAMETER Job
        Specifies which SQL Agent jobs to synchronize to secondary replicas. Accepts an array of job names.
        Use this when you only need to sync critical jobs like backup jobs or maintenance tasks rather than all jobs on the server.

    .PARAMETER ExcludeJob
        Specifies SQL Agent jobs to skip during synchronization. Accepts an array of job names.
        Commonly used to exclude replica-specific jobs like log shipping, local backups, or jobs that should only run on the primary replica.

    .PARAMETER DisableJobOnDestination
        Disables all synchronized jobs on secondary replicas after copying them from the primary.
        Use this when jobs should only run on the primary replica or when you need to manually control which jobs run on each replica after failover.

    .PARAMETER UseJobLastModified
        Passed through as -UseLastModified to Copy-DbaAgentJob for the AgentJob sync only; no other object type is affected.
        Instead of skipping every job that already exists on a secondary (or recreating all of them with -Force), jobs are compared
        by definition - properties, enabled state, steps and schedules - and only those that actually differ are updated, with the
        primary winning when it is not older than the secondary. Jobs that differ only in enabled state are updated in place.
        When combined with -Force, this switch takes precedence for jobs: existing jobs are still only updated when their definition
        differs, and -Force only suppresses prompts and remaps missing job owners to sa, while -Force continues to drop and recreate
        all other object types as usual.
        See Copy-DbaAgentJob for the full behaviour.

    .PARAMETER UpdateExistingLogin
        Passed through as -UpdateExisting to Copy-DbaLogin for the Logins sync only; no other object type is affected.
        Instead of skipping every login that already exists on a secondary (or dropping and recreating all of them with -Force), logins
        whose password hash, password policy, default database, default language or disabled state differs from the primary are updated
        in place with ALTER LOGIN, so their SIDs, the databases and jobs they own and their open sessions on the secondaries are kept.
        A login with a different SID on a secondary is skipped with a warning, because the database users of the availability group
        databases are not mapped to it. When combined with -Force, this switch takes precedence for logins: only logins with a different
        SID are dropped and recreated, while -Force continues to drop and recreate all other object types as usual.
        See Copy-DbaLogin for the full behaviour.

    .PARAMETER InputObject
        Accepts availability group objects from Get-DbaAvailabilityGroup for pipeline processing.
        Use this to sync multiple availability groups at once or to process specific AGs returned by filtering commands.

    .PARAMETER ExcludePassword
        Copies credentials, linked servers, and other objects without the actual password values.
        Use this in security-conscious environments where password decryption is restricted or when passwords should be manually reset after migration.
        Also use it when the dedicated admin connection or PowerShell remoting described above is not available, because the sync then needs neither.

    .PARAMETER Force
        Drops and recreates existing objects on secondary replicas instead of skipping them.
        Use this when you need to update objects that already exist on secondaries or when objects have configuration differences that need to be synchronized.
        For agent jobs, -UseJobLastModified takes precedence when both are specified.
        For logins, -UpdateExistingLogin takes precedence when both are specified, and only logins with a different SID are dropped and recreated.

    .PARAMETER WhatIf
        Shows what would happen if the command were to run. No actions are actually performed.

    .PARAMETER Confirm
        Prompts you for confirmation before executing any changing operations within the command.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: AG, HA
        Author: Chrissy LeMaire (@cl), netnerds.net

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Sync-DbaAvailabilityGroup

    .OUTPUTS
        None

        This function does not return output objects to the user. It performs synchronization operations by calling underlying Copy-Dba* and Sync-Dba* commands to synchronize server-level objects from the primary to secondary replicas.

        The underlying sync commands (Copy-DbaSpConfigure, Copy-DbaLogin, Copy-DbaCustomError, Copy-DbaCredential, Copy-DbaDbMail, Copy-DbaLinkedServer, Copy-DbaInstanceTrigger, Copy-DbaAgentJobCategory, Copy-DbaAgentOperator, Copy-DbaAgentAlert, Copy-DbaAgentProxy, Copy-DbaAgentSchedule, Copy-DbaAgentJob, and Sync-DbaLoginPermission) may produce output when called directly with the underlying Copy-Dba* and Sync-Dba* commands.

    .EXAMPLE
        PS C:\> Sync-DbaAvailabilityGroup -Primary sql2016a -AvailabilityGroup db3

        Syncs the following on all replicas found in the db3 AG:
        SpConfigure, CustomErrors, Credentials, DatabaseMail, LinkedServers
        Logins, LoginPermissions, SystemTriggers, DatabaseOwner, AgentCategory,
        AgentOperator, AgentAlert, AgentProxy, AgentSchedule, AgentJob

    .EXAMPLE
        PS C:\> Get-DbaAvailabilityGroup -SqlInstance sql2016a | Sync-DbaAvailabilityGroup -ExcludeType LoginPermissions, LinkedServers -ExcludeLogin login1, login2 -Job job1, job2

        Syncs the following on all replicas found in all AGs on the specified instance:
        SpConfigure, CustomErrors, Credentials, DatabaseMail, Logins,
        SystemTriggers, DatabaseOwner, AgentCategory, AgentOperator
        AgentAlert, AgentProxy, AgentSchedule, AgentJob.

        Copies all logins except for login1 and login2 and only syncs job1 and job2

    .EXAMPLE
        PS C:\> Get-DbaAvailabilityGroup -SqlInstance sql2016a | Sync-DbaAvailabilityGroup -WhatIf

        Shows what would happen if the command were to run but doesn't actually perform the action.

    .EXAMPLE
        PS C:\> Sync-DbaAvailabilityGroup -Primary sql2016a -AvailabilityGroup db3 -UseJobLastModified

        Syncs all object types to the replicas in the db3 AG. Agent jobs that already exist on a secondary are only updated when their
        definition differs from the primary; identical jobs are left untouched. All other object types sync as they normally would.

    .EXAMPLE
        PS C:\> Sync-DbaAvailabilityGroup -Primary sql2016a -AvailabilityGroup db3 -UpdateExistingLogin

        Syncs all object types to the replicas in the db3 AG. Logins that already exist on a secondary are not dropped, but updated in
        place when their password or properties differ from the primary, so a password changed on the primary reaches the secondaries.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param (
        [DbaInstanceParameter]$Primary,
        [PSCredential]$PrimarySqlCredential,
        [DbaInstanceParameter[]]$Secondary,
        [PSCredential]$SecondarySqlCredential,
        [PSCredential]$Credential,
        [string]$AvailabilityGroup,
        [Alias("ExcludeType")]
        [ValidateSet('AgentCategory', 'AgentOperator', 'AgentAlert', 'AgentProxy', 'AgentSchedule', 'AgentJob', 'Credentials', 'CustomErrors', 'DatabaseMail', 'DatabaseOwner', 'LinkedServers', 'Logins', 'LoginPermissions', 'SpConfigure', 'SystemTriggers')]
        [string[]]$Exclude,
        [string[]]$Login,
        [string[]]$ExcludeLogin,
        [string[]]$Job,
        [string[]]$ExcludeJob,
        [switch]$DisableJobOnDestination,
        [switch]$UseJobLastModified,
        [switch]$UpdateExistingLogin,
        [parameter(ValueFromPipeline)]
        [Microsoft.SqlServer.Management.Smo.AvailabilityGroup[]]$InputObject,
        [switch]$ExcludePassword,
        [switch]$Force,
        [switch]$EnableException
    )
    begin {
        if ($Force) { $ConfirmPreference = 'none' }

        $allcombos = @()
    }
    process {
        if (Test-Bound -Not Primary, InputObject) {
            Stop-Function -Message "You must supply either -Primary or an Input Object"
            return
        }

        if (-not $AvailabilityGroup -and -not $Secondary -and -not $InputObject) {
            Stop-Function -Message "You must specify a secondary or an availability group."
            return
        }

        if ($InputObject) {
            $server = $InputObject.Parent
        } else {
            try {
                $server = Connect-DbaInstance -SqlInstance $Primary -SqlCredential $PrimarySqlCredential
            } catch {
                Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $Primary
                return
            }
        }

        # If we already got a dedicated admin connection, we reuse it for the commands that need it.
        # As the DAC is a single restricted session, we open an additional normal connection for all the other commands.
        $serverDac = $null
        if (Test-DacConnection -InputObject $server) {
            Write-Message -Level Verbose -Message "Reusing dedicated admin connection for password retrieval."
            $serverDac = $server
            try {
                Write-Message -Level Verbose -Message "Opening additional normal connection for all commands that don't require a dedicated admin connection."
                $server = Connect-DbaInstance -SqlInstance $serverDac.DomainInstanceName -SqlCredential $PrimarySqlCredential
            } catch {
                Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $serverDac.DomainInstanceName
                return
            }
        }

        if ($AvailabilityGroup) {
            $InputObject += Get-DbaAvailabilityGroup -SqlInstance $server -AvailabilityGroup $AvailabilityGroup
        }

        if ($InputObject) {
            $Secondary += (($InputObject.AvailabilityReplicas | Where-Object Name -ne $server.DomainInstanceName).Name | Select-Object -Unique)
        }

        if ($Secondary) {
            $Secondary = $Secondary | Sort-Object
            $secondaries = @()
            foreach ($computer in $Secondary) {
                try {
                    $secondaries += Connect-DbaInstance -SqlInstance $computer -SqlCredential $SecondarySqlCredential
                } catch {
                    Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $computer -Continue
                }
            }
        }

        $thiscombo = [PSCustomObject]@{
            PrimaryServer    = $server
            PrimaryServerDac = $serverDac
            SecondaryServer  = $secondaries
        }

        # In the event that someone pipes in an availability group, this will keep the sync from running a bunch of times
        $dupe = $false

        foreach ($ag in $allcombos) {
            if ($ag.PrimaryServer.Name -eq $thiscombo.PrimaryServer.Name -and
                $ag.SecondaryServer.Name.ToString() -eq $thiscombo.SecondaryServer.Name.ToString()) {
                $dupe = $true
            }
        }

        if ($dupe -eq $false) {
            $allcombos += $thiscombo
        }
    }

    end {
        if (Test-FunctionInterrupt) { return }

        # now that all combinations have been figured out, begin sync without duplicating work
        foreach ($ag in $allcombos) {
            $server = $ag.PrimaryServer
            $serverDac = $ag.PrimaryServerDac
            $secondaries = $ag.SecondaryServer

            $stepCounter = 0
            $activity = "Syncing availability group $AvailabilityGroup"
            # The bar is owned, so the bar of Sync-DbaLoginPermission is shown under it and cannot end it (#10548)

            if (-not $secondaries) {
                Stop-Function -Message "No secondaries found."
                return
            }

            $primaryserver = $server.Name
            $secondaryservers = $secondaries.Name -join ", "

            # Set before the try, so the finally knows whether a dedicated admin connection of ours is still open.
            $dacOpened = $false
            $dacOnHost = $false
            try {
                if ($Exclude -notcontains "SpConfigure") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing SQL Server Configuration"
                    Copy-DbaSpConfigure -Source $server -Destination $secondaries
                }

                if ($Exclude -notcontains "Logins") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing logins"
                    $splatCopyLogin = @{
                        Source         = $server
                        Destination    = $secondaries
                        Login          = $Login
                        ExcludeLogin   = $ExcludeLogin
                        Force          = $Force
                        UpdateExisting = $UpdateExistingLogin
                    }
                    Copy-DbaLogin @splatCopyLogin
                }

                if ($Exclude -notcontains "DatabaseOwner") {
                    if ($PSCmdlet.ShouldProcess("Updating database owners to match newly migrated logins from $primaryserver to $secondaryservers")) {
                        Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Updating database owners to match newly migrated logins"
                        foreach ($sec in $secondaries) {
                            $null = Update-SqlDbOwner -Source $server -Destination $sec
                        }
                    }
                }

                if ($Exclude -notcontains "CustomErrors") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing custom errors (user defined messages)"
                    Copy-DbaCustomError -Source $server -Destination $secondaries -Force:$Force
                }

                # Do we need a dedicated admin connection to the primary for password retrieval?
                # If not all of the three are excluded, we do. If passwords are excluded, we don't.
                $dacNeeded = -not $ExcludePassword -and ($Exclude -notcontains "Credentials" -or $Exclude -notcontains "DatabaseMail" -or $Exclude -notcontains "LinkedServers")

                # With the configuration commands.passworddecryption.dac set to Local, the three commands that copy passwords read them
                # over a dedicated admin connection on the host of the primary, so none is opened here. One that is passed in is still used.
                if ($dacNeeded -and -not $serverDac -and (Get-DbatoolsConfigValue -FullName "commands.passworddecryption.dac") -eq "Local") {
                    Write-Message -Level Verbose -Message "The commands that copy passwords read them over a dedicated admin connection on the host."
                    $dacNeeded = $false
                    $dacOnHost = $true
                }

                # We open the DAC as late as possible and close it as early as possible, because SQL Server only allows one DAC per instance.
                if ($dacNeeded -and -not $serverDac) {
                    Write-Message -Level Verbose -Message "Opening dedicated admin connection for password retrieval."
                    $dacError = $null
                    try {
                        $serverDac = Connect-DbaInstance -SqlInstance $server -SqlCredential $PrimarySqlCredential -DedicatedAdminConnection -WarningAction SilentlyContinue
                    } catch {
                        $dacError = $_
                    }
                    # Connect-DbaInstance throws when it cannot connect, unless DisableException is set as a default parameter value.
                    if ($serverDac) {
                        $dacOpened = $true
                    } elseif ($EnableException) {
                        $splatDacFailure = @{
                            Message     = (Get-DacFailureMessage -SqlInstance $server.DomainInstanceName)
                            Category    = "ConnectionError"
                            ErrorRecord = $dacError
                            Target      = $server
                        }
                        Stop-Function @splatDacFailure
                        return
                    } else {
                        $splatDacWarning = @{
                            Level       = "Warning"
                            Message     = "$(Get-DacFailureMessage -SqlInstance $server.DomainInstanceName) The commands that copy passwords will try to open their own."
                            ErrorRecord = $dacError
                        }
                        Write-Message @splatDacWarning
                    }
                }

                # The commands that copy passwords use the dedicated admin connection, all the others use the normal connection.
                if ($serverDac) {
                    $passwordServer = $serverDac
                } else {
                    $passwordServer = $server
                }

                # With Local, the dedicated admin connection fails inside the commands that copy passwords, not here, so they
                # get -EnableException to stop the sync as a failed connection here does. Otherwise they keep warning, and
                # a default value of the caller for their -EnableException still applies.
                $splatPasswordCopy = @{
                    Source          = $passwordServer
                    Destination     = $secondaries
                    Credential      = $Credential
                    ExcludePassword = $ExcludePassword
                    Force           = $Force
                }
                if ($EnableException -and $dacOnHost) {
                    $splatPasswordCopy.EnableException = $true
                }

                if ($Exclude -notcontains "Credentials") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing SQL credentials"
                    Copy-DbaCredential @splatPasswordCopy
                }

                if ($Exclude -notcontains "DatabaseMail") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing database mail"
                    Copy-DbaDbMail @splatPasswordCopy
                }

                if ($Exclude -notcontains "LinkedServers") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing linked servers"
                    Copy-DbaLinkedServer @splatPasswordCopy
                }

                # Disconnect is important because it is a DAC, but only if we opened it ourselves.
                if ($dacOpened) {
                    $null = $serverDac | Disconnect-DbaInstance -WhatIf:$false
                    $dacOpened = $false
                }

                if ($Exclude -notcontains "SystemTriggers") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing System Triggers"
                    Copy-DbaInstanceTrigger -Source $server -Destination $secondaries -Force:$Force
                }

                if ($Exclude -notcontains "AgentCategory") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing Agent Categories"
                    Copy-DbaAgentJobCategory -Source $server -Destination $secondaries -Force:$force
                    foreach ($sec in $secondaries) {
                        if ($sec.JobServer) {
                            $sec.JobServer.JobCategories.Refresh()
                            $sec.JobServer.OperatorCategories.Refresh()
                            $sec.JobServer.AlertCategories.Refresh()
                        }
                    }
                }

                if ($Exclude -notcontains "AgentOperator") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing Agent Operators"
                    Copy-DbaAgentOperator -Source $server -Destination $secondaries -Force:$force
                    foreach ($sec in $secondaries) {
                        if ($sec.JobServer) {
                            $sec.JobServer.Operators.Refresh()
                        }
                    }
                }

                if ($Exclude -notcontains "AgentAlert") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing Agent Alerts"
                    Copy-DbaAgentAlert -Source $server -Destination $secondaries -Force:$force -IncludeDefaults
                }

                if ($Exclude -notcontains "AgentProxy") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing Agent Proxy Accounts"
                    Copy-DbaAgentProxy -Source $server -Destination $secondaries -Force:$force
                    foreach ($sec in $secondaries) {
                        if ($sec.JobServer) {
                            $sec.JobServer.ProxyAccounts.Refresh()
                        }
                    }
                }

                if ($Exclude -notcontains "AgentSchedule") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing Agent Schedules"
                    Copy-DbaAgentSchedule -Source $server -Destination $secondaries -Force:$force
                    foreach ($sec in $secondaries) {
                        if ($sec.JobServer) {
                            $sec.JobServer.SharedSchedules.Refresh()
                            $sec.JobServer.Refresh()
                        }
                        $sec.Refresh()
                    }
                }

                if ($Exclude -notcontains "AgentJob") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing Agent Jobs"
                    $splatGetJob = @{
                        SqlInstance = $server
                        Type        = "Local"
                    }
                    if (Test-Bound 'Job') {
                        $splatGetJob['Job'] = $Job
                    }
                    if (Test-Bound 'ExcludeJob') {
                        $splatGetJob['ExcludeJob'] = $ExcludeJob
                    }
                    $jobsToSync = Get-DbaAgentJob @splatGetJob

                    $splatCopyJob = @{
                        Destination          = $secondaries
                        Force                = $force
                        DisableOnDestination = $DisableJobOnDestination
                        UseLastModified      = $UseJobLastModified
                        InputObject          = $jobsToSync
                    }
                    Copy-DbaAgentJob @splatCopyJob
                }

                if ($Exclude -notcontains "LoginPermissions") {
                    Write-ProgressHelper -Owned -Activity $activity -StepNumber ($stepCounter++) -Message "Syncing login permissions"
                    Sync-DbaLoginPermission -Source $server -Destination $secondaries -Login $Login -ExcludeLogin $ExcludeLogin
                }
            } finally {
                Write-ProgressHelper -Owned -Activity $activity -Completed
                # A throw or a stopped pipeline in one of the commands that copy passwords skips the disconnect above.
                # SQL Server allows only one dedicated admin connection per instance, so it must not stay open.
                if ($dacOpened) {
                    $null = $serverDac | Disconnect-DbaInstance -WhatIf:$false
                }
            }
        }
    }
}
