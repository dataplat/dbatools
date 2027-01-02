function Start-DbaMigration {
    <#
    .SYNOPSIS
        Migrates entire SQL Server instances including all databases, logins, server configuration, and server objects from source to destination servers.

    .DESCRIPTION
        Start-DbaMigration consolidates most of the migration tools in dbatools into one command for complete instance migrations. This function serves as an "easy button" when you need to move an entire SQL Server instance to new hardware, perform version upgrades, or consolidate servers. It's less flexible than using individual migration functions but handles the complexity of orchestrating a full migration workflow.

        The function migrates:

        All user databases to exclude support databases such as ReportServerTempDB (Use -IncludeSupportDbs for this). Use -Exclude Databases to skip.
        All logins. Use -Exclude Logins to skip.
        All database mail objects. Use -Exclude DatabaseMail
        All credentials. Use -Exclude Credentials to skip.
        All objects within the Job Server (SQL Agent). Use -Exclude AgentServer to skip.
        All linked servers. Use -Exclude LinkedServers to skip.
        All groups and servers within Central Management Server. Use -Exclude CentralManagementServer to skip.
        All SQL Server configuration objects (everything in sp_configure). Use -Exclude SpConfigure to skip.
        All user objects in system databases. Use -Exclude SysDbUserObjects to skip.
        All system triggers. Use -Exclude SystemTriggers to skip.
        All system backup devices. Use -Exclude BackupDevices to skip.
        All Audits. Use -Exclude Audits to skip.
        All Endpoints. Use -Exclude Endpoints to skip.
        All Extended Events. Use -Exclude ExtendedEvents to skip.
        All Policy Management objects. Use -Exclude PolicyManagement to skip.
        All Resource Governor objects. Use -Exclude ResourceGovernor to skip.
        All Server Audit Specifications. Use -Exclude ServerAuditSpecifications to skip.
        All Custom Errors (User Defined Messages). Use -Exclude CustomErrors to skip.
        All Server Roles. Use -Exclude ServerRoles to skip.
        All Data Collector collection sets. Does not configure the server. Use -Exclude DataCollector to skip.
        All startup procedures. Use -Exclude StartupProcedures to skip.
        All custom Extended Stored Procedures. Use -Exclude ExtendedStoredProcedures to skip.
        All SSIS catalog folders, projects, and environments. Use -Exclude SsisCatalog to skip.

        This script provides the ability to migrate databases using detach/copy/attach or backup/restore. SQL Server logins, including passwords, SID and database/server roles can also be migrated. In addition, job server objects can be migrated and server configuration settings can be exported or migrated. This script works with named instances, clusters and SQL Express.

        By default, databases will be migrated to the destination SQL Server's default data and log directories. You can override this by specifying -ReuseSourceFolderStructure. Filestreams and filegroups are also migrated. Safety is emphasized.

        Migrating credentials, database mail accounts and linked servers includes their stored passwords. Decrypting those requires a dedicated admin connection (DAC) to the source instance and Windows administrator access to its host; when this command runs on a different machine than the source instance, that means remote admin connections enabled on the source instance, its DAC TCP port reachable, and PowerShell remoting to its host. As SQL Server only allows one DAC per instance, this command opens a single one and hands it to all three copy operations instead of letting each open its own. See Copy-DbaCredential, Copy-DbaDbMail and Copy-DbaLinkedServer for the details and prerequisites. With the configuration commands.passworddecryption.dac set to Local, this command opens no DAC, and the three copy operations read the passwords over a DAC on the source host instead; see Copy-DbaCredential.

        Use -ExcludePassword, or exclude all three of Credentials, DatabaseMail and LinkedServers, if no DAC should be opened at all.

    .PARAMETER Source
        Specifies the source SQL Server instance to migrate from. Accepts server name, server\instance, or connection string formats.
        This is the instance where all databases, logins, and server objects currently exist.

    .PARAMETER SourceSqlCredential
        Specifies credentials to connect to the source SQL Server instance. Use when the current Windows account lacks sufficient permissions.
        Accepts PowerShell credential objects created with Get-Credential for SQL Authentication or alternative Windows accounts.

    .PARAMETER Destination
        Specifies one or more destination SQL Server instances to migrate to. Accepts server name, server\instance, or connection string formats.
        When specifying multiple destinations, all objects will be migrated to each destination server.
        Multiple destinations require -Reattach when using -DetachAttach method.

    .PARAMETER DestinationSqlCredential
        Specifies credentials to connect to the destination SQL Server instance(s). Use when the current Windows account lacks sufficient permissions.
        Accepts PowerShell credential objects created with Get-Credential for SQL Authentication or alternative Windows accounts.

    .PARAMETER Credential
        Login to the target OS using alternative credentials. Accepts credential objects (Get-Credential)

        Only used when passwords are being exported, as it requires access to the Windows OS via PowerShell remoting to decrypt the passwords.

    .PARAMETER BackupRestore
        Uses backup and restore method to migrate databases instead of detach/attach. Creates copy-only backups to preserve existing backup chains.
        Requires either -SharedPath for new backups or -UseLastBackup to restore from existing backup files.
        This method is safer for production environments as it doesn't detach databases.

    .PARAMETER SharedPath
        Specifies the network path where backup files will be created and stored during migration. Must be a UNC path (\\server\share) or Azure Storage URL.
        Both source and destination SQL Server service accounts require read/write permissions to this location.
        Only used with -BackupRestore method when not using -UseLastBackup.

    .PARAMETER WithReplace
        Forces restore operations to overwrite existing databases with the same name on the destination.
        Use this when you need to replace existing databases or when destination databases have different file paths than source.
        Only applies to backup/restore method.

    .PARAMETER ReuseSourceFolderStructure
        Preserves the original file paths from the source server when restoring databases on the destination.
        By default, databases are restored to the destination's default data and log directories.
        Use this when you need to maintain specific drive letters or folder structures on the destination server.

    .PARAMETER DetachAttach
        Uses detach, copy, and attach method to migrate databases. Temporarily makes databases unavailable during the migration process.
        Files are copied using BITS over administrative shares and databases are reattached if destination attachment fails.
        This method is faster than backup/restore but requires downtime and breaks mirroring/replication.

    .PARAMETER Reattach
        Reattaches all databases to the source server after a detach/attach migration completes.
        Use this when you want to keep the source databases online after migration, such as for testing or gradual cutover scenarios.
        Required when using -DetachAttach with multiple destination servers.

    .PARAMETER NoRecovery
        Restores databases in NORECOVERY mode, leaving them in a restoring state for additional log backups.
        Use this when you plan to apply differential or transaction log backups after the initial restore.
        Only applies to backup/restore method and prevents normal database access until recovered.

    .PARAMETER IncludeSupportDbs
        Includes system support databases in the migration: ReportServer, ReportServerTempDB, SSISDB, and distribution databases.
        By default, these databases are excluded to prevent conflicts with existing services.
        Use this when migrating servers with SQL Server Reporting Services, Integration Services, or replication configured.

    .PARAMETER SetSourceReadOnly
        Sets migrated databases to read-only mode on the source server before migration begins.
        This prevents data changes during migration and helps ensure data consistency.
        When combined with -Reattach, databases remain read-only after being reattached to the source.

    .PARAMETER SetSourceOffline
        Sets migrated databases offline on the source server before migration begins.
        This prevents any connections to the source databases during migration, ensuring complete isolation.
        When combined with -Reattach, databases are brought back online after being reattached to the source.

    .PARAMETER AzureCredential
        Specifies the name of a SQL Server credential for accessing Azure Storage when SharedPath points to an Azure Storage account.
        The credential must already exist on both source and destination servers with proper access to the Azure Storage container.
        Only needed when using Azure Storage URLs for the SharedPath parameter.

    .PARAMETER Exclude
        Specifies which migration components to skip during the migration process.
        Use this to exclude specific object types when you only need partial migrations or when certain objects should remain on the source.
        Valid values: Databases, Logins, AgentServer, Credentials, LinkedServers, SpConfigure, CentralManagementServer, DatabaseMail, SysDbUserObjects, SystemTriggers, BackupDevices, Audits, Endpoints, ExtendedEvents, PolicyManagement, ResourceGovernor, ServerAuditSpecifications, CustomErrors, ServerRoles, DataCollector, StartupProcedures, ExtendedStoredProcedures, AgentServerProperties, MasterCertificates, SsisCatalog.

    .PARAMETER ExcludeSaRename
        Prevents renaming the sa account on the destination to match the source server's sa account name.
        By default, the destination sa account is renamed to match the source for consistency.
        Use this when you want to maintain the destination server's original sa account name.

    .PARAMETER DisableJobsOnDestination
        Disables all migrated SQL Agent jobs on the destination server after migration completes.
        Use this to prevent jobs from running automatically on the destination until you're ready to activate them.
        Helpful for staged migrations or when you need to update job schedules before activation.

    .PARAMETER DisableJobsOnSource
        Disables all SQL Agent jobs on the source server during the migration process.
        Use this to prevent jobs from running and potentially interfering with database migrations.
        Jobs remain disabled on the source after migration completes.

    .PARAMETER UseLastBackup
        Uses existing backup files instead of creating new backups during database migration.
        The function will locate the most recent full, differential, and log backups for each database.
        Backup files must be accessible to all destination servers, typically on a network share.

    .PARAMETER Continue
        Attempts to apply additional transaction log backups to databases already in RESTORING or STANDBY states.
        Use this to bring destination databases up-to-date when they were previously restored with NORECOVERY.
        Only works with -UseLastBackup and requires databases to already exist in a restoring state.

    .PARAMETER KeepCDC
        Preserves Change Data Capture (CDC) configuration and data during database migration.
        By default, CDC information is not migrated to avoid potential conflicts with existing CDC configurations.
        Use this when you need to maintain CDC functionality on the destination server.

    .PARAMETER KeepReplication
        Preserves replication configuration and metadata during database migration.
        By default, replication settings are not migrated to prevent conflicts with existing replication topologies.
        Use this when migrating databases that participate in replication and you want to maintain those settings.

    .PARAMETER MasterKeyPassword
        Specifies the password for creating or opening database master keys during certificate migration.
        Required when migrating databases with encrypted objects or certificates that need master key protection.
        Must be provided as a SecureString object for security.

    .PARAMETER ExcludePassword
        Copies credentials, linked servers, and other objects without the actual password values.
        Use this in security-conscious environments where password decryption is restricted or when passwords should be manually reset after migration.
        Also use it when the dedicated admin connection or PowerShell remoting described above is not available, because the migration then needs neither.

    .PARAMETER Force
        Overwrites existing objects on the destination server without prompting for confirmation.
        For databases: drops existing databases with matching names before restoring.
        For logins: drops and recreates existing logins instead of skipping them.
        For DetachAttach method: breaks database mirroring and removes databases from Availability Groups.

    .PARAMETER WhatIf
        If this switch is enabled, no actions are performed but informational messages will be displayed that explain what would happen if the command were to run.

    .PARAMETER Confirm
        If this switch is enabled, you will be prompted for confirmation before executing any operations that change state.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Migration
        Author: Chrissy LeMaire (@cl), netnerds.net

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Start-DbaMigration

    .OUTPUTS
        Object

        When databases are migrated (default behavior unless -Exclude Databases is used), this function returns the output from Copy-DbaDatabase. The specific object type and properties depend on the migration method selected:

        When using -BackupRestore method:
        Returns database migration status objects showing which databases were successfully restored on destination servers.

        When using -DetachAttach method:
        Returns database reattachment status objects showing which databases were successfully attached on destination servers.

        When -Exclude Databases is specified, most server-level migration operations do not return pipeline output. The exception is SSIS catalog migration, which returns MigrationObject status objects from Copy-DbaSsisCatalog when the source instance has an SSISDB catalog.

        All other migration operations (logins, SQL Agent jobs, configuration, etc.) perform their tasks without returning objects to the pipeline. Use -Verbose to see detailed progress messages for all migration steps.

    .EXAMPLE
        PS C:\> Start-DbaMigration -Source sqlserver\instance -Destination sqlcluster -DetachAttach

        All databases, logins, job objects and sp_configure options will be migrated from sqlserver\instance to sqlcluster. Databases will be migrated using the detach/copy files/attach method. Dbowner will be updated. User passwords, SIDs, database roles and server roles will be migrated along with the login.

    .EXAMPLE
        PS C:\> $params = @{
        >> Source = "sqlcluster"
        >> Destination = "sql2016"
        >> SourceSqlCredential = $scred
        >> DestinationSqlCredential = $cred
        >> SharedPath = "\\fileserver\share\sqlbackups\Migration"
        >> BackupRestore = $true
        >> ReuseSourceFolderStructure = $true
        >> Force = $true
        >> }
        >>
        PS C:\> Start-DbaMigration @params -Verbose

        Utilizes splatting technique to set all the needed parameters. This will migrate databases using the backup/restore method. It will also include migration of the logins, database mail configuration, credentials, SQL Agent, Central Management Server, and SQL Server global configuration.

    .EXAMPLE
        PS C:\> Start-DbaMigration -Verbose -Source sqlcluster -Destination sql2016 -DetachAttach -Reattach -SetSourceReadonly

        Migrates databases using detach/copy/attach. Reattach at source and set source databases read-only. Also migrates everything else.

    .EXAMPLE
        PS C:\> Start-DbaMigration -Verbose -Source sqlcluster -Destination sql2016 -BackupRestore -SharedPath "\\fileserver\backups" -SetSourceOffline

        Migrates databases using backup/restore method. Sets source databases offline before migration to prevent any connections during the process.

    .EXAMPLE
        PS C:\> $PSDefaultParameters = @{
        >> "dbatools:Source" = "sqlcluster"
        >> "dbatools:Destination" = "sql2016"
        >> }
        >>
        PS C:\> Start-DbaMigration -Verbose -Exclude Databases, Logins

        Utilizes the PSDefaultParameterValues system variable, and sets the Source and Destination parameters for any function in the module that has those parameter names. This prevents the need from passing them in constantly.
        The execution of the function will migrate everything but logins and databases.

    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "Medium")]
    param (
        [DbaInstanceParameter]$Source,
        [DbaInstanceParameter[]]$Destination,
        [PSCredential]$Credential,
        [switch]$DetachAttach,
        [switch]$Reattach,
        [switch]$BackupRestore,
        [parameter(HelpMessage = "Specify a valid network share in the format \\server\share that can be accessed by your account and both Sql Server service accounts, or a URL to an Azure Storage account")]
        [string]$SharedPath,
        [switch]$WithReplace,
        [switch]$NoRecovery,
        [switch]$SetSourceReadOnly,
        [switch]$SetSourceOffline,
        [switch]$ReuseSourceFolderStructure,
        [switch]$IncludeSupportDbs,
        [PSCredential]$SourceSqlCredential,
        [PSCredential]$DestinationSqlCredential,
        [ValidateSet('Databases', 'Logins', 'AgentServer', 'Credentials', 'LinkedServers', 'SpConfigure', 'CentralManagementServer', 'DatabaseMail', 'SysDbUserObjects', 'SystemTriggers', 'BackupDevices', 'Audits', 'Endpoints', 'ExtendedEvents', 'PolicyManagement', 'ResourceGovernor', 'ServerAuditSpecifications', 'CustomErrors', 'ServerRoles', 'DataCollector', 'StartupProcedures', 'ExtendedStoredProcedures', 'AgentServerProperties', 'MasterCertificates', 'SsisCatalog')]
        [string[]]$Exclude,
        [switch]$DisableJobsOnDestination,
        [switch]$DisableJobsOnSource,
        [switch]$ExcludeSaRename,
        [switch]$UseLastBackup,
        [switch]$KeepCDC,
        [switch]$KeepReplication,
        [switch]$Continue,
        [switch]$ExcludePassword,
        [switch]$Force,
        [string]$AzureCredential,
        [Security.SecureString]$MasterKeyPassword,
        [switch]$EnableException
    )

    begin {
        if ($Force) { $ConfirmPreference = 'none' }

        if ($Exclude -notcontains "Databases") {
            if (-not $BackupRestore -and -not $DetachAttach -and -not $UseLastBackup) {
                Stop-Function -Message "You must specify a database migration method (-BackupRestore or -DetachAttach) or -Exclude Databases"
                return
            }
        }
        if ($DetachAttach -and ($BackupRestore -or $UseLastBackup)) {
            Stop-Function -Message "-DetachAttach cannot be used with -BackupRestore or -UseLastBackup"
            return
        }
        if ($BackupRestore -and (-not $SharedPath -and -not $UseLastBackup)) {
            Stop-Function -Message "When using -BackupRestore, you must specify -SharedPath or -UseLastBackup"
            return
        }
        if ($SharedPath -and $UseLastBackup) {
            Stop-Function -Message "-SharedPath cannot be used with -UseLastBackup because the backup path is determined by the paths in the last backups"
            return
        }
        if ($DetachAttach -and -not $Reattach -and $Destination.Count -gt 1) {
            Stop-Function -Message "When using -DetachAttach with multiple servers, you must specify -Reattach to reattach database at source"
            return
        }
        if ($Continue -and -not $UseLastBackup) {
            Stop-Function -Message "-Continue cannot be used without -UseLastBackup"
            return
        }
        if ($UseLastBackup -and -not $BackupRestore) {
            $BackupRestore = $true
        }

        $elapsed = [System.Diagnostics.Stopwatch]::StartNew()
        $started = Get-Date
        $stepCounter = 0
    }

    process {
        if (Test-FunctionInterrupt) { return }

        # testing twice for whatif reasons
        if ($Exclude -notcontains "Databases") {
            if (-not $BackupRestore -and -not $DetachAttach -and -not $UseLastBackup) {
                Stop-Function -Message "You must specify a database migration method (-BackupRestore or -DetachAttach) or -Exclude Databases"
                return
            }
        }

        if ($DetachAttach -and ($BackupRestore -or $UseLastBackup)) {
            Stop-Function -Message "-DetachAttach cannot be used with -BackupRestore or -UseLastBackup"
            return
        }
        if ($BackupRestore -and (-not $SharedPath -and -not $UseLastBackup)) {
            Stop-Function -Message "When using -BackupRestore, you must specify -SharedPath or -UseLastBackup"
            return
        }
        if ($SharedPath -like 'https*' -and $DetachAttach) {
            Stop-Function -Message "URL shared storage is only supported by BackupRstore"
            return
        }
        if ($SharedPath -and $UseLastBackup) {
            Stop-Function -Message "-SharedPath cannot be used with -UseLastBackup because the backup path is determined by the paths in the last backups"
            return
        }
        if ($DetachAttach -and -not $Reattach -and $Destination.Count -gt 1) {
            Stop-Function -Message "When using -DetachAttach with multiple servers, you must specify -Reattach to reattach database at source"
            return
        }
        if ($Continue -and -not $UseLastBackup) {
            Stop-Function -Message "-Continue cannot be used without -UseLastBackup"
            return
        }
        if ($UseLastBackup -and -not $BackupRestore) {
            $BackupRestore = $true
        }

        # One try for the whole lifetime of a dedicated admin connection the command opens, from the connections to the
        # end of the migration: a stop while the normal connection is opened skips the catch of the connections, and
        # SQL Server allows only one dedicated admin connection per instance.
        $dacOpened = $false
        $dacOnHost = $false
        try {
            try {
                # Do we need a dedicated admin connection to the source for password retrieval?
                # If not all of the three are excluded, we do
                $dacNeeded = $Exclude -notcontains "Credentials" -or $Exclude -notcontains "DatabaseMail" -or $Exclude -notcontains "LinkedServers"
                # If passwords are excluded, we don't need a DAC
                if ($ExcludePassword) { $dacNeeded = $false }

                # Do we have a dedicated admin connection already?
                $dacConnected = Test-DacConnection -InputObject $Source

                # With the configuration commands.passworddecryption.dac set to Local, the three commands that copy passwords read them
                # over a dedicated admin connection on the host, so none is opened here. One that is passed in is still used.
                if ($dacNeeded -and -not $dacConnected -and (Get-DbatoolsConfigValue -FullName "commands.passworddecryption.dac") -eq "Local") {
                    Write-Message -Level Verbose -Message "The commands that copy passwords read them over a dedicated admin connection on the host."
                    $dacNeeded = $false
                    $dacOnHost = $true
                }

                if ($dacNeeded) {
                    if ($dacConnected) {
                        Write-Message -Level Verbose -Message "Reusing dedicated admin connection for password retrieval."
                        $sourceServerDac = $Source.InputObject
                        # Reconnect without DAC for Copy-DbaDatabase
                        Write-Message -Level Verbose -Message "Opening additional normal connection for all commands that don't require DAC."
                        $sourceServer = Connect-DbaInstance -SqlInstance $Source.FullName -SqlCredential $SourceSqlCredential
                    } else {
                        Write-Message -Level Verbose -Message "Opening dedicated admin connection for password retrieval."
                        $sourceServerDac = $null
                        $dacError = $null
                        try {
                            $sourceServerDac = Connect-DbaInstance -SqlInstance $Source -SqlCredential $SourceSqlCredential -DedicatedAdminConnection -WarningAction SilentlyContinue
                        } catch {
                            $dacError = $_
                        }
                        # Connect-DbaInstance throws when it cannot connect, unless DisableException is set as a default parameter value.
                        if (-not $sourceServerDac) {
                            $splatDacFailure = @{
                                Message     = (Get-DacFailureMessage -SqlInstance $Source)
                                Category    = "ConnectionError"
                                ErrorRecord = $dacError
                                Target      = $Source
                            }
                            Stop-Function @splatDacFailure
                            return
                        }
                        $dacOpened = $true
                        Write-Message -Level Verbose -Message "Opening or reusing additional normal connection for all commands that don't require DAC."
                        $sourceServer = Connect-DbaInstance -SqlInstance $Source -SqlCredential $SourceSqlCredential
                    }
                } else {
                    if ($dacConnected) {
                        # Reconnect without DAC for Copy-DbaDatabase
                        Write-Message -Level Verbose -Message "Opening additional normal connection for all commands that don't require DAC."
                        $sourceServer = Connect-DbaInstance -SqlInstance $Source.FullName -SqlCredential $SourceSqlCredential
                    } else {
                        Write-Message -Level Verbose -Message "Opening or reusing normal connection for all commands that don't require DAC."
                        $sourceServer = Connect-DbaInstance -SqlInstance $Source -SqlCredential $SourceSqlCredential
                    }
                }
                if (-not $sourceServer) {
                    Stop-Function -Message "Could not connect to source instance $Source." -Category ConnectionError -Target $Source
                    return
                }
            } catch {
                Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $Source
                return
            }

            if ($Exclude -notcontains 'SpConfigure') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating SQL Server Configuration"
                Write-Message -Level Verbose -Message "Migrating SQL Server Configuration"
                Copy-DbaSpConfigure -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential
            }

            if ($Exclude -notcontains 'MasterCertificates') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Copying certificates in the master database"
                Write-Message -Level Verbose -Message "Copying certificates in the master database"
                Copy-DbaDbCertificate -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -EncryptionPassword (Get-RandomPassword) -MasterKeyPassword $MasterKeyPassword -Database master -SharedPath $SharedPath

            }

            if ($Exclude -notcontains 'CustomErrors') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating custom errors (user defined messages)"
                Write-Message -Level Verbose -Message "Migrating custom errors (user defined messages)"
                Copy-DbaCustomError -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force
            }

            if ($Exclude -notcontains 'ServerRoles') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating server roles"
                Write-Message -Level Verbose -Message "Migrating server roles"
                Copy-DbaServerRole -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force
            }

            # The three commands that copy passwords use the dedicated admin connection, if there is one. With Local, it fails
            # inside them, not here, so they get -EnableException to stop the migration as a failed connection here does.
            # Otherwise they keep warning, and a default value of the caller for their -EnableException still applies.
            if ($dacNeeded) {
                $passwordSource = $sourceServerDac
            } else {
                $passwordSource = $sourceserver
            }
            $splatPasswordCopy = @{
                Source                   = $passwordSource
                Destination              = $Destination
                DestinationSqlCredential = $DestinationSqlCredential
                Credential               = $Credential
                ExcludePassword          = $ExcludePassword
                Force                    = $Force
            }
            if ($EnableException -and $dacOnHost) {
                $splatPasswordCopy.EnableException = $true
            }

            if ($Exclude -notcontains 'Credentials') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating SQL credentials"
                Write-Message -Level Verbose -Message "Migrating SQL credentials"
                Copy-DbaCredential @splatPasswordCopy
            }

            if ($Exclude -notcontains 'DatabaseMail') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating database mail"
                Write-Message -Level Verbose -Message "Migrating database mail"
                Copy-DbaDbMail @splatPasswordCopy
            }

            if ($Exclude -notcontains 'CentralManagementServer') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating Central Management Server"
                Write-Message -Level Verbose -Message "Migrating Central Management Server"
                Copy-DbaRegServer -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force
            }

            if ($Exclude -notcontains 'BackupDevices') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating Backup Devices"
                Write-Message -Level Verbose -Message "Migrating Backup Devices"
                Copy-DbaBackupDevice -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force
            }

            if ($Exclude -notcontains 'SystemTriggers') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating System Triggers"
                Write-Message -Level Verbose -Message "Migrating System Triggers"
                Copy-DbaInstanceTrigger -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force
            }

            if ($Exclude -notcontains 'Databases') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating databases"
                Write-Message -Level Verbose -Message "Migrating databases"

                $CopyDatabaseSplat = @{
                    Source                     = $sourceserver
                    Destination                = $Destination
                    DestinationSqlCredential   = $DestinationSqlCredential
                    SetSourceReadOnly          = $SetSourceReadOnly
                    SetSourceOffline           = $SetSourceOffline
                    ReuseSourceFolderStructure = $ReuseSourceFolderStructure
                    AllDatabases               = $true
                    Force                      = $Force
                    IncludeSupportDbs          = $IncludeSupportDbs
                }

                if ($BackupRestore) {
                    $CopyDatabaseSplat += @{
                        BackupRestore   = $true
                        NoRecovery      = $NoRecovery
                        WithReplace     = $WithReplace
                        KeepCDC         = $KeepCDC
                        KeepReplication = $KeepReplication
                    }
                    if ($UseLastBackup) {
                        $CopyDatabaseSplat += @{
                            UseLastBackup = $UseLastBackup
                            Continue      = $Continue
                        }
                    } else {
                        $CopyDatabaseSplat += @{
                            SharedPath      = $SharedPath
                            AzureCredential = $AzureCredential
                        }
                    }
                } else {
                    $CopyDatabaseSplat += @{
                        DetachAttach = $DetachAttach
                        Reattach     = $Reattach
                    }
                }

                # Read before the copy, because a detached database is no longer on the source afterwards
                # Ordinal, because Orders and orders are two databases on a case sensitive instance
                $trustworthyOwners = New-Object -TypeName System.Collections.Hashtable -ArgumentList ([System.StringComparer]::Ordinal)
                foreach ($sourceDb in ($sourceServer.Databases | Where-Object { -not $PSItem.IsSystemObject -and $PSItem.Trustworthy })) {
                    $trustworthyOwners[$sourceDb.Name] = Get-DatabaseOwnerInfo -Server $sourceServer -Database $sourceDb.Name
                }
                $trustworthyCopies = @()

                Copy-DbaDatabase @CopyDatabaseSplat | ForEach-Object {
                    if ($PSItem.Status -eq "Successful" -and $trustworthyOwners.ContainsKey($PSItem.Name)) {
                        $trustworthyCopies += $PSItem
                    }
                    $PSItem
                }
            }

            if ($Exclude -notcontains 'Logins') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating logins"
                Write-Message -Level Verbose -Message "Migrating logins"
                $syncit = $ExcludeSaRename -eq $false
                Copy-DbaLogin -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force -SyncSaName:$syncit
            }

            if ($Exclude -notcontains 'Logins' -and $Exclude -notcontains 'Databases' -and -not $NoRecovery) {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Updating database owners to match newly migrated logins"
                Write-Message -Level Verbose -Message "Updating database owners to match newly migrated logins"
                foreach ($dest in $Destination) {
                    $null = Update-SqlDbOwner -Source $sourceserver -Destination $dest -DestinationSqlCredential $DestinationSqlCredential
                }

                # Copy-DbaDatabase leaves TRUSTWORTHY off for a database whose owner had no login on the destination yet
                foreach ($dest in $Destination) {
                    if ($trustworthyCopies.Count -eq 0) { break }
                    $destServer = Connect-DbaInstance -SqlInstance $dest -SqlCredential $DestinationSqlCredential
                    foreach ($copy in ($trustworthyCopies | Where-Object DestinationServer -eq $destServer.Name)) {
                        $destDbName = $copy.DestinationDatabase
                        if ((Get-DatabaseOwnerInfo -Server $destServer -Database $destDbName).Trustworthy) { continue }
                        if (-not (Test-DatabaseOwnerKept -Server $destServer -Database $destDbName -OwnerInfo $trustworthyOwners[$copy.Name])) { continue }
                        if ($PSCmdlet.ShouldProcess($destServer.Name, "Setting TRUSTWORTHY for $destDbName, which has its owner back")) {
                            try {
                                $null = $destServer.Query("ALTER DATABASE [$($destDbName.Replace("]", "]]"))] SET TRUSTWORTHY ON")
                                Write-Message -Level Verbose -Message "$destDbName on $dest has its owner back, TRUSTWORTHY is on again."
                            } catch {
                                Stop-Function -Message "Failed to set TRUSTWORTHY for $destDbName on $dest" -ErrorRecord $_ -Target $destDbName -Continue
                            }
                        }
                    }
                }
            }

            if ($Exclude -notcontains 'LinkedServers') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating linked servers"
                Write-Message -Level Verbose -Message "Migrating linked servers"
                Copy-DbaLinkedServer @splatPasswordCopy
            }

            if ($Exclude -notcontains 'DataCollector') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating Data Collector collection sets"
                Write-Message -Level Verbose -Message "Migrating Data Collector collection sets"
                Copy-DbaDataCollector -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force
            }

            if ($Exclude -notcontains 'Audits') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating Audits"
                Write-Message -Level Verbose -Message "Migrating Audits"
                Copy-DbaInstanceAudit -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force
            }

            if ($Exclude -notcontains 'ServerAuditSpecifications') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating Server Audit Specifications"
                Write-Message -Level Verbose -Message "Migrating Server Audit Specifications"
                Copy-DbaInstanceAuditSpecification -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force
            }

            if ($Exclude -notcontains 'Endpoints') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating Endpoints"
                Write-Message -Level Verbose -Message "Migrating Endpoints"
                Copy-DbaEndpoint -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force
            }

            if ($Exclude -notcontains 'PolicyManagement') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating Policy Management"
                Write-Message -Level Verbose -Message "Migrating Policy Management"
                Copy-DbaPolicyManagement -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force
            }

            if ($Exclude -notcontains 'ResourceGovernor') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating Resource Governor"
                Write-Message -Level Verbose -Message "Migrating Resource Governor"
                Copy-DbaResourceGovernor -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force
            }

            if ($Exclude -notcontains 'SysDbUserObjects') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating user objects in system databases (this can take a second)"
                Write-Message -Level Verbose -Message "Migrating user objects in system databases (this can take a second)."
                If ($Pscmdlet.ShouldProcess($destination, "Copying user objects.")) {
                    Copy-DbaSystemDbUserObject -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$force
                }
            }

            if ($Exclude -notcontains 'ExtendedEvents') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating Extended Events"
                Write-Message -Level Verbose -Message "Migrating Extended Events"
                Copy-DbaXESession -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force
            }

            if ($Exclude -notcontains 'AgentServer') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating job server"
                Write-Message -Level Verbose -Message "Migrating job server"
                $ExcludeAgentServerProperties = $Exclude -contains 'AgentServerProperties'
                Copy-DbaAgentServer -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -DisableJobsOnDestination:$DisableJobsOnDestination -DisableJobsOnSource:$DisableJobsOnSource -Force:$Force -ExcludeServerProperties:$ExcludeAgentServerProperties
            }

            if ($Exclude -notcontains 'StartupProcedures') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating startup procedures"
                Write-Message -Level Verbose -Message "Migrating startup procedures"
                Copy-DbaStartupProcedure -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential
            }

            if ($Exclude -notcontains 'ExtendedStoredProcedures') {
                Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating Extended Stored Procedures"
                Write-Message -Level Verbose -Message "Migrating Extended Stored Procedures"
                Copy-DbaExtendedStoredProcedure -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential
            }

            if ($Exclude -notcontains "SsisCatalog") {
                $sourceHasSsisCatalog = $sourceServer.VersionMajor -ge 11
                if ($sourceHasSsisCatalog) {
                    $sourceHasSsisCatalog = $null -ne $sourceServer.Databases["SSISDB"]
                }

                if ($sourceHasSsisCatalog) {
                    Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Migrating SSIS catalog"
                    Write-Message -Level Verbose -Message "Migrating SSIS catalog"
                    Copy-DbaSsisCatalog -Source $sourceserver -Destination $Destination -DestinationSqlCredential $DestinationSqlCredential -Force:$Force
                } else {
                    Write-Message -Level Verbose -Message "Skipping SSIS catalog migration because the source instance does not have an SSISDB catalog."
                }
            }
        } finally {
            Write-ProgressHelper -Completed
            # A throw under EnableException, Ctrl+C and Select-Object -First skip the end block, and SQL Server allows only
            # one dedicated admin connection per instance.
            if ($dacOpened) {
                $null = $sourceServerDac | Disconnect-DbaInstance -WhatIf:$false
                $dacOpened = $false
            }
        }
    }
    end {
        if ($dacOpened) {
            $null = $sourceServerDac | Disconnect-DbaInstance -WhatIf:$false
        }
        if (Test-FunctionInterrupt) { return }
        $totaltime = ($elapsed.Elapsed.toString().Split(".")[0])
        Write-Message -Level Verbose -Message "SQL Server migration complete."
        Write-Message -Level Verbose -Message "Migration started: $started"
        Write-Message -Level Verbose -Message "Migration completed: $(Get-Date)"
        Write-Message -Level Verbose -Message "Total Elapsed time: $totaltime"
    }
}