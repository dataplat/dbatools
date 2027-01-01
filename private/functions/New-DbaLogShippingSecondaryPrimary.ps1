function New-DbaLogShippingSecondaryPrimary {
    <#
        .SYNOPSIS
            New-DbaLogShippingPrimarySecondary sets up the primary information for the primary database.

        .DESCRIPTION
            New-DbaLogShippingPrimarySecondary sets up the primary information, adds local and remote monitor links,
            and creates copy and restore jobs for the specified primary database.
            This is executed on the secondary server.

        .PARAMETER SqlInstance
            SQL Server instance. You must have sysadmin access and server version must be SQL Server version 2000 or greater.

        .PARAMETER SqlCredential
            Login to the target instance using alternative credentials. Windows and SQL Authentication supported. Accepts credential objects (Get-Credential)

        .PARAMETER BackupSourceDirectory
            The directory where transaction log backup files from the primary server are stored.

        .PARAMETER BackupDestinationDirectory
            The directory on the secondary server where backup files are copied to.

        .PARAMETER CopyJob
            The name to use for the SQL Server Agent job being created to copy transaction log backups to the secondary server.

        .PARAMETER CopyJobID
            The UID associated with the copy job on the secondary server.

        .PARAMETER FileRetentionPeriod
            The length of time, in minutes, that a backup file is retained on the secondary server in the path specified by the BackupDestinationDirectory parameter before being deleted.
            The default is 14420.

        .PARAMETER MonitorServer
            Is the name of the monitor server. The default is the secondary server.
            If null a monitor server will not be passed to the procedure and SQL Server will default to creating the LS alert job locally

        .PARAMETER MonitorServerLogin
            Is the username of the account used to access the monitor server.

        .PARAMETER MonitorServerPassword
            Is the password of the account used to access the monitor server.

        .PARAMETER MonitorServerSecurityMode
            The security mode used to connect to the monitor server. Allowed values are 0, "sqlserver", 1, "windows"
            The default is 1 or Windows.

        .PARAMETER PrimaryServer
            The name of the primary instance of the Microsoft SQL Server Database Engine in the log shipping configuration.

        .PARAMETER PrimaryDatabase
            Is the name of the database on the primary server.

        .PARAMETER RestoreJob
            Is the name of the SQL Server Agent job on the secondary server that restores the backups to the secondary database.

        .PARAMETER RestoreJobID
            The UID associated with the restore job on the secondary server.

        .PARAMETER WhatIf
            Shows what would happen if the command were to run. No actions are actually performed.

        .PARAMETER Confirm
            Prompts you for confirmation before executing any changing operations within the command.

        .PARAMETER EnableException
            By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
            This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
            Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

        .PARAMETER Force
            The force parameter will ignore some errors in the parameters and assume defaults.
            It will also remove the any present schedules with the same name for the specific job.

        .NOTES
            Author: Sander Stad (@sqlstad, sqlstad.nl), Azure blob storage support added by Claude
            Website: https://dbatools.io
            Copyright: (c) 2018 by dbatools, licensed under MIT
            License: MIT https://opensource.org/licenses/MIT

        .LINK
            https://dbatools.io/New-DbaLogShippingPrimarySecondary

        .EXAMPLE
            New-DbaLogShippingSecondaryPrimary -SqlInstance sql2 -BackupSourceDirectory "\\sql1\logshipping\DB1" -BackupDestinationDirectory D:\Data\logshippingdestination\DB1_DR -CopyJob LSCopy_sql2_DB1_DR -FileRetentionPeriod 4320 -MonitorServer sql2 -MonitorServerSecurityMode 'Windows' -PrimaryServer sql1 -PrimaryDatabase DB1 -RestoreJob LSRestore_sql2_DB1_DR
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "Low")]
    param (
        [parameter(Mandatory)]
        [object]$SqlInstance,
        [PSCredential]$SqlCredential,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$BackupSourceDirectory,
        [string]$BackupDestinationDirectory,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$CopyJob,
        [int]$FileRetentionPeriod = 14420,
        [string]$MonitorServer,
        [PSCredential]$MonitorCredential,
        [Parameter(Mandatory)]
        [ValidateSet(0, "sqlserver", 1, "windows")]
        [object]$MonitorServerSecurityMode = 1,
        [object]$PrimaryServer,
        [PSCredential]$PrimarySqlCredential,
        [object]$PrimaryDatabase,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$RestoreJob,
        [string]$AzureCredential,
        [switch]$EnableException,
        [switch]$Force
    )

    # Try connecting to the instance
    try {
        $ServerSecondary = Connect-DbaInstance -SqlInstance $SqlInstance -SqlCredential $SqlCredential
    } catch {
        Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $SqlInstance
        return
    }

    # Try connecting to the instance
    try {
        $ServerPrimary = Connect-DbaInstance -SqlInstance $PrimaryServer -SqlCredential $PrimarySqlCredential
    } catch {
        Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $PrimaryServer
        return
    }

    # Check if using Azure blob storage or traditional file path
    $IsAzureSource = $BackupSourceDirectory -match '^https?://'
    $IsAzureDestination = $BackupDestinationDirectory -match '^https?://'

    if ($IsAzureSource -or $IsAzureDestination) {
        # Azure blob storage scenario
        Write-Message -Message "Azure blob storage detected for log shipping restore source" -Level Verbose

        # For Azure, source and destination should typically be the same (no local copy needed)
        if ($IsAzureSource -and -not $IsAzureDestination) {
            Write-Message -Message "Azure source with local destination - copy job will download from Azure" -Level Verbose
        } elseif ($IsAzureSource -and $IsAzureDestination) {
            Write-Message -Message "Azure source and destination - copy job will be minimal/disabled" -Level Verbose
        }

        # Validate Azure URL format if provided
        if ($IsAzureSource -and $BackupSourceDirectory -notmatch '^https?://[a-z0-9]{3,24}\.blob\.core\.windows\.net/') {
            Stop-Function -Message "The Azure backup source URL should be in the format https://storageaccount.blob.core.windows.net/container (example: https://mystorageaccount.blob.core.windows.net/logshipping)" -Target $SqlInstance
            return
        }

        if ($IsAzureDestination -and $BackupDestinationDirectory -notmatch '^https?://[a-z0-9]{3,24}\.blob\.core\.windows\.net/') {
            Stop-Function -Message "The Azure backup destination URL should be in the format https://storageaccount.blob.core.windows.net/container (example: https://mystorageaccount.blob.core.windows.net/logshipping)" -Target $SqlInstance
            return
        }

        # Check SQL Server version for Azure support
        if ($ServerSecondary.Version.Major -lt 11) {
            Stop-Function -Message "Azure blob storage restore requires SQL Server 2012 or later. Instance is version $($ServerSecondary.Version.Major)" -Target $SqlInstance
            return
        }

        # Validate Azure credentials exist on SQL Server instance
        # For storage account key authentication, use explicit credential name if provided
        # For SAS token authentication, credential name must match the container URL
        if ($IsAzureSource) {
            if ($AzureCredential) {
                # Explicit credential name provided (storage account key authentication)
                $sourceCredentialName = $AzureCredential
                Write-Message -Message "Using explicit Azure source credential name: $sourceCredentialName" -Level Verbose
            } else {
                # No explicit credential - assume SAS token (credential name must match URL)
                # Extract base container URL from database-specific path if needed
                $base = $BackupSourceDirectory -split "/"
                if ($base.Count -gt 4) {
                    # URL has subfolders (database-specific path), extract base container URL
                    $sourceCredentialName = $base[0] + "//" + $base[2] + "/" + $base[3]
                    Write-Message -Message "Extracted base source credential name: $sourceCredentialName" -Level Verbose
                } else {
                    # URL is just the container
                    $sourceCredentialName = $BackupSourceDirectory
                }
            }

            $sourceCredential = $ServerSecondary.Credentials | Where-Object Name -eq $sourceCredentialName

            if (-not $sourceCredential) {
                Stop-Function -Message "Azure blob storage requires a SQL Server credential named '$sourceCredentialName' to exist on instance $SqlInstance. Create the credential using New-DbaCredential with either a Shared Access Signature (SAS) token or storage account key before setting up log shipping." -Target $SqlInstance
                return
            }

            Write-Message -Message "Found Azure source credential: $sourceCredentialName" -Level Verbose
        }

        if ($IsAzureDestination) {
            if ($AzureCredential) {
                # Explicit credential name provided (storage account key authentication)
                $destCredentialName = $AzureCredential
                Write-Message -Message "Using explicit Azure destination credential name: $destCredentialName" -Level Verbose
            } else {
                # No explicit credential - assume SAS token (credential name must match URL)
                # Extract base container URL from database-specific path if needed
                $base = $BackupDestinationDirectory -split "/"
                if ($base.Count -gt 4) {
                    # URL has subfolders (database-specific path), extract base container URL
                    $destCredentialName = $base[0] + "//" + $base[2] + "/" + $base[3]
                    Write-Message -Message "Extracted base destination credential name: $destCredentialName" -Level Verbose
                } else {
                    # URL is just the container
                    $destCredentialName = $BackupDestinationDirectory
                }
            }

            $destCredential = $ServerSecondary.Credentials | Where-Object Name -eq $destCredentialName

            if (-not $destCredential) {
                Stop-Function -Message "Azure blob storage requires a SQL Server credential named '$destCredentialName' to exist on instance $SqlInstance. Create the credential using New-DbaCredential with either a Shared Access Signature (SAS) token or storage account key before setting up log shipping." -Target $SqlInstance
                return
            }

            Write-Message -Message "Found Azure destination credential: $destCredentialName" -Level Verbose
        }
    } else {
        # Traditional file path scenario - validate UNC path
        if ([bool]([uri]$BackupDestinationDirectory).IsUnc -and $BackupDestinationDirectory -notmatch '^\\(?:\\[^<>:`"/\\|?*]+)+$') {
            Stop-Function -Message "The backup destination path should be formatted in the form \\server\share." -Target $SqlInstance
            return
        } else {
            if (-not ((Test-DbaPath -Path $BackupDestinationDirectory -SqlInstance $ServerSecondary) -and ((Get-Item $BackupDestinationDirectory).PSProvider.Name -eq 'FileSystem'))) {
                Stop-Function -Message "The backup destination path is not valid or can't be reached." -Target $SqlInstance
                return
            }
        }
    }

    # Check if MonitorServer is provided
    if ($MonitorServer) {
        # Check of the MonitorServerSecurityMode value is of type string and set the integer value
        if ($MonitorServerSecurityMode -notin 0, 1) {
            $MonitorServerSecurityMode = switch ($MonitorServerSecurityMode) { "WINDOWS" { 1 } "SQLSERVER" { 0 } }
            Write-Message -Message "Setting monitor server security mode to $MonitorServerSecurityMode." -Level Verbose
        }

        # Check the MonitorServerSecurityMode if it's SQL Server authentication
        if ($MonitorServerSecurityMode -eq 0 -and -not $MonitorCredential) {
            # No -Continue on any stop in this function: no loop encloses them, so the continue would
            # escape into the caller (before the return below ever ran) and bypass the catch that
            # Invoke-DbaDbLogShipping wraps around it.
            Stop-Function -Message "The MonitorServerCredential cannot be empty when using SQL Server authentication." -Target $SqlInstance
            return
        } elseif ($MonitorServerSecurityMode -eq 0 -and $MonitorCredential) {
            # Get the username and password from the credential
            $MonitorLogin = $MonitorCredential.UserName
            $MonitorPassword = $MonitorCredential.GetNetworkCredential().Password
        }

        # Check if the database is present on the primary sql server
        if ($ServerPrimary.Databases.Name -notcontains $PrimaryDatabase) {
            Stop-Function -Message "Database $PrimaryDatabase is not available on instance $PrimaryServer" -Target $PrimaryServer
            return
        }
    }

    # Everything below that is part of a string literal in the T-SQL
    $escapedPrimaryServer = "$PrimaryServer".Replace("'", "''")
    $escapedPrimaryDatabase = "$PrimaryDatabase".Replace("'", "''")
    $escapedBackupSourceDirectory = $BackupSourceDirectory.Replace("'", "''")
    $escapedBackupDestinationDirectory = "$BackupDestinationDirectory".Replace("'", "''")
    $escapedCopyJob = $CopyJob.Replace("'", "''")
    $escapedRestoreJob = $RestoreJob.Replace("'", "''")
    $escapedMonitorServer = "$MonitorServer".Replace("'", "''")
    $escapedMonitorLogin = "$MonitorLogin".Replace("'", "''")
    $escapedMonitorPassword = "$MonitorPassword".Replace("'", "''")

    # The messages are kept in the log files, so they show the query without the password.
    $passwordParameter = "@monitor_server_password = N'$escapedMonitorPassword'"
    $maskedPasswordParameter = "@monitor_server_password = N'********'"

    # Set up the query
    $Query = "
        DECLARE @LS_Secondary__CopyJobId AS UNIQUEIDENTIFIER;
        DECLARE @LS_Secondary__RestoreJobId AS UNIQUEIDENTIFIER;
        DECLARE @LS_Secondary__SecondaryId AS UNIQUEIDENTIFIER;
        DECLARE @SP_Add_RetCode AS INT;
        EXEC @SP_Add_RetCode = master.dbo.sp_add_log_shipping_secondary_primary
                @primary_server = N'$escapedPrimaryServer'
                ,@primary_database = N'$escapedPrimaryDatabase'
                ,@backup_source_directory = N'$escapedBackupSourceDirectory'
                ,@backup_destination_directory = N'$escapedBackupDestinationDirectory'
                ,@copy_job_name = N'$escapedCopyJob'
                ,@restore_job_name = N'$escapedRestoreJob'
                ,@file_retention_period = $FileRetentionPeriod
                ,@copy_job_id = @LS_Secondary__CopyJobId OUTPUT
                ,@restore_job_id = @LS_Secondary__RestoreJobId OUTPUT
                ,@secondary_id = @LS_Secondary__SecondaryId OUTPUT "

    if ($MonitorServer) {
        $Query += ",@monitor_server = N'$escapedMonitorServer'
                ,@monitor_server_security_mode = $($MonitorServerSecurityMode) "
    }

    # Check the MonitorServerSecurityMode if it's SQL Server authentication
    if ($MonitorServerSecurityMode -eq 0 -and $MonitorServer) {
        $Query += ",@monitor_server_login = N'$escapedMonitorLogin'
            ,$passwordParameter "
    }

    if ($ServerSecondary.Version.Major -gt 9) {
        $Query += ",@overwrite = 1;"
    } else {
        $Query += ";"
    }

    # catch any non-success non error and throw:
    if ($ServerSecondary.Version.Major -ge 11) {
        $Query += "
            IF (@SP_Add_RetCode <> 0)
            BEGIN
                DECLARE @msg VARCHAR(1000);
                SELECT @msg = 'Unexpected result executing sp_add_log_shipping_secondary_primary ('
                    + CAST(@SP_Add_RetCode AS VARCHAR(5)) + ').';
                THROW 51000, @msg, 1;
            END
            "
    } else {
        $Query += "
            IF (@SP_Add_RetCode <> 0)
            BEGIN
                DECLARE @msg VARCHAR(1000);
                SELECT @msg = 'Unexpected result executing sp_add_log_shipping_secondary_primary ('
                    + CAST(@SP_Add_RetCode AS VARCHAR(5)) + ').';
                RAISERROR(@msg, 16, 1) WITH NOWAIT;
                RETURN;
            END
        "
    }
    # Execute the query to add the log shipping primary
    if ($PSCmdlet.ShouldProcess($SqlServer, ("Configuring logshipping making settings for the primary database to secondary database on $SqlInstance"))) {
        try {
            Write-Message -Message "Configuring logshipping making settings for the primary database." -Level Verbose
            Write-Message -Message "Executing query:`n$($Query.Replace($passwordParameter, $maskedPasswordParameter))" -Level Verbose
            $null = $ServerSecondary.Query($Query)
        } catch {
            Write-Message -Message "$($_.Exception.InnerException.InnerException.InnerException.InnerException.Message)" -Level Warning
            Stop-Function -Message "Error executing the query.`n$($_.Exception.Message)"  -ErrorRecord $_ -Target $SqlInstance
            return
        }
    }

    Write-Message -Message "Finished configuring of secondary database to primary database $PrimaryDatabase." -Level Verbose
}