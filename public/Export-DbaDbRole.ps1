function Export-DbaDbRole {
    <#
    .SYNOPSIS
        Generates T-SQL scripts for database role definitions with their complete permission sets and schema ownership

    .DESCRIPTION
        Creates executable T-SQL scripts that fully define database roles including CREATE ROLE statements, granular object permissions, and schema ownership assignments. The output captures every permission granted to custom roles across all database securables like tables, schemas, assemblies, and certificates so you can recreate identical security configurations in other environments. This is particularly useful for migrating role-based security between development, test, and production databases, or documenting security configurations for compliance audits.

        This command is based off of John Eisbrener's post "Fully Script out a MSSQL Database Role"
        Reference:  https://dbaeyes.wordpress.com/2013/04/19/fully-script-out-a-mssql-database-role/

    .PARAMETER SqlInstance
        The target SQL Server instance or instances. SQL Server 2005 and above supported.
        Any databases in CompatibilityLevel 80 or lower will be skipped

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER InputObject
        Accepts database role objects from Get-DbaDbRole, database objects from Get-DbaDatabase, or server instances.
        Use this when you need to export roles from a filtered set of databases or specific role objects.

    .PARAMETER ScriptingOptionsObject
        Controls T-SQL script generation options using an SMO ScriptingOptions object from New-DbaScriptingOption.
        Customize output format, object naming, and scripting behavior to match your deployment requirements.

    .PARAMETER Database
        Specifies which databases to export role definitions from. Accepts wildcards for pattern matching.
        Use this when you need role scripts for specific databases rather than processing all databases on the instance.

    .PARAMETER Role
        Specifies which database roles to export. Accepts wildcards and multiple role names.
        Use this when you need scripts for specific custom roles rather than all roles in the database.

    .PARAMETER ExcludeRole
        Excludes specific database roles from the export operation. Accepts wildcards and multiple role names.
        Useful when you want most roles except certain application-specific or sensitive roles.

    .PARAMETER ExcludeFixedRole
        Excludes built-in SQL Server fixed database roles like db_datareader, db_datawriter, and db_owner.
        Use this when you only want to export custom application roles and not the standard SQL Server roles.

    .PARAMETER IncludeRoleMember
        Includes ALTER ROLE statements to add existing members back to the roles.
        Use this when you need to recreate both the role definitions and their current membership assignments.

    .PARAMETER Path
        Specifies the output directory for generated SQL script files. Defaults to the configured DbatoolsExport path.
        Each database gets its own script file named with the instance and database name for organization.

    .PARAMETER FilePath
        Specifies the exact file path for the output script. Auto-generates filename based on instance and database if not provided.
        Only use this when processing a single database, as multiple databases would overwrite the same file.

    .PARAMETER Passthru
        Outputs the T-SQL script to the console instead of writing to files.
        Use this to review the generated scripts before saving them or to pipe output to other commands.

    .PARAMETER BatchSeparator
        Sets the batch separator between T-SQL statements in the output script. Defaults to "GO" from configuration.
        Change this when deploying to tools that require different batch separators or set to null to remove separators entirely.

    .PARAMETER NoClobber
        Prevents overwriting existing files at the target location. The operation will fail if files already exist.
        Use this as a safety measure when you want to avoid accidentally replacing existing role scripts.

    .PARAMETER Append
        Adds the generated T-SQL scripts to the end of existing files rather than overwriting them.
        Use this to combine role scripts from multiple operations into a single deployment file.

    .PARAMETER NoPrefix
        Removes the header comment block that includes creation timestamp, user, and source information.
        Use this when you need clean T-SQL scripts without metadata comments for automated deployments.

    .PARAMETER Encoding
        Sets the character encoding for output files. Defaults to UTF8 for broad compatibility.
        Change to Unicode when working with international character sets in role names or comments.


    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Export, Role
        Author: Patrick Flynn (@sqllensman)

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Export-DbaDbRole

    .OUTPUTS
        System.String (when -Passthru is specified or no -Path/-FilePath is provided)

        Returns the generated T-SQL script as a string containing all role definitions, permission statements, and optionally role membership commands.

        System.IO.FileInfo (when -Path or -FilePath is specified)

        Returns file information objects for each created script file. Multiple databases result in multiple FileInfo objects.

    .EXAMPLE
        PS C:\> Export-DbaDbRole -SqlInstance sql2005 -Path C:\temp

        Exports all the Database Roles for SQL Server "sql2005" and writes them to the file "C:\temp\sql2005-logins.sql"

    .EXAMPLE
        PS C:\> Export-DbaDbRole -SqlInstance sqlserver2014a -ExcludeRole realcajun -SqlCredential $scred -Path C:\temp\roles.sql -Append

        Authenticates to sqlserver2014a using SQL Authentication. Exports all roles except for realcajun to C:\temp\roles.sql, and appends to the file if it exists. If not, the file will be created.

    .EXAMPLE
        PS C:\> Export-DbaDbRole -SqlInstance sqlserver2014a -Role realcajun,netnerds -Path C:\temp\roles.sql

        Exports ONLY roles netnerds and realcajun FROM sqlserver2014a to the file C:\temp\roles.sql

    .EXAMPLE
        PS C:\> Export-DbaDbRole -SqlInstance sqlserver2014a -Role realcajun,netnerds -Database HR, Accounting

        Exports ONLY roles netnerds and realcajun FROM sqlserver2014a with the permissions on databases HR and Accounting

    .EXAMPLE
        PS C:\> Get-DbaDatabase -SqlInstance sqlserver2014a -Database HR, Accounting | Export-DbaDbRole

        Exports ONLY roles FROM sqlserver2014a with permissions on databases HR and Accounting

    .EXAMPLE
        PS C:\> Set-DbatoolsConfig -FullName formatting.batchseparator -Value $null
        PS C:\> Export-DbaDbRole -SqlInstance sqlserver2008 -Role realcajun,netnerds -Path C:\temp\roles.sql

        Sets the BatchSeparator configuration to null, removing the default "GO" value.
        Exports ONLY roles netnerds and realcajun FROM sqlserver2008 server, to the C:\temp\roles.sql file, without the "GO" batch separator.

    .EXAMPLE
        PS C:\> Export-DbaDbRole -SqlInstance sqlserver2008 -Role realcajun,netnerds -Path C:\temp\roles.sql -BatchSeparator $null

        Exports ONLY roles netnerds and realcajun FROM sqlserver2008 server, to the C:\temp\roles.sql file, without the "GO" batch separator.

    .EXAMPLE
        PS C:\> Get-DbaDatabase -SqlInstance sqlserver2008 | Export-DbaDbRole -Role realcajun

        Exports role realcajun for all databases on sqlserver2008

    .EXAMPLE
        PS C:\> Get-DbaDbRole -SqlInstance sqlserver2008 -ExcludeFixedRole | Export-DbaDbRole

        Exports all roles from all databases on sqlserver2008, excludes all roles marked as as FixedRole

    #>
    [CmdletBinding()]
    param (
        [parameter()]
        [DbaInstanceParameter[]]$SqlInstance,
        [PSCredential]$SqlCredential,
        [Parameter(ValueFromPipeline)]
        [object[]]$InputObject,
        [Microsoft.SqlServer.Management.Smo.ScriptingOptions]$ScriptingOptionsObject,
        [object[]]$Database,
        [object[]]$Role,
        [object[]]$ExcludeRole,
        [switch]$ExcludeFixedRole,
        [switch]$IncludeRoleMember,
        [string]$Path = (Get-DbatoolsConfigValue -FullName 'Path.DbatoolsExport'),
        [Alias("OutFile", "FileName")]
        [string]$FilePath,
        [switch]$Passthru,
        [string]$BatchSeparator = (Get-DbatoolsConfigValue -FullName 'Formatting.BatchSeparator'),
        [switch]$NoClobber,
        [switch]$Append,
        [switch]$NoPrefix,
        [ValidateSet('ASCII', 'BigEndianUnicode', 'Byte', 'String', 'Unicode', 'UTF7', 'UTF8', 'Unknown')]
        [string]$Encoding = 'UTF8',
        [switch]$EnableException
    )
    begin {
        $null = Test-ExportDirectory -Path $Path
        $outsql = @()
        $outputFileArray = @()
        $roleCollection = New-Object System.Collections.ArrayList
        if ($IsLinux -or $IsMacOs) {
            $executingUser = $env:USER
        } else {
            $executingUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        }
        $commandName = $MyInvocation.MyCommand.Name

        $roleSQL = "SELECT
                        N'/*RoleName*/' AS RoleName,
                        CASE dp.state
                            WHEN 'D' THEN 'DENY'
                            WHEN 'G' THEN 'GRANT'
                            WHEN 'R' THEN 'REVOKE'
                            WHEN 'W' THEN 'GRANT'
                        END AS GrantState,
                        dp.permission_name AS Permission,
                        CASE dp.class
                            WHEN 0 THEN ''
                            WHEN 1 THEN --table or column subset on the table
                                CASE WHEN dp.major_id < 0 THEN COALESCE('[sys].' + QUOTENAME(OBJECT_NAME(dp.major_id)), '')
                                    ELSE (SELECT QUOTENAME(SCHEMA_NAME(schema_id)) + '.' + QUOTENAME(name) FROM sys.objects WHERE object_id = dp.major_id)
                                END + -- optionally concatenate column names
                                    CASE WHEN MAX(dp.minor_id) > 0 THEN ' ('
                                        + STUFF((SELECT ', ' + QUOTENAME(name) FROM sys.columns
                                                WHERE object_id = dp.major_id
                                                AND column_id IN (SELECT minor_id FROM sys.database_permissions WHERE class = dp.class AND major_id = dp.major_id AND permission_name = dp.permission_name AND state = dp.state AND USER_NAME(grantee_principal_id) = N'/*RoleName*/')
                                        FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, '') + ')'
                                        ELSE ''
                                    END
                            WHEN 3 THEN 'SCHEMA::' + QUOTENAME(SCHEMA_NAME(dp.major_id))
                            WHEN 4 THEN (SELECT RIGHT(type_desc, 4) + '::' + QUOTENAME(name) FROM sys.database_principals WHERE principal_id = dp.major_id)
                            WHEN 5 THEN 'ASSEMBLY::' + (SELECT QUOTENAME(name) FROM sys.assemblies WHERE assembly_id = dp.major_id)
                            WHEN 6 THEN 'TYPE::' + (SELECT QUOTENAME(SCHEMA_NAME(schema_id)) + '.' + QUOTENAME(name) FROM sys.types WHERE user_type_id = dp.major_id)
                            WHEN 10 THEN 'XML SCHEMA COLLECTION::' + (SELECT QUOTENAME(SCHEMA_NAME(schema_id)) + '.' + QUOTENAME(name) FROM sys.xml_schema_collections WHERE xml_collection_id = dp.major_id)
                            WHEN 15 THEN 'MESSAGE TYPE::' + (SELECT QUOTENAME(name) FROM sys.service_message_types WHERE message_type_id = dp.major_id)
                            WHEN 16 THEN 'CONTRACT::' + (SELECT QUOTENAME(name) FROM sys.service_contracts WHERE service_contract_id = dp.major_id)
                            WHEN 17 THEN 'SERVICE::' + (SELECT QUOTENAME(name) FROM sys.services WHERE service_id = dp.major_id)
                            WHEN 18 THEN 'REMOTE SERVICE BINDING::' + (SELECT QUOTENAME(name) FROM sys.remote_service_bindings WHERE remote_service_binding_id = dp.major_id)
                            WHEN 19 THEN 'ROUTE::' + (SELECT QUOTENAME(name) FROM sys.routes WHERE route_id = dp.major_id)
                            WHEN 23 THEN 'FULLTEXT CATALOG::' + (SELECT QUOTENAME(name) FROM sys.fulltext_catalogs WHERE fulltext_catalog_id = dp.major_id)
                            WHEN 24 THEN 'SYMMETRIC KEY::' + (SELECT QUOTENAME(name) FROM sys.symmetric_keys WHERE symmetric_key_id = dp.major_id)
                            WHEN 25 THEN 'CERTIFICATE::' + (SELECT QUOTENAME(name) FROM sys.certificates WHERE certificate_id = dp.major_id)
                            WHEN 26 THEN 'ASYMMETRIC KEY::' + (SELECT QUOTENAME(name) FROM sys.asymmetric_keys WHERE asymmetric_key_id = dp.major_id)
                        END COLLATE DATABASE_DEFAULT AS Type,
                        CASE dp.state WHEN 'W' THEN ' WITH GRANT OPTION' ELSE '' END AS GrantType
                    FROM sys.database_permissions dp
                    WHERE USER_NAME(dp.grantee_principal_id) = N'/*RoleName*/'
                    GROUP BY dp.state, dp.major_id, dp.permission_name, dp.class
                    UNION ALL
                    SELECT
                        N'/*RoleName*/' AS RoleName,
                        'ALTER' AS GrantState,
                        'AUTHORIZATION' AS permission_name,
                        'SCHEMA::' + QUOTENAME(s.[name]) AS Type,
                        '' AS GrantType
                    FROM sys.schemas s
                    JOIN sys.sysusers u ON s.principal_id = u.[uid]
                    WHERE u.[name] = N'/*RoleName*/'"

        $userSQL = "SELECT roles.name AS RoleName, users.name AS Member
                    FROM sys.database_principals users
                    INNER JOIN sys.database_role_members link
                        ON link.member_principal_id = users.principal_id
                    INNER JOIN sys.database_principals roles
                        ON roles.principal_id = link.role_principal_id
                    WHERE roles.name = N'/*RoleName*/'
                    AND users.name != N'dbo'"

        if (Test-Bound -Not -ParameterName ScriptingOptionsObject) {
            $ScriptingOptionsObject = New-DbaScriptingOption
            $ScriptingOptionsObject.AllowSystemObjects = $false
            $ScriptingOptionsObject.IncludeDatabaseRoleMemberships = $true
            $ScriptingOptionsObject.ContinueScriptingOnError = $false
            $ScriptingOptionsObject.IncludeDatabaseContext = $true
            $ScriptingOptionsObject.IncludeIfNotExists = $false
        }

        if ($ScriptingOptionsObject.NoCommandTerminator) {
            $commandTerminator = ''
        } else {
            $commandTerminator = ';'
        }
        $outsql = @()
    }
    process {
        if (Test-FunctionInterrupt) {
            return
        }

        if (-not $InputObject -and -not $SqlInstance) {
            Stop-Function -Message "You must pipe in a role, database, or server or specify a SqlInstance"
            return
        }

        if ($SqlInstance) {
            $InputObject = $SqlInstance
        }

        foreach ($input in $InputObject) {
            $inputType = $input.GetType().FullName
            switch ($inputType) {
                'Dataplat.Dbatools.Parameter.DbaInstanceParameter' {
                    Write-Message -Level Verbose -Message "Processing DbaInstanceParameter through InputObject"
                    $databaseRoles = Get-DbaDbRole -SqlInstance $input -SqlCredential $SqlCredential -Database $Database -ExcludeDatabase $ExcludeDatabase -Role $Role -ExcludeRole $ExcludeRole -ExcludeFixedRole:$ExcludeFixedRole
                }
                'Microsoft.SqlServer.Management.Smo.Server' {
                    Write-Message -Level Verbose -Message "Processing Server through InputObject"
                    $databaseRoles = Get-DbaDbRole -SqlInstance $input -SqlCredential $SqlCredential -Database $Database -ExcludeDatabase $ExcludeDatabase -Role $Role -ExcludeRole $ExcludeRole -ExcludeFixedRole:$ExcludeFixedRole
                }
                'Microsoft.SqlServer.Management.Smo.Database' {
                    Write-Message -Level Verbose -Message "Processing Database through InputObject"
                    $databaseRoles = $input | Get-DbaDbRole -ExcludeDatabase $ExcludeDatabase -Role $Role -ExcludeRole $ExcludeRole -ExcludeFixedRole:$ExcludeFixedRole
                }
                'Microsoft.SqlServer.Management.Smo.DatabaseRole' {
                    Write-Message -Level Verbose -Message "Processing DatabaseRole through InputObject"
                    $databaseRoles = $input
                }
                default {
                    Stop-Function -Message "InputObject is not a server, database, or login."
                    return
                }
            }
            foreach ($dbRole in $databaseRoles) {
                try {
                    $server = $dbRole.Parent.Parent
                    $db = $dbRole.Parent
                    if ($server.VersionMajor -lt 9) {
                        Stop-Function -Message "SQL Server version 9 or higher required - $server not supported." -Continue
                    }
                    $dbCompatibilityLevel = [int]($db.CompatibilityLevel.ToString().Replace('Version', ''))
                    if ($dbCompatibilityLevel -lt 90) {
                        Stop-Function -Message "$db has a compatibility level lower than Version90 and will be skipped." -Target $db -Continue
                    }

                    $outsql += $dbRole.Script($ScriptingOptionsObject)

                    $escapedRoleName = $dbRole.Name.Replace("'", "''")
                    $query = $roleSQL.Replace("/*RoleName*/", $escapedRoleName)
                    $rolePermissions = $($dbRole.Parent).Query($query)

                    foreach ($rolePermission in $rolePermissions) {
                        $script = $rolePermission.GrantState + " " + $rolePermission.Permission
                        if ($rolePermission.Type) {
                            $script += " ON " + $rolePermission.Type
                        }
                        if ($rolePermission.RoleName) {
                            $script += " TO [" + $rolePermission.RoleName.Replace("]", "]]") + "]"
                        }
                        if ($rolePermission.GrantType) {
                            $script += " WITH GRANT OPTION" + $commandTerminator
                        } else {
                            $script += $commandTerminator
                        }
                        $outsql += "$script"
                    }

                    if ($IncludeRoleMember) {
                        $query = $userSQL.Replace("/*RoleName*/", $escapedRoleName)
                        $roleUsers = $($dbRole.Parent).Query($query)

                        foreach ($roleUser in $roleUsers) {
                            if ($server.VersionMajor -lt 11) {
                                $escapedMember = $roleUser.Member.Replace("'", "''")
                                $script = "EXEC sys.sp_addrolemember @rolename=N'$escapedRoleName', @membername=N'$escapedMember'"
                            } else {
                                $script = "ALTER ROLE [" + $roleUser.RoleName.Replace("]", "]]") + "] ADD MEMBER [" + $roleUser.Member.Replace("]", "]]") + "]" + $commandTerminator
                            }
                            $outsql += "$script"
                        }
                    }
                    $roleObject = [PSCustomObject]@{
                        Name     = $dbRole.Name
                        Instance = $dbRole.SqlInstance
                        Database = $dbRole.Database
                        Sql      = $outsql
                    }
                    $roleCollection.Add($roleObject) | Out-Null
                    $outsql = @()
                } catch {
                    $outsql = @()
                    Stop-Function -Message "Error occurred processing role $dbRole" -Category ConnectionError -ErrorRecord $_ -Target $server -Continue
                }
            }
        }
    }
    end {
        if (Test-FunctionInterrupt) { return }

        $eol = [System.Environment]::NewLine

        $timeNow = $(Get-Date -Format (Get-DbatoolsConfigValue -FullName 'Formatting.DateTime'))
        foreach ($dbRole in $roleCollection) {
            $instanceName = $dbRole.Instance
            $databaseName = $dbRole.Database

            $outputFileName = $instanceName.Replace('\', '$') + '-' + $databaseName.Replace('\', '$')

            if ($NoPrefix) {
                $prefix = $null
            } else {
                $prefix = "/*$eol`tCreated by $executingUser using dbatools $commandName for objects on $instanceName.$databaseName at $timeNow$eol`tSee https://dbatools.io/$commandName for more information$eol*/"
            }

            if ($BatchSeparator) {
                $sql = $dbRole.SQL -join "$eol$BatchSeparator$eol"
                #add the final GO
                $sql += "$eol$BatchSeparator"
            } else {
                $sql = $dbRole.SQL
            }

            if ($Passthru) {
                if ($null -ne $prefix) {
                    $sql = "$prefix$eol$sql"
                }
                $sql
            } elseif ($Path -Or $FilePath) {
                if ($outputFileArray -notcontains $outputFileName) {
                    $scriptPath = Get-ExportFilePath -Path $PSBoundParameters.Path -FilePath $PSBoundParameters.FilePath -Type sql -ServerName $outputFileName
                    Write-Message -Level Verbose -Message "New File $scriptPath"
                    if ($null -ne $prefix) {
                        $sql = "$prefix$eol$sql"
                    }
                    $sql | Out-File -Encoding $Encoding -LiteralPath $scriptPath -Append:$Append -NoClobber:$NoClobber
                    $outputFileArray += $outputFileName
                    Get-ChildItem $scriptPath
                } else {
                    Write-Message -Level Verbose -Message "Adding to $scriptPath"
                    $sql | Out-File -Encoding $Encoding -LiteralPath $scriptPath -Append
                }
            } else {
                $sql
            }
        }
    }
}