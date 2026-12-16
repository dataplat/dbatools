function Export-DbaInstance {
    <#
    .SYNOPSIS
        Exports complete SQL Server instance configuration as T-SQL scripts for migration or disaster recovery

    .DESCRIPTION
        Export-DbaInstance consolidates most of the export scripts in dbatools into one command that captures everything needed to recreate or migrate a SQL Server instance.

        This command saves hours of manual work when migrating instances to new servers, creating disaster recovery scripts, or documenting configurations for compliance. It generates individual T-SQL script files for each component type, organized in a timestamped folder structure that's perfect for version control or automated deployment pipelines.

        Unless an -Exclude is specified, it exports:

        All database 'restore from backup' scripts.  Note: if a database does not have a backup the 'restore from backup' script won't be generated.
        All logins.
        All database mail objects.
        All credentials.
        All objects within the Job Server (SQL Agent).
        All linked servers.
        All groups and servers within Central Management Server.
        All SQL Server configuration objects (everything in sp_configure).
        All user objects in system databases.
        All system triggers.
        All system backup devices.
        All Audits.
        All Endpoints.
        All Extended Events.
        All Policy Management objects.
        All Resource Governor objects.
        All Server Audit Specifications.
        All Custom Errors (User Defined Messages).
        All Server Roles.
        All Availability Groups.
        All OLEDB Providers.

        When -IncludeDbMasterKey is specified: all database certificates (exported as .cer files; private keys exported as .pvk files when -EncryptionPassword is provided) and all database master keys encrypted with the -EncryptionPassword.

        The exported files are written to a folder using the naming convention "machinename$instance-yyyyMMddHHmmss", making it easy to identify the source instance and export timestamp.

        This command is particularly valuable for:
        - Instance migrations when moving to new hardware or cloud platforms
        - Creating standardized development and test environments that match production
        - Disaster recovery planning by maintaining current configuration snapshots
        - Compliance documentation that automatically captures security settings and configurations
        - Change management workflows where you need baseline configurations before major updates

        Two folder management options are supported:
        1. Default behavior creates new timestamped folders for historical archiving
        2. Using -Force overwrites files in the same location, ideal for scheduled exports that feed into version control systems

        Exporting credentials and linked servers includes their stored passwords. Decrypting those requires a dedicated admin connection (DAC) to the instance and Windows administrator access to its host; when this command runs on a different machine than the instance, that means remote admin connections enabled on the instance, its DAC TCP port reachable, and PowerShell remoting to its host. As SQL Server only allows one DAC per instance, this command opens a single one and hands it to both export operations instead of letting each open its own. See Export-DbaCredential and Export-DbaLinkedServer for the details and prerequisites. With the configuration commands.passworddecryption.dac set to Local, this command opens no DAC, and both export operations read the passwords over a DAC on the host of the instance instead; see Export-DbaCredential.

        Use -ExcludePassword, or exclude both Credentials and LinkedServers, if no DAC should be opened at all.

        For more granular control, please use one of the -Exclude parameters and use the other functions available within the dbatools module.

    .PARAMETER SqlInstance
        The target SQL Server instances

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Credential
        Alternative Windows credentials for exporting Linked Servers and Credentials. Accepts credential objects (Get-Credential)

    .PARAMETER Path
        Specifies the root directory where export files will be created in a timestamped subfolder.
        Defaults to the dbatools export path configuration setting, typically Documents\DbatoolsExport.

    .PARAMETER WithReplace
        Adds WITH REPLACE option to generated database restore scripts, allowing restore over existing databases.
        Use this when you need the restore scripts to overwrite databases that already exist on the target server.

    .PARAMETER NoRecovery
        Generates database restore scripts with NORECOVERY option, leaving databases in restoring state.
        Essential for log shipping scenarios or when you need to apply additional transaction log backups after the initial restore.

    .PARAMETER AzureCredential
        Specifies the Azure storage credential name for accessing backups stored in Azure Blob Storage.
        Required when generating restore scripts for databases backed up to Azure storage containers.

    .PARAMETER IncludeDbMasterKey
        When specified, exports database certificates (.cer files) and database master keys (.key files) to the export directory.
        Certificate private keys (.pvk files) are also exported when -EncryptionPassword is provided.
        Database master keys require -EncryptionPassword to be specified; if omitted, only certificates are exported.
        Use -Exclude DbCertificates to suppress certificate export while still exporting master keys.

    .PARAMETER EncryptionPassword
        Secure password used to encrypt exported certificate private key files (.pvk) and database master key backups (.key).
        When specified with -IncludeDbMasterKey, enables export of private keys alongside certificates and also backs up database master keys.
        Required for database master key export; optional for certificate export (without it only .cer files are generated).

    .PARAMETER DecryptionPassword
        Password required to decrypt the certificate's existing private key before it can be re-encrypted for backup.
        Use this when certificates were originally created with a password or imported from a password-protected source.
        Only applies when -IncludeDbMasterKey is specified and DbCertificates is not in -Exclude.

    .PARAMETER Exclude
        Skips specific object types from the export to reduce scope or avoid problematic areas.
        Useful when you only need certain components or when specific features cause export issues in your environment.
        Valid values: Databases, Logins, AgentServer, Credentials, LinkedServers, SpConfigure, CentralManagementServer, DatabaseMail, SysDbUserObjects, SystemTriggers, BackupDevices, Audits, Endpoints, ExtendedEvents, PolicyManagement, ResourceGovernor, ServerAuditSpecifications, CustomErrors, ServerRoles, AvailabilityGroups, ReplicationSettings, OleDbProvider, DbCertificates.

    .PARAMETER BatchSeparator
        Defines the T-SQL batch separator used in generated scripts, defaults to "GO".
        Change this if your deployment tools or target environment requires a different batch separator like semicolon or custom delimiter.

    .PARAMETER NoPrefix
        Removes header comments from generated scripts that normally include creation timestamp and dbatools version.
        Use this for cleaner scripts when feeding into version control systems or automated deployment pipelines that don't need metadata headers.

    .PARAMETER ExcludePassword
        Omits passwords from exported scripts for logins, credentials, and linked servers, replacing them with placeholder text.
        Essential for security compliance when export scripts will be stored in version control or shared with other team members.
        Also use it when the dedicated admin connection or PowerShell remoting described above is not available, because the export then needs neither.

    .PARAMETER ScriptingOption
        Provides a Microsoft.SqlServer.Management.Smo.ScriptingOptions object to customize script generation behavior.
        Use this to control advanced scripting options like check constraints, triggers, indexes, or permissions that aren't controlled by other parameters.

    .PARAMETER Force
        Overwrites existing export files and uses a static folder name without timestamp.
        Ideal for scheduled exports that always write to the same location, such as automated backup documentation or CI/CD integration.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Export
        Author: Chrissy LeMaire (@cl), netnerds.net

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Export-DbaInstance

    .OUTPUTS
        System.IO.FileInfo

        Returns one or more FileInfo objects representing the exported SQL script files and configuration files created during the instance export. Each file represents a different component type being exported (logins, jobs, credentials, etc.).

        The command returns file objects for successfully created export files, such as:
        - sp_configure.sql: SQL Server configuration settings
        - customererrors.sql: User-defined error messages
        - serverroles.sql: Server role definitions
        - credentials.sql: SQL credentials
        - logins.sql: SQL Server logins
        - dbmail.sql: Database Mail configuration
        - regserver.xml: Central Management Server registration settings
        - backupdevices.sql: Backup device definitions
        - linkedservers.sql: Linked server configurations
        - servertriggers.sql: Server-level triggers
        - databases.sql: Database restore scripts
        - audits.sql: Server audits
        - auditspecs.sql: Server audit specifications
        - endpoints.sql: Server endpoints
        - policymanagement.sql: Policy-Based Management policies and conditions
        - resourcegov.sql: Resource Governor configuration
        - extendedevents.sql: Extended Events sessions
        - sqlagent.sql: SQL Agent jobs, schedules, operators, alerts, and proxies
        - replication.sql: Replication settings
        - userobjectsinsysdbs.sql: User-created objects in system databases
        - AvailabilityGroups.sql: Availability Groups configuration
        - OleDbProvider.sql: OLEDB provider configuration
        - *.cer: Database certificate backups when -IncludeDbMasterKey is specified
        - *.pvk: Database certificate private key backups when -IncludeDbMasterKey and -EncryptionPassword are specified
        - *.key: Database master key backups when -IncludeDbMasterKey and -EncryptionPassword are specified

        Files are returned only if they were successfully created and are not excluded via the -Exclude parameter.
        The -ErrorAction Ignore used in Get-ChildItem means that if a file is not created, no error object is returned for that file.

        All FileInfo properties are accessible, including:
        - FullName: Complete path to the exported file
        - Name: File name
        - Length: File size in bytes
        - CreationTime: When the file was created
        - LastWriteTime: When the file was last written

    .EXAMPLE
        PS C:\> Export-DbaInstance -SqlInstance sqlserver\instance

        All databases, logins, job objects and sp_configure options will be exported from sqlserver\instance to an automatically generated folder name in Documents. For example, %userprofile%\Documents\DbatoolsExport\sqldev1$sqlcluster-20201108140000

    .EXAMPLE
        PS C:\> Export-DbaInstance -SqlInstance sqlcluster -Exclude Databases, Logins -Path C:\dr\sqlcluster

        Exports everything but logins and database restore scripts to a folder such as C:\dr\sqlcluster\sqldev1$sqlcluster-20201108140000

    .EXAMPLE
        PS C:\> Export-DbaInstance -SqlInstance sqlcluster -Path C:\servers\ -NoPrefix

        Exports everything to a folder such as C:\servers\sqldev1$sqlcluster-20201108140000 but scripts will not include prefix information.

    .EXAMPLE
        PS C:\> Export-DbaInstance -SqlInstance sqlcluster -Path C:\servers\ -Force

        Exports everything to a folder such as C:\servers\sqldev1$sqlcluster and will overwrite/refresh existing files in that folder. Note: when the -Force param is used the generated folder name will not include a timestamp. This supports the use case of running Export-DbaInstance on a schedule and writing to the same dir each time.
    #>
    [CmdletBinding()]
    param (
        [parameter(Mandatory, ValueFromPipeline)]
        [DbaInstanceParameter[]]$SqlInstance,
        [PSCredential]$SqlCredential,
        [PSCredential]$Credential,
        [Alias("FilePath")]
        [string]$Path = (Get-DbatoolsConfigValue -FullName 'Path.DbatoolsExport'),
        [switch]$NoRecovery,
        [string]$AzureCredential,
        [switch]$IncludeDbMasterKey,
        [Security.SecureString]$EncryptionPassword,
        [Security.SecureString]$DecryptionPassword,
        [ValidateSet('AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'DbCertificates', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider')]
        [string[]]$Exclude,
        [string]$BatchSeparator = (Get-DbatoolsConfigValue -FullName 'formatting.batchseparator'),
        [Microsoft.SqlServer.Management.Smo.ScriptingOptions]$ScriptingOption,
        [switch]$NoPrefix = $false,
        [switch]$ExcludePassword,
        [switch]$Force,
        [switch]$EnableException
    )
    begin {
        $null = Test-ExportDirectory -Path $Path

        if (-not $ScriptingOption) {
            $ScriptingOption = New-DbaScriptingOption
        }

        $elapsed = [System.Diagnostics.Stopwatch]::StartNew()
        $started = Get-Date

        $eol = [System.Environment]::NewLine

        function Get-ExportedFileInfo {
            param (
                [Parameter(Mandatory)]
                [object]$Server,
                [Parameter(Mandatory)]
                [string]$SourcePath,
                [Parameter(Mandatory)]
                [string]$DestinationDirectory,
                [switch]$CopyFromServer
            )

            if ([string]::IsNullOrWhiteSpace($SourcePath) -or $SourcePath -eq "Password required to export key") {
                return
            }

            $targetPath = $SourcePath
            if ($CopyFromServer) {
                $sourcePathUnc = Join-AdminUnc -Servername $Server.ComputerName -Filepath $SourcePath
                $targetPath = Join-Path -Path $DestinationDirectory -ChildPath (Split-Path -Path $SourcePath -Leaf)

                try {
                    Copy-Item -Path $sourcePathUnc -Destination $targetPath -Force -ErrorAction Stop
                } catch {
                    Stop-Function -Message "Failed to copy staged export artifact $SourcePath from $($Server.DomainInstanceName) to $DestinationDirectory." -ErrorRecord $_ -Target $SourcePath
                    return
                }

                try {
                    Remove-Item -Path $sourcePathUnc -Force -ErrorAction Stop
                } catch {
                    Write-Message -Level Verbose -Message "Failed to remove staged export artifact $sourcePathUnc."
                }
            }

            Get-ChildItem -ErrorAction Ignore -Path $targetPath
        }
    }
    process {
        if (Test-FunctionInterrupt) { return }
        foreach ($instance in $SqlInstance) {
            $stepCounter = 0
            try {
                $server = $null
                $dacOpened = $false
                try {
                    # Do we need a dedicated admin connection for password retrieval?
                    # If not both are excluded, we do
                    $dacNeeded = $Exclude -notcontains 'Credentials' -or $Exclude -notcontains 'LinkedServers'
                    # If passwords are excluded, we don't need a DAC
                    if ($ExcludePassword) { $dacNeeded = $false }

                    # Do we have a dedicated admin connection already?
                    $dacConnected = Test-DacConnection -InputObject $instance

                    # With the configuration commands.passworddecryption.dac set to Local, Export-DbaCredential and Export-DbaLinkedServer read
                    # the passwords over a dedicated admin connection on the host, so none is opened here. One that is passed in is still used.
                    if ($dacNeeded -and -not $dacConnected -and (Get-DbatoolsConfigValue -FullName "commands.passworddecryption.dac") -eq "Local") {
                        Write-Message -Level Verbose -Message "The passwords are read over a dedicated admin connection on the host."
                        $dacNeeded = $false
                    }

                    if ($dacNeeded) {
                        if ($dacConnected) {
                            Write-Message -Level Verbose -Message "Reusing dedicated admin connection for password retrieval."
                            $server = $instance.InputObject
                        } else {
                            Write-Message -Level Verbose -Message "Opening dedicated admin connection for password retrieval."
                            try {
                                $server = Connect-DbaInstance -SqlInstance $instance -SqlCredential $SqlCredential -MinimumVersion 10 -DedicatedAdminConnection -WarningAction SilentlyContinue
                            } catch {
                                $splatDacFailure = @{
                                    Message     = (Get-DacFailureMessage -SqlInstance $instance)
                                    Category    = "ConnectionError"
                                    ErrorRecord = $_
                                    Target      = $instance
                                    Continue    = $true
                                }
                                Stop-Function @splatDacFailure
                            }
                            $dacOpened = $true
                        }
                    } else {
                        Write-Message -Level Verbose -Message "Opening or reusing normal connection because passwords are excluded or read on the host."
                        $server = Connect-DbaInstance -SqlInstance $instance -SqlCredential $SqlCredential -MinimumVersion 10
                    }
                } catch {
                    Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $instance -Continue
                }

                if ($Force) {
                    # when the caller requests to overwrite existing scripts we won't add the dynamic timestamp to the folder name, so that a pre-existing location can be overwritten.
                    $exportPath = Join-DbaPath -Path $Path -Child "$($server.DomainInstanceName.replace('\', '$'))"
                } else {
                    $timeNow = (Get-Date -UFormat (Get-DbatoolsConfigValue -FullName 'formatting.uformat'))
                    $exportPath = Join-DbaPath -Path $Path -Child "$($server.DomainInstanceName.replace('\', '$'))-$timeNow"
                }

                # Ensure the export dir exists.
                if (-not (Test-Path $exportPath)) {
                    try {
                        $null = New-Item -ItemType Directory -Path $exportPath -Force -ErrorAction Stop
                    } catch {
                        Stop-Function -Message "Failure" -ErrorRecord $_
                        return
                    }
                }

                try {
                    $copyDbKeyExports = $false
                    if ($IncludeDbMasterKey) {
                        $copyDbKeyExports = -not (Test-DbaPath -SqlInstance $server -Path $exportPath)
                        if ($copyDbKeyExports) {
                            Write-Message -Level Verbose -Message "Export path $exportPath is not accessible from $($server.DomainInstanceName). Database certificates and keys will be staged on the SQL Server host and copied back to the export directory."
                        }
                    }

                    if ($Exclude -notcontains 'SpConfigure') {
                        Write-Message -Level Verbose -Message "Exporting SQL Server Configuration"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting SQL Server Configuration"
                        Export-DbaSpConfigure -SqlInstance $server -FilePath "$exportPath\sp_configure.sql" -EnableException:$EnableException
                        # no call to Get-ChildItem because Export-DbaSpConfigure does it
                    }

                    if ($Exclude -notcontains 'CustomErrors') {
                        Write-Message -Level Verbose -Message "Exporting custom errors (user defined messages)"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting custom errors (user defined messages)"
                        # sp_addmessage rejects a localized message whose us_english version does not exist yet,
                        # and SMO returns the messages sorted by language name. So we script all us_english
                        # messages first, the same way Copy-DbaCustomError orders them.
                        $allCustomErrors = @(Get-DbaCustomError -SqlInstance $server -EnableException:$EnableException)
                        $orderedCustomErrors = @($allCustomErrors | Where-Object Language -eq "us_english")
                        $orderedCustomErrors += $allCustomErrors | Where-Object Language -ne "us_english"
                        $null = $orderedCustomErrors | Export-DbaScript -FilePath "$exportPath\customererrors.sql" -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\customererrors.sql"
                    }

                    if ($Exclude -notcontains 'ServerRoles') {
                        Write-Message -Level Verbose -Message "Exporting server roles"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting server roles"
                        $null = Get-DbaServerRole -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\serverroles.sql" -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\serverroles.sql"
                    }

                    if ($Exclude -notcontains 'Credentials') {
                        Write-Message -Level Verbose -Message "Exporting SQL credentials"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting SQL credentials"
                        # With Local, the passwords can fail to be read inside Export-DbaCredential, which then writes and returns
                        # no file, while -Force keeps the file of an earlier export here. So its own output is returned.
                        $splatExportCredential = @{
                            SqlInstance     = $server
                            Credential      = $Credential
                            FilePath        = "$exportPath\credentials.sql"
                            ExcludePassword = $ExcludePassword
                            Passthru        = $false
                            EnableException = $EnableException
                        }
                        Export-DbaCredential @splatExportCredential
                    }

                    if ($Exclude -notcontains 'Logins') {
                        Write-Message -Level Verbose -Message "Exporting logins"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting logins"
                        Export-DbaLogin -SqlInstance $server -FilePath "$exportPath\logins.sql" -ExcludePassword:$ExcludePassword -NoPrefix:$NoPrefix -WarningAction SilentlyContinue -EnableException:$EnableException
                        # no call to Get-ChildItem because Export-DbaLogin does it
                    }

                    if ($Exclude -notcontains 'DatabaseMail') {
                        Write-Message -Level Verbose -Message "Exporting database mail"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting database mail"
                        # The first invocation to Export-DbaScript needs to have -Append:$false so that the previous file contents are discarded. Otherwise, the file would end up with duplicate SQL.
                        # The subsequent calls to Export-DbaScript need to have -Append:$true because this is a multi-step export and the objects are written to the same file.
                        $null = Get-DbaDbMailConfig -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\dbmail.sql" -Append:$false -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        $null = Get-DbaDbMailAccount -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\dbmail.sql" -Append:$true -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        $null = Get-DbaDbMailProfile -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\dbmail.sql" -Append:$true -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        $null = Get-DbaDbMailServer -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\dbmail.sql" -Append:$true -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException

                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\dbmail.sql"
                    }

                    if ($Exclude -notcontains 'CentralManagementServer') {
                        Write-Message -Level Verbose -Message "Exporting Central Management Server"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting Central Management Server"
                        $outputFilePath = "$exportPath\regserver.xml"
                        $null = Export-DbaRegServer -SqlInstance $server -FilePath $outputFilePath -Overwrite:$Force -EnableException:$EnableException
                        Get-ChildItem -ErrorAction Ignore -Path $outputFilePath
                    }

                    if ($Exclude -notcontains 'BackupDevices') {
                        Write-Message -Level Verbose -Message "Exporting Backup Devices"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting Backup Devices"
                        $null = Get-DbaBackupDevice -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\backupdevices.sql" -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\backupdevices.sql"
                    }

                    if ($Exclude -notcontains 'LinkedServers') {
                        Write-Message -Level Verbose -Message "Exporting linked servers"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting linked servers"
                        Export-DbaLinkedServer -SqlInstance $server -FilePath "$exportPath\linkedservers.sql" -Credential $Credential -ExcludePassword:$ExcludePassword -EnableException:$EnableException
                        # no call to Get-ChildItem because Export-DbaLinkedServer does it
                    }

                    if ($Exclude -notcontains 'SystemTriggers') {
                        Write-Message -Level Verbose -Message "Exporting System Triggers"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting System Triggers"
                        $null = Get-DbaInstanceTrigger -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\servertriggers.sql" -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        $triggers = Get-Content -Path "$exportPath\servertriggers.sql" -Raw -ErrorAction Ignore
                        if ($triggers) {
                            $triggers = $triggers.ToString() -replace 'CREATE TRIGGER', "$BatchSeparator$($eol)CREATE TRIGGER"
                            $triggers = $triggers.ToString() -replace 'ENABLE TRIGGER', "$BatchSeparator$($eol)ENABLE TRIGGER"
                            $null = $triggers | Set-Content -Path "$exportPath\servertriggers.sql" -Force
                            Get-ChildItem -ErrorAction Ignore -Path "$exportPath\servertriggers.sql"
                        }
                    }

                    if ($Exclude -notcontains 'Databases') {
                        Write-Message -Level Verbose -Message "Exporting database restores"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting database restores"
                        Get-DbaDbBackupHistory -SqlInstance $server -Last -WarningAction SilentlyContinue -EnableException:$EnableException | Restore-DbaDatabase -SqlInstance $server -NoRecovery:$NoRecovery -WithReplace -OutputScriptOnly -WarningAction SilentlyContinue -AzureCredential $AzureCredential -EnableException:$EnableException | Out-File -FilePath "$exportPath\databases.sql"
                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\databases.sql"
                    }

                    if ($Exclude -notcontains 'Audits') {
                        Write-Message -Level Verbose -Message "Exporting Audits"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting Audits"
                        $null = Get-DbaInstanceAudit -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\audits.sql" -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\audits.sql"
                    }

                    if ($Exclude -notcontains 'ServerAuditSpecifications') {
                        Write-Message -Level Verbose -Message "Exporting Server Audit Specifications"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting Server Audit Specifications"
                        $null = Get-DbaInstanceAuditSpecification -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\auditspecs.sql" -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\auditspecs.sql"
                    }

                    if ($Exclude -notcontains 'Endpoints') {
                        Write-Message -Level Verbose -Message "Exporting Endpoints"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting Endpoints"
                        $null = Get-DbaEndpoint -SqlInstance $server -EnableException:$EnableException | Where-Object IsSystemObject -EQ $false | Export-DbaScript -FilePath "$exportPath\endpoints.sql" -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\endpoints.sql"
                    }

                    if ($Exclude -notcontains "PolicyManagement" -and ($IsLinux -or $IsMacOS)) {
                        Write-Message -Level Verbose -Message "Skipping Policy Management -- not supported on Linux or macOS"
                    }
                    if ($Exclude -notcontains "PolicyManagement" -and -not ($IsLinux -or $IsMacOS)) {
                        Write-Message -Level Verbose -Message "Exporting Policy Management"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting Policy Management"

                        $outputFilePath = "$exportPath\policymanagement.sql"
                        $scriptText = ""
                        $policyObjects = @()

                        # the policy objects are a different set of classes and are not compatible with the SMO object usage in Export-DbaScript

                        $policyObjects += Get-DbaPbmCondition -SqlInstance $server -EnableException:$EnableException
                        $policyObjects += Get-DbaPbmObjectSet -SqlInstance $server -EnableException:$EnableException
                        $policyObjects += Get-DbaPbmPolicy -SqlInstance $server -EnableException:$EnableException

                        foreach ($policyObject in $policyObjects) {
                            $tsqlScript = $policyObject.ScriptCreate()
                            $scriptText += $tsqlScript.GetScript() + "$eol$BatchSeparator$eol$eol"
                        }

                        Set-Content -Path $outputFilePath -Value $scriptText

                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\policymanagement.sql"
                    }

                    if ($Exclude -notcontains 'ResourceGovernor') {
                        Write-Message -Level Verbose -Message "Exporting Resource Governor"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting Resource Governor"
                        # The first invocation to Export-DbaScript needs to have -Append:$false so that the previous file contents are discarded. Otherwise, the file would end up with duplicate SQL.
                        # The subsequent calls to Export-DbaScript need to have -Append:$true because this is a multi-step export and the objects are written to the same file.
                        $null = Get-DbaRgClassifierFunction -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\resourcegov.sql" -Append:$false -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        $null = Get-DbaRgResourcePool -SqlInstance $server -EnableException:$EnableException | Where-Object Name -NotIn 'default', 'internal' | Export-DbaScript -FilePath "$exportPath\resourcegov.sql" -Append:$true -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        $null = Get-DbaRgWorkloadGroup -SqlInstance $server -EnableException:$EnableException | Where-Object Name -NotIn 'default', 'internal' | Export-DbaScript -FilePath "$exportPath\resourcegov.sql" -Append:$true -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        $null = Get-DbaResourceGovernor -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\resourcegov.sql" -Append:$true -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\resourcegov.sql"
                    }

                    if ($Exclude -notcontains 'ExtendedEvents') {
                        Write-Message -Level Verbose -Message "Exporting Extended Events"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting Extended Events"
                        $null = Get-DbaXESession -SqlInstance $server -EnableException:$EnableException | Export-DbaXESession -FilePath "$exportPath\extendedevents.sql" -BatchSeparator $BatchSeparator -NoPrefix:$NoPrefix -EnableException:$EnableException
                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\extendedevents.sql"
                    }

                    if ($Exclude -notcontains 'AgentServer') {
                        Write-Message -Level Verbose -Message "Exporting job server"

                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting job server"
                        # The first invocation to Export-DbaScript needs to have -Append:$false so that the previous file contents are discarded. Otherwise, the file would end up with duplicate SQL.
                        # The subsequent calls to Export-DbaScript need to have -Append:$true because this is a multi-step export and the objects are written to the same file.
                        $null = Get-DbaAgentJobCategory -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\sqlagent.sql" -Append:$false -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        $null = Get-DbaAgentOperator -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\sqlagent.sql" -Append:$true -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        $null = Get-DbaAgentAlert -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\sqlagent.sql" -Append:$true -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        $null = Get-DbaAgentProxy -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\sqlagent.sql" -Append:$true -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        $null = Get-DbaAgentSchedule -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\sqlagent.sql" -Append:$true -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        $null = Get-DbaAgentJob -SqlInstance $server -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\sqlagent.sql" -Append:$true -BatchSeparator $BatchSeparator -ScriptingOptionsObject $ScriptingOption -NoPrefix:$NoPrefix -EnableException:$EnableException
                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\sqlagent.sql"
                    }

                    if ($Exclude -notcontains 'ReplicationSettings') {
                        Write-Message -Level Verbose -Message "Exporting replication settings"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting replication settings"

                        try {
                            $null = Export-DbaReplServerSetting -SqlInstance $instance -SqlCredential $SqlCredential -FilePath "$exportPath\replication.sql" -EnableException
                            Get-ChildItem -ErrorAction Ignore -Path "$exportPath\replication.sql"
                        } catch {
                            Write-Message -Level Verbose -Message "Replication failed, skipping"
                        }
                    }

                    if ($Exclude -notcontains 'SysDbUserObjects') {
                        Write-Message -Level Verbose -Message "Exporting user objects in system databases (this can take a minute)."
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting user objects in system databases (this can take a minute)."
                        $outputFile = "$exportPath\userobjectsinsysdbs.sql"
                        $sysDbUserObjects = Export-DbaSysDbUserObject -SqlInstance $server -BatchSeparator $BatchSeparator -NoPrefix:$NoPrefix -ScriptingOptionsObject $ScriptingOption -PassThru -EnableException:$EnableException
                        Set-Content -Path $outputFile -Value $sysDbUserObjects # this approach is needed because -Append is used in Export-DbaSysDbUserObject.ps1
                        Get-ChildItem -ErrorAction Ignore -Path $outputFile
                    }

                    if ($Exclude -notcontains 'AvailabilityGroups') {
                        Write-Message -Level Verbose -Message "Exporting availability group"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting availability groups"
                        $null = Get-DbaAvailabilityGroup -SqlInstance $server -WarningAction SilentlyContinue -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\AvailabilityGroups.sql" -BatchSeparator $BatchSeparator -NoPrefix:$NoPrefix -ScriptingOptionsObject $ScriptingOption -EnableException:$EnableException
                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\AvailabilityGroups.sql"
                    }

                    if ($Exclude -notcontains 'OleDbProvider') {
                        Write-Message -Level Verbose -Message "Exporting OLEDB Providers"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting OLEDB Providers"
                        $null = Get-DbaOleDbProvider -SqlInstance $server -WarningAction SilentlyContinue -EnableException:$EnableException | Export-DbaScript -FilePath "$exportPath\OleDbProvider.sql" -BatchSeparator $BatchSeparator -NoPrefix:$NoPrefix -ScriptingOptionsObject $ScriptingOption -EnableException:$EnableException
                        Get-ChildItem -ErrorAction Ignore -Path "$exportPath\oledbprovider.sql"
                    }

                    if ($IncludeDbMasterKey -and $Exclude -notcontains 'DbCertificates') {
                        Write-Message -Level Verbose -Message "Exporting database certificates"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting database certificates"
                        $splatDbCert = @{
                            SqlInstance     = $server
                            EnableException = $EnableException
                        }
                        if (-not $copyDbKeyExports) {
                            $splatDbCert["Path"] = $exportPath
                        }
                        if ($EncryptionPassword) {
                            $splatDbCert["EncryptionPassword"] = $EncryptionPassword
                        }
                        if ($DecryptionPassword) {
                            $splatDbCert["DecryptionPassword"] = $DecryptionPassword
                        }
                        $databaseCertificates = Backup-DbaDbCertificate @splatDbCert
                        foreach ($databaseCertificate in $databaseCertificates) {
                            Get-ExportedFileInfo -Server $server -SourcePath $databaseCertificate.Path -DestinationDirectory $exportPath -CopyFromServer:$copyDbKeyExports
                            Get-ExportedFileInfo -Server $server -SourcePath $databaseCertificate.Key -DestinationDirectory $exportPath -CopyFromServer:$copyDbKeyExports
                        }
                    }

                    if ($IncludeDbMasterKey -and $EncryptionPassword) {
                        Write-Message -Level Verbose -Message "Exporting database master keys"
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Exporting database master keys"
                        $splatMasterKey = @{
                            SqlInstance     = $server
                            SecurePassword  = $EncryptionPassword
                            EnableException = $EnableException
                        }
                        if (-not $copyDbKeyExports) {
                            $splatMasterKey["Path"] = $exportPath
                        }
                        $databaseMasterKeys = Backup-DbaDbMasterKey @splatMasterKey
                        foreach ($databaseMasterKey in $databaseMasterKeys) {
                            Get-ExportedFileInfo -Server $server -SourcePath $databaseMasterKey.Filename -DestinationDirectory $exportPath -CopyFromServer:$copyDbKeyExports
                        }
                    } elseif ($IncludeDbMasterKey -and -not $EncryptionPassword) {
                        Write-Message -Level Warning -Message "IncludeDbMasterKey was specified but no EncryptionPassword was provided. Skipping database master key export."
                    }
                } catch {
                    Stop-Function -Message "Failure" -ErrorRecord $_ -Continue
                }
            } finally {
                Write-Progress -Activity "Performing Instance Export for $instance" -Completed
                if ($dacOpened -and $null -ne $server) {
                    $null = $server | Disconnect-DbaInstance -WhatIf:$false
                }
            }
        }
    }
    end {
        $totalTime = ($elapsed.Elapsed.toString().Split(".")[0])
        Write-Message -Level Verbose -Message "SQL Server export complete."
        Write-Message -Level Verbose -Message "Export started: $started"
        Write-Message -Level Verbose -Message "Export completed: $(Get-Date)"
        Write-Message -Level Verbose -Message "Total Elapsed time: $totalTime"
    }
}