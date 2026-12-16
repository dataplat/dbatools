function Install-DbaMaintenanceSolution {
    <#
    .SYNOPSIS
        Installs Ola Hallengren's Maintenance Solution stored procedures and optional SQL Agent jobs for automated database maintenance

    .DESCRIPTION
        Deploys Ola Hallengren's comprehensive maintenance framework including DatabaseBackup, DatabaseIntegrityCheck, IndexOptimize, and CommandExecute stored procedures to automate backup, DBCC checks, and index maintenance tasks. Optionally creates pre-configured SQL Agent jobs with intelligent scheduling for daily, weekly, and log backup routines. Replaces manual maintenance scripting with industry-standard procedures used by thousands of SQL Server environments worldwide.

        The Maintenance Solution is compatible with SQL Server 2017 and later.
        For earlier versions, please use the version of Ola Hallengren's scripts that corresponds to your SQL Server version.
        You can find the appropriate version of the scripts at https://ola.hallengren.com/downloads.html.

    .PARAMETER SqlInstance
        The target SQL Server instance onto which the Maintenance Solution will be installed.

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Database
        Specifies the database where Ola Hallengren's maintenance solution objects will be installed. Defaults to master.
        Consider using a dedicated DBA or maintenance database instead of master to keep system databases clean and simplify backup strategies.

    .PARAMETER BackupLocation
        Sets the root directory path where backup files will be stored by the maintenance jobs. Defaults to the instance's default backup location.
        Specify this when you need backups in a specific location for storage policies, network shares, or disk space management.

    .PARAMETER CleanupTime
        Defines retention period in hours before backup files are automatically deleted by cleanup jobs.
        Only used when InstallJobs is specified. Common values: 168 hours (1 week), 720 hours (30 days), or 2160 hours (90 days).

    .PARAMETER OutputFileDirectory
        Sets the directory path where SQL Agent jobs will write their output log files during maintenance operations.
        Use this to centralize job output logs for monitoring and troubleshooting maintenance activities.

    .PARAMETER ReplaceExisting
        Forces replacement of existing Ola Hallengren objects including stored procedures and SQL Agent jobs.
        Use this when upgrading to newer versions of the maintenance solution or when previous installations need to be refreshed.
        CommandLog and Queue tables are only dropped when LogToTable or InstallParallel switches are also specified.

    .PARAMETER LogToTable
        Enables command logging to the CommandLog table for tracking maintenance operation history and performance.
        Essential for monitoring backup completion times, index maintenance duration, and troubleshooting failed operations.

    .PARAMETER Solution
        Determines which maintenance components to install: All, Backup, IntegrityCheck, or IndexOptimize.
        Use specific components when you only need certain maintenance functions or want to install different parts on different servers.

    .PARAMETER InstallJobs
        Creates pre-configured SQL Agent jobs for automated execution of backup, integrity check, and index maintenance tasks.
        Without this switch, only the stored procedures are installed and must be scheduled manually or called from custom jobs.

    .PARAMETER AutoScheduleJobs
        Automatically creates optimized job schedules for backup operations when InstallJobs is specified. Valid values: WeeklyFull, DailyFull, NoDiff, FifteenMinuteLog, HourlyLog.
        Specify exactly one full backup cadence, WeeklyFull or DailyFull, and optionally combine it with NoDiff, FifteenMinuteLog, or HourlyLog.
        WeeklyFull creates weekly full backups, daily differentials, and 15-minute log backups. DailyFull skips differentials. Use HourlyLog for less frequent transaction log backups.
        System databases are always backed up daily regardless of user database schedule. Automatically resolves schedule conflicts by adjusting start times.

    .PARAMETER StartTime
        Sets the preferred start time for automatically scheduled jobs in HHMMSS format. Defaults to 011500 (1:15 AM).
        The system automatically adjusts this time if conflicts exist with other scheduled jobs. Choose off-peak hours to minimize impact on production workloads.

    .PARAMETER LocalFile
        Specifies path to a local zip file containing Ola Hallengren's maintenance solution instead of downloading from GitHub.
        Use this in environments without internet access or when you need to install a specific version for consistency across multiple servers.

    .PARAMETER Force
        Forces fresh download of the maintenance solution from GitHub, bypassing any locally cached version.
        Use this to ensure you're installing the latest version when the cache might contain an older release.

    .PARAMETER WhatIf
        If this switch is enabled, no actions are performed but informational messages will be displayed that explain what would happen if the command were to run.

    .PARAMETER Confirm
        If this switch is enabled, you will be prompted for confirmation before executing any operations that change state.

    .PARAMETER InstallParallel
        Creates Queue and QueueDatabase tables required for parallel execution of maintenance operations across multiple databases.
        Enable this when you have many databases and want to run maintenance tasks concurrently to reduce overall completion time.

    .PARAMETER ChangeBackupType
        Enables automatic backup type conversion when a full backup is missing. When enabled, differential backups automatically become full backups,
        and log backups become full or differential backups as appropriate. Only applies when InstallJobs is specified.
        This ensures backup chains remain valid even if scheduled full backups fail or are missed.

    .PARAMETER Compress
        Controls backup compression in job commands. Valid values: Default, ForceOn, ForceOff, Remove.
        Default: does not include @Compress in job text, so the SQL Server instance's compression setting applies.
        ForceOn: explicitly sets @Compress = 'Y' in job commands.
        ForceOff: explicitly sets @Compress = 'N' in job commands.
        Remove: removes @Compress from job commands if present.
        Only applies when InstallJobs is specified.

    .PARAMETER CopyOnly
        Creates copy-only backups that do not affect the normal backup sequence. Copy-only backups do not break the differential backup chain
        and are ideal for ad-hoc backups, backup verification, or sending backups to external systems without impacting regular backup schedules.
        Only applies when InstallJobs is specified.

    .PARAMETER Verify
        Controls backup verification in job commands. Valid values: Default, ForceOn, ForceOff, Remove.
        Default: uses Ola's default, which includes @Verify = 'Y' in job commands.
        ForceOn: explicitly sets @Verify = 'Y' in job commands.
        ForceOff: explicitly sets @Verify = 'N' in job commands.
        Remove: removes @Verify from job commands, letting the stored procedure's built-in default apply.
        Only applies when InstallJobs is specified.

    .PARAMETER CheckSum
        Controls checksum validation in job commands. Valid values: Default, ForceOn, ForceOff, Remove.
        Default: uses Ola's default, which includes @Checksum = 'Y' in job commands.
        ForceOn: explicitly sets @Checksum = 'Y' in job commands.
        ForceOff: explicitly sets @Checksum = 'N' in job commands.
        Remove: removes @Checksum from job commands, letting the stored procedure's built-in default apply.
        Only applies when InstallJobs is specified.

    .PARAMETER ModificationLevel
        Specifies minimum modification percentage required before ChangeBackupType converts a differential backup to full backup.
        Valid range: 0-100. Use this with ChangeBackupType to control when backup type changes occur based on data modification levels.
        Only applies when InstallJobs is specified.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Community, OlaHallengren
        Author: Viorel Ciucu, cviorel.com

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

        https://ola.hallengren.com

    .LINK
        https://dbatools.io/Install-DbaMaintenanceSolution

    .OUTPUTS
        PSCustomObject

        Returns one object per SQL Server instance where the maintenance solution was installed. Each object contains installation result information.

        Properties:
        - ComputerName: The computer name of the SQL Server instance
        - InstanceName: The SQL Server instance name
        - SqlInstance: The full SQL Server instance name (computer\instance format)
        - Results: Status of the installation ("Success" or "Failed")

        Only returns output when installation actually executes (not during WhatIf). When using -WhatIf, no output is generated.

    .EXAMPLE
        PS C:\> Install-DbaMaintenanceSolution -SqlInstance RES14224 -Database DBA -InstallJobs -CleanupTime 72

        Installs Ola Hallengren's Solution objects on RES14224 in the DBA database.
        Backups will default to the default Backup Directory.
        If the Maintenance Solution already exists, the script will be halted.

    .EXAMPLE
        PS C:\> Install-DbaMaintenanceSolution -SqlInstance RES14224 -Database DBA -InstallJobs -BackupLocation "Z:\SQLBackup" -CleanupTime 72

        This will create the Ola Hallengren's Solution objects. Existing objects are not affected in any way.

    .EXAMPLE
        PS C:\> $params = @{
        >> SqlInstance = 'MyServer'
        >> Database = 'maintenance'
        >> ReplaceExisting = $true
        >> InstallJobs = $true
        >> LogToTable = $true
        >> BackupLocation = 'C:\Data\Backup'
        >> CleanupTime = 65
        >> Verbose = $true
        >> }
        >> Install-DbaMaintenanceSolution @params

        Installs Maintenance Solution to myserver in database. Adds Agent Jobs, and if any currently exist, they'll be replaced.

        Since the `LogToTable` switch is enabled, the CommandLog table will be dropped and recreated also.

        If the tables relating to `InstallParallel` are present, they will not be dropped.

    .EXAMPLE
        PS C:\> $params = @{
        >> SqlInstance = 'RES14224'
        >> Database = 'DBA'
        >> InstallJobs = $true
        >> BackupLocation = 'Z:\SQLBackup'
        >> CleanupTime = 72
        >> ReplaceExisting = $true
        >> }
        PS C:\> Install-DbaMaintenanceSolution @params

        This will drop and then recreate the Ola Hallengren's Solution objects
        The cleanup script will drop and recreate:
        - STORED PROCEDURE [dbo].[CommandExecute]
        - STORED PROCEDURE [dbo].[DatabaseBackup]
        - STORED PROCEDURE [dbo].[DatabaseIntegrityCheck]
        - STORED PROCEDURE [dbo].[IndexOptimize]

        The tables will not be dropped as the `LogToTable` and `InstallParallel` switches are not enabled.
        - [dbo].[CommandLog]
        - [dbo].[Queue]
        - [dbo].[QueueDatabase]

        The following SQL Agent jobs will be deleted:
        - 'Output File Cleanup'
        - 'IndexOptimize - USER_DATABASES'
        - 'sp_delete_backuphistory'
        - 'DatabaseBackup - USER_DATABASES - LOG'
        - 'DatabaseBackup - SYSTEM_DATABASES - FULL'
        - 'DatabaseBackup - USER_DATABASES - FULL'
        - 'sp_purge_jobhistory'
        - 'DatabaseIntegrityCheck - SYSTEM_DATABASES'
        - 'CommandLog Cleanup'
        - 'DatabaseIntegrityCheck - USER_DATABASES'
        - 'DatabaseBackup - USER_DATABASES - DIFF'

    .EXAMPLE
        PS C:\> Install-DbaMaintenanceSolution -SqlInstance RES14224 -Database DBA -InstallParallel

        This will create the Queue and QueueDatabase tables for uses when manually changing jobs to use the @DatabasesInParallel = 'Y' flag

    .EXAMPLE
        PS C:\> $params = @{
        >> SqlInstance = "localhost"
        >> InstallJobs = $true
        >> CleanupTime = 720
        >> AutoScheduleJobs = "WeeklyFull"
        >> }
        >> Install-DbaMaintenanceSolution @params

        This will create the Ola Hallengren's Solution objects and the SQL Agent Jobs.

        WeeklyFull will create weekly full, daily differential and 15 minute log backups of _user_ databases.

        _System_ databases will be backed up daily.

        Databases will be backed up to the default location for the instance, and backups will be deleted after 720 hours (30 days).

        See https://github.com/dataplat/dbatools/pull/8911 for details on job schedules.

    .EXAMPLE
        PS C:\> $params = @{
        >> SqlInstance = "localhost"
        >> InstallJobs = $true
        >> CleanupTime = 720
        >> AutoScheduleJobs = "DailyFull", "HourlyLog"
        >> BackupLocation = "\\sql\backups"
        >> StartTime = "231500"
        >> }

        PS C:\> Install-DbaMaintenanceSolution @params

        This will create the Ola Hallengren's Solution objects and the SQL Agent Jobs.

        The jobs will be scheduled to run daily full user backups at 11:15pm, no differential backups will be created and hourly log backups will be made.
        System databases will be backed up at 1:15 am, two hours after the user databases.

        Databases will be backed up to a fileshare, and the backups will be deleted after 720 hours (30 days).

        See https://blog.netnerds.net/2023/05/install-dbamaintenancesolution-now-supports-auto-scheduling/ for more information.

    .EXAMPLE
        PS C:\> $params = @{
        >> SqlInstance = "localhost"
        >> Database = "DBAMaintenance"
        >> InstallJobs = $true
        >> BackupLocation = "D:\SQLBackups"
        >> CleanupTime = 168
        >> ChangeBackupType = $true
        >> Compress = "ForceOn"
        >> Verify = "ForceOn"
        >> CheckSum = "ForceOn"
        >> }

        PS C:\> Install-DbaMaintenanceSolution @params

        Installs Ola Hallengren's Solution with backup jobs that include automatic backup type conversion, compression, verification, and checksum validation.
        The ChangeBackupType parameter ensures differential and log backups automatically become full backups if a full backup is missing.
        Backups are compressed, verified after creation, and validated with checksums for maximum data integrity.

    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "Medium")]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute("PSUseSingularNouns", "", Justification = "Internal functions are ignored")]
    param (
        [parameter(Mandatory, ValueFromPipeline)]
        [DbaInstance[]]$SqlInstance,
        [PSCredential]$SqlCredential,
        [string]$Database = "master",
        [string]$BackupLocation,
        [int]$CleanupTime,
        [string]$OutputFileDirectory,
        [switch]$ReplaceExisting,
        [switch]$LogToTable,
        [ValidateSet('All', 'Backup', 'IntegrityCheck', 'IndexOptimize')]
        [string[]]$Solution = 'All',
        [switch]$InstallJobs,
        [ValidateSet('WeeklyFull', 'DailyFull', 'NoDiff', 'FifteenMinuteLog', 'HourlyLog')]
        [string[]]$AutoScheduleJobs,
        [string]$StartTime = "011500",
        [string]$LocalFile,
        [switch]$Force,
        [switch]$InstallParallel,
        [switch]$ChangeBackupType,
        [ValidateSet('Default', 'ForceOn', 'ForceOff', 'Remove')]
        [string]$Compress = "Default",
        [switch]$CopyOnly,
        [ValidateSet('Default', 'ForceOn', 'ForceOff', 'Remove')]
        [string]$Verify = "Default",
        [ValidateSet('Default', 'ForceOn', 'ForceOff', 'Remove')]
        [string]$CheckSum = "Default",
        [ValidateRange(0, 100)]
        [int]$ModificationLevel,
        [switch]$EnableException

    )
    begin {
        if ($Force) { $ConfirmPreference = 'none' }

        if ($Solution -contains 'All') {
            $Solution = @('All');
        }

        if ($InstallJobs -and $Solution -notcontains 'All') {
            Stop-Function -Message "Jobs can only be created for all solutions. To create SQL Agent jobs you need to use '-Solution All' (or not specify the Solution and let it default to All) and '-InstallJobs'."
            return
        }

        if ($InstallJobs -and $BackupLocation -eq "NUL" -and $Verify -notin "ForceOff", "Remove") {
            Stop-Function -Message "Verify is not supported when backing up to NUL. Either backup to a different directory or set -Verify to 'ForceOff' or 'Remove'."
            return
        }

        if ((Test-Bound -ParameterName CleanupTime) -and -not $InstallJobs) {
            Stop-Function -Message "CleanupTime is only useful when installing jobs. To install jobs, please use '-InstallJobs' in addition to CleanupTime."
            return
        }

        if (Test-Bound -ParameterName AutoScheduleJobs) {
            if (-not $InstallJobs) {
                Stop-Function -Message "AutoScheduleJobs is only useful when installing jobs. To create and schedule SQL Agent jobs, please use '-InstallJobs' in addition to AutoScheduleJobs."
                return
            }

            $hasWeeklyFull = "WeeklyFull" -in $AutoScheduleJobs
            $hasDailyFull = "DailyFull" -in $AutoScheduleJobs

            if ($hasWeeklyFull -eq $hasDailyFull) {
                Stop-Function -Message "AutoScheduleJobs requires exactly one full backup schedule. Specify either 'WeeklyFull' or 'DailyFull'."
                return
            }
        }

        # does this machine have internet access to download the files if required?
        if (-not $isLinux -and -not $isMacOs) {
            if ((Get-Command -Name Get-NetConnectionProfile -ErrorAction SilentlyContinue)) {
                $script:internet = (Get-NetConnectionProfile -ErrorAction SilentlyContinue).IPv4Connectivity -contains "Internet"
            } else {
                try {
                    $network = [Type]::GetTypeFromCLSID([Guid]"{DCB00C01-570F-4A9B-8D69-199FDBA5723B}")
                    $script:internet = ([Activator]::CreateInstance($network)).GetNetworkConnections() | ForEach-Object { $_.GetNetwork().GetConnectivity() } | Where-Object { ($_ -band 64) -eq 64 }
                } catch {
                    # probably a container with internet
                    $script:internet = $true
                }
            }

            if (-not $internet) {
                Write-Message -Level Verbose -Message "No internet connection found, using included copy of Maintenance Solution."
                $localCachedCopy = [System.IO.Path]::Combine($script:PSModuleRoot, "bin", "maintenancesolution")
            }
        }

        if (-not $localCachedCopy) {
            # Do we need a fresly cached version of the software?
            $dbatoolsData = Get-DbatoolsConfigValue -FullName 'Path.DbatoolsData'
            $localCachedCopy = Join-DbaPath -Path $dbatoolsData -Child 'sql-server-maintenance-solution-main'
            if ($Force -or $LocalFile -or -not (Test-Path -Path $localCachedCopy)) {
                if ($PSCmdlet.ShouldProcess('MaintenanceSolution', 'Update local cached copy of the software')) {
                    try {
                        Save-DbaCommunitySoftware -Software MaintenanceSolution -LocalFile $LocalFile -EnableException
                    } catch {
                        # this will help offline Linux machines too
                        Write-Message -Level Verbose -Message "No internet connection found, using included copy of Maintenance Solution."
                        $localCachedCopy = [System.IO.Path]::Combine($script:PSModuleRoot, "bin", "maintenancesolution")
                    }
                }
            }
        }

        function Get-DbaOlaWithParameters($listOfFiles) {

            $fileContents = @{ }
            foreach ($file in $listOfFiles) {
                $fileContents[$file] = Get-Content -Path $file -Raw
            }

            foreach ($file in $($fileContents.Keys)) {
                # In which database we install
                if ($Database -ne 'master') {
                    $findDB = 'USE [master]'
                    $replaceDB = 'USE [' + $Database + ']'
                    $fileContents[$file] = $fileContents[$file].Replace($findDB, $replaceDB)
                }

                # Backup location
                if ($BackupLocation) {
                    $findBKP = 'DECLARE @BackupDirectory nvarchar(max)     = NULL'
                    $replaceBKP = 'DECLARE @BackupDirectory nvarchar(max)     = N''' + $BackupLocation + ''''
                    $fileContents[$file] = $fileContents[$file].Replace($findBKP, $replaceBKP)
                }

                # CleanupTime
                if ($CleanupTime -ne 0) {
                    $findCleanupTime = 'DECLARE @CleanupTime int                   = NULL'
                    $replaceCleanupTime = 'DECLARE @CleanupTime int                   = ' + $CleanupTime
                    $fileContents[$file] = $fileContents[$file].Replace($findCleanupTime, $replaceCleanupTime)
                }

                # OutputFileDirectory
                if ($OutputFileDirectory) {
                    $findOutputFileDirectory = 'DECLARE @OutputFileDirectory nvarchar(max) = NULL'
                    $replaceOutputFileDirectory = 'DECLARE @OutputFileDirectory nvarchar(max) = N''' + $OutputFileDirectory + ''''
                    $fileContents[$file] = $fileContents[$file].Replace($findOutputFileDirectory, $replaceOutputFileDirectory)
                }

                # LogToTable
                if (!$LogToTable) {
                    $findLogToTable = "DECLARE @LogToTable nvarchar(max)          = 'Y'"
                    $replaceLogToTable = "DECLARE @LogToTable nvarchar(max)          = 'N'"
                    $fileContents[$file] = $fileContents[$file].Replace($findLogToTable, $replaceLogToTable)
                }

                # Create Jobs
                if (-not $InstallJobs) {
                    $findCreateJobs = "DECLARE @CreateJobs nvarchar(max)          = 'Y'"
                    $replaceCreateJobs = "DECLARE @CreateJobs nvarchar(max)          = 'N'"
                    $fileContents[$file] = $fileContents[$file].Replace($findCreateJobs, $replaceCreateJobs)
                }
            }
            return $fileContents
        }
    }

    process {
        if (Test-FunctionInterrupt) {
            return
        }

        try {
            # Drawn here and not in begin: the finally below completes the bar, and an empty pipeline never runs process
            if ($ReplaceExisting -eq $true) {
                Write-ProgressHelper -ExcludePercent -Message "If Ola Hallengren's scripts are found, we will drop and recreate them"
            }

            foreach ($instance in $SqlInstance) {
                # Connect-DbaInstance tells us whether it opened a connection for us. We must only close what we opened
                # ourselves, because closing a connection of the caller takes their session with it. See #10554.
                $isNewConnection = $false
                $splatConnect = @{
                    SqlInstance              = $instance
                    SqlCredential            = $SqlCredential
                    NonPooledConnection      = $true
                    IsNewConnectionReference = [ref]$isNewConnection
                }
                try {
                    $server = Connect-DbaInstance @splatConnect
                } catch {
                    Stop-Function -Message "Error occurred while establishing connection to $instance" -Category ConnectionError -ErrorRecord $_ -Target $instance -Continue
                }
                try {

                    if ($server.Version.Major -lt 14) {
                        Stop-Function -Message "The Maintenance Solution is not supported on SQL Server version $($server.Version). Skipping $instance." -Target $instance -Continue
                    }

                    $db = $server.Databases[$Database]

                    if ($null -eq $db) {
                        Stop-Function -Message "Database $Database not found on $instance. Skipping." -Target $instance -Continue
                    }

                    if ((Test-Bound -ParameterName ReplaceExisting -Not)) {
                        $procs = Get-DbaModule -SqlInstance $server -Database $Database | Where-Object Name -in 'CommandExecute', 'DatabaseBackup', 'DatabaseIntegrityCheck', 'IndexOptimize'
                        $tables = Get-DbaDbTable -SqlInstance $server -Database $Database -Table CommandLog, Queue, QueueDatabase -IncludeSystemDBs | Where-Object Database -eq $Database

                        if ($null -ne $procs -or $null -ne $tables) {
                            Stop-Function -Message "The Maintenance Solution already exists in $Database on $instance. Use -ReplaceExisting to automatically drop and recreate."
                            continue
                        }
                    }

                    if ((Test-Bound -ParameterName BackupLocation -Not)) {
                        $BackupLocation = (Get-DbaDefaultPath -SqlInstance $server).Backup
                    }
                    Write-ProgressHelper -ExcludePercent -Message "Ola Hallengren's solution will be installed on database $Database"

                    if ($Solution -notcontains 'All') {
                        $required = @('CommandExecute.sql')
                    }

                    if ($LogToTable -and $InstallJobs -eq $false) {
                        $required += 'CommandLog.sql'
                    }

                    if ($Solution -contains 'Backup') {
                        $required += 'DatabaseBackup.sql'
                    }

                    if ($Solution -contains 'IntegrityCheck') {
                        $required += 'DatabaseIntegrityCheck.sql'
                    }

                    if ($Solution -contains 'IndexOptimize') {
                        $required += 'IndexOptimize.sql'
                    }

                    if ($Solution -contains 'All' -and $InstallJobs) {
                        $required += 'MaintenanceSolution.sql'
                    }

                    if ($Solution -contains 'All' -and $InstallJobs -eq $false) {
                        $required += 'CommandExecute.sql'
                        $required += 'DatabaseBackup.sql'
                        $required += 'DatabaseIntegrityCheck.sql'
                        $required += 'IndexOptimize.sql'
                    }

                    if ($InstallParallel) {
                        $required += 'Queue.sql'
                        $required += 'QueueDatabase.sql'
                    }

                    $listOfFiles = Get-ChildItem -Filter "*.sql" -Path $localCachedCopy -Recurse | Select-Object -ExpandProperty FullName

                    $fileContents = Get-DbaOlaWithParameters -listOfFiles $listOfFiles

                    $cleanupQuery = $null
                    if ($ReplaceExisting) {
                        [string]$cleanupQuery = $("
                                IF OBJECT_ID('[dbo].[CommandExecute]', 'P') IS NOT NULL
                                    DROP PROCEDURE [dbo].[CommandExecute];
                                IF OBJECT_ID('[dbo].[DatabaseBackup]', 'P') IS NOT NULL
                                    DROP PROCEDURE [dbo].[DatabaseBackup];
                                IF OBJECT_ID('[dbo].[DatabaseIntegrityCheck]', 'P') IS NOT NULL
                                    DROP PROCEDURE [dbo].[DatabaseIntegrityCheck];
                                IF OBJECT_ID('[dbo].[IndexOptimize]', 'P') IS NOT NULL
                                    DROP PROCEDURE [dbo].[IndexOptimize];
                                ")

                        if ($LogToTable) {
                            $cleanupQuery += $("
                                IF OBJECT_ID('[dbo].[CommandLog]', 'U') IS NOT NULL
                                    DROP TABLE [dbo].[CommandLog];
                                ")
                        }

                        if ($InstallParallel) {
                            $cleanupQuery += $("
                                IF OBJECT_ID('[dbo].[QueueDatabase]', 'U') IS NOT NULL
                                    DROP TABLE [dbo].[QueueDatabase];
                                IF OBJECT_ID('[dbo].[Queue]', 'U') IS NOT NULL
                                    DROP TABLE [dbo].[Queue];
                                ")
                        }

                        if ($Pscmdlet.ShouldProcess($instance, "Dropping all objects created by Ola's Maintenance Solution")) {
                            Write-ProgressHelper -ExcludePercent -Message "Dropping objects created by Ola's Maintenance Solution"
                            # Invoke-DbaQuery names the database instead of running on the connection of the caller, which
                            # $db.Invoke() would leave in that database. This is how the installation below runs as well.
                            $null = Invoke-DbaQuery -SqlInstance $server -Database $Database -Query $cleanupQuery -EnableException
                        }

                        # Remove Ola's Jobs
                        if ($InstallJobs -and $ReplaceExisting) {
                            Write-ProgressHelper -ExcludePercent -Message "Removing existing SQL Agent Jobs created by Ola's Maintenance Solution"
                            $jobs = Get-DbaAgentJob -SqlInstance $server | Where-Object Description -match "hallengren"
                            if ($jobs) {
                                $jobs | ForEach-Object {
                                    if ($Pscmdlet.ShouldProcess($instance, "Dropping job $_.name")) {
                                        $null = Remove-DbaAgentJob -SqlInstance $server -Job $_.name -Confirm:$false
                                    }
                                }
                            }
                        }
                    }

                    Write-ProgressHelper -ExcludePercent -Message "Installing on server $instance, database $Database"

                    $result = "Success"
                    foreach ($file in $fileContents.Keys | Sort-Object) {
                        $shortFileName = Split-Path $file -Leaf
                        if ($required.Contains($shortFileName)) {
                            if ($Pscmdlet.ShouldProcess($instance, "Installing $shortFileName")) {
                                Write-ProgressHelper -ExcludePercent -Message "Installing $shortFileName"
                                $sql = $fileContents[$file]
                                try {
                                    # We use Invoke-DbaQuery because using ExecuteNonQuery with long batches causes problems on AppVeyor.
                                    $null = Invoke-DbaQuery -SqlInstance $server -Database $Database -Query $sql -EnableException
                                } catch {
                                    $result = "Failed"
                                    Stop-Function -Message "Could not execute $shortFileName in $Database on $instance" -ErrorRecord $_ -Target $db -Continue
                                }
                            }
                        }
                    }

                    if ($PSBoundParameters.AutoScheduleJobs) {
                        Write-ProgressHelper -ExcludePercent -Message "Scheduling jobs"

                        <#
                            WeeklyFull will create weekly full, daily differential and 15 minute log backups.

                            To skip diffs, specify NoDiff in the values. To perform log backups each hour instead of every
                            15 minutes, specify HourlyLog in the values.

                            System databases:
                            Full backup every day
                            Integrity check one day per week

                            I (Ola) recommend that you run a full backup after the index maintenance. The following differential backups will then be small. I also recommend that you perform the full backup after the integrity check. Then you know that the integrity of the backup is okay.

                            Cleanup:

                            sp_delete_backuphistory one day per week
                            sp_purge_jobhistory one day per week
                            CommandLog cleanup one day per week
                            Output file cleanup one day per week
                        #>
                        $null = $server.Refresh()
                        $null = $server.JobServer.Jobs.Refresh()

                        $schedules = Get-DbaAgentSchedule -SqlInstance $server
                        $sunday = $schedules | Where-Object FrequencyInterval -eq 1
                        $start = $StartTime
                        $hour = New-TimeSpan -Hours 1
                        $twohours = New-TimeSpan -Hours 2
                        $twelvehours = New-TimeSpan -Hours 12
                        $twentyfourhours = New-TimeSpan -Hours 24

                        if ($sunday) {
                            foreach ($time in $sunday) {
                                if ($time.ActiveStartTimeOfDay) {
                                    if ($time.ActiveStartTimeOfDay.ToString().Replace(":", "") -eq $start) {
                                        $start = $time.ActiveStartTimeOfDay.Add($hour).ToString().Replace(":", "")
                                    }
                                }
                            }
                        }

                        if ("WeeklyFull" -in $AutoScheduleJobs) {
                            $fullparams = @{
                                SqlInstance       = $server
                                Job               = "DatabaseBackup - USER_DATABASES - FULL"
                                Schedule          = "Weekly Full User Backup"
                                FrequencyType     = "Weekly"
                                FrequencyInterval = "Sunday" # 1
                                StartTime         = $start
                                Force             = $true
                            }
                        } elseif ("DailyFull" -in $AutoScheduleJobs) {
                            $fullparams = @{
                                SqlInstance       = $server
                                Job               = "DatabaseBackup - USER_DATABASES - FULL"
                                Schedule          = "Daily Full User Backup"
                                FrequencyType     = "Daily"
                                FrequencyInterval = "EveryDay"
                                StartTime         = $start
                                Force             = $true
                            }
                        }

                        if ("WeeklyFull" -in $AutoScheduleJobs -or "DailyFull" -in $AutoScheduleJobs) {
                            $fullschedule = New-DbaAgentSchedule @fullparams
                        }

                        if ($fullschedule.ActiveStartTimeOfDay) {
                            $systemdaily = $fullschedule.ActiveStartTimeOfDay.Add($twohours) -replace ":|\-|1\.", ""
                        } else {
                            $systemdaily = "031500"
                        }

                        $fullsystemparams = @{
                            SqlInstance       = $server
                            Job               = "DatabaseBackup - SYSTEM_DATABASES - FULL"
                            Schedule          = "Daily Full System Backup"
                            FrequencyType     = "Daily"
                            FrequencyInterval = "EveryDay"
                            StartTime         = $systemdaily
                            Force             = $true
                        }

                        $null = New-DbaAgentSchedule @fullsystemparams

                        if ($fullschedule.ActiveStartTimeOfDay) {
                            $integrity = $fullschedule.ActiveStartTimeOfDay.Subtract($twelvehours) -replace ":|\-|1\.", ""
                        } else {
                            $integrity = "044500"
                        }

                        $integrityparams = @{
                            SqlInstance       = $server
                            Job               = "DatabaseIntegrityCheck - SYSTEM_DATABASES", "DatabaseIntegrityCheck - USER_DATABASES"
                            Schedule          = "Weekly Integrity Check"
                            FrequencyType     = "Weekly"
                            FrequencyInterval = "Saturday" # 6
                            StartTime         = $integrity
                            Force             = $true
                        }

                        $null = New-DbaAgentSchedule @integrityparams

                        if ($fullschedule.ActiveStartTimeOfDay) {
                            $indexoptimize = $fullschedule.ActiveStartTimeOfDay.Subtract($twentyfourhours) -replace ":|\-|1\.", ""
                        } else {
                            $indexoptimize = "224500"
                        }


                        $integrityparams = @{
                            SqlInstance       = $server
                            Job               = "IndexOptimize - USER_DATABASES"
                            Schedule          = "Weekly Index Optimization"
                            FrequencyType     = "Weekly"
                            FrequencyInterval = "Saturday" # 6
                            StartTime         = $indexoptimize
                            Force             = $true
                        }

                        $null = New-DbaAgentSchedule @integrityparams

                        if ("NoDiff" -notin $AutoScheduleJobs -and "DailyFull" -notin $AutoScheduleJobs) {
                            $diffparams = @{
                                SqlInstance       = $server
                                Job               = "DatabaseBackup - USER_DATABASES - DIFF"
                                Schedule          = "Daily Diff Backup"
                                FrequencyType     = "Weekly"
                                FrequencyInterval = 126 # all days but sunday
                                StartTime         = $start
                                Force             = $true
                            }
                            $null = New-DbaAgentSchedule @diffparams
                        }

                        if ("HourlyLog" -in $AutoScheduleJobs) {
                            $logparams = @{
                                SqlInstance             = $server
                                Job                     = "DatabaseBackup - USER_DATABASES - LOG"
                                Schedule                = "Hourly Log Backup"
                                FrequencyType           = "Daily"
                                FrequencyInterval       = 1
                                FrequencySubDayType     = "Hours"
                                FrequencySubDayInterval = 1
                                StartTime               = "000000"
                                Force                   = $true
                            }
                        } else {
                            $logparams = @{
                                SqlInstance             = $server
                                Job                     = "DatabaseBackup - USER_DATABASES - LOG"
                                Schedule                = "15 Minute Log Backup"
                                FrequencyType           = "Daily"
                                FrequencyInterval       = 1
                                FrequencySubDayInterval = 15
                                FrequencySubDayType     = "Minute"
                                StartTime               = "000000"
                                Force                   = $true
                            }
                        }
                        $null = New-DbaAgentSchedule @logparams

                        # You know... why not? These are lightweight tasks.
                        $cleanparams = @{
                            SqlInstance       = $server
                            Job               = "Output File Cleanup", "sp_delete_backuphistory", "sp_purge_jobhistory", "CommandLog Cleanup"
                            Schedule          = "Weekly Clean and Purge"
                            FrequencyType     = "Weekly"
                            FrequencyInterval = "Sunday"
                            StartTime         = "235000" # 11:50 pm
                            Force             = $true
                        }

                        $null = New-DbaAgentSchedule @cleanparams
                    }

                    # Modify backup job steps to include additional parameters
                    if ($InstallJobs) {
                        Write-ProgressHelper -ExcludePercent -Message "Applying additional backup parameters to job steps"

                        $null = $server.Refresh()
                        $null = $server.JobServer.Jobs.Refresh()

                        $backupJobs = Get-DbaAgentJob -SqlInstance $server | Where-Object Description -match "hallengren"

                        foreach ($job in $backupJobs) {
                            if ($job.Name -notmatch "DatabaseBackup") {
                                continue
                            }

                            $jobSteps = Get-DbaAgentJobStep -SqlInstance $server -Job $job.Name

                            foreach ($step in $jobSteps) {
                                $originalCommand = $step.Command
                                $modifiedCommand = $originalCommand

                                # Add ChangeBackupType parameter for DIFF and LOG backups only
                                if ($ChangeBackupType -and ($job.Name -match "DIFF|LOG")) {
                                    if ($modifiedCommand -notmatch "@ChangeBackupType") {
                                        $modifiedCommand = $modifiedCommand -replace "(@LogToTable = '[YN]')", "`$1,$([System.Environment]::NewLine)@ChangeBackupType = 'Y'"
                                    }
                                }

                                # Add ModificationLevel parameter for jobs with ChangeBackupType
                                if ($ModificationLevel -gt 0 -and ($job.Name -match "DIFF")) {
                                    if ($modifiedCommand -notmatch "@ModificationLevel") {
                                        $modifiedCommand = $modifiedCommand -replace "(@LogToTable = '[YN]')", "`$1,$([System.Environment]::NewLine)@ModificationLevel = $ModificationLevel"
                                    }
                                }

                                # Compress parameter for all backup jobs
                                # Default: do not include @Compress (instance-level setting applies)
                                if ($Compress -eq "ForceOn") {
                                    $modifiedCommand = $modifiedCommand -replace "@Compress = 'N'", "@Compress = 'Y'"
                                    if ($modifiedCommand -notmatch "@Compress") {
                                        $modifiedCommand = $modifiedCommand -replace "(@LogToTable = '[YN]')", "`$1,$([System.Environment]::NewLine)@Compress = 'Y'"
                                    }
                                } elseif ($Compress -eq "ForceOff") {
                                    $modifiedCommand = $modifiedCommand -replace "@Compress = 'Y'", "@Compress = 'N'"
                                    if ($modifiedCommand -notmatch "@Compress") {
                                        $modifiedCommand = $modifiedCommand -replace "(@LogToTable = '[YN]')", "`$1,$([System.Environment]::NewLine)@Compress = 'N'"
                                    }
                                } elseif ($Compress -eq "Remove") {
                                    $modifiedCommand = $modifiedCommand -replace "@Compress = '[YN]',\r?\n", ""
                                    $modifiedCommand = $modifiedCommand -replace ",\r?\n@Compress = '[YN]'", ""
                                }

                                # Add CopyOnly parameter for all backup jobs
                                if ($CopyOnly) {
                                    if ($modifiedCommand -notmatch "@CopyOnly") {
                                        $modifiedCommand = $modifiedCommand -replace "(@LogToTable = '[YN]')", "`$1,$([System.Environment]::NewLine)@CopyOnly = 'Y'"
                                    }
                                }

                                # Verify parameter for all backup jobs
                                # Ola includes @Verify = 'Y' by default. Default: leave unchanged.
                                if ($Verify -eq "ForceOn") {
                                    $modifiedCommand = $modifiedCommand -replace "@Verify = 'N'", "@Verify = 'Y'"
                                    if ($modifiedCommand -notmatch "@Verify") {
                                        $modifiedCommand = $modifiedCommand -replace "(@LogToTable = '[YN]')", "`$1,$([System.Environment]::NewLine)@Verify = 'Y'"
                                    }
                                } elseif ($Verify -eq "ForceOff") {
                                    $modifiedCommand = $modifiedCommand -replace "@Verify = 'Y'", "@Verify = 'N'"
                                    if ($modifiedCommand -notmatch "@Verify") {
                                        $modifiedCommand = $modifiedCommand -replace "(@LogToTable = '[YN]')", "`$1,$([System.Environment]::NewLine)@Verify = 'N'"
                                    }
                                } elseif ($Verify -eq "Remove") {
                                    $modifiedCommand = $modifiedCommand -replace "@Verify = '[YN]',\r?\n", ""
                                    $modifiedCommand = $modifiedCommand -replace ",\r?\n@Verify = '[YN]'", ""
                                }

                                # CheckSum parameter for all backup jobs
                                # Ola includes @Checksum = 'Y' by default. Default: leave unchanged.
                                if ($CheckSum -eq "ForceOn") {
                                    $modifiedCommand = $modifiedCommand -replace "@Checksum = 'N'", "@Checksum = 'Y'"
                                    if ($modifiedCommand -notmatch "@Checksum") {
                                        $modifiedCommand = $modifiedCommand -replace "(@LogToTable = '[YN]')", "`$1,$([System.Environment]::NewLine)@Checksum = 'Y'"
                                    }
                                } elseif ($CheckSum -eq "ForceOff") {
                                    $modifiedCommand = $modifiedCommand -replace "@Checksum = 'Y'", "@Checksum = 'N'"
                                    if ($modifiedCommand -notmatch "@Checksum") {
                                        $modifiedCommand = $modifiedCommand -replace "(@LogToTable = '[YN]')", "`$1,$([System.Environment]::NewLine)@Checksum = 'N'"
                                    }
                                } elseif ($CheckSum -eq "Remove") {
                                    $modifiedCommand = $modifiedCommand -replace "@Checksum = '[YN]',\r?\n", ""
                                    $modifiedCommand = $modifiedCommand -replace ",\r?\n@Checksum = '[YN]'", ""
                                }

                                # Update job step if command was modified
                                if ($modifiedCommand -ne $originalCommand) {
                                    if ($Pscmdlet.ShouldProcess($instance, "Updating job step '$($step.Name)' in job '$($job.Name)'")) {
                                        $splatJobStep = @{
                                            SqlInstance = $server
                                            Job         = $job.Name
                                            StepName    = $step.Name
                                            Command     = $modifiedCommand
                                        }
                                        $null = Set-DbaAgentJobStep @splatJobStep
                                    }
                                }
                            }
                        }
                    }

                    if ($sql) {
                        # then whatif wasn't passed
                        [PSCustomObject]@{
                            ComputerName = $server.ComputerName
                            InstanceName = $server.ServiceName
                            SqlInstance  = $server.DomainInstanceName
                            Results      = $result
                        }
                    }

                } finally {
                    # Only close the connection if Connect-DbaInstance opened a new one for us. The disconnect sits in a
                    # finally, because the -Continue exits after the connection is opened, and any exception thrown under
                    # -EnableException, used to skip it and leave the non-pooled session behind (#10659). Non-pooled
                    # connections are the ones nothing else cleans up.
                    if ($isNewConnection) {
                        # Close non-pooled connection as this is not done automatically.
                        # -WhatIf:$false because this is ownership bookkeeping, not the user's operation: Disconnect-DbaInstance
                        # supports ShouldProcess, so a propagated $WhatIfPreference would skip the actual disconnect.
                        $null = $server | Disconnect-DbaInstance -WhatIf:$false -Confirm:$false
                    }
                }
            }

            Write-ProgressHelper -ExcludePercent -Message "Installation complete"
        } finally {
            Write-ProgressHelper -Completed
        }
    }
}
