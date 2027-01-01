function Copy-DbaLogin {
    <#
    .SYNOPSIS
        Copies SQL Server logins between instances with passwords, permissions, and role memberships intact

    .DESCRIPTION
        Transfers SQL Server logins from one instance to another while preserving authentication details and security context. Essential for server migrations, disaster recovery setups, and environment synchronization where you need users to maintain the same access without recreating accounts manually.

        Handles both SQL Server and Windows Authentication logins, copying passwords (with original SIDs to prevent orphaned users), server roles, database permissions, and login properties like password policy enforcement. Includes smart conflict resolution - can drop and recreate existing logins, rename logins during copy, or generate new SIDs when copying to the same server.

        Version compatibility: SQL Server 2000-2008 R2 logins copy to any version, but SQL Server 2012+ logins (due to hash algorithm changes) only copy to SQL Server 2012 and newer. SQL logins with a password hash in the format of SQL Server 2025 only copy to SQL Server 2022 CU12 and newer. A SQL login whose password hash the destination does not know is skipped with a warning, before anything is dropped. Automatically handles version-specific features and validates compatibility before attempting migration.

    .PARAMETER Source
        Source SQL Server. You must have sysadmin access and server version must be SQL Server version 2000 or higher.

    .PARAMETER SourceSqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Destination
        Destination SQL Server. You must have sysadmin access and the server must be SQL Server 2000 or higher.

    .PARAMETER DestinationSqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Login
        Specifies which SQL Server logins to copy from the source instance. Accepts an array of login names.
        Use this when you need to copy specific logins rather than all logins, such as during application migrations or when setting up users for specific databases.
        The names are compared as the source compares them: with case on a case sensitive server, where Ops and ops are two logins, and without case on any other.

    .PARAMETER ExcludeLogin
        Specifies which logins to skip during the copy operation. Accepts an array of login names.
        Useful for excluding test accounts, service accounts that should remain environment-specific, or logins that already exist on the destination with different configurations.
        The names are compared as the source compares them, as for Login.

    .PARAMETER ExcludeSystemLogins
        Excludes NT SERVICE accounts and other system-generated logins from the copy operation.
        Use this during server migrations when you don't want to copy OS-level service accounts that may differ between environments.

    .PARAMETER ExcludePermissionSync
        Skips copying server roles, database permissions, and security mappings for the login accounts.
        Use this when you only need the login accounts created but plan to configure permissions separately, or when copying logins for testing purposes.

    .PARAMETER ExcludeDatabaseMapping
        Skips copying database-level permissions and role memberships, syncing only server-level roles and securables.
        Use this when you want to sync server permissions (sysadmin membership, server securables, etc.) without iterating through all databases, which significantly improves performance on instances with many databases. When used with -OutFile, generated scripts also exclude database user mappings and permissions.

    .PARAMETER SyncSaName
        Renames the destination sa account to match the source sa account name if they differ.
        Use this during migrations when your organization has renamed the sa account for security purposes and you need consistent naming across instances.
        The rename runs once per destination, before its logins are copied, so that the copy sees the names the logins of the destination have after it. The sa of the destination (principal 1) is never replaced by a login of the source, whatever its name.
        When the connection to a destination authenticates as its sa, the session that renames sa stays open, because sa can no longer log in under the name the connection uses. A server object passed to -Destination keeps that session for every later login and after the command; close it with Disconnect-DbaInstance when it is no longer needed. A connection that the command opens itself is closed after the login it renamed sa for, also when the pipeline stops early; the later logins connect anew under the new name of sa, with the connection string of that connection, which keeps its password. If sa cannot be renamed, the connection is left as it was.

    .PARAMETER OutFile
        Exports login creation scripts to a T-SQL file instead of copying directly to a destination instance.
        Use this to generate scripts for manual review, version control, or deployment through automated processes rather than performing immediate migration.

    .PARAMETER InputObject
        Accepts login objects from Get-DbaLogin or other dbatools commands through the pipeline.
        Use this when you want to filter or manipulate login objects before copying, such as selecting logins through Out-GridView or combining multiple sources.

    .PARAMETER NewSid
        Forces generation of new Security Identifiers (SIDs) for copied logins instead of preserving original SIDs.
        Use this when copying logins to the same instance (login cloning) or when SID conflicts exist on the destination server.

    .PARAMETER LoginRenameHashtable
        Renames logins during copy using a hashtable with old names as keys and new names as values.
        Use this for login consolidation, environment-specific naming conventions, or when resolving naming conflicts during migrations.
        The old names are compared as the source compares them, as for Login. A hashtable written as @{ } ignores the case of its keys. To rename two logins whose names differ only in case, create it with New-Object System.Collections.Hashtable.

    .PARAMETER ObjectLevel
        Copies granular object-level permissions (table, view, procedure permissions) in addition to database and server roles.
        Use this for complete security replication when applications rely on specific object permissions rather than just role memberships.

    .PARAMETER KillActiveConnection
        Terminates active sessions for logins being replaced when using -Force, allowing the drop and recreate operation to proceed.
        Use this during maintenance windows when you need to force login replacement despite active connections, but ensure users are notified of potential disruption.

    .PARAMETER WhatIf
        If this switch is enabled, no actions are performed but informational messages will be displayed that explain what would happen if the command were to run.

    .PARAMETER Confirm
        If this switch is enabled, you will be prompted for confirmation before executing any operations that change state.

    .PARAMETER Force
        Drops and recreates existing logins on the destination server, transferring ownership of databases and SQL Agent jobs to sa (principal 1, under its current name) first.
        Use this when you need to update login passwords or properties that can't be modified in place, but ensure job ownership changes are acceptable.
        If the login cannot be created again, the existing login and the ownership of its databases and jobs are kept.
        When -UpdateExisting is also specified, it takes precedence: only logins with a different SID on the destination are dropped and recreated.
        A SQL login whose password hash cannot be read on the source, which requires CONTROL SERVER there, is not dropped but gets a Failed result, because it could not be created again.

    .PARAMETER UpdateExisting
        Updates logins that already exist on the destination in place instead of skipping them, so a password changed on the source reaches the destination without a drop.
        For SQL logins the password hash, CHECK_POLICY and CHECK_EXPIRATION are compared, for all logins the default database, the default language and the disabled state. A login that differs is altered with ALTER LOGIN in one transaction, so its SID, the databases and jobs it owns and its open sessions stay as they are.
        Permissions are then synced for every existing login, whether it differed or not, as after a copy, unless -ExcludePermissionSync is used. Permissions of the login on other logins and server roles, such as IMPERSONATE, that the source login does not have are revoked as well; permissions on endpoints and availability groups stay, because they belong to the replica. A permission is revoked from every login that granted it, and a grant option the source login does not have is revoked with CASCADE, so the grants the login passed on with it are revoked as well. When the default database of the source login does not exist on the destination, the default database of the destination login is left as it is.
        An in-place update cannot change the SID, so a login with a different SID on the destination is skipped with a warning: database users that come from the source, such as those of an availability group database, are not mapped to it. Add -Force to drop and recreate only those logins. A login of another type on the destination, such as a SQL login where the source has a certificate login, is skipped with a warning, also with -NewSid and with -Force, because an update in place cannot change the type.
        The login performing the migration is skipped, as with -Force, and so is a Windows group that the current login may depend on for its access.
        SQL Server 2025 converts an older password hash to its own format at the first successful login. When a login connected to the destination while the source still has the older format, the hashes differ although the password is the same, and the same password is set again.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Migration, Login
        Author: Chrissy LeMaire (@cl), netnerds.net

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

        Requires: sysadmin access on SQL Servers

    .LINK
        https://dbatools.io/Copy-DbaLogin

    .OUTPUTS
        PSCustomObject

        Returns one object per login migration attempt. Each object represents the result of copying a single login to a destination instance.

        Default display properties (via Select-DefaultView with TypeName MigrationObject):
        - DateTime: Timestamp when the migration operation occurred (DbaDateTime)
        - SourceServer: Name of the source SQL Server instance
        - DestinationServer: Name of the destination SQL Server instance
        - Name: Login name that was copied (or renamed login name if -LoginRenameHashtable was used)
        - Type: Login type (e.g., "Login - SqlLogin", "Login - WindowsUser", "Login - WindowsGroup")
        - Status: Result of the migration attempt (Successful, Skipped, or Failed). The object is returned after the permissions of the login are synced, and Failed also means that syncing a permission failed
        - Notes: Additional details about the operation or reason for skipping/failure. With -UpdateExisting, a login updated in place lists the properties that were updated. When syncing a permission failed, it ends with "Syncing the permissions failed:" and the first warning

        All properties available on the returned object:
        - SourceServer: Name of the source SQL Server instance
        - DestinationServer: Name of the destination SQL Server instance
        - Type: Login type classification
        - Name: Destination login name (post-rename if applicable)
        - DestinationLogin: Destination login name (same as Name)
        - SourceLogin: Original login name from source server
        - Status: Operation result
        - Notes: Operation details or error message
        - DateTime: Operation timestamp

        System.String (when -OutFile is specified)

        When exporting login scripts to a file using -OutFile, the function returns the file path where the T-SQL scripts were written.

    .EXAMPLE
        PS C:\> Copy-DbaLogin -Source sqlserver2014a -Destination sqlcluster -Force

        Copies all logins from Source Destination. If a SQL Login on Source exists on the Destination, the Login on Destination will be dropped and recreated.

        If active connections are found for a login, the copy of that Login will fail as it cannot be dropped.

    .EXAMPLE
        PS C:\> Copy-DbaLogin -Source sqlserver2014a -Destination sqlcluster -Force -KillActiveConnection

        Copies all logins from Source Destination. If a SQL Login on Source exists on the Destination, the Login on Destination will be dropped and recreated.

        If any active connections are found they will be killed.

    .EXAMPLE
        PS C:\> Copy-DbaLogin -Source sqlserver2014a -Destination sqlcluster -ExcludeLogin realcajun -SourceSqlCredential $scred -DestinationSqlCredential $dcred

        Copies all Logins from Source to Destination except for realcajun using SQL Authentication to connect to both instances.

        If a Login already exists on the destination, it will not be migrated.

    .EXAMPLE
        PS C:\> Copy-DbaLogin -Source sqlserver2014a -Destination sqlcluster -Login realcajun, netnerds -force

        Copies ONLY Logins netnerds and realcajun. If Login realcajun or netnerds exists on Destination, the existing Login(s) will be dropped and recreated.

    .EXAMPLE
        PS C:\> Copy-DbaLogin -Source sqlserver2014a -Destination sqlcluster -UpdateExisting

        Copies all logins from Source to Destination. A login that already exists on Destination is not dropped, but updated in place when its password, password policy, default database, default language or disabled state differs from Source, and its permissions are synced.

        A login with a different SID on Destination is skipped with a warning. Add -Force to drop and recreate those logins.

    .EXAMPLE
        PS C:\> Copy-DbaLogin -LoginRenameHashtable @{ "PreviousUser" = "newlogin" } -Source $Sql01 -Destination Localhost -SourceSqlCredential $sqlcred -Login PreviousUser

        Copies PreviousUser as newlogin.

    .EXAMPLE
        PS C:\> Copy-DbaLogin -LoginRenameHashtable @{ OldLogin = "NewLogin" } -Source Sql01 -Destination Sql01 -Login ORG\OldLogin -ObjectLevel -NewSid

        Clones OldLogin as NewLogin onto the same server, generating a new SID for the login. Also clones object-level permissions.

    .EXAMPLE
        PS C:\> Get-DbaLogin -SqlInstance sql2016 | Out-GridView -Passthru | Copy-DbaLogin -Destination sql2017

        Displays all available logins on sql2016 in a grid view, then copies all selected logins to sql2017.

    .EXAMPLE
        PS C:\> $loginSplat = @{
        >> Source = $Sql01
        >> Destination = "Localhost"
        >> SourceSqlCredential = $sqlcred
        >> Login = 'ReadUserP', 'ReadWriteUserP', 'AdminP'
        >> LoginRenameHashtable = @{
        >> "ReadUserP" = "ReadUserT"
        >> "ReadWriteUserP" = "ReadWriteUserT"
        >> "AdminP"         = "AdminT"
        >> }
        >> }
        PS C:\> Copy-DbaLogin @loginSplat

        Copies the three specified logins to 'localhost' and renames them according to the LoginRenameHashTable.

    #>
    [CmdletBinding(DefaultParameterSetName = "Default", SupportsShouldProcess, ConfirmImpact = "Medium")]
    param (
        [parameter(ParameterSetName = "File", Mandatory)]
        [parameter(ParameterSetName = "SqlInstance", Mandatory)]
        [DbaInstanceParameter]$Source,
        [PSCredential]$SourceSqlCredential,
        [parameter(ParameterSetName = "SqlInstance", Mandatory)]
        [parameter(ParameterSetName = "InputObject", Mandatory)]
        [DbaInstanceParameter[]]$Destination,
        [PSCredential]$DestinationSqlCredential,
        [object[]]$Login,
        [object[]]$ExcludeLogin,
        [switch]$ExcludeSystemLogins,
        [parameter(ParameterSetName = "Live")]
        [parameter(ParameterSetName = "SqlInstance")]
        [parameter(ParameterSetName = "InputObject")]
        [switch]$SyncSaName,
        [parameter(ParameterSetName = "File", Mandatory)]
        [string]$OutFile,
        [parameter(ParameterSetName = "InputObject", ValueFromPipeline)]
        [object[]]$InputObject,
        [hashtable]$LoginRenameHashtable,
        [switch]$KillActiveConnection,
        [switch]$NewSid,
        [switch]$Force,
        [switch]$UpdateExisting,
        [switch]$ObjectLevel,
        [switch]$ExcludePermissionSync,
        [switch]$ExcludeDatabaseMapping,
        [switch]$EnableException
    )

    begin {
        if ($Force) { $ConfirmPreference = 'none' }
        # -SyncSaName renames the sa of a destination once, not once for every login copied to it.
        $saSyncedDestinations = @{}
        # The destinations whose connection authenticates as the sa that -SyncSaName renames, with the server whose session
        # stays open: after the rename, a new session under the name of the connection is refused.
        $saSessions = @{}
        # For a connection that this command opened as sa, its connection string with the new name of sa as User ID, for the
        # logins after the one sa was renamed for. Built from the string of the connection, not from a credential: so it stays
        # SQL authentication whatever the name looks like, and a destination given as a connection string or a registered
        # server connects with all its settings again.
        $saRenamedConnectionStrings = @{}
        $saNameQuery = "SELECT name FROM sys.server_principals WHERE principal_id = 1"
        # Gives a server the way of disconnecting it had before its session was kept open for the rename of sa, and closes
        # the session if it was closed before. A connection of this command is closed in any case, whatever state it had.
        # Only .NET calls, so that it also works while the pipeline stops.
        function Close-SaSession {
            param (
                [Parameter(Mandatory)]
                [object]$SaSession
            )
            $SaSession.Server.ConnectionContext.AutoDisconnectMode = $SaSession.AutoDisconnectMode
            if ($SaSession.IsNewConnection -or -not $SaSession.WasOpen) {
                $SaSession.Server.ConnectionContext.Disconnect()
            }
        }
        function Copy-Login {
            [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "Medium")]
            Param (
                $SourceServer,
                $DestServer,
                $Login,
                $Exclude,
                $SourceComparer,
                $DestComparer
            )
            $destinstance = $DestServer.Name
            # The names given to this command mean logins of the source, so they are compared as the source compares them, and
            # everything found on the destination as the destination does. On a case sensitive server dbatoolsci_CaseOps and
            # dbatoolsci_caseops are two logins, and -contains and -eq took one for the other. New-DbaLogin gets a hashtable
            # with the name of this login only, because it looks the name up without case as well.
            $newUserName = $Login.name
            $loginRename = $null
            foreach ($oldName in $LoginRenameHashtable.Keys) {
                if ($SourceComparer.Compare([string]$oldName, $Login.name) -eq 0) {
                    $newUserName = $LoginRenameHashtable[$oldName]
                    $loginRename = @{ $Login.name = $newUserName }
                    # A hashtable can have several keys that the source takes for this login. The one spelled like it wins.
                    if ($oldName -ceq $Login.name) { break }
                }
            }

            $copyLoginStatus = [PSCustomObject]@{
                SourceServer      = $sourceServer.Name
                DestinationServer = $destServer.Name
                Type              = "Login - $($Login.LoginType)"
                Name              = $newUserName
                DestinationLogin  = $newUserName
                SourceLogin       = $Login.name
                Status            = $null
                Notes             = $null
                DateTime          = [DbaDateTime](Get-Date)
            }

            foreach ($excludedName in $ExcludeLogin) {
                if ($SourceComparer.Compare([string]$excludedName, $Login.name) -eq 0) { return }
            }

            if ($Login.id -eq 1) { return }

            if ($newUserName.StartsWith("##") -or $newUserName -eq 'sa') {
                Write-Message -Level Verbose -Message "Skipping $newUserName."
                return
            }

            if ($newUserName -like "BUILTIN\Administrators" -and $sourceServer.HostPlatform -eq "Linux") {
                if ($Pscmdlet.ShouldProcess($destinstance, "Skipping BUILTIN\Administrators")) {
                    Write-Message -Level Verbose -Message "BUILTIN\Administrators is a critical system login and should not be dropped. Skipping."
                    $copyLoginStatus.Status = "Skipped"
                    $copyLoginStatus.Notes = "BUILTIN\Administrators is a critical system login"
                    $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                }
                return
            }

            if ($Login.LoginType -like 'Window*' -and $destServer.DatabaseEngineEdition -eq 'SqlManagedInstance' ) {
                if ($Pscmdlet.ShouldProcess($destinstance, "$Login is a Windows login and not supported on a SQL Managed Instance, skipping on $destInstance")) {
                    Write-Message -Level Verbose -Message "$Login is a Windows login and not supported on a SQL Managed Instance, skipping on $destInstance"
                    $copyLoginStatus.Status = "Skipped"
                    $copyLoginStatus.Notes = "$($Login.name) is a Windows login, not supported on a SQL Managed Instance"
                    $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                }
                return
            }

            # Here we don't need the FullComputerName, but only the machine name to compare to the host part of the login name. So ComputerName should be fine.
            $serverName = $sourceServer.ComputerName

            $currentLogin = $DestServer.ConnectionContext.truelogin

            if ($DestComparer.Compare([string]$currentLogin, $newUserName) -eq 0 -and ($force -or $UpdateExisting)) {
                if ($Pscmdlet.ShouldProcess($destinstance, "Login $newUserName is skipped because it is performing the migration")) {
                    Write-Message -Level Verbose -Message "Cannot drop login performing the migration. Skipping."
                    $copyLoginStatus.Status = "Skipped"
                    $copyLoginStatus.Notes = "Current login"
                    $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                }
                return
            }

            if (($destServer.LoginMode -ne [Microsoft.SqlServer.Management.Smo.ServerLoginMode]::Mixed) -and ($Login.LoginType -eq [Microsoft.SqlServer.Management.Smo.LoginType]::SqlLogin)) {
                Write-Message -Level Verbose -Message "$Destination does not have Mixed Mode enabled. [$($Login.Name)] is an SQL Login. Enable mixed mode authentication after the migration completes to use this type of login."
            }

            $userBase = ($Login.Name.Split("\")[0]).ToLowerInvariant()

            if ($serverName -eq $userBase -or $Login.Name.StartsWith("NT ")) {
                if ($sourceServer.ComputerName -ne $destServer.ComputerName) {
                    if ($Pscmdlet.ShouldProcess($destinstance, "Skipping $($Login.Name) because it is a local machine name")) {
                        Write-Message -Level Verbose -Message "$($Login.Name) was skipped because it is a local machine name."
                        $copyLoginStatus.Status = "Skipped"
                        $copyLoginStatus.Notes = "Local machine name"
                        $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                    }
                    return
                } else {
                    if ($ExcludeSystemLogins) {
                        if ($Pscmdlet.ShouldProcess($destinstance, "$($Login.Name) was skipped because ExcludeSystemLogins was specified")) {
                            Write-Message -Level Verbose -Message "$($Login.Name) was skipped because ExcludeSystemLogins was specified."
                            $copyLoginStatus.Status = "Skipped"
                            $copyLoginStatus.Notes = "System login"
                            $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                        }
                        return
                    }
                    Write-Message -Level Verbose -Message "Skipping local login $($Login.Name) since the source and destination server reside on the same machine."
                }
            }

            # sa, principal 1 of the destination, is never the copy of a login of the source, whatever its name. Found by
            # its name, it was dropped with -Force, which fails, and with -UpdateExisting -NewSid it got the password of
            # the source login. A login of the source can have that name from the start, through -LoginRenameHashtable,
            # or because -SyncSaName gave sa the name of the sa of the source.
            $existingDestLogin = $destServer.Logins.Item($newUserName)
            if ($null -ne $existingDestLogin -and $existingDestLogin.ID -eq 1) {
                if ($Pscmdlet.ShouldProcess($destinstance, "Skipping $newUserName because it is the name of sa (principal 1) on the destination")) {
                    Write-Message -Level Verbose -Message "$newUserName is the name of sa (principal 1) on $destinstance, which is not replaced by a login of the source. Skipping."
                    $copyLoginStatus.Status = "Skipped"
                    $copyLoginStatus.Notes = "Name of sa (principal 1) on destination"
                    $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                }
                return
            }

            if ($null -ne $destServer.Logins.Item($newUserName) -and !$force -and !$UpdateExisting) {
                if ($Pscmdlet.ShouldProcess($destinstance, "Skipping $newUserName because it exists at destination")) {
                    Write-Message -Level Verbose -Message "$newUserName already exists in destination. Use -UpdateExisting to update it in place or -Force to drop and recreate it."
                    $copyLoginStatus.Status = "Skipped"
                    $copyLoginStatus.Notes = "Already exists on destination"
                    $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                }
                return
            }

            # A SQL login can only be created from a password hash in a format the destination knows. SQL Server 2012
            # introduced the format 0x0200, which older versions refuse. SQL Server 2025 introduced 0x0300, which SQL
            # Server 2022 knows from CU12 (16.0.4115) on. SQL Server 2019 and 2022 RTM (16.0.1000) refuse it with error
            # 15021 in CREATE LOGIN and ALTER LOGIN. This is checked per login, so other logins are still copied, and
            # before anything is dropped, because -Force would otherwise drop the destination login and then fail to
            # create it.
            # The same holds for a hash that cannot be read at all, on any version: LOGINPROPERTY returns no hash to a
            # source connection without CONTROL SERVER, even when that connection can see the logins.
            if ($Login.LoginType -eq "SqlLogin") {
                try {
                    $sourceHash = Get-LoginPasswordHash -Login $Login
                } catch {
                    $sourceHash = $null
                }
                # A hash that could not be read comes back empty or as 0x00.
                if ($sourceHash -notmatch "^0x0[1-9]00[0-9A-F]+$") {
                    if ($Pscmdlet.ShouldProcess($destinstance, "Skipping $newUserName because its password hash could not be read")) {
                        Write-Message -Level Warning -Message "Could not read the password hash of $($Login.Name) on $($sourceServer.Name), which requires CONTROL SERVER there. Skipping $newUserName."
                        $copyLoginStatus.Status = "Failed"
                        $copyLoginStatus.Notes = "Could not read the password hash"
                        $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                    }
                    return
                }
            }
            # For SQL Server 2022 the build decides. It comes from Version, which says 12.0 on Azure SQL Database and
            # Managed Instance, so they are not affected.
            $destBeforeHash0300 = $destServer.VersionMajor -lt 16 -or ($destServer.Version.Major -eq 16 -and $destServer.Version -lt [version]"16.0.4115")
            if ($Login.LoginType -eq "SqlLogin" -and $sourceServer.VersionMajor -ge 11 -and $destBeforeHash0300) {
                if ($sourceHash -like "0x0300*") {
                    $hashFormat = "SQL Server 2025"
                } elseif ($sourceHash -like "0x0200*" -and $destServer.VersionMajor -lt 11) {
                    $hashFormat = "SQL Server 2012"
                } else {
                    $hashFormat = $null
                }
                if ($hashFormat) {
                    if ($Pscmdlet.ShouldProcess($destinstance, "Skipping $newUserName because the destination does not support its password hash")) {
                        Write-Message -Level Warning -Message "The password hash of $newUserName on $($sourceServer.Name) has the format of $hashFormat, which $destinstance does not support. Skipping."
                        $copyLoginStatus.Status = "Skipped"
                        $copyLoginStatus.Notes = "Password hash format of $hashFormat not supported by destination"
                        $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                    }
                    return
                }
            }

            $replaceLogin = $false
            if ($null -ne $destServer.Logins.Item($newUserName) -and ($force -or $UpdateExisting)) {
                if ($newUserName -eq $destServer.ServiceAccount) {
                    if ($Pscmdlet.ShouldProcess($destinstance, "$newUserName is the destination service account, skipping")) {
                        Write-Message -Level Verbose -Message "$newUserName is the destination service account. Skipping."
                        $copyLoginStatus.Status = "Skipped"
                        $copyLoginStatus.Notes = "Destination service account"
                        $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                    }
                    return
                }

                if ($newUserName -like "BUILTIN\Administrators" -and $destServer.HostPlatform -eq "Linux") {
                    if ($Pscmdlet.ShouldProcess($destinstance, "Skipping BUILTIN\Administrators")) {
                        Write-Message -Level Verbose -Message "BUILTIN\Administrators is a critical system login and should not be dropped. Skipping."
                        $copyLoginStatus.Status = "Skipped"
                        $copyLoginStatus.Notes = "BUILTIN\Administrators is a critical system login"
                        $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                    }
                    return
                }

                # Check if dropping this Windows group would lock out the current user (Issue #8572)
                if ($Login.LoginType -eq "WindowsGroup") {
                    # Only check if current login is not directly in the logins list (access via group only)
                    $currentLoginIsDirect = $currentLogin -in $destServer.Logins.Name
                    if (-not $currentLoginIsDirect) {
                        Write-Message -Level Verbose -Message "Current login '$currentLogin' is not a direct login on $destinstance"

                        # Check if this is a high-privilege group
                        # Note: $groupLogin is guaranteed to exist here because we're inside the block
                        # that checks: if ($null -ne $destServer.Logins.Item($newUserName) -and $force)
                        $groupLogin = $destServer.Logins.Item($newUserName)
                        $isHighPrivilege = $false

                        # Check for sysadmin or securityadmin roles
                        if ($groupLogin.IsMember("sysadmin") -or $groupLogin.IsMember("securityadmin")) {
                            $isHighPrivilege = $true
                        }

                        # Check for ALTER ANY LOGIN permission
                        if (-not $isHighPrivilege) {
                            try {
                                $splatPermissions = @{
                                    SqlInstance = $destServer
                                    Login       = $newUserName
                                }
                                $permissions = Get-DbaPermission @splatPermissions | Where-Object { $_.Permission -eq "ALTER ANY LOGIN" -and $_.State -eq "GRANT" }
                                if ($permissions) {
                                    $isHighPrivilege = $true
                                }
                            } catch {
                                Write-Message -Level Verbose -Message "Could not check ALTER ANY LOGIN permission for $newUserName"
                            }
                        }

                        # If this is a high-privilege group, check if current user is a member
                        if ($isHighPrivilege) {
                            Write-Message -Level Verbose -Message "Group '$newUserName' has high privileges - checking membership"
                            try {
                                $memberCheckQuery = "EXEC xp_logininfo @acctname, @option = 'members'"
                                $splatMemberCheck = @{
                                    SqlInstance     = $destServer
                                    Query           = $memberCheckQuery
                                    SqlParameter    = @{ acctname = $newUserName }
                                    EnableException = $true
                                }
                                $members = Invoke-DbaQuery @splatMemberCheck
                                $memberNames = $members."account name"

                                if ($currentLogin -in $memberNames) {
                                    if ($Pscmdlet.ShouldProcess($destinstance, "Skipping $newUserName - potential lockout risk")) {
                                        Write-Message -Level Warning -Message "Skipping $newUserName. You appear to access this server only through this Windows group. Dropping it with -Force or changing it with -UpdateExisting may lock you out. Either: 1) Add your individual login first, 2) Use -ExcludeLogin to skip this group, or 3) Ensure you have another way to access this server."
                                        $copyLoginStatus.Status = "Skipped"
                                        $copyLoginStatus.Notes = "Potential lockout risk - current user may depend on this group for access"
                                        $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                                    }
                                    return
                                }
                            } catch {
                                # If we cannot enumerate members (permission issues), err on the side of caution
                                if ($Pscmdlet.ShouldProcess($destinstance, "Skipping $newUserName - cannot verify group membership")) {
                                    Write-Message -Level Warning -Message "Cannot enumerate members of $newUserName. If you are a member of this group, dropping or changing it may lock you out. Either: 1) Add your individual login first, 2) Use -ExcludeLogin to skip this group, or 3) Ensure you have another way to access this server."
                                    $copyLoginStatus.Status = "Skipped"
                                    $copyLoginStatus.Notes = "Cannot verify group membership - potential lockout risk"
                                    $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                                }
                                return
                            }
                        }
                    }
                }

                # After the lockout check of the Windows groups above, because an update can disable a group or the
                # permission sync can take it out of a server role, just like a drop.
                if ($UpdateExisting) {
                    $destLogin = $destServer.Logins.Item($newUserName)
                    # The server objects can come from the caller and be reused, so the properties cached in both
                    # login objects may be outdated.
                    $Login.Refresh()
                    $destLogin.Refresh()

                    # An update in place keeps the destination login, so it has to be the same kind of login as the
                    # source. With -NewSid the SIDs are not compared, so a certificate login of the source handed its
                    # permissions, like CONTROL SERVER, to a SQL login of the same name on the destination, which has a
                    # password and can connect. A login of another type is not replaced here, also not with -Force: a
                    # certificate or asymmetric key login can only be created when that key exists in master of the
                    # destination, so after the drop there could be no login at all.
                    if ($Login.LoginType -ne $destLogin.LoginType) {
                        if ($Pscmdlet.ShouldProcess($destinstance, "Skipping $newUserName because it is a login of another type on the destination")) {
                            Write-Message -Level Warning -Message "Login $newUserName is a $($destLogin.LoginType) login on $destinstance and a $($Login.LoginType) login on $($sourceServer.Name). An update in place cannot change the type of a login, so it is skipped. Drop the login on the destination, or use -Force without -UpdateExisting, to replace it."
                            $copyLoginStatus.Status = "Skipped"
                            $copyLoginStatus.Notes = "Different login type on destination"
                            $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                        }
                        return
                    }

                    # With -NewSid the destination login got a SID of its own, so only then a different SID is expected.
                    $sidDiffers = -not $NewSid -and (Convert-ByteToHexString $Login.Sid) -ne (Convert-ByteToHexString $destLogin.Sid)
                    if ($sidDiffers -and -not $force) {
                        if ($Pscmdlet.ShouldProcess($destinstance, "Skipping $newUserName because it has a different SID on the destination")) {
                            Write-Message -Level Warning -Message "Login $newUserName exists on $destinstance with a different SID, so database users that come from $($sourceServer.Name), such as those of an availability group database, are not mapped to it. An update in place cannot change the SID. Use -Force to drop and recreate the login."
                            $copyLoginStatus.Status = "Skipped"
                            $copyLoginStatus.Notes = "Different SID on destination, use -Force to drop and recreate"
                            $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                        }
                        return
                    }

                    if ($sidDiffers) {
                        Write-Message -Level Verbose -Message "$newUserName has a different SID on $destinstance. Force was specified, so it is dropped and recreated."
                    } else {
                        $loginIdentifier = "[" + $newUserName.Replace("]", "]]") + "]"
                        $changes = @()
                        $setOptions = @()
                        $newPasswordHash = $null

                        if ($Login.LoginType -eq "SqlLogin") {
                            try {
                                $sourceHash = Get-LoginPasswordHash -Login $Login
                                $destHash = Get-LoginPasswordHash -Login $destLogin
                            } catch {
                                $sourceHash = $destHash = $null
                            }
                            # A hash that could not be read comes back empty or as 0x00.
                            if ($sourceHash -notmatch "^0x0[1-9]00[0-9A-F]+$" -or $destHash -notmatch "^0x0[1-9]00[0-9A-F]+$") {
                                $copyLoginStatus.Status = "Failed"
                                $copyLoginStatus.Notes = "Could not read the password hash"
                                $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                                Write-Message -Level Verbose -Message "Could not read the password hash of $newUserName on both instances. Skipping."
                                return
                            }
                            if ($sourceHash -ne $destHash) {
                                $changes += "password"
                                $newPasswordHash = $sourceHash
                            }
                            if ($Login.PasswordPolicyEnforced -ne $destLogin.PasswordPolicyEnforced) {
                                $changes += "CHECK_POLICY"
                            }
                            if ($Login.PasswordExpirationEnabled -ne $destLogin.PasswordExpirationEnabled) {
                                $changes += "CHECK_EXPIRATION"
                            }
                        }

                        if ($Login.LoginType -in "WindowsUser", "WindowsGroup", "SqlLogin", "ExternalUser", "ExternalGroup") {
                            if ($Login.DefaultDatabase) {
                                $defaultDatabase = $destServer.Databases[$Login.DefaultDatabase]
                                if ($null -eq $defaultDatabase) {
                                    Write-Message -Level Verbose -Message "Database $($Login.DefaultDatabase) does not exist on $destinstance, so the default database of $newUserName stays $($destLogin.DefaultDatabase)."
                                } elseif ($defaultDatabase.Name -cne $destLogin.DefaultDatabase) {
                                    $changes += "default database"
                                    $setOptions += "DEFAULT_DATABASE = [" + $defaultDatabase.Name.Replace("]", "]]") + "]"
                                }
                            }
                            if ($Login.Language -and $Login.Language -ne $destLogin.Language) {
                                $changes += "default language"
                                $setOptions += "DEFAULT_LANGUAGE = [" + $Login.Language.Replace("]", "]]") + "]"
                            }
                        }

                        if ($Login.IsDisabled -ne $destLogin.IsDisabled) {
                            $changes += "disabled state"
                        }

                        $checkExpiration = if ($Login.PasswordExpirationEnabled) { "ON" } else { "OFF" }
                        $statements = @()
                        if ($newPasswordHash) {
                            # SQL Server refuses a hashed password for a login with CHECK_POLICY turned on (error 33020),
                            # so the policy is turned off first and set to the value of the source login afterwards.
                            if ($destLogin.PasswordPolicyEnforced) {
                                $statements += "ALTER LOGIN $loginIdentifier WITH CHECK_POLICY = OFF, CHECK_EXPIRATION = OFF"
                            }
                            $statements += "ALTER LOGIN $loginIdentifier WITH " + ((@("PASSWORD = $newPasswordHash HASHED") + $setOptions) -join ", ")
                            if ($Login.PasswordPolicyEnforced) {
                                $statements += "ALTER LOGIN $loginIdentifier WITH CHECK_POLICY = ON, CHECK_EXPIRATION = $checkExpiration"
                            }
                        } else {
                            if ($changes -contains "CHECK_POLICY" -or $changes -contains "CHECK_EXPIRATION") {
                                $checkPolicy = if ($Login.PasswordPolicyEnforced) { "ON" } else { "OFF" }
                                $setOptions += "CHECK_POLICY = $checkPolicy", "CHECK_EXPIRATION = $checkExpiration"
                            }
                            if ($setOptions) {
                                $statements += "ALTER LOGIN $loginIdentifier WITH " + ($setOptions -join ", ")
                            }
                        }
                        if ($changes -contains "disabled state") {
                            $loginState = if ($Login.IsDisabled) { "DISABLE" } else { "ENABLE" }
                            $statements += "ALTER LOGIN $loginIdentifier $loginState"
                        }

                        $resultPending = $false
                        if ($changes) {
                            $changeList = $changes -join ", "
                            if ($Pscmdlet.ShouldProcess($destinstance, "Updating $changeList of login $newUserName in place")) {
                                try {
                                    # One transaction, so a failing statement takes back the ones before it and the
                                    # policy turned off for the password is never left off.
                                    # The connection can come from the caller with a transaction of its own. A rollback
                                    # would take back the work of the caller as well, so inside that transaction the
                                    # statements are only taken back to a savepoint.
                                    $ownsTransaction = $destServer.ConnectionContext.ExecuteScalar("SELECT @@TRANCOUNT") -eq 0
                                    if ($ownsTransaction) {
                                        $destServer.ConnectionContext.BeginTransaction()
                                    } else {
                                        $null = $destServer.ConnectionContext.ExecuteNonQuery("SAVE TRANSACTION dbatools_CopyDbaLogin")
                                    }
                                    $applied = $false
                                    try {
                                        foreach ($statement in $statements) {
                                            $null = $destServer.ConnectionContext.ExecuteNonQuery($statement)
                                        }
                                        if ($ownsTransaction) {
                                            $destServer.ConnectionContext.CommitTransaction()
                                        }
                                        $applied = $true
                                    } finally {
                                        # A failed ALTER LOGIN leaves the transaction open, and so does a stopped pipeline.
                                        if (-not $applied) {
                                            try {
                                                if ($ownsTransaction) {
                                                    $destServer.ConnectionContext.RollBackTransaction()
                                                } elseif ($destServer.ConnectionContext.ExecuteScalar("SELECT XACT_STATE()") -eq 1) {
                                                    # Back to the savepoint only. A transaction of the caller that can no longer
                                                    # commit can only be rolled back as a whole, and that is up to the caller.
                                                    $null = $destServer.ConnectionContext.ExecuteNonQuery("ROLLBACK TRANSACTION dbatools_CopyDbaLogin")
                                                }
                                            } catch {
                                                Write-Message -Level Verbose -Message "Could not roll back the transaction on $destinstance | $PSItem"
                                            }
                                        }
                                    }
                                    $destLogin.Refresh()
                                    Write-Message -Level Verbose -Message "Updated $changeList of $newUserName on $destinstance in place."
                                    $copyLoginStatus.Status = "Successful"
                                    $copyLoginStatus.Notes = "Updated in place: $changeList"
                                } catch {
                                    $copyLoginStatus.Status = "Failed"
                                    $copyLoginStatus.Notes = (Get-ErrorMessage -Record $_)
                                    $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                                    Write-Message -Level Verbose -Message "Could not update $newUserName on $destinstance | $PSItem"
                                    return
                                }
                                $resultPending = $true
                            }
                        } else {
                            if ($Pscmdlet.ShouldProcess($destinstance, "Skipping $newUserName because it is identical on source and destination")) {
                                Write-Message -Level Verbose -Message "$newUserName is identical on source and destination."
                                $copyLoginStatus.Status = "Skipped"
                                $copyLoginStatus.Notes = "Login is identical on source and destination"
                                $resultPending = $true
                            }
                        }

                        # The permissions of an existing login are synced whether the login itself differed or not,
                        # just as -Force syncs them for every login it recreates.
                        if (-not $ExcludePermissionSync) {
                            if ($Pscmdlet.ShouldProcess($destinstance, "Updating SQL login $newUserName permissions")) {
                                $splatPermission = @{
                                    SourceServer           = $sourceServer
                                    SourceLogin            = $Login
                                    DestServer             = $destServer
                                    DestLogin              = $destLogin
                                    ObjectLevel            = $ObjectLevel
                                    ExcludeDatabaseMapping = $ExcludeDatabaseMapping
                                    WarningVariable        = "permissionWarnings"
                                }
                                Update-SqlPermission @splatPermission
                                # Update-SqlPermission warns about every permission it could not sync and goes on
                                # with the next one, so a warning means the permissions are not those of the source.
                                if ($permissionWarnings) {
                                    $copyLoginStatus.Status = "Failed"
                                    $copyLoginStatus.Notes = (@($copyLoginStatus.Notes, "Syncing the permissions failed: $($permissionWarnings[0].Message)") | Where-Object { $PSItem }) -join ". "
                                }
                            }
                        }
                        # The result comes after the permissions. A pipeline that stops at the result, like one with
                        # Select-Object -First 1, stops this command there, so the permissions were never synced and a
                        # permission that the source login does not have stayed, although the result said Successful.
                        if ($resultPending) {
                            $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                        }
                        # Return, not continue: like a created login, the destination goes on, and a continue would look for
                        # its loop in the caller (rule 1 of the command invariants).
                        return
                    }
                }

                if ($Pscmdlet.ShouldProcess($destinstance, "Dropping $newUserName")) {
                    $replaceLogin = $true
                }
            }

            if ($Pscmdlet.ShouldProcess($destinstance, "Adding SQL login $newUserName")) {
                $replaceOpen = $false
                $ownsTransaction = $false
                $disabled = $false
                try {
                    if ($replaceLogin) {
                        # Kill connections, delete user
                        Write-Message -Level Verbose -Message "Attempting to migrate $newUserName"
                        Write-Message -Level Verbose -Message "Force was specified. Attempting to drop $newUserName on $destinstance."

                        try {
                            # Before the transaction, because KILL is not allowed in one.
                            # Only what belongs to this login: on a case sensitive destination, -eq also took the databases, the
                            # jobs and the sessions of a login whose name differs only in case.
                            $activeConnections = $destServer.EnumProcesses() | Where-Object { $DestComparer.Compare([string]$PSItem.Login, $newUserName) -eq 0 }

                            if ($activeConnections -and $KillActiveConnection) {
                                if (!$destServer.Logins.Item($newUserName).IsDisabled) {
                                    $disabled = $true
                                    $destServer.Logins.Item($newUserName).Disable()
                                }

                                $activeConnections | ForEach-Object { $destServer.KillProcess($_.Spid) }
                                Write-Message -Level Verbose -Message "-KillActiveConnection was provided. There are $($activeConnections.Count) active connections killed."
                            } elseif ($activeConnections) {
                                Write-Message -Level Verbose -Message "There are $($activeConnections.Count) active connections found for the login $newUserName. Utilize -KillActiveConnection to kill the connections."
                            }

                            # One transaction up to the create, so the login still exists and owns its databases and jobs when
                            # the new one cannot be created, for example because another login of the destination has its SID.
                            # The connection can come from the caller with a transaction of its own. A rollback would take back
                            # the work of the caller as well, so inside that transaction the statements are only taken back to
                            # a savepoint.
                            $ownsTransaction = $destServer.ConnectionContext.ExecuteScalar("SELECT @@TRANCOUNT") -eq 0
                            if ($ownsTransaction) {
                                $destServer.ConnectionContext.BeginTransaction()
                            } else {
                                $null = $destServer.ConnectionContext.ExecuteNonQuery("SAVE TRANSACTION dbatools_CopyDbaLogin")
                            }
                            $replaceOpen = $true

                            # The databases and jobs of the login go to sa, principal 1, under the name it has now. It can have
                            # another name than sa, from the start or because -SyncSaName renamed it before the logins of this
                            # destination were copied, and an owner of a name that no login has made the copy fail.
                            $destSaName = ($destServer.Logins | Where-Object Id -eq 1).Name
                            $ownedDbs = @($destServer.Databases | Where-Object { $DestComparer.Compare([string]$PSItem.Owner, $newUserName) -eq 0 })

                            foreach ($ownedDb in $ownedDbs) {
                                Write-Message -Level Verbose -Message "Changing database owner for $($ownedDb.name) from $newUserName to $destSaName."
                                $ownedDb.SetOwner($destSaName)
                                $ownedDb.Alter()
                            }

                            $ownedJobs = @($destServer.JobServer.Jobs | Where-Object { $DestComparer.Compare([string]$PSItem.OwnerLoginName, $newUserName) -eq 0 })

                            foreach ($ownedJob in $ownedJobs) {
                                Write-Message -Level Verbose -Message "Changing job owner for $($ownedJob.name) from $newUserName to $destSaName."
                                $ownedJob.Set_OwnerLoginName($destSaName)
                                $ownedJob.Alter()
                            }

                            $destServer.Logins.Item($newUserName).Drop()
                            Write-Message -Level Verbose -Message "Successfully dropped $newUserName on $destinstance."
                        } catch {
                            $copyLoginStatus.Status = "Failed"
                            $copyLoginStatus.Notes = (Get-ErrorMessage -Record $_)
                            Write-Message -Level Verbose -Message "Could not drop $newuserName on $destinstance | $PSItem"
                            return
                        }
                    }

                    Write-Message -Level Verbose -Message "Attempting to add $newUserName to $destinstance."
                    try {
                        $splatNewLogin = @{
                            SqlInstance          = $destServer
                            InputObject          = $Login
                            NewSid               = $NewSid
                            LoginRenameHashtable = $loginRename
                        }
                        $defaultDatabaseExists = $destServer.Databases | Where-Object { $DestComparer.Compare($PSItem.Name, [string]$Login.DefaultDatabase) -eq 0 }
                        if (-not $defaultDatabaseExists) {
                            $copyLoginStatus.Notes = "Database $($Login.DefaultDatabase) does not exist on $destServer, switching DefaultDatabase to 'master' for $($Login.Name)"
                            Write-Message -Level Warning -Message $copyLoginStatus.Notes
                            $splatNewLogin.DefaultDatabase = "master"
                        }
                        $destLogin = New-DbaLogin @splatNewLogin -EnableException:$true
                        if ($replaceOpen) {
                            if ($ownsTransaction) {
                                $destServer.ConnectionContext.CommitTransaction()
                            }
                            $replaceOpen = $false
                        }
                        $disabled = $false
                        $copyLoginStatus.Status = "Successful"
                    } catch {
                        $copyLoginStatus.Status = "Failed"
                        $copyLoginStatus.Notes = (Get-ErrorMessage -Record $_)
                        Write-Message -Level Verbose -Message "Could not create $newuserName on $destinstance | $PSItem"
                        return
                    }
                } finally {
                    # Also reached when the pipeline is stopped.
                    if ($replaceOpen) {
                        try {
                            if ($ownsTransaction) {
                                $destServer.ConnectionContext.RollBackTransaction()
                            } elseif ($destServer.ConnectionContext.ExecuteScalar("SELECT XACT_STATE()") -eq 1) {
                                # Back to the savepoint only. A transaction of the caller that can no longer commit can only
                                # be rolled back as a whole, and that is up to the caller.
                                $null = $destServer.ConnectionContext.ExecuteNonQuery("ROLLBACK TRANSACTION dbatools_CopyDbaLogin")
                            }
                            # The server object can come from the caller and still has the state before the rollback.
                            $destServer.Logins.Refresh()
                            foreach ($ownedObject in @($ownedDbs) + @($ownedJobs)) {
                                if ($ownedObject) { $ownedObject.Refresh() }
                            }
                        } catch {
                            Write-Message -Level Warning -Message "Could not roll back the transaction on $destinstance, check login $newUserName | $PSItem"
                        }
                    }
                    if ($disabled) {
                        # just in case the kill didn't work, it'll leave behind a disabled account
                        try {
                            $destServer.Logins.Item($newUserName).Enable()
                        } catch {
                            Write-Message -Level Warning -Message "Could not enable login $newUserName on $destinstance again | $PSItem"
                        }
                    }
                    # Only now, so that nothing that reads the result finds the transaction still open.
                    if ($copyLoginStatus.Status -eq "Failed") {
                        $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                    }
                }

                if (-not $ExcludePermissionSync) {
                    if ($Pscmdlet.ShouldProcess($destinstance, "Updating SQL login $newUserName permissions")) {
                        # In rare cases, when the instance has a case sensitive collation and there are two logins that differ only in case, New-DbaLogin will return them both into $destLogin
                        # So we loop, just in case...
                        # Only the login that the destination finds under the name is the one created here, as for the check
                        # whether it exists above. The other one belongs to someone else: the sync would grant and revoke
                        # permissions of it and of its database users.
                        $destServer.Logins.Refresh()
                        $createdLoginId = $destServer.Logins.Item($newUserName).ID
                        foreach ($dl in ($destLogin | Where-Object ID -eq $createdLoginId)) {
                            $splatPermission = @{
                                SourceServer           = $sourceServer
                                SourceLogin            = $Login
                                DestServer             = $destServer
                                DestLogin              = $dl
                                ObjectLevel            = $ObjectLevel
                                ExcludeDatabaseMapping = $ExcludeDatabaseMapping
                                WarningVariable        = "permissionWarnings"
                            }
                            Update-SqlPermission @splatPermission
                            # See the update in place above.
                            if ($permissionWarnings) {
                                $copyLoginStatus.Status = "Failed"
                                $copyLoginStatus.Notes = (@($copyLoginStatus.Notes, "Syncing the permissions failed: $($permissionWarnings[0].Message)") | Where-Object { $PSItem }) -join ". "
                            }
                        }
                    }
                }

                # The result comes after the permissions, as for the update in place above.
                $copyLoginStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
            }
        }
    }
    process {
        if (Test-FunctionInterrupt) { return }
        $loginsCollection = @()
        if ($InputObject) {
            $loginsCollection += $InputObject
        } else {
            $loginsCollection += Get-DbaLogin -SqlInstance $Source -SqlCredential $SourceSqlCredential -Login $Login -EnableException:$EnableException
        }

        # Warn if specific logins were requested but not found
        # By the presence of -Login, not by its value: a name such as the number 0 is false, but Get-DbaLogin filters by it.
        if ((Test-Bound -ParameterName "Login") -and -not $InputObject) {
            foreach ($requestedLogin in $Login) {
                # An empty name is no filter for Get-DbaLogin, so it cannot be missing.
                if ([string]::IsNullOrEmpty([string]$requestedLogin)) { continue }
                # Most names are given as the source spells them. Any other spelling is compared as the source compares it.
                if ($requestedLogin -cin $loginsCollection.Name) { continue }
                $foundLogin = $loginsCollection | Where-Object { $PSItem.Parent.GetStringComparer().Compare($PSItem.Name, [string]$requestedLogin) -eq 0 }
                if (-not $foundLogin) {
                    Write-Message -Level Warning -Message "Login '$requestedLogin' not found on source instance $Source"
                }
            }
        }

        if ($OutFile) {
            # Export-DbaLogin takes an empty -Login for no filter and would write every other login to the file. Without
            # -Login the collection holds every login of the source, so it is empty only when nothing that was asked for exists.
            if (-not $loginsCollection) { return }

            $splatExportLogin = @{
                SqlInstance     = $Source
                SqlCredential   = $SourceSqlCredential
                FilePath        = $OutFile
                Login           = $loginsCollection
                ObjectLevel     = $ObjectLevel
                ExcludeLogin    = $ExcludeLogin
                EnableException = $EnableException
            }
            if ($ExcludeDatabaseMapping) {
                $splatExportLogin.ExcludeDatabase = $true
            }
            return (Export-DbaLogin @splatExportLogin)
        }
        foreach ($loginObject in $loginsCollection) {
            $sourceServer = $loginObject.Parent
            $sourceVersionMajor = $sourceServer.VersionMajor

            # The comparer of a server is the one SMO uses for the collections of the server. Without it no name can be matched
            # as the server does, so the login is not copied rather than copied under a name or with a drop nobody asked for.
            try {
                $sourceComparer = $sourceServer.GetStringComparer()
            } catch {
                Stop-Function -Message "Could not get the string comparer of $sourceServer to match the names of the logins" -ErrorRecord $_ -Target $sourceServer -Continue
            }

            # Copying a login drops and creates server level objects and syncs its permissions through the
            # database level collections of both servers, all of which moves the connection into another
            # database and never moves it back. The database of each caller connection is put back
            # afterwards. See #10555.
            $sourceCallerDatabase = $sourceServer.ConnectionContext.CurrentDatabase

            try {
                foreach ($destinstance in $Destination) {
                    # Keyed by the destination as it was given. DomainInstanceName is the name the server reports, and
                    # two containers with the same host name report the same one behind two ports.
                    $saSyncKey = $destinstance.FullSmoName
                    if ($saSessions.ContainsKey($saSyncKey)) {
                        $destServer = $saSessions[$saSyncKey].Server
                    } else {
                        $destIsNewConnection = $false
                        # After -SyncSaName renamed the sa that the connection of this command logged in as, that sa logs in
                        # under its new name, through the connection string of that connection.
                        $destTarget = $destinstance
                        $destCredential = $DestinationSqlCredential
                        if ($saRenamedConnectionStrings.ContainsKey($saSyncKey)) {
                            $destTarget = $saRenamedConnectionStrings[$saSyncKey]
                            $destCredential = $null
                        }
                        try {
                            $splatConnectDestination = @{
                                SqlInstance              = $destTarget
                                SqlCredential            = $destCredential
                                AzureUnsupported         = $true
                                IsNewConnectionReference = ([ref]$destIsNewConnection)
                            }
                            $destServer = Connect-DbaInstance @splatConnectDestination
                        } catch {
                            Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $destinstance -Continue
                        }
                    }

                    # See the comment above - the same for the connection of the destination.
                    $destCallerDatabase = $destServer.ConnectionContext.CurrentDatabase

                    try {
                        $destVersionMajor = $destServer.VersionMajor
                        # The password hash format of a source of SQL Server 2012 or later is checked per login in
                        # Copy-Login, so that Windows logins are still copied to an older destination and SQL logins are
                        # skipped before -Force can drop them.
                        if ($sourceVersionMajor -lt 8 -or $destVersionMajor -lt 8) {
                            Stop-Function -Message "SQL Server 7 and below are not supported." -Target $sourceServer -Continue
                        }

                        try {
                            $destComparer = $destServer.GetStringComparer()
                        } catch {
                            Stop-Function -Message "Could not get the string comparer of $destinstance to match the names of the logins" -ErrorRecord $_ -Target $destinstance -Continue
                        }

                        # A connection that authenticates as sa still reports the name that sa had before -SyncSaName
                        # renamed it, and no login has that name any more.
                        if ($destserver.ConnectionContext.TrueLogin -notin $destserver.Logins.Name -and $Force -and -not $saSessions.ContainsKey($saSyncKey)) {
                            if ($Login -or $ExcludeLogin -or $InputObject) {
                                Write-Message -Level Verbose -Message "Force was used and $($destserver.ConnectionContext.TrueLogin) not found in logins list but an explicit Login or ExcludeLogin was specified, so we trust you won't drop the group that allows $($destserver.ConnectionContext.TrueLogin) access. Proceeding."
                            } else {
                                Stop-Function -Message "Force was used, no explicit -Login or -ExcludeLogin was specified and $($destserver.ConnectionContext.TrueLogin) cannot be found in the logins list. It may be part of a group. This will likely result in you being locked out of the server. To use Force, $($destserver.ConnectionContext.TrueLogin) must be added directly to logins before proceeding." -Target $destserver
                                continue
                            }
                        }

                        # Before the first login of the destination is copied: the copy decides by the name whether a login
                        # exists there, and the sa of the destination can have the name of a login of the source. Renamed
                        # afterwards, it made that login count as existing, and then took another name (#10927).
                        if ($SyncSaName -and -not $saSyncedDestinations[$saSyncKey]) {
                            $saSyncedDestinations[$saSyncKey] = $true
                            $sa = $sourceServer.Logins | Where-Object id -eq 1
                            $destSa = $destServer.Logins | Where-Object id -eq 1
                            $saName = $sa.Name
                            if ($destComparer.Compare($saName, $destSa.name) -ne 0) {
                                Write-Message -Level Verbose -Message "Changing sa username to match source ($saName)."
                                if ($Pscmdlet.ShouldProcess($destinstance, "Changing sa username to match source ($saName)")) {
                                    $saRenamed = $false
                                    try {
                                        # A connection that authenticates as sa cannot log in again under its name once sa
                                        # has another one: SMO gives the connection back after every batch, and the next
                                        # batch is refused, on a new session and on one from the pool alike. So its session
                                        # is opened by the rename and kept open for the logins that follow.
                                        $saSessionWasOpen = $destServer.ConnectionContext.IsOpen
                                        $saSessionQuery = "SELECT CASE WHEN SUSER_SID(ORIGINAL_LOGIN()) = 0x01 THEN 1 ELSE 0 END"
                                        if ($destServer.ConnectionContext.ExecuteScalar($saSessionQuery) -eq 1) {
                                            $saSessions[$saSyncKey] = [PSCustomObject]@{
                                                Server             = $destServer
                                                IsNewConnection    = $destIsNewConnection
                                                AutoDisconnectMode = $destServer.ConnectionContext.AutoDisconnectMode
                                                WasOpen            = $saSessionWasOpen
                                            }
                                            $destServer.ConnectionContext.AutoDisconnectMode = [Microsoft.SqlServer.Management.Common.AutoDisconnectMode]::NoAutoDisconnect
                                        }
                                        $destSa.Rename($saName)
                                        $saRenamed = $true
                                        $destSa.Alter()
                                    } catch {
                                        $saRenameError = $PSItem
                                        if (-not $saRenamed -and $saSessions.ContainsKey($saSyncKey)) {
                                            # SMO can fail after the rename went through, so the session that is still open
                                            # tells. sa kept its name: the connection can log in as before and gets back the
                                            # way it was. After a rename, or when the session cannot tell, the session stays
                                            # open: no other one can log in. Before the warning, which ends the command under
                                            # -WarningAction Stop.
                                            $saRenameKnown = $false
                                            try {
                                                $saRenamed = $destServer.ConnectionContext.ExecuteScalar($saNameQuery) -ceq $saName
                                                $saRenameKnown = $true
                                            } catch {
                                                Write-Message -Level Verbose -Message "Could not read the name of sa on $destinstance after the failed rename, so the session stays open: $PSItem"
                                            }
                                            if ($saRenameKnown -and -not $saRenamed) {
                                                Close-SaSession -SaSession $saSessions[$saSyncKey]
                                                $saSessions.Remove($saSyncKey)
                                            }
                                        }
                                        Write-Message -Level Warning -Message "Could not change sa username to match source ($saName) on $destinstance" -ErrorRecord $saRenameError -Target $destinstance
                                    }
                                    if ($saRenamed -and $saSessions.ContainsKey($saSyncKey) -and $saSessions[$saSyncKey].IsNewConnection) {
                                        # The string of the connection still has the password after it was opened. Without
                                        # one there is nothing to log in with, and the later logins fail as before the rename.
                                        $saConnectionString = New-Object -TypeName Microsoft.Data.SqlClient.SqlConnectionStringBuilder -ArgumentList $destServer.ConnectionContext.ConnectionString
                                        if ($saConnectionString["Password"]) {
                                            $saConnectionString["User ID"] = $saName
                                            $saRenamedConnectionStrings[$saSyncKey] = $saConnectionString.ConnectionString
                                        }
                                    }
                                    # After a Rename, Logins.Item() of SMO did not find some logins that exist, which ones
                                    # depending on where the old name sorted, and the copy below tried to create them again.
                                    # Refresh reads the logins anew.
                                    $destServer.Logins.Refresh()
                                }
                            }
                        }

                        Write-Message -Level Verbose -Message "Attempting Login Migration."
                        $splatCopyLogin = @{
                            SourceServer   = $sourceServer
                            DestServer     = $destServer
                            Login          = $loginObject
                            Exclude        = $ExcludeLogin
                            SourceComparer = $sourceComparer
                            DestComparer   = $destComparer
                        }
                        Copy-Login @splatCopyLogin
                    } finally {
                        try {
                            Restore-DatabaseContext -Server $destServer -Database $destCallerDatabase
                        } finally {
                            # A session kept open for the rename of sa on a connection of this command is closed after the
                            # login it was renamed for, and not in end: end does not run when the pipeline stops early
                            # (Select-Object -First) or a command before this one fails. The later logins connect under the
                            # new name of sa. A server that was passed in keeps its session: under the name it connects
                            # with, it could not open another one.
                            if ($saSessions.ContainsKey($saSyncKey) -and $saSessions[$saSyncKey].IsNewConnection) {
                                Close-SaSession -SaSession $saSessions[$saSyncKey]
                                $saSessions.Remove($saSyncKey)
                            }
                        }
                    }
                }
            } finally {
                Restore-DatabaseContext -Server $sourceServer -Database $sourceCallerDatabase
            }
        }
    }
}
