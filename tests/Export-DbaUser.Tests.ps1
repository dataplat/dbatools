#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Export-DbaUser",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "SqlInstance",
                "InputObject",
                "SqlCredential",
                "Database",
                "ExcludeDatabase",
                "User",
                "DestinationVersion",
                "Path",
                "FilePath",
                "Encoding",
                "NoClobber",
                "Append",
                "Passthru",
                "Template",
                "EnableException",
                "ScriptingOptionsObject",
                "ExcludeGoBatchSeparator"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    InModuleScope dbatools {
        Context "Schema ownership compatibility" {
            BeforeEach {
                function Write-Message { }
                function Write-ProgressHelper { }
                function Test-ExportDirectory { }
                function Test-FunctionInterrupt { $false }

                Mock Get-ExportFilePath { "C:\temp\mock-export.sql" }
                Mock Stop-Function { }

                $mockServerBase = New-Object Microsoft.SqlServer.Management.Smo.Server
                $mockServer = New-MockObject -InputObject $mockServerBase -Properties @{
                    Name         = "mockserver"
                    VersionMajor = 16
                }

                $mockServiceBroker = [PSCustomObject]@{
                    MessageTypes     = @()
                    Routes           = @()
                    ServiceContracts = @()
                    Services         = @()
                }

                $mockUser = [PSCustomObject]@{
                    Name           = "app_user"
                    IsSystemObject = $false
                    Login          = "app_login"
                }
                $mockUser | Add-Member -Force -MemberType ScriptMethod -Name Script -Value {
                    param($ScriptingOptionsObject)
                    @("CREATE USER [app_user] FOR LOGIN [app_login]")
                }

                $mockSchema = [PSCustomObject]@{
                    Name  = "app_schema"
                    Owner = "app_user"
                }

                $mockDatabaseBase = New-Object Microsoft.SqlServer.Management.Smo.Database
                $mockDatabaseBase.Name = "appdb"
                $mockDatabase = New-MockObject -InputObject $mockDatabaseBase -Properties @{
                    Parent                = $mockServer
                    CompatibilityLevel    = "Version160"
                    Users                 = @($mockUser)
                    Roles                 = @()
                    Schemas               = @($mockSchema)
                    ApplicationRoles      = @()
                    Assemblies            = @()
                    Certificates          = @()
                    DatabaseRoles         = @()
                    FullTextCatalogs      = @()
                    FullTextStopLists     = @()
                    SearchPropertyLists   = @()
                    RemoteServiceBindings = @()
                    AsymmetricKeys        = @()
                    SymmetricKeys         = @()
                    XmlSchemaCollections  = @()
                    ServiceBroker         = $mockServiceBroker
                } -Methods @{
                    EnumDatabasePermissions = { @() }
                    EnumObjectPermissions   = {
                        param($UserName)
                        @()
                    }
                }

                Mock Get-DbaDatabase { $mockDatabase }
            }

            It "Stops instead of emitting invalid schema ownership for SQL Server 2000 destinations" {
                $results = Export-DbaUser -SqlInstance "mockserver" -Database "appdb" -User "app_user" -DestinationVersion SQLServer2000 -Passthru

                $results | Should -Not -Match "ALTER AUTHORIZATION ON SCHEMA::"
                Should -Invoke Stop-Function -Times 1 -Exactly -ParameterFilter {
                    $Message -like "*does not exist on the destination version (SQLServer2000)*" -and
                    $Continue
                }
            }
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # For all the backups that we want to clean up after the test, we create a directory that we can delete at the end.
        # Other files can be written there as well, maybe we change the name of that variable later. But for now we focus on backups.
        $backupPath = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
        $null = New-Item -Path $backupPath -ItemType Directory

        # Explain what needs to be set up for the test:
        # To test user export, we need a database with users, logins, roles, and permissions.
        # For testing role dependencies, we need multiple users and roles with complex relationships.

        # Set variables. They are available in all the It blocks.
        $dbname = "dbatoolsci_exportdbauser"
        $login = "dbatoolsci_exportdbauser_login"
        $login2 = "dbatoolsci_exportdbauser_login2"
        $user = "dbatoolsci_exportdbauser_user"
        $user2 = "dbatoolsci_exportdbauser_user2"
        $table = "dbatoolsci_exportdbauser_table"
        $role = "dbatoolsci_exportdbauser_role"
        $schema = "dbatoolsci_exportdbauser_schema"

        $outputPath = "$($TestConfig.Temp)\Dbatoolsci_user_CustomFolder"
        $outputFile = "$($TestConfig.Temp)\Dbatoolsci_user_CustomFile.sql"
        $outputFile2 = "$($TestConfig.Temp)\Dbatoolsci_user_CustomFile2.sql"

        # For Dependencies elimination test
        $login01 = "dbatoolsci_exportdbauser_login01"
        $login02 = "dbatoolsci_exportdbauser_login02"
        $user01 = "dbatoolsci_exportdbauser_user01"
        $user02 = "dbatoolsci_exportdbauser_user02"
        $role01 = "dbatoolsci_exportdbauser_role01"
        $role02 = "dbatoolsci_exportdbauser_role02"
        $role03 = "dbatoolsci_exportdbauser_role03"

        # Create the objects.
        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $null = $server.Query("CREATE DATABASE [$dbname]")

        $securePassword = $(ConvertTo-SecureString -String "GoodPass1234!" -AsPlainText -Force)
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login -Password $securePassword
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login2 -Password $securePassword
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login01 -Password $securePassword
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login02 -Password $securePassword

        $db = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbname
        $null = $db.Query("CREATE USER [$user] FOR LOGIN [$login]")
        $null = $db.Query("CREATE USER [$user2] FOR LOGIN [$login2]")
        $null = $db.Query("CREATE USER [$user01] FOR LOGIN [$login01]")
        $null = $db.Query("CREATE USER [$user02] FOR LOGIN [$login02]")
        $null = $db.Query("CREATE ROLE [$role]")
        $null = $db.Query("CREATE ROLE [$role01]")
        $null = $db.Query("CREATE ROLE [$role02]")
        $null = $db.Query("CREATE ROLE [$role03]")

        $null = $db.Query("CREATE TABLE $table (C1 INT);")
        $null = $db.Query("GRANT SELECT ON OBJECT::$table TO [$user];")
        $null = $db.Query("EXEC sp_addrolemember '$role', '$user';")
        $null = $db.Query("CREATE SCHEMA [$schema] AUTHORIZATION [$user];")
        $null = $db.Query("EXEC sp_addrolemember '$role01', '$user01';")
        $null = $db.Query("EXEC sp_addrolemember '$role02', '$user01';")
        $null = $db.Query("EXEC sp_addrolemember '$role02', '$user02';")
        $null = $db.Query("EXEC sp_addrolemember '$role03', '$user02';")
        $null = $db.Query("GRANT SELECT ON OBJECT::$table TO [$user2];")

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created object.
        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbname
        $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login, $login2, $login01, $login02

        # Remove the backup directory.
        Remove-Item -Path $backupPath -Recurse
        Remove-Item -Path $outputPath -Recurse -ErrorAction SilentlyContinue
        Remove-Item -Path $outputFile -ErrorAction SilentlyContinue
        Remove-Item -Path $outputFile2 -ErrorAction SilentlyContinue

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Check if output file was created" {
        BeforeAll {
            $null = Export-DbaUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -User $user -FilePath $outputFile
        }

        It "Exports results to one sql file" {
            @(Get-ChildItem $outputFile).Count | Should -BeExactly 1
        }

        It "Exported file is bigger than 0" {
            (Get-ChildItem $outputFile).Length | Should -BeGreaterThan 0
        }
    }

    Context "Respects options specified in the ScriptingOptionsObject parameter" {
        It "Excludes database context" {
            $scriptingOptions = New-DbaScriptingOption
            $scriptingOptions.IncludeDatabaseContext = $false
            $null = Export-DbaUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -ScriptingOptionsObject $scriptingOptions -FilePath $outputFile2
            $results = Get-Content -Path $outputFile2 -Raw
            $results | Should -Not -Match ([regex]::Escape("USE [$dbname]"))
            Remove-Item -Path $outputFile2 -ErrorAction SilentlyContinue
        }

        It "Includes database context" {
            $scriptingOptions = New-DbaScriptingOption
            $scriptingOptions.IncludeDatabaseContext = $true
            $null = Export-DbaUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -ScriptingOptionsObject $scriptingOptions -FilePath $outputFile2
            $results = Get-Content -Path $outputFile2 -Raw
            $results | Should -Match ([regex]::Escape("USE [$dbname]"))
            Remove-Item -Path $outputFile2 -ErrorAction SilentlyContinue
        }

        It "Defaults to include database context" {
            $null = Export-DbaUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -FilePath $outputFile2
            $results = Get-Content -Path $outputFile2 -Raw
            $results | Should -Match ([regex]::Escape("USE [$dbname]"))
            Remove-Item -Path $outputFile2 -ErrorAction SilentlyContinue
        }

        It "Exports as template" {
            $results = Export-DbaUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -User $user -Template -DestinationVersion SQLServer2016 -WarningAction SilentlyContinue -Passthru
            $results | Should -BeLike "*CREATE USER ``[{templateUser}``] FOR LOGIN ``[{templateLogin}``]*"
            $results | Should -BeLike "*GRANT SELECT ON OBJECT::``[dbo``].``[$table``] TO ``[{templateUser}``]*"
            $results | Should -BeLike "*ALTER ROLE ``[$role``] ADD MEMBER ``[{templateUser}``]*"
        }
    }

    Context "Check if one output file per user was created" {
        BeforeAll {
            $null = Export-DbaUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Path $outputPath
            $exportedFiles = @(Get-ChildItem $outputPath)
            $userCount = @(Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname | Where-Object { $PSItem.Name -notin @("dbo", "guest", "sys", "INFORMATION_SCHEMA") }).Count
        }

        It "Exports files to the path" {
            $exportedFiles.Count | Should -BeExactly $userCount
        }

        It "Exported file name contains username '$user'" {
            $exportedFiles | Where-Object Name -like ("*" + $user + "*") | Should -Not -BeNullOrEmpty
        }

        It "Exported file name contains username '$user2'" {
            $exportedFiles | Where-Object Name -like ("*" + $user2 + "*") | Should -Not -BeNullOrEmpty
        }
    }

    Context "Check if the output scripts were self-contained" {
        It "Contains the CREATE ROLE and ALTER ROLE statements for its own roles" {
            # Clean up the output folder
            Remove-Item -Path $outputPath -Recurse -ErrorAction SilentlyContinue
            $null = Export-DbaUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Path $outputPath
            Get-ChildItem $outputPath | Where-Object Name -like ("*" + $user01 + "*") | ForEach-Object {
                $content = Get-Content -Path $PSItem.FullName -Raw
                $content | Should -BeLike "*CREATE ROLE [[]$role01]*"
                $content | Should -BeLike "*CREATE ROLE [[]$role02]*"
                $content | Should -Not -BeLike "*CREATE ROLE [[]$role03]*"

                $content | Should -BeLike "*ALTER ROLE [[]$role01] ADD MEMBER [[]$user01]*"
                $content | Should -BeLike "*ALTER ROLE [[]$role02] ADD MEMBER [[]$user01]*"
                $content | Should -Not -BeLike "*ALTER ROLE [[]$role03]*"
            }

            Get-ChildItem $outputPath | Where-Object Name -like ("*" + $user02 + "*") | ForEach-Object {
                $content = Get-Content -Path $PSItem.FullName -Raw
                $content | Should -BeLike "*CREATE ROLE [[]$role02]*"
                $content | Should -BeLike "*CREATE ROLE [[]$role03]*"
                $content | Should -Not -BeLike "*CREATE ROLE [[]$role01]*"

                $content | Should -BeLike "*ALTER ROLE [[]$role02] ADD MEMBER [[]$user02]*"
                $content | Should -BeLike "*ALTER ROLE [[]$role03] ADD MEMBER [[]$user02]*"
                $content | Should -Not -BeLike "*ALTER ROLE [[]$role01]*"
            }
        }
    }

    Context "Schema ownership" {
        It "Exports schema ownership for users that own schemas" {
            $results = Export-DbaUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -User $user -Passthru
            $results | Should -BeLike "*ALTER AUTHORIZATION ON SCHEMA::[[]$schema] TO [[]$user]*"
        }

        It "Exports schema ownership with template placeholders" {
            $results = Export-DbaUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -User $user -Template -Passthru
            $results | Should -BeLike "*ALTER AUTHORIZATION ON SCHEMA::[[]$schema] TO [[]``{templateUser``}]*"
        }

        It "Warns when schema ownership cannot be scripted to SQL Server 2000" {
            $WarnVar = $null
            $results = Export-DbaUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -User $user -DestinationVersion SQLServer2000 -Passthru -WarningVariable WarnVar -WarningAction SilentlyContinue
            $results | Should -Not -Match "ALTER AUTHORIZATION ON SCHEMA::"
            $WarnVar | Should -Match "does not exist on the destination version"
        }
    }

    Context "When the pipeline ends at the script" {
        BeforeAll {
            # The command runs in a runspace of its own, created by the PowerShell API without a host. There
            # Write-Progress puts every record into Streams.Progress, so a bar that was never completed shows
            # as an Id whose last record is not a completed one. Select-Object -First 1 stops the command at
            # the script of the user. The runspace imports the manifest: an import of the psm1 without a
            # command line skips the type data.
            $splatFirstUser = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbname
                User        = $user
                Passthru    = $true
            }
            if ($TestConfig.SqlCred) {
                $splatFirstUser.SqlCredential = $TestConfig.SqlCred
            }
            $exportRunspace = [runspacefactory]::CreateRunspace()
            $exportRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $exportRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $exportShell = [powershell]::Create()
            $exportShell.Runspace = $exportRunspace
            $firstUserScript = $exportShell.AddCommand("Export-DbaUser").AddParameters($splatFirstUser).AddCommand("Select-Object").AddParameter("First", 1).Invoke()
            $exportRecords = @($exportShell.Streams.Progress)
            $exportShell.Dispose()
            $exportRunspace.Dispose()
        }

        It "Returns the script of the user" {
            "$firstUserScript" | Should -Match "CREATE USER"
        }

        It "Completes its progress bar" {
            # An Id stays on screen when its last record is not a completed one. Windows PowerShell completes its
            # own bar for loading modules with Id 0 as well, so a completed record somewhere is not enough.
            $openIds = $exportRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $exportRecords | Where-Object Activity -eq "Exporting from $dbname" | Should -Not -BeNullOrEmpty
            $openIds | Should -BeNullOrEmpty
        }
    }

    Context "Names with an apostrophe and a closing bracket" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Every name has an apostrophe and a closing bracket, so that every identifier the command writes itself is
            # tested. The permission on the table is granted by another user, so that the AS clause has such a name as well.
            # The XML schema collection is not in dbo, so that its grant needs the name of its schema.
            $quoteRandom = Get-Random
            $quoteDb = "dbatoolsci_db'x]$quoteRandom"
            $quoteLogin = "dbatoolsci_login'x]$quoteRandom"
            $quoteUser = "dbatoolsci_user'x]$quoteRandom"
            $quoteGrantor = "dbatoolsci_grantor'x]$quoteRandom"
            $quoteRole = "dbatoolsci_role'x]$quoteRandom"
            $quoteOwnedSchema = "dbatoolsci_owned'x]$quoteRandom"
            $quoteSchema = "dbatoolsci_schema'x]$quoteRandom"
            $quoteTable = "dbatoolsci_table'x]$quoteRandom"
            $quoteColumn = "dbatoolsci_column'x]"
            $quoteXmlSchemaCollection = "dbatoolsci_xsc'x]$quoteRandom"

            $quoteDbIdentifier = "[" + $quoteDb.Replace("]", "]]") + "]"
            $quoteLoginIdentifier = "[" + $quoteLogin.Replace("]", "]]") + "]"
            $quoteUserIdentifier = "[" + $quoteUser.Replace("]", "]]") + "]"
            $quoteGrantorIdentifier = "[" + $quoteGrantor.Replace("]", "]]") + "]"
            $quoteRoleIdentifier = "[" + $quoteRole.Replace("]", "]]") + "]"
            $quoteOwnedSchemaIdentifier = "[" + $quoteOwnedSchema.Replace("]", "]]") + "]"
            $quoteSchemaIdentifier = "[" + $quoteSchema.Replace("]", "]]") + "]"
            $quoteTableIdentifier = $quoteSchemaIdentifier + ".[" + $quoteTable.Replace("]", "]]") + "]"
            $quoteColumnIdentifier = "[" + $quoteColumn.Replace("]", "]]") + "]"
            $quoteXmlSchemaCollectionIdentifier = $quoteSchemaIdentifier + ".[" + $quoteXmlSchemaCollection.Replace("]", "]]") + "]"

            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "CREATE DATABASE $quoteDbIdentifier; CREATE LOGIN $quoteLoginIdentifier WITH PASSWORD = N'GoodPass1234!';"

            $databaseSetupQuery = @"
CREATE USER $quoteUserIdentifier FOR LOGIN $quoteLoginIdentifier;
CREATE USER $quoteGrantorIdentifier WITHOUT LOGIN;
CREATE ROLE $quoteRoleIdentifier;
ALTER ROLE $quoteRoleIdentifier ADD MEMBER $quoteUserIdentifier;
GO
CREATE SCHEMA $quoteOwnedSchemaIdentifier AUTHORIZATION $quoteUserIdentifier;
GO
CREATE SCHEMA $quoteSchemaIdentifier;
GO
CREATE TABLE $quoteTableIdentifier ($quoteColumnIdentifier INT);
GRANT CREATE TABLE TO $quoteUserIdentifier;
GRANT VIEW DEFINITION ON ROLE::$quoteRoleIdentifier TO $quoteUserIdentifier;
GRANT EXECUTE ON SCHEMA::$quoteSchemaIdentifier TO $quoteUserIdentifier;
GRANT UPDATE ($quoteColumnIdentifier) ON OBJECT::$quoteTableIdentifier TO $quoteUserIdentifier;
GRANT SELECT ON OBJECT::$quoteTableIdentifier TO $quoteGrantorIdentifier WITH GRANT OPTION;
GRANT SELECT ON OBJECT::$quoteTableIdentifier TO $quoteUserIdentifier AS $quoteGrantorIdentifier;
CREATE XML SCHEMA COLLECTION $quoteXmlSchemaCollectionIdentifier AS N'<xsd:schema xmlns:xsd="http://www.w3.org/2001/XMLSchema"><xsd:element name="dbatoolsci" type="xsd:string" /></xsd:schema>';
GRANT EXECUTE ON XML SCHEMA COLLECTION::$quoteXmlSchemaCollectionIdentifier TO $quoteUserIdentifier;
"@
            $splatDatabaseSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $quoteDb
                Query       = $databaseSetupQuery
            }
            $null = Invoke-DbaQuery @splatDatabaseSetup

            $splatQuoteExport = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $quoteDb
                User        = $quoteUser
                Passthru    = $true
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $cleanupQuery = @"
IF DB_ID(@dbName) IS NOT NULL BEGIN
    ALTER DATABASE $quoteDbIdentifier SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE $quoteDbIdentifier;
END;
IF SUSER_ID(@loginName) IS NOT NULL DROP LOGIN $quoteLoginIdentifier;
"@
            $splatCleanup = @{
                SqlInstance  = $TestConfig.InstanceSingle
                Query        = $cleanupQuery
                SqlParameter = @{
                    dbName    = $quoteDb
                    loginName = $quoteLogin
                }
            }
            $null = Invoke-DbaQuery @splatCleanup

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Puts the placeholders in place of the names of the user and its login in a template" {
            $templateScript = Export-DbaUser @splatQuoteExport -Template
            $templateScript | Should -Match ([regex]::Escape("CREATE USER [{templateUser}] FOR LOGIN [{templateLogin}]"))
            $templateScript | Should -Not -Match "dbatoolsci_user"
            $templateScript | Should -Not -Match "dbatoolsci_login"
        }

        It "Recreates the user and its permissions from the exported script" {
            $exportedScript = Export-DbaUser @splatQuoteExport

            # A user that owns a schema cannot be dropped, so the schema goes to dbo first.
            $splatRemoveUser = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $quoteDb
                Query           = "ALTER AUTHORIZATION ON SCHEMA::$quoteOwnedSchemaIdentifier TO [dbo]; DROP USER $quoteUserIdentifier;"
                EnableException = $true
            }
            $null = Invoke-DbaQuery @splatRemoveUser

            $splatRunScript = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Query           = $exportedScript
                EnableException = $true
            }
            $null = Invoke-DbaQuery @splatRunScript

            $databaseCheckQuery = @"
SELECT CASE WHEN dp.sid = SUSER_SID(@loginName) THEN 1 ELSE 0 END AS IsUserOfLogin,
       (SELECT COUNT(*) FROM sys.database_role_members AS rm WHERE rm.member_principal_id = dp.principal_id AND rm.role_principal_id = DATABASE_PRINCIPAL_ID(@roleName)) AS RoleMembershipCount,
       (SELECT COUNT(*) FROM sys.schemas AS s WHERE s.principal_id = dp.principal_id AND s.name = @ownedSchemaName) AS OwnedSchemaCount,
       (SELECT COUNT(*) FROM sys.database_permissions AS p WHERE p.grantee_principal_id = dp.principal_id AND p.state = 'G' AND (
            (p.class = 0 AND p.permission_name = 'CREATE TABLE')
            OR (p.class = 4 AND p.permission_name = 'VIEW DEFINITION' AND p.major_id = DATABASE_PRINCIPAL_ID(@roleName))
            OR (p.class = 3 AND p.permission_name = 'EXECUTE' AND p.major_id = SCHEMA_ID(@schemaName))
            OR (p.class = 1 AND p.permission_name = 'UPDATE' AND p.major_id = OBJECT_ID(@tableName) AND COL_NAME(p.major_id, p.minor_id) = @columnName)
            OR (p.class = 10 AND p.permission_name = 'EXECUTE' AND p.major_id = (SELECT x.xml_collection_id FROM sys.xml_schema_collections AS x WHERE x.schema_id = SCHEMA_ID(@schemaName) AND x.name = @xmlSchemaCollectionName))
       )) AS PermissionCount,
       (SELECT USER_NAME(p.grantor_principal_id) FROM sys.database_permissions AS p WHERE p.grantee_principal_id = dp.principal_id AND p.class = 1 AND p.permission_name = 'SELECT' AND p.major_id = OBJECT_ID(@tableName) AND p.minor_id = 0) AS SelectGrantor
FROM sys.database_principals AS dp
WHERE dp.name = @userName
"@
            $splatDatabaseCheck = @{
                SqlInstance  = $TestConfig.InstanceSingle
                Database     = $quoteDb
                Query        = $databaseCheckQuery
                SqlParameter = @{
                    userName                = $quoteUser
                    loginName               = $quoteLogin
                    roleName                = $quoteRole
                    ownedSchemaName         = $quoteOwnedSchema
                    schemaName              = $quoteSchema
                    tableName               = $quoteTableIdentifier
                    columnName              = $quoteColumn
                    xmlSchemaCollectionName = $quoteXmlSchemaCollection
                }
            }
            $databaseCheck = Invoke-DbaQuery @splatDatabaseCheck
            @($databaseCheck).Count | Should -Be 1
            $databaseCheck.IsUserOfLogin | Should -Be 1
            $databaseCheck.RoleMembershipCount | Should -Be 1
            $databaseCheck.OwnedSchemaCount | Should -Be 1
            $databaseCheck.PermissionCount | Should -Be 5
            $databaseCheck.SelectGrantor | Should -Be $quoteGrantor
        }
    }

    Context "Templates replayed for another user and login" {
        BeforeDiscovery {
            # SQL Server 2008 has no ALTER ROLE ... ADD MEMBER, so that template adds the user to the role with sp_addrolemember.
            $templateVersionCases = @(
                @{ DestinationVersion = "SQLServer2022"; TargetServerVersion = "Version160" },
                @{ DestinationVersion = "SQLServer2008/2008R2"; TargetServerVersion = "Version100" }
            )
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Only the names of the user and of its login may become placeholders. The first user has the name of its
            # login. The login of the second user has the name of a database role, of which both users are members.
            # The template of each user is filled in with new names that need quoting between brackets and in string
            # literals, and the filled in script has to create a user of the new login with the roles and permissions.
            $templateRandom = Get-Random
            $templateDb = "dbatoolsci_template_$templateRandom"
            $sameNameLogin = "dbatoolsci_tpl_a'b]$templateRandom"
            $roleNameLogin = "dbatoolsci_tpl_ops'east]$templateRandom"
            $roleNameLoginUser = "dbatoolsci_tpl_alice_$templateRandom"
            $templateTable = "dbatoolsci_tpl_table"
            $templateAuditor = "dbatoolsci_tpl_aud]itor"
            $templateCases = @(
                @{
                    User     = $sameNameLogin
                    NewUser  = "dbatoolsci_tpl_new'user]1_$templateRandom"
                    NewLogin = "dbatoolsci_tpl_new'login]1_$templateRandom"
                },
                @{
                    User     = $roleNameLoginUser
                    NewUser  = "dbatoolsci_tpl_new'user]2_$templateRandom"
                    NewLogin = "dbatoolsci_tpl_new'login]2_$templateRandom"
                }
            )
            $templateLogins = @($sameNameLogin, $roleNameLogin) + @($templateCases | ForEach-Object { $PSItem.NewLogin })

            foreach ($templateLogin in $templateLogins) {
                $templateLoginIdentifier = "[" + $templateLogin.Replace("]", "]]") + "]"
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "CREATE LOGIN $templateLoginIdentifier WITH PASSWORD = N'GoodPass1234!';"
            }

            $sameNameIdentifier = "[" + $sameNameLogin.Replace("]", "]]") + "]"
            $roleNameIdentifier = "[" + $roleNameLogin.Replace("]", "]]") + "]"
            $templateAuditorIdentifier = "[" + $templateAuditor.Replace("]", "]]") + "]"
            $sameNameLiteral = "N'" + $sameNameLogin.Replace("'", "''") + "'"
            $templateSetupQuery = @"
CREATE USER $sameNameIdentifier FOR LOGIN $sameNameIdentifier;
CREATE USER [$roleNameLoginUser] FOR LOGIN $roleNameIdentifier;
CREATE ROLE $roleNameIdentifier;
ALTER ROLE $roleNameIdentifier ADD MEMBER $sameNameIdentifier;
ALTER ROLE $roleNameIdentifier ADD MEMBER [$roleNameLoginUser];
CREATE TABLE dbo.$templateTable (C1 INT);
GRANT SELECT ON OBJECT::dbo.$templateTable TO $sameNameIdentifier;
GRANT SELECT ON OBJECT::dbo.$templateTable TO [$roleNameLoginUser];
CREATE USER $templateAuditorIdentifier WITHOUT LOGIN;
GRANT IMPERSONATE ON USER::$sameNameIdentifier TO $templateAuditorIdentifier;
GRANT IMPERSONATE ON USER::[$roleNameLoginUser] TO $templateAuditorIdentifier;
EXEC sys.sp_addextendedproperty @name = N'dbatoolsci_note', @value = N'template test', @level0type = N'USER', @level0name = $sameNameLiteral;
EXEC sys.sp_addextendedproperty @name = N'dbatoolsci_note', @value = N'template test', @level0type = N'USER', @level0name = N'$roleNameLoginUser';
"@
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "CREATE DATABASE [$templateDb];"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $templateDb -Query $templateSetupQuery

            $templateCheckQuery = @"
SELECT CASE WHEN dp.sid = SUSER_SID(@loginName) THEN 1 ELSE 0 END AS IsUserOfLogin,
       (SELECT COUNT(*) FROM sys.database_role_members AS rm WHERE rm.member_principal_id = dp.principal_id AND rm.role_principal_id = DATABASE_PRINCIPAL_ID(@roleName)) AS RoleMembershipCount,
       (SELECT COUNT(*) FROM sys.database_permissions AS p WHERE p.grantee_principal_id = dp.principal_id AND p.state = 'G' AND p.class = 1 AND p.permission_name = 'SELECT' AND p.major_id = OBJECT_ID(@tableName)) AS SelectCount,
       (SELECT COUNT(*) FROM sys.database_principals AS r WHERE r.name IN (@roleName, @loginName) AND r.type = 'R') AS RoleCount
FROM sys.database_principals AS dp
WHERE dp.name = @userName
"@
            $templateOptionsCheckQuery = @"
SELECT (SELECT COUNT(*) FROM sys.database_permissions AS p WHERE p.class = 4 AND p.major_id = DATABASE_PRINCIPAL_ID(@userName) AND p.grantee_principal_id = DATABASE_PRINCIPAL_ID(@auditorName) AND p.permission_name = 'IMPERSONATE' AND p.state = 'G') AS NewUserGrantCount,
       (SELECT COUNT(*) FROM sys.database_permissions AS p WHERE p.class = 4 AND p.major_id = DATABASE_PRINCIPAL_ID(@oldUserName) AND p.grantee_principal_id = DATABASE_PRINCIPAL_ID(@auditorName) AND p.permission_name = 'IMPERSONATE' AND p.state = 'G') AS OldUserGrantCount,
       (SELECT COUNT(*) FROM sys.extended_properties AS ep WHERE ep.class = 4 AND ep.major_id = DATABASE_PRINCIPAL_ID(@userName) AND ep.name = N'dbatoolsci_note') AS NewUserPropertyCount,
       (SELECT COUNT(*) FROM sys.extended_properties AS ep WHERE ep.class = 4 AND ep.major_id = DATABASE_PRINCIPAL_ID(@oldUserName) AND ep.name = N'dbatoolsci_note') AS OldUserPropertyCount
"@

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $templateDb
            $templateCleanupQuery = "DECLARE @dropLogin nvarchar(max) = N'DROP LOGIN ' + QUOTENAME(@loginName); IF SUSER_ID(@loginName) IS NOT NULL EXEC (@dropLogin);"
            foreach ($templateLogin in $templateLogins) {
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $templateCleanupQuery -SqlParameter @{ loginName = $templateLogin }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Puts the placeholders only in place of the user and its login" {
            $sameNameTemplate = Export-DbaUser -SqlInstance $TestConfig.InstanceSingle -Database $templateDb -User $sameNameLogin -Template -Passthru
            $sameNameTemplate | Should -Match ([regex]::Escape("IF NOT EXISTS (SELECT * FROM sys.database_principals WHERE name = N'{templateUser}')"))
            $sameNameTemplate | Should -Match ([regex]::Escape("CREATE USER [{templateUser}] FOR LOGIN [{templateLogin}]"))
            $sameNameTemplate | Should -Match ([regex]::Escape("ALTER ROLE $roleNameIdentifier ADD MEMBER [{templateUser}]"))

            $roleNameTemplate = Export-DbaUser -SqlInstance $TestConfig.InstanceSingle -Database $templateDb -User $roleNameLoginUser -Template -Passthru
            $roleNameTemplate | Should -Match ([regex]::Escape("CREATE ROLE $roleNameIdentifier"))
            $roleNameTemplate | Should -Match ([regex]::Escape("CREATE USER [{templateUser}] FOR LOGIN [{templateLogin}]"))
            $roleNameTemplate | Should -Match ([regex]::Escape("ALTER ROLE $roleNameIdentifier ADD MEMBER [{templateUser}]"))
        }

        It "Creates a user of the new login with the roles and permissions from the template filled in for <DestinationVersion>" -ForEach $templateVersionCases {
            foreach ($templateCase in $templateCases) {
                $splatTemplate = @{
                    SqlInstance        = $TestConfig.InstanceSingle
                    Database           = $templateDb
                    User               = $templateCase.User
                    DestinationVersion = $DestinationVersion
                    Template           = $true
                    Passthru           = $true
                }
                $templateScript = Export-DbaUser @splatTemplate
                $filledScript = $templateScript.Replace("[{templateUser}]", "[" + $templateCase.NewUser.Replace("]", "]]") + "]")
                $filledScript = $filledScript.Replace("'{templateUser}'", "'" + $templateCase.NewUser.Replace("'", "''") + "'")
                $filledScript = $filledScript.Replace("[{templateLogin}]", "[" + $templateCase.NewLogin.Replace("]", "]]") + "]")
                $filledScript = $filledScript.Replace("'{templateLogin}'", "'" + $templateCase.NewLogin.Replace("'", "''") + "'")
                $filledScript | Should -Not -Match "\{template"

                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $filledScript -EnableException

                $splatTemplateCheck = @{
                    SqlInstance  = $TestConfig.InstanceSingle
                    Database     = $templateDb
                    Query        = $templateCheckQuery
                    SqlParameter = @{
                        userName  = $templateCase.NewUser
                        loginName = $templateCase.NewLogin
                        roleName  = $roleNameLogin
                        tableName = "dbo.$templateTable"
                    }
                }
                $templateCheck = Invoke-DbaQuery @splatTemplateCheck
                @($templateCheck).Count | Should -Be 1
                $templateCheck.IsUserOfLogin | Should -Be 1
                $templateCheck.RoleMembershipCount | Should -Be 1
                $templateCheck.SelectCount | Should -Be 1
                $templateCheck.RoleCount | Should -Be 1

                $newUserIdentifier = "[" + $templateCase.NewUser.Replace("]", "]]") + "]"
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $templateDb -Query "DROP USER $newUserIdentifier;" -EnableException
            }
        }

        It "Gives the new user the permissions on the user and its extended properties when the scripting options include them for <DestinationVersion>" -ForEach $templateVersionCases {
            # With Permissions, SMO also writes the permissions that others have on the user, as in
            # GRANT IMPERSONATE ON USER::[user] TO [grantee] AS [grantor], with ExtendedProperties the properties of the user,
            # and with IncludeHeaders a header that names the user. The filled in template has to give them to the new user.
            $permissionOptions = New-DbaScriptingOption
            $permissionOptions.TargetServerVersion = [Microsoft.SqlServer.Management.Smo.SqlServerVersion]$TargetServerVersion
            $permissionOptions.IncludeDatabaseRoleMemberships = $true
            $permissionOptions.IncludeIfNotExists = $true
            $permissionOptions.Permissions = $true
            $permissionOptions.ExtendedProperties = $true
            $permissionOptions.IncludeHeaders = $true
            foreach ($templateCase in $templateCases) {
                $splatPermissionTemplate = @{
                    SqlInstance            = $TestConfig.InstanceSingle
                    Database               = $templateDb
                    User                   = $templateCase.User
                    ScriptingOptionsObject = $permissionOptions
                    Template               = $true
                    Passthru               = $true
                }
                $templateScript = Export-DbaUser @splatPermissionTemplate
                $templateScript | Should -Match ([regex]::Escape("GRANT IMPERSONATE ON USER::[{templateUser}] TO $templateAuditorIdentifier"))
                $templateScript | Should -Match ([regex]::Escape("@level0type=N'USER',@level0name=N'{templateUser}'"))
                $templateScript.Contains("[" + $templateCase.User.Replace("]", "]]") + "]") | Should -BeFalse
                $templateScript.Contains("N'" + $templateCase.User.Replace("'", "''") + "'") | Should -BeFalse
                $filledScript = $templateScript.Replace("[{templateUser}]", "[" + $templateCase.NewUser.Replace("]", "]]") + "]")
                $filledScript = $filledScript.Replace("'{templateUser}'", "'" + $templateCase.NewUser.Replace("'", "''") + "'")
                $filledScript = $filledScript.Replace("[{templateLogin}]", "[" + $templateCase.NewLogin.Replace("]", "]]") + "]")
                $filledScript = $filledScript.Replace("'{templateLogin}'", "'" + $templateCase.NewLogin.Replace("'", "''") + "'")
                $filledScript | Should -Not -Match "\{template"

                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $templateDb -Query $filledScript -EnableException

                $splatOptionsCheck = @{
                    SqlInstance  = $TestConfig.InstanceSingle
                    Database     = $templateDb
                    Query        = $templateOptionsCheckQuery
                    SqlParameter = @{
                        userName    = $templateCase.NewUser
                        oldUserName = $templateCase.User
                        auditorName = $templateAuditor
                    }
                }
                $optionsCheck = Invoke-DbaQuery @splatOptionsCheck
                $optionsCheck.NewUserGrantCount | Should -Be 1
                $optionsCheck.OldUserGrantCount | Should -Be 1
                $optionsCheck.NewUserPropertyCount | Should -Be 1
                $optionsCheck.OldUserPropertyCount | Should -Be 1

                # SQL Server records a user as the grantor of the permissions on it, so the grant goes before the user.
                $newUserIdentifier = "[" + $templateCase.NewUser.Replace("]", "]]") + "]"
                $newUserCleanupQuery = "REVOKE IMPERSONATE ON USER::$newUserIdentifier FROM $templateAuditorIdentifier AS $newUserIdentifier; DROP USER $newUserIdentifier;"
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $templateDb -Query $newUserCleanupQuery -EnableException
            }
        }
    }
}