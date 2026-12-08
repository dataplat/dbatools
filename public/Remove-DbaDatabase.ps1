function Remove-DbaDatabase {
    <#
    .SYNOPSIS
        Removes user databases using multiple fallback methods to handle stuck or locked databases.

    .DESCRIPTION
        Removes user databases by attempting three different drop methods in sequence until one succeeds. First tries the standard KillDatabase() method, then attempts to set the database to single-user mode with rollback immediate before dropping, and finally uses the SMO Drop() method. This approach handles databases that are stuck due to active connections, replication, mirroring, or other locks that prevent normal removal. System databases are automatically excluded from removal operations.

    .PARAMETER SqlInstance
        The target SQL Server instance or instances.You must have sysadmin access and server version must be SQL Server version 2000 or higher.

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Database
        Specifies the user database(s) to remove from the SQL Server instance. Accepts multiple database names and supports wildcards for pattern matching.
        Use this when you need to remove specific databases rather than all user databases. System databases (master, model, msdb, tempdb, resource) are automatically excluded and cannot be removed.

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
        A failed drop also writes a warning, or throws an exception when -EnableException is used, also when a later drop method is declined at the confirmation prompt. The database keeps the user access it had on the server before the attempt; sessions that took the single user slot in the meantime are ended to give it back, and a failure to give it back is added to the warning or exception.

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
            $InputObject += $server.Databases | Where-Object { $_.Name -in $Database }
        }

        # Excludes system databases as these cannot be deleted
        $system_dbs = @( "master", "model", "tempdb", "resource", "msdb" )
        $InputObject = $InputObject | Where-Object { $_.Name -notin $system_dbs }

        foreach ($db in $InputObject) {
            $server = $db.Parent
            $dbNameLiteral = $db.Name.Replace("'", "''")

            # Read the user access from the server, not from the SMO object: a piped object can still hold a mode that another session changed since.
            $userAccessBefore = $null
            try {
                $userAccessBefore = $server.Query("SELECT user_access_desc FROM sys.databases WHERE name = N'$dbNameLiteral'").user_access_desc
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
            }

            # Each method is tried only when the one before it failed. A declined method ends the attempts, as before.
            $dropped = $false
            $declined = $false
            $dropError = $null

            try {
                if ($Pscmdlet.ShouldProcess("$db on $server", "KillDatabase")) {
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

            if (-not $dropped -and -not $declined) {
                try {
                    if ($Pscmdlet.ShouldProcess("$db on $server", "alter db set single_user with rollback immediate then drop")) {
                        $null = $server.Query("IF EXISTS (SELECT * FROM sys.databases WHERE name = '$($db.name)' AND state = 0) ALTER DATABASE $db SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE $db")
                        $dropped = $true
                    } else {
                        $declined = $true
                    }
                } catch {
                    $dropError = $_
                }
            }

            if (-not $dropped -and -not $declined) {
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

            # The second attempt sets the database to SINGLE_USER before it drops it. When the drop fails, give the database back the user access it had.
            # This also runs when a later method is declined after an earlier one failed.
            $cleanupError = $null
            if ($userAccessBefore -in "MULTI_USER", "SINGLE_USER", "RESTRICTED_USER") {
                $restoreAccessQuery = @"
IF EXISTS (SELECT * FROM sys.databases WHERE name = N'$dbNameLiteral' AND state = 0 AND user_access_desc <> '$userAccessBefore')
BEGIN
    -- Another session can hold the single user slot, and SQL Server then refuses the change with error 5064.
    -- End the sessions in the database first; the drop that was asked for would have ended them as well.
    DECLARE @sessionId int;
    DECLARE @kill nvarchar(30);
    DECLARE sessionCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT session_id FROM sys.dm_exec_sessions WHERE database_id = DB_ID(N'$dbNameLiteral') AND session_id <> @@SPID;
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
    ALTER DATABASE $db SET $userAccessBefore WITH ROLLBACK IMMEDIATE;
END
"@
                $restoreAttempt = 0
                do {
                    $restoreAttempt++
                    try {
                        $null = $server.Query($restoreAccessQuery)
                        $cleanupError = $null
                    } catch {
                        $cleanupError = $_
                        Write-Message -Level Verbose -Message "Could not restore the user access of database $db on $server (attempt $restoreAttempt)"
                        Start-Sleep -Milliseconds 500
                    }
                } while ($cleanupError -and $restoreAttempt -lt 3)
            }

            $failureMessage = "Failed to drop database $db on $server"
            if ($cleanupError) {
                $failureMessage = "$failureMessage. Could not set it back to $userAccessBefore either: $(Get-ErrorMessage -Record $cleanupError)"
            }

            [PSCustomObject]@{
                ComputerName = $server.ComputerName
                InstanceName = $server.ServiceName
                SqlInstance  = $server.DomainInstanceName
                Database     = $db.name
                Status       = (Get-ErrorMessage -Record $dropError)
            }

            Stop-Function -Message $failureMessage -ErrorRecord $dropError -Target $db -Continue
        }
    }
}