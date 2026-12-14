function Invoke-DbaAdvancedRestore {
    <#
    .SYNOPSIS
        Executes database restores from processed BackupHistory objects with advanced customization options

    .DESCRIPTION
        This is the final execution step in the dbatools restore pipeline. It takes pre-processed BackupHistory objects and performs the actual SQL Server database restoration with support for complex scenarios that aren't handled by the standard Restore-DbaDatabase command.

        The typical pipeline flow is: Get-DbaBackupInformation | Select-DbaBackupInformation | Format-DbaBackupInformation | Test-DbaBackupInformation | Invoke-DbaAdvancedRestore

        This function handles advanced restore scenarios including point-in-time recovery, page-level restores, Azure blob storage backups, custom file relocations, and specialized options like CDC preservation or standby mode. It can generate T-SQL scripts for review before execution, verify backup integrity, or perform the actual restore operations.

        Most DBAs should use Restore-DbaDatabase for standard scenarios. This function is designed for situations requiring custom backup processing logic, complex migrations with file redirection, or when you need granular control over the restore process that isn't available in the simplified commands.

        Always validate your BackupHistory objects with Test-DbaBackupInformation before using this function to ensure the restore chain is logically consistent.

    .PARAMETER BackupHistory
        Processed BackupHistory objects from the dbatools restore pipeline containing backup file metadata and restore instructions.
        Typically comes from Format-DbaBackupInformation after running Get-DbaBackupInformation and Select-DbaBackupInformation.
        Each object contains the backup file paths, database name, file relocations, and sequencing information needed for the restore operation.

    .PARAMETER SqlInstance
        The SqlInstance to which the backups should be restored

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER OutputScriptOnly
        Generates T-SQL RESTORE scripts without executing them, allowing you to review the commands before running.
        Useful for validating complex restores, creating deployment scripts, or troubleshooting restore logic.
        The generated scripts can be saved and executed manually or through other automation tools.

    .PARAMETER VerifyOnly
        Performs RESTORE VERIFYONLY operations to check backup file integrity without actually restoring the database.
        Use this to validate backup files are readable and not corrupted before attempting a full restore.
        Particularly valuable when testing backup files from different environments or after transferring backup files.

    .PARAMETER RestoreTime
        Specifies the exact point-in-time for log restore operations when performing point-in-time recovery.
        Use this for recovering to a specific moment before data corruption or unwanted changes occurred.
        Must be within the timeframe covered by your transaction log backups and should match the value used in earlier pipeline stages.

    .PARAMETER StandbyDirectory
        Directory path where SQL Server creates standby files for read-only access during restore operations.
        Puts the database in standby mode, allowing read-only queries while maintaining the ability to apply additional transaction log restores.
        Commonly used for log shipping warm standby servers or when you need to query data during a staged restore process.

    .PARAMETER NoRecovery
        Leaves the database in RESTORING state after the operation, allowing additional transaction log restores to be applied.
        Essential for point-in-time recovery scenarios where you need to apply multiple transaction log backups sequentially.
        The database remains inaccessible until a final restore operation is performed WITH RECOVERY.

    .PARAMETER MaxTransferSize
        Sets the maximum amount of data transferred between SQL Server and backup devices in each read operation.
        Specify in bytes as a multiple of 64KB to optimize restore performance for large databases or slow storage.
        Higher values can improve performance but use more memory; typically ranges from 64KB to 4MB depending on your system.

    .PARAMETER Blocksize
        Physical block size used for backup device I/O operations, must be 512, 1024, 2048, 4096, 8192, 16384, 32768, or 65536 bytes.
        Should match the block size used when the backup was created to avoid performance issues.
        Most backups use the default 64KB unless created with specific block size requirements for tape devices or storage optimization.

    .PARAMETER BufferCount
        Number of I/O buffers SQL Server uses during the restore operation to improve throughput.
        Higher buffer counts can speed up restores for large databases, especially when reading from multiple backup files.
        Typically ranges from 2 to 64 buffers depending on available memory and restore performance requirements.

    .PARAMETER Continue
        Continues a previously started restore sequence where the database is already in RESTORING or STANDBY state.
        Use this when applying additional transaction log backups to a database that was restored WITH NORECOVERY.
        Automatically enables WithReplace to allow the operation on existing database objects.

    .PARAMETER StorageCredential
        Name of the SQL Server credential object required to access backup files stored in Azure Blob Storage or S3-compatible object storage.
        The credential must already exist on the target SQL Server instance with proper access keys for the storage account.
        For Azure: The credential must contain valid Azure storage account keys or SAS tokens.
        For S3: The credential must use Identity = 'S3 Access Key' and Secret = 'AccessKeyID:SecretKeyID'. Requires SQL Server 2022 or higher.

    .PARAMETER WithReplace
        Allows the restore operation to overwrite an existing database with the same name.
        Without this parameter, the restore will fail if a database with the target name already exists on the instance.
        Commonly used during database migrations, refresh operations, or when restoring over development/test databases.

    .PARAMETER KeepReplication
        Preserves replication settings when restoring a database that was part of a replication topology.
        Use this when restoring a replicated database to maintain publisher, subscriber, or distributor configurations.
        Without this parameter, replication metadata is removed during the restore process.

    .PARAMETER KeepCDC
        Preserves Change Data Capture (CDC) configuration and metadata during database restore operations.
        Essential when restoring databases where CDC is actively capturing data changes for auditing or ETL processes.
        Cannot be combined with NoRecovery or StandbyDirectory parameters as CDC requires the database to be fully recovered.

    .PARAMETER ErrorBrokerConversations
        Ends all conversations in the database with an error message when restoring, using the ERROR_BROKER_CONVERSATIONS option.
        Use this when you want to clean up Service Broker conversations that may be left in an inconsistent state after a restore.
        Only applied during the final restore step (WITH RECOVERY), not during intermediate log restores.

    .PARAMETER PageRestore
        Array of page objects from Get-DbaSuspectPage specifying corrupted pages to restore using page-level restore.
        Use this for targeted repair of specific corrupted pages without restoring the entire database.
        Each object should contain FileId and PageID properties identifying the exact pages needing restoration.

    .PARAMETER WhatIf
        Shows what would happen if the cmdlet runs. The cmdlet is not run.

    .PARAMETER Confirm
        Prompts you for confirmation before running the cmdlet.

    .PARAMETER ExecuteAs
        SQL Server login name to impersonate during the restore operation, affecting database ownership.
        When specified, the restore runs under this login context, making them the database owner.
        Typically used to ensure specific ownership patterns or when the current login lacks sufficient permissions.

    .PARAMETER StopMark
        Named transaction mark in the transaction log where the restore operation should stop.
        Use this for precise point-in-time recovery to a specific marked transaction, typically created with BEGIN TRAN WITH MARK.
        Provides more granular control than timestamp-based recovery for critical business operations.
        Once the mark is reached, the remaining backups of the chain are skipped and the database is recovered, unless -NoRecovery is used. A mark in a later backup than the one restored is reported by SQL Server, so nothing is skipped by guesswork.

    .PARAMETER StopBefore
        Stops the restore operation just before the specified StopMark or StopAtLsn rather than after it.
        Use this when you need to exclude a particular marked transaction or LSN from the restored database.
        Only effective when used in combination with the StopMark or StopAtLsn parameter.

    .PARAMETER StopAfterDate
        DateTime value specifying that only StopMark occurrences after this date should be considered for restore termination.
        Use this when the same mark name appears multiple times in your transaction log backups.
        Ensures the restore stops at the correct instance of the mark when identical mark names exist at different times.

    .PARAMETER StopAtLsn
        Log Sequence Number (LSN) in the transaction log at which to stop the restore operation.
        Use this for precise point-in-time recovery to an exact LSN, which provides more granular control than timestamp-based recovery.
        Accepts either the numeric restore format used by SQL Server or the colon-delimited format returned by sys.fn_dblog.
        Combine with -StopBefore to stop just before the specified LSN.

    .PARAMETER Checksum
        Enables backup checksum verification during restore operations. Forces the restore to verify backup checksums and fail if checksums are not present.
        Use this to ensure backup files contain checksums and validate them during restore, following backup best practices.
        Without this parameter, SQL Server verifies checksums if present but doesn't fail if checksums are missing. With this parameter, the operation fails if checksums are not present in the backup.

    .PARAMETER Restart
        Instructs the restore operation to restart an interrupted restore sequence.
        Use this when a previous restore operation was interrupted due to a reboot, service failure, or other system event.
        Allows resuming large transaction log restores that were partially completed before interruption.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Restore, Backup
        Author: Stuart Moore (@napalmgram), stuart-moore.com

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .OUTPUTS
        PSCustomObject (default operation)

        Returns one object per backup file processed in the restore sequence, containing comprehensive restore operation details and status.

        Default display properties (via Select-DefaultView):
        - ComputerName: The computer name of the SQL Server instance where the restore occurred
        - InstanceName: The SQL Server instance name
        - SqlInstance: The full SQL Server instance name (computer\instance)
        - BackupFile: Comma-separated list of backup file paths processed in this restore operation
        - BackupFilesCount: Number of backup files included in the restore operation (int)
        - BackupSize: Total size of backup files; dbasize object convertible to Bytes, KB, MB, GB, TB
        - CompressedBackupSize: Compressed size of backup files if available in backup metadata
        - Database: The name of the database being restored
        - Owner: The database owner, typically the login that performed the restore
        - DatabaseRestoreTime: Total elapsed time for the complete database restore operation (TimeSpan)
        - FileRestoreTime: Elapsed time for the current backup file restore (TimeSpan)
        - NoRecovery: Boolean indicating if the database was left in RESTORING state for log restore sequences
        - RestoreComplete: Boolean indicating if the restore operation completed successfully
        - RestoredFile: Comma-separated list of logical file names restored to the database
        - RestoredFilesCount: Number of files restored in the database (int)
        - Script: The T-SQL RESTORE script executed or generated (populated when actual T-SQL is run or when OutputScriptOnly is used)
        - RestoreDirectory: Directory path(s) where the restored database files are located on the target server
        - WithReplace: Boolean indicating if the restore was performed with the REPLACE option to overwrite existing database

        Additional properties available:
        - DatabaseName: Alternate property containing the database name (duplicate of Database)
        - DatabaseOwner: Alternate property containing the database owner (duplicate of Owner)
        - BackupSizeMB: Backup size expressed in megabytes (double)
        - CompressedBackupSizeMB: Compressed backup size expressed in megabytes (double)
        - RestoredFileFull: Full physical paths of all restored files separated by commas
        - BackupStartTime: DateTime when the backup operation started
        - BackupEndTime: DateTime when the backup operation completed
        - RestoreTargetTime: Target point-in-time for log recovery operations, or string "Latest" if restoring to current time
        - BackupFileRaw: Raw array of all backup file paths without string conversion
        - ExitError: Any exception object that occurred during restoration
        - KeepReplication: Boolean indicating if replication settings were preserved during restore
        - SACredential: The SA credential passed (if applicable)

        System.String (when -VerifyOnly is specified)

        Returns verification result strings: "Verify successful" or "Verify failed"

        System.String (when -OutputScriptOnly is specified)

        Returns the generated T-SQL RESTORE script as a string without executing the restore operation. Script can include EXECUTE AS LOGIN clause if ExecuteAs parameter was specified.

    .LINK
        https://dbatools.io/Invoke-DbaAdvancedRestore

    .EXAMPLE
        PS C:\> $BackupHistory | Invoke-DbaAdvancedRestore -SqlInstance MyInstance

        Will restore all the backups in the BackupHistory object according to the transformations it contains

    .EXAMPLE
        PS C:\> $BackupHistory | Invoke-DbaAdvancedRestore -SqlInstance MyInstance -OutputScriptOnly
        PS C:\> $BackupHistory | Invoke-DbaAdvancedRestore -SqlInstance MyInstance

        First generates just the T-SQL restore scripts so they can be sanity checked, and then if they are good perform the full restore.
        By reusing the BackupHistory object there is no need to rescan all the backup files again

    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "Low")]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute("PSAvoidUsingPlainTextForPassword", "StorageCredential", Justification = "For Parameter StorageCredential")]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute("PSUseOutputTypeCorrectly", "", Justification = "PSSA Rule Ignored by BOH")]
    param (
        [parameter(Mandatory, ValueFromPipeline)]
        [Object[]]$BackupHistory,
        [DbaInstanceParameter]$SqlInstance,
        [PSCredential]$SqlCredential,
        [switch]$OutputScriptOnly,
        [switch]$VerifyOnly,
        [datetime]$RestoreTime = (Get-Date).AddDays(2),
        [string]$StandbyDirectory,
        [switch]$NoRecovery,
        [int]$MaxTransferSize,
        [int]$BlockSize,
        [int]$BufferCount,
        [switch]$Continue,
        [Alias("AzureCredential", "S3Credential")]
        [string]$StorageCredential,
        [switch]$WithReplace,
        [switch]$KeepReplication,
        [switch]$KeepCDC,
        [switch]$ErrorBrokerConversations,
        [object[]]$PageRestore,
        [string]$ExecuteAs,
        [switch]$StopBefore,
        [string]$StopMark,
        [datetime]$StopAfterDate,
        [string]$StopAtLsn,
        [switch]$Checksum,
        [switch]$Restart,
        [switch]$EnableException
    )
    begin {
        # Connect-DbaInstance tells us whether it opened a connection for us. We must only close what we opened
        # ourselves, because closing a connection of the caller takes their session with it. Restore-DbaDatabase
        # connects once and hands that server object down to here, so this is the connection of its caller. See #10554.
        $isNewConnection = $false
        $splatConnect = @{
            SqlInstance              = $SqlInstance
            SqlCredential            = $SqlCredential
            IsNewConnectionReference = [ref]$isNewConnection
        }
        try {
            $server = Connect-DbaInstance @splatConnect
        } catch {
            Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $SqlInstance
            return
        }
        if ($KeepCDC -and ($NoRecovery -or ("" -ne $StandbyDirectory))) {
            Stop-Function -Category InvalidArgument -Message "KeepCDC cannot be specified with Norecovery or Standby as it needs recovery to work"
            return
        }
        if ($ErrorBrokerConversations -and ($NoRecovery -or ("" -ne $StandbyDirectory))) {
            Stop-Function -Category InvalidArgument -Message "ErrorBrokerConversations cannot be specified with Norecovery or Standby as it needs recovery to work"
            return
        }
        if (-not [string]::IsNullOrWhiteSpace($StopAtLsn)) {
            $stopAtLsnValue = $StopAtLsn.Trim()
            if ($stopAtLsnValue -like "lsn:*") {
                $stopAtLsnValue = $stopAtLsnValue.Substring(4)
            }
            if ($stopAtLsnValue -like "0x*") {
                $stopAtLsnValue = $stopAtLsnValue.Substring(2)
            }
            if ($stopAtLsnValue -notmatch "^[0-9]+$") {
                $splatLsnConversion = @{
                    LSN             = $stopAtLsnValue
                    EnableException = $true
                }
                $message = "StopAtLsn must be a numeric restore LSN or a colon-delimited value such as 00000030:00000f28:0001."
                try {
                    $convertedLsn = Convert-DbaLSN @splatLsnConversion
                } catch {
                    Stop-Function -Category InvalidArgument -Message $message -ErrorRecord $_
                    return
                }
                if ($null -eq $convertedLsn -or [string]::IsNullOrWhiteSpace($convertedLsn.Numeric)) {
                    Stop-Function -Category InvalidArgument -Message $message
                    return
                }
                $stopAtLsnValue = $convertedLsn.Numeric
            }
            $StopAtLsn = $stopAtLsnValue
        }

        if ($null -ne $PageRestore) {
            # A managed instance restores whole databases only. Its branch below drops an existing database before the
            # restore, which is the database a page restore repairs, so the page restore is refused before anything runs.
            if ($server.DatabaseEngineEdition -eq "SqlManagedInstance") {
                Stop-Function -Category InvalidArgument -Message "A page restore is not supported on Azure SQL Managed Instance" -Target $SqlInstance
                return
            }
            Write-Message -Message "Doing Page Recovery" -Level Verbose
            $tmpPages = @()
            foreach ($Page in $PageRestore) {
                $tmpPages += "$($Page.FileId):$($Page.PageID)"
            }
            $NoRecovery = $True
            $Pages = $tmpPages -join ','
        }
        $internalHistory = @()
    }
    process {
        if (Test-FunctionInterrupt) { return }
        foreach ($bh in $BackupHistory) {
            $internalHistory += $bh
        }
    }
    end {
        if (Test-FunctionInterrupt) { return }
        if ($Continue -eq $True) {
            $WithReplace = $True
        }
        $databases = $internalHistory.Database | Select-Object -Unique
        # How many EXECUTE AS LOGIN of this command are in effect on the connection: one per database restored with
        # -ExecuteAs, as nothing reverts them after a successful restore. On a connection that stays open, each is executed
        # on its own, before the restore statement, so it only counts when the impersonation really started. A pooled
        # connection is reset between statements, so there it stays in the same batch as the restore and counts nothing.
        # A failed restore then undoes these and no other, such as one the caller had already started on a connection it
        # passed in.
        $impersonationCount = 0
        # One EXECUTE AS LOGIN statement for the permission check, the restore and the script alike. The N prefix keeps a
        # login name outside the code page of the server: without it, SQL Server converts the name and looks up another
        # login, so the check would pass for a login the restore then fails to impersonate.
        $executeAsStatement = $null
        if ($ExecuteAs -ne "") {
            $executeAsStatement = "EXECUTE AS LOGIN = N'$($ExecuteAs.Replace("'", "''"))'"
        }
        # Whether the connection was open before this command. A server object the caller passes in may be closed, and
        # the preparation below opens it with Connect(), which holds a session until it is disconnected. The finally after
        # the loop releases a session opened here, also when a restore stops with a terminating error, and leaves a
        # connection that was already open as it is.
        $connectionWasOpen = $server.ConnectionContext.IsOpen
        try {
            foreach ($database in $databases) {
                $databaseRestoreStartTime = Get-Date
                # The access mode the database had before the preparation below put it in RESTRICTED_USER, and whether any
                # backup file was restored since. When none was, the database is still the original one, and the finally
                # after the restore puts its access mode back.
                $originalUserAccess = $null
                $backupRestored = $false
                # Check that the -ExecuteAs login may restore this database before the preparation below stops sessions or
                # takes the database offline: otherwise that only shows when the restore itself fails. RESTORE needs sysadmin
                # or dbcreator, or to own the existing database, or CREATE DATABASE for a new one. A managed instance drops
                # the existing database first, so there the login always needs the rights for a new one. A page restore runs
                # no EXECUTE AS and no preparation, so it is not checked. The impersonation is reverted in the same batch, so
                # it never outlives this check.
                if ($ExecuteAs -ne "" -and $null -eq $Pages -and -not $OutputScriptOnly -and -not $VerifyOnly) {
                    $checkDatabase = $database.Replace("'", "''")
                    $mayCreate = "(HAS_PERMS_BY_NAME(NULL, NULL, 'CREATE ANY DATABASE') = 1 OR HAS_PERMS_BY_NAME(N'master', 'DATABASE', 'CREATE DATABASE') = 1)"
                    if ($server.DatabaseEngineEdition -eq "SqlManagedInstance") {
                        $databaseRights = $mayCreate
                    } else {
                        $databaseRights = "EXISTS (SELECT * FROM sys.databases WHERE name = N'$checkDatabase' AND owner_sid = SUSER_SID()) OR (DB_ID(N'$checkDatabase') IS NULL AND $mayCreate)"
                    }
                    $restorePermissionQuery = "$executeAsStatement; SELECT CASE WHEN IS_SRVROLEMEMBER('sysadmin') = 1 OR IS_SRVROLEMEMBER('dbcreator') = 1 OR $databaseRights THEN 1 ELSE 0 END; REVERT;"
                    $mayRestore = $null
                    try {
                        $mayRestore = $server.ConnectionContext.ExecuteScalar($restorePermissionQuery)
                    } catch {
                        Stop-Function -Message "Could not check whether $ExecuteAs may restore $database on $SqlInstance, nothing was changed" -ErrorRecord $_ -Target $database -Continue
                    }
                    if ($mayRestore -ne 1) {
                        Stop-Function -Message "The login $ExecuteAs may not restore $database on $SqlInstance, nothing was changed" -Target $database -Continue
                    }
                }
                if ($database -in $server.Databases.Name) {
                    if (-not $OutputScriptOnly -and -not $VerifyOnly -and $server.DatabaseEngineEdition -ne "SqlManagedInstance") {
                        # A page restore leaves the database as it is: an online page restore keeps it online and for the offline
                        # one it is already restoring. Taking it offline and putting it in RESTRICTED_USER would only leave the
                        # database restricted for good after the restore (#10898).
                        if ($null -eq $Pages -and $Pscmdlet.ShouldProcess("Killing processes in $database on $SqlInstance as it exists and WithReplace specified  `n", "Cannot proceed if processes exist, ", "Database Exists and WithReplace specified, need to kill processes to restore")) {
                            try {
                                Write-Message -Level Verbose -Message "Killing processes on $database"
                                $null = Stop-DbaProcess -SqlInstance $server -Database $database -WarningAction Silentlycontinue
                                # With -Continue the database is restoring or in standby, where the ALTER DATABASE statements fail.
                                # A caller with database ALTER can take it offline but cannot bring it back online
                                # without ALTER ANY DATABASE. Leave access unchanged in that case. The restore can
                                # still succeed under -ExecuteAs when there are no other connections.
                                if ($true -ne $Continue -and $server.ConnectionContext.ExecuteScalar("SELECT HAS_PERMS_BY_NAME(NULL, NULL, 'ALTER ANY DATABASE')") -eq 1) {
                                    $quotedDatabase = "[" + $database.Replace("]", "]]") + "]"
                                    $originalUserAccess = $server.Query("SELECT user_access_desc FROM sys.databases WHERE name = N'$($database.Replace("'", "''"))'", "master").user_access_desc
                                    $null = $server.Query("ALTER DATABASE $quotedDatabase SET OFFLINE WITH ROLLBACK IMMEDIATE; ALTER DATABASE $quotedDatabase SET RESTRICTED_USER; ALTER DATABASE $quotedDatabase SET ONLINE WITH ROLLBACK IMMEDIATE", 'master')
                                }
                                $server.ConnectionContext.Connect()
                            } catch {
                                Write-Message -Level Verbose -Message "No processes to kill in $database"
                            }
                        }
                    } elseif (-not $OutputScriptOnly -and -not $VerifyOnly -and $server.DatabaseEngineEdition -eq "SqlManagedInstance") {
                        if ($Pscmdlet.ShouldProcess("Dropping $database on $SqlInstance as it exists and WithReplace specified  `n", "Cannot proceed if database exist, ", "Database Exists and WithReplace specified, need to drop database to restore")) {
                            try {
                                Write-Message -Level Verbose "$SqlInstance is a Managed instance so dropping database was WithReplace not supported"
                                $null = Stop-DbaProcess -SqlInstance $server -Database $database -WarningAction Silentlycontinue
                                $null = Remove-DbaDatabase -SqlInstance $server -Database $database -Confirm:$false
                                $server.ConnectionContext.Connect()
                            } catch {
                                Write-Message -Level Verbose -Message "No processes to kill in $database"
                            }
                        }

                    } elseif (-not $WithReplace -and (-not $VerifyOnly)) {
                        Write-Message -Level verbose -Message "$database exists and WithReplace not specified, stopping"
                        continue
                    }
                }
                Write-Message -Message "WithReplace  = $WithReplace" -Level Debug
                $backups = @($internalHistory | Where-Object { $_.Database -eq $database } | Sort-Object -Property Type, FirstLsn)
                $BackupCnt = 1

                # A restore that stops at a mark (an LSN is a mark to SQL Server as well) reaches its stop point in one of the
                # log backups, and SQL Server refuses every log after that one with error 4305 ("too recent to apply"). The
                # command used to attempt them anyway, so a successful stop-at-mark restore ended with warnings, threw under
                # -EnableException, and left the database restoring (#10656). SQL Server says whether a log reached the mark:
                # when it did not, the restore carries message 4329 ("contains records logged before the designated mark").
                # No 4329 after a successful log restore with a mark means the stop point is reached: the remaining backups
                # are skipped, and the database is recovered right there when the last backup would have recovered it.
                # Point-in-time restores need none of this, SQL Server takes the later logs of the chain after a STOPAT and
                # applies nothing from them.
                $stopAtMarkRequested = -not [string]::IsNullOrEmpty($StopAtLsn) -or -not [string]::IsNullOrEmpty($StopMark)
                $stopPointReached = $false

                try {
                    foreach ($backup in $backups) {
                        if ($stopPointReached) {
                            Write-Message -Level Verbose -Message "The stop point was reached before $($backup.FullName -join ", "), skipping it"
                            $BackupCnt++
                            continue
                        }
                        $fileRestoreStartTime = Get-Date
                        $restore = New-Object Microsoft.SqlServer.Management.Smo.Restore
                        if (($backup -ne $backups[-1]) -or $true -eq $NoRecovery) {
                            $restore.NoRecovery = $True
                        } elseif ($backup -eq $backups[-1] -and '' -ne $StandbyDirectory) {
                            $restore.StandbyFile = $StandByDirectory + "\" + $database + (Get-Date -Format yyyyMMddHHmmss) + ".bak"
                            Write-Message -Level Verbose -Message "Setting standby on last file $($restore.StandbyFile)"
                        } else {
                            $restore.NoRecovery = $False
                        }
                        if (-not [string]::IsNullOrEmpty($StopAtLsn)) {
                            if ($StopBefore -eq $True) {
                                $restore.StopBeforeMarkName = "lsn:$StopAtLsn"
                            } else {
                                $restore.StopAtMarkName = "lsn:$StopAtLsn"
                            }
                        } elseif (-not [string]::IsNullOrEmpty($StopMark)) {
                            if ($StopBefore -eq $True) {
                                $restore.StopBeforeMarkName = $StopMark
                                if ($null -ne $StopAfterDate) {
                                    $restore.StopBeforeMarkAfterDate = $StopAfterDate
                                }
                            } else {
                                $restore.StopAtMarkName = $StopMark
                                if ($null -ne $StopAfterDate) {
                                    $restore.StopAtMarkAfterDate = $StopAfterDate
                                }
                            }
                        } elseif ($backup -ne $backups[-1] -or $RestoreTime -gt (Get-Date) -or $backup.RestoreTime -gt (Get-Date) -or $backup.RecoveryModel -eq 'Simple') {
                            $restore.ToPointInTime = $null
                        } else {
                            if ($RestoreTime -ne $backup.RestoreTime) {
                                $restore.ToPointInTime = $backup.RestoreTime.ToString("yyyy-MM-ddTHH:mm:ss.fff", [System.Globalization.CultureInfo]::InvariantCulture)
                            } else {
                                $restore.ToPointInTime = $RestoreTime.ToString("yyyy-MM-ddTHH:mm:ss.fff", [System.Globalization.CultureInfo]::InvariantCulture)
                            }
                        }

                        $restore.Database = $database
                        if ($server.DatabaseEngineEdition -ne "SqlManagedInstance") {
                            $restore.ReplaceDatabase = $WithReplace
                        }
                        if ($MaxTransferSize) {
                            $restore.MaxTransferSize = $MaxTransferSize
                        }
                        if ($BufferCount) {
                            $restore.BufferCount = $BufferCount
                        }
                        if ($BlockSize) {
                            $restore.Blocksize = $BlockSize
                        }
                        if ($Checksum) {
                            $restore.Checksum = $Checksum
                        }
                        if ($Restart) {
                            $restore.Restart = $Restart
                        }
                        if ($KeepReplication) {
                            $restore.KeepReplication = $KeepReplication
                        }
                        if ($true -ne $Continue -and ($null -eq $Pages)) {
                            foreach ($file in $backup.FileList) {
                                $moveFile = New-Object Microsoft.SqlServer.Management.Smo.RelocateFile
                                $moveFile.LogicalFileName = $file.LogicalName
                                $moveFile.PhysicalFileName = $file.PhysicalName
                                $null = $restore.RelocateFiles.Add($moveFile)
                            }
                        }
                        $action = switch ($backup.Type) {
                            '1' { 'Database' }
                            '2' { 'Log' }
                            '5' { 'Database' }
                            'Transaction Log' { 'Log' }
                            Default { 'Database' }
                        }

                        Write-Message -Level Debug -Message "restore action = $action"
                        $restore.Action = $action
                        foreach ($file in $backup.FullName) {
                            Write-Message -Message "Adding device $file" -Level Debug
                            $device = New-Object -TypeName Microsoft.SqlServer.Management.Smo.BackupDeviceItem
                            $device.Name = $file
                            if ($file -like "http*" -or $file -like "s3*") {
                                $device.devicetype = "URL"
                            } else {
                                $device.devicetype = "File"
                            }

                            if ($StorageCredential) {
                                $restore.CredentialName = $StorageCredential
                            }

                            $restore.FileNumber = $backup.Position
                            $restore.Devices.Add($device)
                        }
                        Write-Message -Level Verbose -Message "Performing restore action"
                        if ($Pscmdlet.ShouldProcess($SqlInstance, "Restoring $database to $SqlInstance based on these files: $($backup.FullName -join ', ')")) {
                            try {
                                $restoreComplete = $true
                                $executeAsLogin = $null
                                # The messages of the restore are read from the connection, which covers the SMO restore and the
                                # statements executed directly alike. The flag is a reference so the handler can set it.
                                # The handler is removed in the finally.
                                $markNotReached = [ref]$false
                                $stopHandler = $null
                                if ($stopAtMarkRequested -and $action -eq "Log" -and -not $OutputScriptOnly -and -not $VerifyOnly) {
                                    $stopHandler = [Microsoft.Data.SqlClient.SqlInfoMessageEventHandler] {
                                        param($sender, $eventArgs)
                                        foreach ($sqlError in $eventArgs.Errors) {
                                            if ($sqlError.Number -eq 4329) {
                                                $markNotReached.Value = $true
                                            }
                                        }
                                    }
                                    $server.ConnectionContext.SqlConnectionObject.add_InfoMessage($stopHandler)
                                }
                                if ($ExecuteAs -ne "" -and $BackupCnt -eq 1) {
                                    $executeAsLogin = $ExecuteAs.Replace("'", "''")
                                }
                                # -VerifyOnly never takes the two branches that execute a restore statement of their own. Since
                                # the verification goes on to the last backup file, it reaches the one that recovers, which the
                                # first branch would restore.
                                if (-not $VerifyOnly -and ($KeepCDC -or $ErrorBrokerConversations) -and $restore.NoRecovery -eq $false) {
                                    $script = $restore.Script($server)
                                    $withOptions = @()
                                    if ($KeepCDC) { $withOptions += "KEEP_CDC" }
                                    if ($ErrorBrokerConversations) { $withOptions += "ERROR_BROKER_CONVERSATIONS" }
                                    if ($script -like "*WITH*") {
                                        $script = $script.TrimEnd() + " , " + ($withOptions -join " , ")
                                    } else {
                                        $script = $script.TrimEnd() + " WITH " + ($withOptions -join " , ")
                                    }
                                    $restoreScript = $script
                                    if ($null -ne $executeAsLogin) {
                                        $script = "$executeAsStatement; " + $script
                                    }
                                    if ($true -ne $OutputScriptOnly) {
                                        Write-Progress -id 1 -activity "Restoring $database to $SqlInstance - Backup $BackupCnt of $($Backups.count)" -percentcomplete 0 -status ([System.String]::Format("Progress: {0} %", 0))
                                        if ($null -ne $executeAsLogin -and $server.ConnectionContext.IsOpen) {
                                            $null = $server.ConnectionContext.ExecuteNonQuery($executeAsStatement)
                                            $impersonationCount++
                                            $null = $server.ConnectionContext.ExecuteNonQuery($restoreScript)
                                        } else {
                                            $null = $server.ConnectionContext.ExecuteNonQuery($script)
                                        }
                                        Write-Progress -id 1 -activity "Restoring $database to $SqlInstance - Backup $BackupCnt of $($Backups.count)" -status "Complete" -Completed
                                    }
                                } elseif (-not $VerifyOnly -and $null -ne $Pages -and $action -eq "Database") {
                                    $script = $restore.Script($server)
                                    $script = $script -replace "] FROM", "] PAGE='$pages' FROM"
                                    if ($true -ne $OutputScriptOnly) {
                                        Write-Progress -id 1 -activity "Restoring $database to $SqlInstance - Backup $BackupCnt of $($Backups.count)" -percentcomplete 0 -status ([System.String]::Format("Progress: {0} %", 0))
                                        $null = $server.ConnectionContext.ExecuteNonQuery($script)
                                        Write-Progress -id 1 -activity "Restoring $database to $SqlInstance - Backup $BackupCnt of $($Backups.count)" -status "Complete" -Completed
                                    }
                                } elseif ($OutputScriptOnly) {
                                    $script = $restore.Script($server)
                                    if ($null -ne $executeAsLogin) {
                                        $script = "$executeAsStatement; " + $script
                                    }
                                } elseif ($VerifyOnly) {
                                    Write-Message -Message "VerifyOnly restore" -Level Verbose
                                    Write-Progress -id 1 -activity "Verifying $database backup file on $SqlInstance - Backup $BackupCnt of $($Backups.count)" -percentcomplete 0 -status ([System.String]::Format("Progress: {0} %", 0))
                                    $verify = $restore.SqlVerify($server)
                                    Write-Progress -id 1 -activity "Verifying $database backup file on $SqlInstance - Backup $BackupCnt of $($Backups.count)" -status "Complete" -Completed
                                    # No return here: it left the whole end block, so only the first backup file was verified.
                                    if ($verify) {
                                        Write-Message -Message "VerifyOnly restore Succeeded" -Level Verbose
                                        $restoreComplete = $true
                                        "Verify successful"
                                    } else {
                                        Write-Message -Message "VerifyOnly restore Failed" -Level Warning
                                        $restoreComplete = $False
                                        "Verify failed"
                                    }
                                } else {
                                    $outerProgress = $BackupCnt / $Backups.Count * 100
                                    if ($BackupCnt -eq 1) {
                                        Write-Progress -id 1 -Activity "Restoring $database to $SqlInstance - Backup $BackupCnt of $($Backups.count)" -percentcomplete 0
                                    }
                                    Write-Progress -id 2 -ParentId 1 -Activity "Restore $($backup.FullName -Join ',')" -percentcomplete 0
                                    $script = $restore.Script($server)
                                    if ($null -ne $executeAsLogin) {
                                        Write-Progress -id 1 -activity "Restoring $database to $SqlInstance - Backup $BackupCnt of $($Backups.count)" -percentcomplete 0 -status ([System.String]::Format("Progress: {0} %", 0))
                                        $restoreScript = $script
                                        $script = "$executeAsStatement; " + $script
                                        if ($server.ConnectionContext.IsOpen) {
                                            $null = $server.ConnectionContext.ExecuteNonQuery($executeAsStatement)
                                            $impersonationCount++
                                            $null = $server.ConnectionContext.ExecuteNonQuery($restoreScript)
                                        } else {
                                            $null = $server.ConnectionContext.ExecuteNonQuery($script)
                                        }
                                        Write-Progress -id 1 -activity "Restoring $database to $SqlInstance - Backup $BackupCnt of $($Backups.count)" -status "Complete" -Completed
                                    } else {
                                        $percentcomplete = [Microsoft.SqlServer.Management.Smo.PercentCompleteEventHandler] {
                                            Write-Progress -id 2 -ParentId 1 -Activity "Restore $($backup.FullName -Join ',')" -percentcomplete $_.Percent -status ([System.String]::Format("Progress: {0} %", $_.Percent))
                                        }
                                        $restore.add_PercentComplete($percentcomplete)
                                        $restore.PercentCompleteNotification = 1
                                        $restore.SqlRestore($server)
                                        Write-Progress -id 2 -ParentId 1 -Activity "Restore $($backup.FullName -Join ',')" -Completed
                                        Add-TeppCacheItem -SqlInstance $server -Type database -Name $database
                                    }
                                    Write-Progress -id 1 -Activity "Restoring $database to $SqlInstance - Backup $BackupCnt of $($Backups.count)" -percentcomplete $outerProgress -status ([System.String]::Format("Progress: {0:N2} %", $outerProgress))
                                }
                                # Only reached when the restore statement above did not fail.
                                $backupRestored = $true
                                if ($stopHandler -and -not $markNotReached.Value) {
                                    $stopPointReached = $true
                                    Write-Message -Level Verbose -Message "The stop point was reached in $($backup.FullName -join ", ")"
                                    if ($backup -ne $backups[-1] -and $restore.NoRecovery -and -not $NoRecovery) {
                                        # The backups after this one are skipped, so the recovery the last one would have done
                                        # happens here, with the standby file the last one would have used.
                                        # The name goes between brackets, so a closing bracket in it is doubled, as SMO does for the restores above.
                                        $escapedDatabase = $database.Replace("]", "]]")
                                        if ("" -ne $StandbyDirectory) {
                                            $standbyFile = $StandbyDirectory + "\" + $database + (Get-Date -Format yyyyMMddHHmmss) + ".bak"
                                            $recoverSql = "RESTORE DATABASE [$escapedDatabase] WITH STANDBY = N'$($standbyFile.Replace("'", "''"))'"
                                        } else {
                                            $recoverSql = "RESTORE DATABASE [$escapedDatabase] WITH RECOVERY"
                                        }
                                        # This statement is now the one that recovers, so it carries the recovery-only options
                                        # the last backup would have carried: the branch above appends them only to a restore
                                        # that recovers, and the marked log was restored with NORECOVERY.
                                        $recoverOptions = @()
                                        if ($KeepCDC) {
                                            $recoverOptions += "KEEP_CDC"
                                        }
                                        if ($ErrorBrokerConversations) {
                                            $recoverOptions += "ERROR_BROKER_CONVERSATIONS"
                                        }
                                        if ($recoverOptions) {
                                            $recoverSql = $recoverSql + " , " + ($recoverOptions -join " , ")
                                        }
                                        Write-Message -Level Verbose -Message "Recovering $database after the stop point: $recoverSql"
                                        $null = $server.ConnectionContext.ExecuteNonQuery($recoverSql)
                                        $restore.NoRecovery = $false
                                        if ($script -is [System.Collections.Specialized.StringCollection]) {
                                            $null = $script.Add($recoverSql)
                                        } else {
                                            $script = "$script`n$recoverSql"
                                        }
                                    }
                                }
                            } catch {
                                $restoreError = $_
                                Write-Message -Level Verbose -Message "Failed to restore $database"
                                $restoreComplete = $False
                                $ExitError = $restoreError.Exception.InnerException
                                # The EXECUTE AS LOGIN of this command stays in effect after a failed restore, so the connection would
                                # go on as that login, which may not be allowed to give the database its access mode back in the
                                # finally below. Only the impersonations this command started are undone: SQL Server keeps them on a
                                # stack, one REVERT takes off one, and one the caller started before stays in place.
                                while ($impersonationCount -gt 0) {
                                    try {
                                        $null = $server.ConnectionContext.ExecuteNonQuery("REVERT")
                                        $impersonationCount--
                                    } catch {
                                        Write-Message -Level Verbose -Message "Could not revert the EXECUTE AS LOGIN of $ExecuteAs after the failed restore" -ErrorRecord $_
                                        break
                                    }
                                }
                                # No -Continue: it continued with the next backup file of this database, so the break that
                                # stops the database and goes on with the next one was never reached.
                                Stop-Function -Message "Failed to restore db $database, stopping" -ErrorRecord $restoreError
                                break
                            } finally {
                                # The bar of this backup file ends with the file, also when its restore failed or was stopped.
                                # It goes before the output below, which a downstream Select-Object -First may stop at.
                                Write-Progress -Id 2 -Activity "Finished" -Completed
                                if ($stopHandler) {
                                    $server.ConnectionContext.SqlConnectionObject.remove_InfoMessage($stopHandler)
                                }
                                if ($OutputScriptOnly -eq $false) {
                                    $pathSep = Get-DbaPathSep -Server $server
                                    $RestoreDirectory = ((Split-Path $backup.FileList.PhysicalName -Parent) | Sort-Object -Unique).Replace('\', $pathSep) -Join ','

                                    if ([bool]($backup.psobject.Properties.Name -contains 'CompressedBackupSize')) {
                                        $bytes = [PSCustomObject]@{ Bytes = $backup.CompressedBackupSize.Byte }
                                        $sum = ($bytes | Measure-Object -Property Bytes -Sum).Sum
                                        $compressedbackupsize = [dbasize]($sum / $backup.FullName.Count)
                                        $compressedbackupsizemb = [Math]::Round($sum / $backup.FullName.Count / 1mb, 2)
                                    } else {
                                        $compressedbackupsize = $null
                                        $compressedbackupsizemb = $null
                                    }

                                    if ([bool]($backup.psobject.Properties.Name -contains 'TotalSize')) {
                                        $bytes = [PSCustomObject]@{ Bytes = $backup.TotalSize.Byte }
                                        $sum = ($bytes | Measure-Object -Property Bytes -Sum).Sum
                                        $backupsize = [dbasize]($sum / $backup.FullName.Count)
                                        $backupsizemb = [Math]::Round($sum / $backup.FullName.Count / 1mb, 2)
                                    } else {
                                        $backupsize = $null
                                        $backupsizemb = $null
                                    }

                                    [PSCustomObject]@{
                                        ComputerName           = $server.ComputerName
                                        InstanceName           = $server.ServiceName
                                        SqlInstance            = $server.DomainInstanceName
                                        Database               = $backup.Database
                                        DatabaseName           = $backup.Database
                                        DatabaseOwner          = $server.ConnectionContext.TrueLogin
                                        Owner                  = $server.ConnectionContext.TrueLogin
                                        NoRecovery             = $restore.NoRecovery
                                        WithReplace            = $WithReplace
                                        KeepReplication        = $KeepReplication
                                        RestoreComplete        = $restoreComplete
                                        BackupFilesCount       = $backup.FullName.Count
                                        RestoredFilesCount     = $backup.Filelist.PhysicalName.count
                                        BackupSizeMB           = $backupsizemb
                                        CompressedBackupSizeMB = $compressedbackupsizemb
                                        BackupFile             = $backup.FullName -Join ','
                                        RestoredFile           = $((Split-Path $backup.FileList.PhysicalName -Leaf) | Sort-Object -Unique) -Join ','
                                        RestoredFileFull       = ($backup.Filelist.PhysicalName -Join ',')
                                        RestoreDirectory       = $RestoreDirectory
                                        BackupSize             = $backupsize
                                        CompressedBackupSize   = $compressedbackupsize
                                        BackupStartTime        = $backup.Start
                                        BackupEndTime          = $backup.End
                                        RestoreTargetTime      = if ($RestoreTime -lt (Get-Date)) { $RestoreTime } else { 'Latest' }
                                        Script                 = $script
                                        BackupFileRaw          = ($backups.Fullname)
                                        FileRestoreTime        = New-TimeSpan -Seconds ((Get-Date) - $fileRestoreStartTime).TotalSeconds
                                        DatabaseRestoreTime    = New-TimeSpan -Seconds ((Get-Date) - $databaseRestoreStartTime).TotalSeconds
                                        ExitError              = $ExitError
                                    } | Select-DefaultView -Property ComputerName, InstanceName, SqlInstance, BackupFile, BackupFilesCount, BackupSize, CompressedBackupSize, Database, Owner, DatabaseRestoreTime, FileRestoreTime, NoRecovery, RestoreComplete, RestoredFile, RestoredFilesCount, Script, RestoreDirectory, WithReplace
                                } else {
                                    $script
                                }
                                if ($restore.Devices.Count -gt 0) {
                                    $restore.Devices.Clear()
                                }
                            }
                        }
                        $BackupCnt++
                    }
                } finally {
                    Write-Progress -Id 1 -Activity "Finished" -Completed
                    # When no backup file was restored, because the first restore failed (the backup file became unavailable,
                    # for example) or was declined, the original database is still there and online. The preparation left it in
                    # RESTRICTED_USER, which locks out its users although nothing was replaced, so it gets its access mode back.
                    if ($null -ne $originalUserAccess -and "RESTRICTED_USER" -ne $originalUserAccess -and -not $backupRestored) {
                        try {
                            $currentDatabaseState = $server.Query("SELECT state_desc, user_access_desc FROM sys.databases WHERE name = N'$($database.Replace("'", "''"))'", "master")
                            if ($currentDatabaseState.state_desc -eq "ONLINE" -and $currentDatabaseState.user_access_desc -eq "RESTRICTED_USER") {
                                Write-Message -Level Verbose -Message "Nothing was restored to $database, setting it back to $originalUserAccess"
                                if ($originalUserAccess -eq "SINGLE_USER") {
                                    $null = $server.Query("ALTER DATABASE $quotedDatabase SET SINGLE_USER WITH ROLLBACK IMMEDIATE", "master")
                                } else {
                                    $null = $server.Query("ALTER DATABASE $quotedDatabase SET $originalUserAccess", "master")
                                }
                            }
                        } catch {
                            Write-Message -Level Warning -Message "Nothing was restored to $database, but it could not be set back to $originalUserAccess and stays in RESTRICTED_USER" -ErrorRecord $_
                        }
                    }
                }
            }

        } finally {
            # This used to sit inside the loop above and be guarded by ConnectionContext.exists, which is not a
            # property of a ServerConnection, so it was never reached. Now it runs once, for a connection that was opened
            # here, and for a session this command opened on a connection of the caller that was closed.
            if ($isNewConnection) {
                Write-Message -Level Verbose -Message "Closing the connection that was opened for the restore"
                $server.ConnectionContext.Disconnect()
            } elseif (-not $connectionWasOpen -and $server.ConnectionContext.IsOpen) {
                Write-Message -Level Verbose -Message "Releasing the session that was opened for the restore"
                $server.ConnectionContext.Disconnect()
            }
        }
    }
}
