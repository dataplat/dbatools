function Remove-DbaDatabase {
    <#
    .SYNOPSIS
        Removes user databases using multiple fallback methods to handle stuck or locked databases.

    .DESCRIPTION
        Removes user databases by attempting three different drop methods in sequence until one succeeds. First tries the standard KillDatabase() method, then attempts to set the database to single-user mode with rollback immediate before dropping, and finally uses the SMO Drop() method. This approach handles databases that are stuck due to active connections, replication, mirroring, or other locks that prevent normal removal. System databases are automatically excluded from removal operations.

        On Azure SQL Database, a connection to master drops each database in a separate batch.

    .PARAMETER SqlInstance
        The target SQL Server instance or instances.You must have sysadmin access and server version must be SQL Server version 2000 or higher.

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Database
        Specifies the user database(s) to remove from the SQL Server instance. Accepts multiple database names, without wildcards.
        Use this when you need to remove specific databases rather than all user databases. System databases (master, model, msdb, tempdb, resource) are automatically excluded and cannot be removed.
        The names are compared as the server compares them: with case on a case sensitive server, where AppDb and appdb are two databases, and without case on any other.

    .PARAMETER InputObject
        Accepts database objects from the pipeline, typically from Get-DbaDatabase or other dbatools database commands.
        Use this for pipeline operations when you want to filter databases first, then remove the filtered results. This provides more flexibility than specifying database names directly.

    .PARAMETER WhatIf
        Shows what would happen if the command were to run. No actions are actually performed.

    .PARAMETER Confirm
        Prompts you for confirmation before executing any changing operations within the command.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Delete, Database
        Author: Chrissy LeMaire (@cl), netnerds.net

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Remove-DbaDatabase

    .OUTPUTS
        PSCustomObject

        Returns one object per database that was processed, regardless of success or failure.

        Properties:
        - ComputerName: The name of the computer where the SQL Server instance is running
        - InstanceName: The SQL Server instance name
        - SqlInstance: The full SQL Server instance name (computer\instance format)
        - Database: The name of the database that was processed
        - Status: Either "Dropped" when the database was successfully removed, or the error message if removal failed

        The command returns results for each database processed even if some fail. Failed databases will have the error message in the Status property instead of "Dropped".
        A failed drop also writes a warning, or throws an exception when -EnableException is used, also when a later drop method is declined at the confirmation prompt. The database keeps the user access it had on the server before the attempt; a session that took the single user slot in the meantime is ended to give it back, and a failure to give it back is added to the warning or exception.

    .EXAMPLE
        PS C:\> Remove-DbaDatabase -SqlInstance sql2016 -Database containeddb

        Prompts then removes the database containeddb on SQL Server sql2016

    .EXAMPLE
        PS C:\> Remove-DbaDatabase -SqlInstance sql2016 -Database containeddb, mydb

        Prompts then removes the databases containeddb and mydb on SQL Server sql2016

    .EXAMPLE
        PS C:\> Remove-DbaDatabase -SqlInstance sql2016 -Database containeddb -Confirm:$false

        Does not prompt and swiftly removes containeddb on SQL Server sql2016

    .EXAMPLE
        PS C:\> Get-DbaDatabase -SqlInstance server\instance | Remove-DbaDatabase

        Removes all the user databases from server\instance

    .EXAMPLE
        PS C:\> Get-DbaDatabase -SqlInstance server\instance | Remove-DbaDatabase -Confirm:$false

        Removes all the user databases from server\instance without any confirmation
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High', DefaultParameterSetName = "Default")]
    param (
        [parameter(Mandatory, ParameterSetName = "instance")]
        [DbaInstanceParameter[]]$SqlInstance,
        [PSCredential]
        $SqlCredential,
        [parameter(Mandatory, ParameterSetName = "instance")]
        [Alias('Name')]
        [object[]]$Database,
        [Parameter(ValueFromPipeline, Mandatory, ParameterSetName = "databases")]
        [Microsoft.SqlServer.Management.Smo.Database[]]$InputObject,
        [switch]$EnableException
    )

    process {

        foreach ($instance in $SqlInstance) {
            try {
                $server = Connect-DbaInstance -SqlInstance $instance -SqlCredential $SqlCredential
            } catch {
                Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $instance -Continue
            }
            # The names are compared as the server compares them. On a case sensitive server dbatoolsci_CaseDb and
            # dbatoolsci_casedb are two databases, and -in dropped both. The comparer of the server is the one SMO uses
            # for the collections of the server.
            $splatDatabaseFilter = @{
                Property = "Name"
                In       = $true
                Value    = $Database
                Comparer = $server.GetStringComparer()
            }
            $InputObject += $server.Databases | Compare-DbaCollationSensitiveObject @splatDatabaseFilter
        }

        # Excludes system databases as these cannot be deleted
        # The names are compared as the server of each database compares them. On a case sensitive server a user database
        # can be named MSDB. On any other server MSDB is msdb, and a database that the caller looked up by name keeps the
        # spelling of the caller: $server.Databases["MSDB"] is msdb with the name MSDB.
        $system_dbs = @( "master", "model", "tempdb", "resource", "msdb" )
        $InputObject = foreach ($inputDb in $InputObject) {
            # A database whose server cannot say how it compares names is not removed, as it could be a system database.
            try {
                $systemDbComparer = $inputDb.Parent.GetStringComparer()
            } catch {
                Stop-Function -Message "Could not read how $($inputDb.Parent) compares names, so database $inputDb is not removed" -ErrorRecord $_ -Target $inputDb -Continue
            }
            $systemDbName = $system_dbs | Where-Object { $systemDbComparer.Compare($inputDb.Name, $PSItem) -eq 0 }
            if ($systemDbName) {
                Write-Message -Level Verbose -Message "Database $inputDb on $($inputDb.Parent) is the system database $systemDbName, which cannot be removed"
            } else {
                $inputDb
            }
        }

        foreach ($db in $InputObject) {
            $server = $db.Parent
            $azureSqlMaster = $server.DatabaseEngineEdition -eq "SqlDatabase" -and $server.ConnectionContext.SqlConnectionObject.Database -eq "master"
            $dbNameLiteral = $db.Name.Replace("'", "''")
            $dbNameBracketLiteral = "$db".Replace("'", "''")

            # Each method is tried only when the one before it failed. A declined method ends the attempts, as before.
            $dropped = $false
            $declined = $false
            $dropError = $null
            $dropAttempted = $false
            $attemptsEnded = $false
            $userAccessBefore = $null
            $databaseIdentity = $null
            $cleanupError = $null

            # The finally gives the database back its user access when a drop was attempted and none succeeded. It also runs when the pipeline is
            # stopped, such as with Ctrl+C at a later prompt, which skips everything after the attempts.
            try {
                try {
                    # Azure SQL requires DROP DATABASE to be the only statement in its batch. Use the
                    # authenticated master connection once, without the SINGLE_USER or SMO retries.
                    if ($azureSqlMaster) {
                        if (-not $Pscmdlet.ShouldProcess("$db on $server", "DROP DATABASE")) {
                            continue
                        }
                        $quotedName = "[" + $db.Name.Replace("]", "]]") + "]"
                        $null = $server.ConnectionContext.ExecuteNonQuery("DROP DATABASE $quotedName")
                        $dropped = $true
                    } elseif ($Pscmdlet.ShouldProcess("$db on $server", "KillDatabase")) {
                        # Read the user access only now that the first drop is confirmed: while the prompt waited, another session could have changed it.
                        # Read it from the server, not from the SMO object, which a piped database can hold with a mode that another session changed since.
                        # The identity of the database is read with it: while a later prompt waits, another session can drop it and create a new one
                        # with the same name, even with the same database_id, and the cleanup below must leave that one alone.
                        try {
                            $databaseIdentity = $server.Query("SELECT user_access_desc, database_id, CONVERT(varchar(23), create_date, 126) AS create_date, CONVERT(varchar(36), service_broker_guid) AS service_broker_guid FROM sys.databases WHERE name = N'$dbNameLiteral'")
                            $userAccessBefore = $databaseIdentity.user_access_desc
                        } catch {
                            Write-Message -Level Verbose -Message "Could not read the user access of database $db on $server"
                        }
                        if (-not $userAccessBefore) {
                            $userAccessFromSmo = @{
                                Multiple   = "MULTI_USER"
                                Single     = "SINGLE_USER"
                                Restricted = "RESTRICTED_USER"
                            }
                            $userAccessBefore = $userAccessFromSmo["$($db.UserAccess)"]
                            # Without these, the user access is not given back after a failed drop, but the drop itself goes ahead.
                            try {
                                $databaseIdentity = [PSCustomObject]@{
                                    database_id         = $db.ID
                                    create_date         = $db.CreateDate.ToString("yyyy-MM-ddTHH:mm:ss.fff", [System.Globalization.CultureInfo]::InvariantCulture)
                                    service_broker_guid = "$($db.ServiceBrokerGuid)"
                                }
                            } catch {
                                $databaseIdentity = $null
                                Write-Message -Level Verbose -Message "Could not read the identity of database $db on $server"
                            }
                        }
                        $dropAttempted = $true
                        $server.KillDatabase($db.name)
                        $server.Refresh()
                        Remove-TeppCacheItem -SqlInstance $server -Type database -Name $db.name
                        $dropped = $true
                    } else {
                        $declined = $true
                    }
                } catch {
                    $dropError = $_
                }

                if (-not $azureSqlMaster -and -not $dropped -and -not $declined) {
                    try {
                        if ($Pscmdlet.ShouldProcess("$db on $server", "alter db set single_user with rollback immediate then drop")) {
                            $null = $server.Query("IF EXISTS (SELECT * FROM sys.databases WHERE name = N'$dbNameLiteral' AND state = 0) ALTER DATABASE $db SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE $db")
                            $dropped = $true
                        } else {
                            $declined = $true
                        }
                    } catch {
                        $dropError = $_
                    }
                }

                if (-not $azureSqlMaster -and -not $dropped -and -not $declined) {
                    try {
                        if ($Pscmdlet.ShouldProcess("$db on $server", "SMO drop")) {
                            $dbName = $db.Name
                            $db.Parent.databases[$dbName].Drop()
                            $server.Refresh()
                            $dropped = $true
                        } else {
                            $declined = $true
                        }
                    } catch {
                        $dropError = $_
                    }
                }
                $attemptsEnded = $true
            } finally {
                # The first two attempts set the database to SINGLE_USER before they drop it. When no drop succeeded, give the database back the user
                # access it had. This also runs when a later method is declined after an earlier one failed. Only SINGLE_USER is undone, and only for a
                # database that was not SINGLE_USER before: a mode that somebody else set in the meantime is left alone. Nothing here may write to
                # the output stream: while the pipeline stops, that ends the finally at once.
                if ($dropAttempted -and -not $dropped) {
                    # Without the identity of the database, it cannot be told apart from a new one with the same name, so it is left as it is.
                    if ($userAccessBefore -in "MULTI_USER", "RESTRICTED_USER" -and $databaseIdentity.database_id) {
                        # The database must still be the one whose drop was confirmed, checked again before each step: a database that replaced it
                        # keeps its sessions and its mode.
                        $sameDatabase = "name = N'$dbNameLiteral' AND database_id = $($databaseIdentity.database_id) AND create_date = '$($databaseIdentity.create_date)' AND service_broker_guid = '$($databaseIdentity.service_broker_guid)'"
                        $restoreAccessQuery = @"
IF EXISTS (SELECT * FROM sys.databases WHERE $sameDatabase AND state = 0 AND user_access_desc = 'SINGLE_USER')
BEGIN
    -- Another session can hold the single user slot, and SQL Server then refuses the change with error 5064.
    -- End that session first; the drop that was asked for would have ended it as well.
    -- sys.sysprocesses, because sys.dm_exec_sessions has no database_id before SQL Server 2012.
    DECLARE @sessionId int;
    DECLARE @kill nvarchar(30);
    DECLARE sessionCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT spid FROM sys.sysprocesses WHERE dbid = $($databaseIdentity.database_id) AND spid <> @@SPID
            AND EXISTS (SELECT * FROM sys.databases WHERE $sameDatabase);
    OPEN sessionCursor;
    FETCH NEXT FROM sessionCursor INTO @sessionId;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @kill = N'KILL ' + CAST(@sessionId AS nvarchar(10));
        BEGIN TRY
            EXEC (@kill);
        END TRY
        BEGIN CATCH
        END CATCH
        FETCH NEXT FROM sessionCursor INTO @sessionId;
    END
    CLOSE sessionCursor;
    DEALLOCATE sessionCursor;
    -- A session that is logging in to take the free slot can deadlock with the change. The high priority makes that session the victim;
    -- it is set inside EXEC, so it ends with that statement and the connection keeps its own priority.
    IF EXISTS (SELECT * FROM sys.databases WHERE $sameDatabase)
        EXEC (N'SET DEADLOCK_PRIORITY HIGH; ALTER DATABASE $dbNameBracketLiteral SET $userAccessBefore WITH ROLLBACK IMMEDIATE;');
END
"@
                        # A session that reconnects at once can still win the slot back between the KILL and the ALTER DATABASE, so the batch gets three attempts.
                        $restoreAttempt = 0
                        do {
                            $restoreAttempt++
                            try {
                                $null = $server.Query($restoreAccessQuery)
                                $cleanupError = $null
                            } catch {
                                $cleanupError = $_
                                if ($restoreAttempt -lt 3) {
                                    [System.Threading.Thread]::Sleep(500)
                                }
                            }
                        } while ($cleanupError -and $restoreAttempt -lt 3)
                    }
                }
                # When the pipeline stopped, nothing after this runs to report a failure to give back the user access, so it is reported here.
                if ($cleanupError -and -not $attemptsEnded) {
                    Write-Message -Level Warning -Message "Database $db on $server stays in SINGLE_USER, could not set it back to $userAccessBefore | $(Get-ErrorMessage -Record $cleanupError)"
                }
            }

            if ($dropped) {
                [PSCustomObject]@{
                    ComputerName = $server.ComputerName
                    InstanceName = $server.ServiceName
                    SqlInstance  = $server.DomainInstanceName
                    Database     = $db.name
                    Status       = "Dropped"
                }
                continue
            }

            if (-not $dropError) {
                # The first method was declined, so nothing was attempted.
                continue
            }

            Write-Message -Level Verbose -Message "Could not drop database $db on $server"
            if ($cleanupError) {
                Write-Message -Level Verbose -Message "Could not restore the user access of database $db on $server"
            }

            $combinedException = $null
            if ($cleanupError) {
                # Stop-Function builds the exception it throws with -EnableException from the drop error alone, so a caller that catches it would
                # not learn that the database stays in SINGLE_USER. This exception names both failures. Its message is also the one the warning
                # shows after the message below, so neither failure is named twice. It has no inner exception, because the message transform of
                # the module replaces an exception by the first SqlException among its inner exceptions, which would be the drop error again.
                # The two errors are in its Data instead.
                $combinedMessage = "$(Get-ErrorMessage -Record $dropError) Could not set it back to $userAccessBefore either, so it stays in SINGLE_USER: $(Get-ErrorMessage -Record $cleanupError)"
                $combinedException = New-Object System.Exception -ArgumentList $combinedMessage
                $combinedException.Data["DropError"] = $dropError.Exception
                $combinedException.Data["CleanupError"] = $cleanupError.Exception
            }

            [PSCustomObject]@{
                ComputerName = $server.ComputerName
                InstanceName = $server.ServiceName
                SqlInstance  = $server.DomainInstanceName
                Database     = $db.name
                Status       = (Get-ErrorMessage -Record $dropError)
            }

            # The target is the name, not the SMO object: the logging runspace writes the target to the error log, and for a database object
            # it reads the whole object tree over a connection of its own, which sits in the database that could not be dropped.
            if ($combinedException) {
                Stop-Function -Message "Failed to drop database $db on $server" -ErrorRecord $dropError -Exception $combinedException -Target $db.Name -Continue
            } else {
                Stop-Function -Message "Failed to drop database $db on $server" -ErrorRecord $dropError -Target $db.Name -Continue
            }
        }
    }
}