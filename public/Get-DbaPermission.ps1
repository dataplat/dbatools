function Get-DbaPermission {
    <#
    .SYNOPSIS
        Retrieves explicit and implicit permissions across SQL Server instances and databases for security auditing

    .DESCRIPTION
        Retrieves comprehensive permission information from SQL Server instances and databases, including both explicit permissions and implicit permissions from fixed roles.

        This function queries sys.server_permissions and sys.database_permissions to capture all granted, denied, and revoked permissions across server and database levels.
        Perfect for security audits, compliance reporting, troubleshooting access issues, and planning permission migrations between environments.

        The output includes permission state (GRANT/DENY/REVOKE), permission type (SELECT, CONNECT, EXECUTE, etc.), grantee information, and the specific securable being protected.
        Also captures implicit CONTROL permissions for dbo users, db_owner role members, and schema owners that aren't explicitly stored in system tables.
        Each result includes ready-to-use GRANT and REVOKE statements for easy permission replication or cleanup.

        Permissions link principals (logins, users, roles) to securables (servers, databases, schemas, objects).
        Principals exist at Windows, instance, and database levels, while securables exist at instance and database levels.

        See https://msdn.microsoft.com/en-us/library/ms191291.aspx for more information about SQL Server permissions

    .PARAMETER SqlInstance
        The target SQL Server instance or instances. Defaults to localhost.

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Database
        Specifies which databases to analyze for permissions. Accepts wildcards and multiple database names.
        When omitted, all accessible databases on the instance are processed, which is useful for comprehensive security audits.

    .PARAMETER ExcludeDatabase
        Excludes specific databases from permission analysis. Accepts wildcards and multiple database names.
        Commonly used to skip system databases like TempDB or exclude sensitive databases from security reports.

    .PARAMETER IncludeServerLevel
        Includes server-level permissions in the output, such as CONTROL SERVER, VIEW SERVER STATE, and fixed server roles like sysadmin.
        Essential for complete security audits as it captures instance-wide permissions that affect all databases.

    .PARAMETER ExcludeSystemObjects
        Excludes permissions on system objects like system tables, views, and stored procedures from the output.
        Use this when focusing on user-created objects to reduce noise in permission reports and compliance audits.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Permissions, Instance, Database, Security
        Author: Klaas Vandenberghe (@PowerDBAKlaas)

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Get-DbaPermission

    .OUTPUTS
        System.Data.DataRow

        Returns one object per permission found across the specified instances and databases. Each permission object represents either an explicit permission from sys.server_permissions or sys.database_permissions, or an implicit permission from fixed roles, schema owners, or the database owner (dbo).

        Properties:
        - ComputerName: The computer name of the SQL Server instance
        - InstanceName: The SQL Server instance name (MSSQLSERVER for default instance)
        - SqlInstance: The full SQL Server instance name (computer\instance format)
        - Database: The database name; empty string for server-level permissions
        - PermState: The permission state - 'GRANT', 'DENY', or 'REVOKE' (empty string for implicit permissions from roles)
        - PermissionName: The name of the permission (e.g., SELECT, CONTROL, CONNECT, ADMINISTER BULK OPERATIONS)
        - SecurableType: The type of securable being protected (e.g., DATABASE, OBJECT, SCHEMA, SERVER, ENDPOINT, AVAILABILITY GROUP, LOGIN)
        - Securable: The name or identifier of the securable being protected (e.g., database name, object name, schema name, server name, login name)
        - Grantee: The name of the principal (login, user, or role) that has the permission (server-level) or the user/role in the database (database-level)
        - GranteeType: The type of principal - 'LOGIN', 'USER', 'APPLICATION ROLE', 'ROLE', 'DATABASE OWNER (dbo user)', 'DATABASE OWNER (db_owner role)', 'SCHEMA OWNER', or fixed role type
        - RevokeStatement: T-SQL REVOKE statement that can be used to revoke this permission (add CASCADE for a permission with grant option); empty string for implicit permissions
        - GrantStatement: T-SQL GRANT, GRANT WITH GRANT OPTION or DENY statement, depending on PermState, that can be used to set this permission; empty string for implicit permissions and fixed role permissions

        Output Conditions:
        - Server-level permissions: Only included when -IncludeServerLevel switch is specified; Database column is empty
        - Database-level permissions: Always included; one object per explicit permission from sys.database_permissions
        - Fixed role permissions: One object per built-in fixed role (db_owner, db_datareader, db_ddladmin, etc.); PermState is empty
        - Implicit CONTROL permissions: Included for dbo users, db_owner role members, and schema owners; PermState is empty
        - ExcludeSystemObjects: When specified, filters results to exclude permissions with major_id = 0 (system objects) in T-SQL WHERE clause

    .EXAMPLE
        PS C:\> Get-DbaPermission -SqlInstance ServerA\sql987

        Returns a custom object with Server name, Database name, permission state, permission type, grantee and securable.

    .EXAMPLE
        PS C:\> Get-DbaPermission -SqlInstance ServerA\sql987 | Format-Table -AutoSize

        Returns a formatted table displaying Server, Database, permission state, permission type, grantee, granteetype, securable and securabletype.

    .EXAMPLE
        PS C:\> Get-DbaPermission -SqlInstance ServerA\sql987 -ExcludeSystemObjects -IncludeServerLevel

        Returns a custom object with Server name, Database name, permission state, permission type, grantee and securable
        in all databases and on the server level, but not on system securables.

    .EXAMPLE
        PS C:\> Get-DbaPermission -SqlInstance sql2016 -Database master

        Returns a custom object with permissions for the master database.

    #>
    [CmdletBinding()]
    param (
        [parameter(Mandatory, ValueFromPipeline)]
        [DbaInstance[]]$SqlInstance,
        [PSCredential]$SqlCredential,
        [object[]]$Database,
        [object[]]$ExcludeDatabase,
        [switch]$IncludeServerLevel,
        [switch]$ExcludeSystemObjects,
        [switch]$EnableException
    )
    begin {
        if ($ExcludeSystemObjects) {
            $ExcludeSystemObjectssql = "WHERE major_id > 0 "
        }

        $ServPermsql = "SELECT SERVERPROPERTY('MachineName') AS ComputerName,
                       ISNULL(SERVERPROPERTY('InstanceName'), 'MSSQLSERVER') AS InstanceName,
                       SERVERPROPERTY('ServerName') AS SqlInstance
                        , [Database] = ''
                        , [PermState] = state_desc
                        , [PermissionName] = permission_name
                        , [SecurableType] = sp.class_desc
                        , [Securable] = CASE
                            WHEN class = 100 THEN @@SERVERNAME
                            WHEN class = 101 THEN SUSER_NAME(major_id)
                            WHEN class = 105 THEN (SELECT TOP (1) name FROM sys.endpoints WHERE endpoint_id = major_id)
                            WHEN class = 108 THEN (SELECT TOP (1) ag.name FROM sys.availability_replicas ar JOIN sys.availability_groups ag ON ar.group_id = ag.group_id WHERE ar.replica_metadata_id = major_id)
                            ELSE CONVERT(NVARCHAR, major_id)
                            END
                        , [Grantee] = SUSER_NAME(grantee_principal_id)
                        , [GranteeType] = pr.type_desc
                        , [revokeStatement] = 'REVOKE ' + permission_name + ' ' + onClause.sqlText + ' FROM ' + QUOTENAME(SUSER_NAME(grantee_principal_id))
                        , [grantStatement] = CASE WHEN sp.state_desc = 'DENY' THEN 'DENY ' ELSE 'GRANT ' END + permission_name + ' ' + onClause.sqlText + ' TO ' + QUOTENAME(SUSER_NAME(grantee_principal_id))
                            + CASE WHEN sp.state_desc = 'GRANT_WITH_GRANT_OPTION' THEN ' WITH GRANT OPTION' ELSE '' END
                    FROM sys.server_permissions sp
                        JOIN sys.server_principals pr ON pr.principal_id = sp.grantee_principal_id
                        CROSS APPLY (SELECT CASE
                            WHEN class = 101 THEN (SELECT CASE WHEN securable.type = 'R' THEN 'ON SERVER ROLE::' ELSE 'ON LOGIN::' END + QUOTENAME(securable.name) COLLATE DATABASE_DEFAULT FROM sys.server_principals securable WHERE securable.principal_id = major_id)
                            WHEN class = 105 THEN (SELECT TOP (1) 'ON ENDPOINT::' + QUOTENAME(name) COLLATE DATABASE_DEFAULT FROM sys.endpoints WHERE endpoint_id = major_id)
                            WHEN class = 108 THEN (SELECT TOP (1) 'ON AVAILABILITY GROUP::' + QUOTENAME(ag.name) COLLATE DATABASE_DEFAULT FROM sys.availability_replicas ar JOIN sys.availability_groups ag ON ar.group_id = ag.group_id WHERE ar.replica_metadata_id = major_id)
                            ELSE ''
                            END AS sqlText) onClause

                    $ExcludeSystemObjectssql

                    UNION ALL
                    SELECT    SERVERPROPERTY('MachineName') AS ComputerName
                            , ISNULL(SERVERPROPERTY('InstanceName'), 'MSSQLSERVER') AS InstanceName
                            , SERVERPROPERTY('ServerName') AS SqlInstance
                            , [database] = ''
                            , [PermState] = 'GRANT'
                            , [PermissionName] = pb.[permission_name]
                            , [SecurableType] = pb.class_desc
                            , [Securable] = @@SERVERNAME
                            , [Grantee] = spr.name
                            , [GranteeType] = spr.type_desc
                            , [revokestatement] = ''
                            , [grantstatement] = ''
                    FROM sys.server_principals AS spr
                    INNER JOIN sys.fn_builtin_permissions('SERVER') AS pb ON
                        spr.[name]='bulkadmin' AND pb.[permission_name]='ADMINISTER BULK OPERATIONS'
                        OR
                        spr.[name]='dbcreator' AND pb.[permission_name]='CREATE ANY DATABASE'
                        OR
                        spr.[name]='diskadmin' AND pb.[permission_name]='ALTER RESOURCES'
                        OR
                        spr.[name]='processadmin' AND pb.[permission_name] IN ('ALTER ANY CONNECTION', 'ALTER SERVER STATE')
                        OR
                        spr.[name]='sysadmin' AND pb.[permission_name]='CONTROL SERVER'
                        OR
                        spr.[name]='securityadmin' AND pb.[permission_name]='ALTER ANY LOGIN'
                        OR
                        spr.[name]='serveradmin'  AND pb.[permission_name] IN ('ALTER ANY ENDPOINT', 'ALTER RESOURCES','ALTER SERVER STATE', 'ALTER SETTINGS','SHUTDOWN', 'VIEW SERVER STATE')
                        OR
                        spr.[name]='setupadmin' AND pb.[permission_name]='ALTER ANY LINKED SERVER'
                    WHERE spr.[type]='R'
                    ;"

        $DBPermsql = "SELECT SERVERPROPERTY('MachineName') AS ComputerName,
                    ISNULL(SERVERPROPERTY('InstanceName'), 'MSSQLSERVER') AS InstanceName,
                    SERVERPROPERTY('ServerName') AS SqlInstance
                    , [Database] = DB_NAME()
                    , [PermState] = state_desc
                    , [PermissionName] = permission_name
                    , [SecurableType] = COALESCE(o.type_desc,dp.class_desc)
                    , [Securable] = CASE    WHEN class = 0 THEN DB_NAME()
                                            WHEN class = 1 THEN ISNULL(s.name + '.','')+OBJECT_NAME(major_id)
                                            WHEN class = 3 THEN SCHEMA_NAME(major_id)
                                            ELSE ISNULL(named.schemaName + '.','') + named.name
                                            END
                    , [Grantee] = USER_NAME(grantee_principal_id)
                    , [GranteeType] = pr.type_desc
                    , [RevokeStatement] = 'REVOKE ' + permission_name COLLATE DATABASE_DEFAULT + onClause.sqlText + ' FROM ' + QUOTENAME(USER_NAME(grantee_principal_id))
                    , [GrantStatement] = CASE WHEN dp.state_desc = 'GRANT_WITH_GRANT_OPTION' THEN 'GRANT' ELSE dp.state_desc END + ' ' + permission_name COLLATE DATABASE_DEFAULT + onClause.sqlText + ' TO ' + QUOTENAME(USER_NAME(grantee_principal_id))
                        + CASE WHEN dp.state_desc = 'GRANT_WITH_GRANT_OPTION' THEN ' WITH GRANT OPTION' ELSE '' END
                    FROM sys.database_permissions dp
                    JOIN sys.database_principals pr ON pr.principal_id = dp.grantee_principal_id
                    -- The meaning of major_id depends on the class, so the id of a user can also be the id of a system table
                    LEFT OUTER JOIN sys.all_objects o ON (o.object_id = dp.major_id AND dp.class = 1)
                    LEFT OUTER JOIN sys.schemas s ON s.schema_id = o.schema_id
                    -- Without the column the statement of a column permission would be for the whole table
                    CROSS APPLY (SELECT CASE WHEN dp.class = 1 AND dp.minor_id > 0 THEN ' (' + QUOTENAME(COL_NAME(dp.major_id, dp.minor_id)) + ')' ELSE '' END AS sqlText) columnList
                    -- The securables that are neither the database nor an object or a schema
                    OUTER APPLY (
                        SELECT CASE securable.type WHEN 'R' THEN 'ROLE' WHEN 'A' THEN 'APPLICATION ROLE' ELSE 'USER' END AS keyword, CAST(NULL AS sysname) COLLATE DATABASE_DEFAULT AS schemaName, securable.name COLLATE DATABASE_DEFAULT AS name FROM sys.database_principals securable WHERE dp.class = 4 AND securable.principal_id = dp.major_id
                        UNION ALL
                        SELECT 'ASSEMBLY', NULL, securable.name COLLATE DATABASE_DEFAULT FROM sys.assemblies securable WHERE dp.class = 5 AND securable.assembly_id = dp.major_id
                        UNION ALL
                        SELECT 'TYPE', SCHEMA_NAME(securable.schema_id) COLLATE DATABASE_DEFAULT, securable.name COLLATE DATABASE_DEFAULT FROM sys.types securable WHERE dp.class = 6 AND securable.user_type_id = dp.major_id
                        UNION ALL
                        SELECT 'XML SCHEMA COLLECTION', SCHEMA_NAME(securable.schema_id) COLLATE DATABASE_DEFAULT, securable.name COLLATE DATABASE_DEFAULT FROM sys.xml_schema_collections securable WHERE dp.class = 10 AND securable.xml_collection_id = dp.major_id
                        UNION ALL
                        SELECT 'MESSAGE TYPE', NULL, securable.name COLLATE DATABASE_DEFAULT FROM sys.service_message_types securable WHERE dp.class = 15 AND securable.message_type_id = dp.major_id
                        UNION ALL
                        SELECT 'CONTRACT', NULL, securable.name COLLATE DATABASE_DEFAULT FROM sys.service_contracts securable WHERE dp.class = 16 AND securable.service_contract_id = dp.major_id
                        UNION ALL
                        SELECT 'SERVICE', NULL, securable.name COLLATE DATABASE_DEFAULT FROM sys.services securable WHERE dp.class = 17 AND securable.service_id = dp.major_id
                        UNION ALL
                        SELECT 'REMOTE SERVICE BINDING', NULL, securable.name COLLATE DATABASE_DEFAULT FROM sys.remote_service_bindings securable WHERE dp.class = 18 AND securable.remote_service_binding_id = dp.major_id
                        UNION ALL
                        SELECT 'ROUTE', NULL, securable.name COLLATE DATABASE_DEFAULT FROM sys.routes securable WHERE dp.class = 19 AND securable.route_id = dp.major_id
                        UNION ALL
                        SELECT 'FULLTEXT CATALOG', NULL, securable.name COLLATE DATABASE_DEFAULT FROM sys.fulltext_catalogs securable WHERE dp.class = 23 AND securable.fulltext_catalog_id = dp.major_id
                        UNION ALL
                        SELECT 'SYMMETRIC KEY', NULL, securable.name COLLATE DATABASE_DEFAULT FROM sys.symmetric_keys securable WHERE dp.class = 24 AND securable.symmetric_key_id = dp.major_id
                        UNION ALL
                        SELECT 'CERTIFICATE', NULL, securable.name COLLATE DATABASE_DEFAULT FROM sys.certificates securable WHERE dp.class = 25 AND securable.certificate_id = dp.major_id
                        UNION ALL
                        SELECT 'ASYMMETRIC KEY', NULL, securable.name COLLATE DATABASE_DEFAULT FROM sys.asymmetric_keys securable WHERE dp.class = 26 AND securable.asymmetric_key_id = dp.major_id
                        UNION ALL
                        SELECT 'FULLTEXT STOPLIST', NULL, securable.name COLLATE DATABASE_DEFAULT FROM sys.fulltext_stoplists securable WHERE dp.class = 29 AND securable.stoplist_id = dp.major_id
                    ) named
                    -- A permission on the database itself needs no ON clause
                    CROSS APPLY (SELECT CASE
                        WHEN dp.class = 0 THEN ''
                        WHEN dp.class = 1 THEN ' ON ' + ISNULL(QUOTENAME(SCHEMA_NAME(o.schema_id) COLLATE DATABASE_DEFAULT) + '.','') + QUOTENAME(OBJECT_NAME(dp.major_id)) + columnList.sqlText
                        WHEN dp.class = 3 THEN ' ON Schema::' + QUOTENAME(ISNULL(SCHEMA_NAME(dp.major_id) COLLATE DATABASE_DEFAULT,''))
                        ELSE ' ON ' + named.keyword + '::' + ISNULL(QUOTENAME(named.schemaName) + '.','') + QUOTENAME(named.name)
                        END AS sqlText) onClause

                $ExcludeSystemObjectssql

                UNION ALL
                SELECT    SERVERPROPERTY('MachineName') AS ComputerName
                        , ISNULL(SERVERPROPERTY('InstanceName'), 'MSSQLSERVER') AS InstanceName
                        , SERVERPROPERTY('ServerName') AS SqlInstance
                        , [database] = DB_NAME()
                        , [PermState] = ''
                        , [PermissionName] = p.[permission_name]
                        , [SecurableType] = p.class_desc
                        , [Securable] = DB_NAME()
                        , [Grantee] = dp.name
                        , [GranteeType] = dp.type_desc
                        , [revokestatement] = ''
                        , [grantstatement] = ''
                FROM sys.database_principals AS dp
                INNER JOIN sys.fn_builtin_permissions('DATABASE') AS p ON
                    dp.[name]='db_accessadmin' AND p.[permission_name] IN ('ALTER ANY USER', 'CREATE SCHEMA')
                    OR
                    dp.[name]='db_backupoperator' AND p.[permission_name] IN ('BACKUP DATABASE', 'BACKUP LOG', 'CHECKPOINT')
                    OR
                    dp.[name] IN ('db_datareader', 'db_denydatareader') AND p.[permission_name]='SELECT'
                    OR
                    dp.[name] IN ('db_datawriter', 'db_denydatawriter') AND p.[permission_name] IN ('INSERT', 'DELETE', 'UPDATE')
                    OR
                    dp.[name]='db_ddladmin' AND
                    p.[permission_name] IN ('ALTER ANY ASSEMBLY', 'ALTER ANY ASYMMETRIC KEY',
                                            'ALTER ANY CERTIFICATE', 'ALTER ANY CONTRACT',
                                            'ALTER ANY DATABASE DDL TRIGGER', 'ALTER ANY DATABASE EVENT',
                                            'NOTIFICATION', 'ALTER ANY DATASPACE', 'ALTER ANY FULLTEXT CATALOG',
                                            'ALTER ANY MESSAGE TYPE', 'ALTER ANY REMOTE SERVICE BINDING',
                                            'ALTER ANY ROUTE', 'ALTER ANY SCHEMA', 'ALTER ANY SERVICE',
                                            'ALTER ANY SYMMETRIC KEY', 'CHECKPOINT', 'CREATE AGGREGATE',
                                            'CREATE DEFAULT', 'CREATE FUNCTION', 'CREATE PROCEDURE',
                                            'CREATE QUEUE', 'CREATE RULE', 'CREATE SYNONYM', 'CREATE TABLE',
                                            'CREATE TYPE', 'CREATE VIEW', 'CREATE XML SCHEMA COLLECTION',
                                            'REFERENCES')
                    OR
                    dp.[name]='db_owner' AND p.[permission_name]='CONTROL'
                    OR
                    dp.[name]='db_securityadmin' AND p.[permission_name] IN ('ALTER ANY APPLICATION ROLE', 'ALTER ANY ROLE', 'CREATE SCHEMA', 'VIEW DEFINITION')

                WHERE dp.[type]='R'
                    AND dp.is_fixed_role=1
                UNION ALL -- include the dbo user
                SELECT
                    [ComputerName]        = SERVERPROPERTY('MachineName')
                ,    [InstanceName]        = ISNULL(SERVERPROPERTY('InstanceName'), 'MSSQLSERVER')
                ,    [SqlInstance]        = SERVERPROPERTY('ServerName')
                ,    [database]            = DB_NAME()
                ,    [PermState]            = ''
                ,    [PermissionName]    = 'CONTROL'
                ,    [SecurableType]        = 'DATABASE'
                ,    [Securable]            = DB_NAME()
                ,    [Grantee]            = SUSER_SNAME(owner_sid)
                ,    [GranteeType]        = 'DATABASE OWNER (dbo user)'
                ,    [revokestatement]    = ''
                ,    [grantstatement]    = ''
                FROM
                    sys.databases
                WHERE
                    name = DB_NAME()
                UNION ALL -- include the users with the db_owner role
                SELECT
                    [ComputerName]        = SERVERPROPERTY('MachineName')
                ,    [InstanceName]        = ISNULL(SERVERPROPERTY('InstanceName'), 'MSSQLSERVER')
                ,    [SqlInstance]        = SERVERPROPERTY('ServerName')
                ,    [database]            = DB_NAME()
                ,    [PermState]            = ''
                ,    [PermissionName]    = 'CONTROL'
                ,    [SecurableType]        = 'DATABASE'
                ,    [Securable]            = DB_NAME()
                ,    [Grantee]            = databaseUser.name
                ,    [GranteeType]        = 'DATABASE OWNER (db_owner role)'
                ,    [revokestatement]    = ''
                ,    [grantstatement]    = ''
                FROM
                (
                    SELECT
                        member_principal_id
                    FROM
                        sys.database_role_members AS roleMembers
                    INNER JOIN
                        sys.database_principals AS roleFilter
                            ON roleMembers.role_principal_id = roleFilter.principal_id
                            AND roleFilter.name = 'db_owner'
                ) dbOwner
                INNER JOIN
                    sys.database_principals AS databaseUser
                        ON dbOwner.member_principal_id = databaseUser.principal_id
                WHERE
                    databaseUser.name <> 'dbo'
                UNION ALL -- include the schema owners
                SELECT
                    [ComputerName]        = SERVERPROPERTY('MachineName')
                ,    [InstanceName]        = ISNULL(SERVERPROPERTY('InstanceName'), 'MSSQLSERVER')
                ,    [SqlInstance]        = SERVERPROPERTY('ServerName')
                ,    [database]            = DB_NAME()
                ,    [PermState]            = ''
                ,    [PermissionName]    = 'CONTROL'
                ,    [SecurableType]        = 'SCHEMA'
                ,    [Securable]            = name
                ,    [Grantee]            = USER_NAME(principal_id)
                ,    [GranteeType]        = 'SCHEMA OWNER'
                ,    [revokestatement]    = ''
                ,    [grantstatement]    = ''
                FROM
                    sys.schemas
                WHERE
                    name NOT IN (SELECT name FROM sys.database_principals WHERE type = 'R')
                AND name NOT IN ('dbo', 'guest', 'INFORMATION_SCHEMA', 'sys')
                ;"
    }

    process {
        foreach ($instance in $SqlInstance) {
            try {
                $server = Connect-DbaInstance -SqlInstance $instance -SqlCredential $SqlCredential -MinimumVersion 9
            } catch {
                Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $instance -Continue
            }

            if ($IncludeServerLevel) {
                if ($server.IsAzure) {
                    Write-Message -Level Warning -Message "Server-level permissions are not supported on Azure SQL Database. Skipping -IncludeServerLevel."
                } else {
                    Write-Message -Level Debug -Message "T-SQL: $ServPermsql"
                    $server.Query($ServPermsql)
                }
            }

            $currentDBPermsql = if ($server.IsAzure) {
                $DBPermsql.Replace("SUSER_SNAME(owner_sid)", "(SELECT TOP 1 name FROM sys.database_principals WHERE sid = owner_sid)")
            } else {
                $DBPermsql
            }

            $dbs = $server.Databases

            if ($Database) {
                $dbs = $dbs | Where-Object Name -In $Database
            }

            if ($ExcludeDatabase) {
                $dbs = $dbs | Where-Object Name -NotIn $ExcludeDatabase
            }

            # Working through a Database object moves the connection into that database and never moves it
            # back - the query below runs there, and so does every enumeration of a database level
            # collection. The database of the caller is put back when the work is done. See #10555.
            $callerDatabase = $server.ConnectionContext.CurrentDatabase
            try {
                foreach ($db in $dbs) {
                    Write-Message -Level Verbose -Message "Processing $db on $instance."

                    if ($db.IsAccessible -eq $false) {
                        Write-Message -Level Warning -Message "The database $db is not accessible. Skipping database."
                        Continue
                    }

                    Write-Message -Level Debug -Message "T-SQL: $currentDBPermsql"
                    try {
                        $db.Query($currentDBPermsql)
                    } catch {
                        Stop-Function -Message "Failure executing against $($db.Name) on $instance" -ErrorRecord $_ -Continue
                    }
                }
            } finally {
                Restore-DatabaseContext -Server $server -Database $callerDatabase
            }
        }
    }
}