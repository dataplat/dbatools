#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaPermission",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "SqlInstance",
                "SqlCredential",
                "Database",
                "ExcludeDatabase",
                "IncludeServerLevel",
                "ExcludeSystemObjects",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $server = $TestConfig.InstanceSingle
        $random = Get-Random
        $password = "MyV3ry$ecur3P@ssw0rd"
        $securePassword = ConvertTo-SecureString $password -AsPlainText -Force

        # setup for implicit 'control' permission at the db level (dbo user and db_owner role assignment)
        $loginNameDBO = "dbo_$random"
        $loginNameDBOwner = "db_owner_$random"
        $loginDBO = New-DbaLogin -SqlInstance $server -Login $loginNameDBO -Password $securePassword
        $loginDBOwner = New-DbaLogin -SqlInstance $server -Login $loginNameDBOwner -Password $securePassword
        $dbName = "dbatoolsci_DB_$random"
        $testDb = New-DbaDatabase -SqlInstance $server -Owner $loginNameDBO -Name $dbName
        $newUserDBOwner = New-DbaDbUser -SqlInstance $server -Database $dbName -Login $loginNameDBOwner
        $roleMember = Add-DbaDbRoleMember -SqlInstance $server -Database $dbName -Role db_owner -User $loginNameDBOwner

        # setup for basic table-level explicit permissions
        $loginNameUser1 = "dbatoolsci_user1_$random"
        $loginUser1 = New-DbaLogin -SqlInstance $server -Login $loginNameUser1 -Password $securePassword
        $newUser1 = New-DbaDbUser -SqlInstance $server -Database $dbName -Login $loginNameUser1

        $tableName1 = "dbatoolsci_table1_$random"
        $tableSpec1 = @{
            Name     = "Table1ID"
            Type     = "INT"
            Nullable = $true
        }

        $table1 = New-DbaDbTable -SqlInstance $server -Database $dbName -Name $tableName1 -ColumnMap $tableSpec1
        $null = Invoke-DbaQuery -SqlInstance $server -Database $dbName -Query "
                                    GRANT SELECT ON OBJECT::$tableName1 TO $loginNameUser1;
                                    DENY UPDATE, INSERT, DELETE ON OBJECT::$tableName1 TO $loginNameUser1;
                                   "
        # setup for the schema 'control' implicit permission check
        $loginNameUser2 = "dbatoolsci_user2_$random"
        $loginUser2 = New-DbaLogin -SqlInstance $server -Login $loginNameUser2 -Password $securePassword
        $newUser2 = New-DbaDbUser -SqlInstance $server -Database $dbName -Login $loginNameUser2

        $schemaNameForTable2 = "dbatoolsci_schema_$random"
        $tableName2 = "dbatoolsci_table2_$random"
        $tableSpec2 = @{
            Name     = "Table2ID"
            Type     = "INT"
            Nullable = $true
        }

        $null = Invoke-DbaQuery -SqlInstance $server -Database $dbName -Query "CREATE SCHEMA $schemaNameForTable2 AUTHORIZATION $loginNameUser1"
        $null = Invoke-DbaQuery -SqlInstance $server -Database $dbName -Query "GRANT CONTROL ON Schema::$schemaNameForTable2 TO $loginNameUser2"

        $table2 = New-DbaDbTable -SqlInstance $server -Database $dbName -Name $tableName2 -Schema $schemaNameForTable2 -ColumnMap $tableSpec2

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $removedDb = Remove-DbaDatabase -SqlInstance $server -Database $dbName -ErrorAction SilentlyContinue
        $removedDBO = Remove-DbaLogin -SqlInstance $server -Login $loginNameDBO -ErrorAction SilentlyContinue
        $removedDBOwner = Remove-DbaLogin -SqlInstance $server -Login $loginNameDBOwner -ErrorAction SilentlyContinue
        $removedUser1 = Remove-DbaLogin -SqlInstance $server -Login $loginNameUser1 -ErrorAction SilentlyContinue
        $removedUser2 = Remove-DbaLogin -SqlInstance $server -Login $loginNameUser2 -ErrorAction SilentlyContinue

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "parameters work" {
        It "returns server level permissions with -IncludeServerLevel" -Skip:$env:appveyor {
            # Skip It on AppVeyor because test failes with "Invalid object name 'sys.availability_replicas'"

            $results = Get-DbaPermission -SqlInstance $server -IncludeServerLevel
            $results | Where-Object Database -eq "" | Should -Not -BeNullOrEmpty
        }
        It "returns no server level permissions without -IncludeServerLevel" {
            $results = Get-DbaPermission -SqlInstance $server
            $results | Where-Object Database -eq "" | Should -HaveCount 0
        }
        It "returns no system object permissions with -ExcludeSystemObjects" {
            $results = Get-DbaPermission -SqlInstance $server -ExcludeSystemObjects
            $results | Where-Object securable -like "sys.*" | Should -HaveCount 0
        }
        It "returns system object permissions without -ExcludeSystemObjects" {
            $results = Get-DbaPermission -SqlInstance $server
            $results | Where-Object securable -like "sys.*" | Should -Not -BeNullOrEmpty
        }
        It "db object level permissions for a user are returned correctly" {
            $results = Get-DbaPermission -SqlInstance $server -Database $dbName -ExcludeSystemObjects | Where-Object { $PSItem.Grantee -eq $loginNameUser1 -and $PSItem.SecurableType -ne "SCHEMA" }
            $results | Should -HaveCount 4
            $results | Where-Object { $PSItem.Securable -eq "dbo.$tableName1" -and $PSItem.PermState -eq "DENY" -and $PSItem.PermissionName -in ("DELETE", "INSERT", "UPDATE") } | Should -HaveCount 3
            $results | Where-Object { $PSItem.Securable -eq "dbo.$tableName1" -and $PSItem.PermState -eq "GRANT" -and $PSItem.PermissionName -eq "SELECT" } | Should -HaveCount 1
        }
    }

    # See https://github.com/dataplat/dbatools/issues/6744
    Context "Ensure implicit permissions are included in the result set" {
        It "the dbo user and db_owner users are returned in the result set with the CONTROL permission" {
            $results = Get-DbaPermission -SqlInstance $server -Database $dbName -ExcludeSystemObjects | Where-Object Grantee -in ($loginNameDBO, $loginNameDBOwner)
            $results | Should -HaveCount 2

            $results | Where-Object { ($PSItem.Grantee -eq $loginNameDBO -and $PSItem.GranteeType -eq "DATABASE OWNER (dbo user)" -and $PSItem.PermissionName -eq "CONTROL") -or ($PSItem.Grantee -eq $loginNameDBOwner -and $PSItem.GranteeType -eq "DATABASE OWNER (db_owner role)" -and $PSItem.PermissionName -eq "CONTROL") } | Should -HaveCount 2
        }

        It "db schema level permissions are returned correctly" {
            $results = Get-DbaPermission -SqlInstance $server -Database $dbName -ExcludeSystemObjects | Where-Object { $PSItem.Grantee -in ($loginNameUser1, $loginNameUser2) -and $PSItem.SecurableType -eq "SCHEMA" }
            $results | Where-Object { $PSItem.Securable -eq "$schemaNameForTable2" -and $PSItem.PermissionName -eq "CONTROL" } | Should -HaveCount 2
            $results | Where-Object { $PSItem.Securable -eq "$schemaNameForTable2" -and $PSItem.PermissionName -eq "CONTROL" -and $PSItem.Grantee -eq $loginNameUser1 -and $PSItem.GranteeType -eq "SCHEMA OWNER" } | Should -HaveCount 1
            $results | Where-Object { $PSItem.Securable -eq "$schemaNameForTable2" -and $PSItem.PermissionName -eq "CONTROL" -and $PSItem.Grantee -eq $loginNameUser2 -and $PSItem.GranteeType -eq "SQL_USER" } | Should -HaveCount 1

        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "The connection of the caller is left in the database it was in (#10555)" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $contextDbName = "dbatoolsci_ctx_permission_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $contextDbName
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $contextDbName -Query "CREATE TABLE dbo.dbatoolsci_table (id INT);"

            # Only a non-pooled connection can show this. A pooled connection that is closed between two
            # calls reconnects at its default database, which puts the database back by accident.
            $callerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -NonPooledConnection
            $contextBefore = $callerServer.ConnectionContext.ExecuteScalar("SELECT DB_NAME()")

            $contextResult = Get-DbaPermission -SqlInstance $callerServer -Database $contextDbName

            $contextAfter = $callerServer.ConnectionContext.ExecuteScalar("SELECT DB_NAME()")

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $callerServer | Disconnect-DbaInstance
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $contextDbName -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "still returns what it was asked for" {
            # Only a call that really runs can move the connection, so a command that returned nothing
            # would pass the assertion below for the wrong reason.
            $contextResult | Should -Not -BeNullOrEmpty
        }

        It "leaves the connection in the database it was in" {
            $contextAfter | Should -Be $contextBefore
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "Statements for names with a closing bracket" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $oddDbName = "dbatoolsci_permission_$(Get-Random)"
            $oddRole = "dbatoolsci_odd's]role_$(Get-Random)"
            $quotedRole = "[$($oddRole.Replace("]", "]]"))]"
            $quotedSchema = "[odd's]]schema]"
            $quotedTable = "$quotedSchema.[odd's]]table]"

            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $oddDbName
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "CREATE SERVER ROLE $quotedRole; GRANT VIEW SERVER STATE TO $quotedRole; DENY ALTER ANY LOGIN TO $quotedRole; GRANT VIEW ANY DEFINITION TO $quotedRole WITH GRANT OPTION"

            # The securables that a server permission can be granted on
            $oddLogin = "dbatoolsci_odd's]login_$(Get-Random)"
            $quotedLogin = "[$($oddLogin.Replace("]", "]]"))]"
            $oddSecurableRole = "dbatoolsci_odd's]securable_$(Get-Random)"
            $quotedSecurableRole = "[$($oddSecurableRole.Replace("]", "]]"))]"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "CREATE LOGIN $quotedLogin WITH PASSWORD = N'$(New-Guid)aA1!'; CREATE SERVER ROLE $quotedSecurableRole"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "DENY IMPERSONATE ON LOGIN::$quotedLogin TO $quotedRole; GRANT ALTER ON SERVER ROLE::$quotedSecurableRole TO $quotedRole; GRANT CONNECT ON ENDPOINT::[TSQL Default TCP] TO $quotedRole"
            foreach ($setupQuery in "CREATE ROLE $quotedRole", "CREATE SCHEMA $quotedSchema", "CREATE TABLE $quotedTable (id INT)", "GRANT SELECT ON $quotedTable TO $quotedRole", "GRANT EXECUTE ON SCHEMA::$quotedSchema TO $quotedRole", "GRANT UPDATE ON $quotedTable TO $quotedRole WITH GRANT OPTION", "GRANT DELETE ON SCHEMA::$quotedSchema TO $quotedRole WITH GRANT OPTION") {
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName -Query $setupQuery
            }

            # Permissions on single columns, for a role of their own
            $columnTable = "$quotedSchema.columntable"
            $bothColumns = "([odd's]]id], other)"
            foreach ($columnSetupQuery in "CREATE ROLE columnrole", "CREATE TABLE $columnTable ([odd's]]id] INT, other INT)", "GRANT SELECT ON $columnTable $bothColumns TO columnrole", "GRANT UPDATE ON $columnTable $bothColumns TO columnrole WITH GRANT OPTION", "DENY REFERENCES ON $columnTable $bothColumns TO columnrole") {
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName -Query $columnSetupQuery
            }

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $oddPermissions = Get-DbaPermission -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName -IncludeServerLevel | Where-Object Grantee -eq $oddRole
            $columnPermissions = Get-DbaPermission -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName | Where-Object Grantee -eq "columnrole"
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "DROP SERVER ROLE $quotedRole; DROP SERVER ROLE $quotedSecurableRole; DROP LOGIN $quotedLogin"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "quotes the names in the statements for <Name>" -ForEach @(
            @{ Name = "a server permission"; Permission = "VIEW SERVER STATE" }
            @{ Name = "a login"; Permission = "IMPERSONATE" }
            @{ Name = "a server role"; Permission = "ALTER" }
            @{ Name = "an endpoint"; Permission = "CONNECT" }
            @{ Name = "a table"; Permission = "SELECT" }
            @{ Name = "a schema"; Permission = "EXECUTE" }
        ) {
            $permissionRow = @($oddPermissions | Where-Object PermissionName -eq $Permission)
            $permissionRow | Should -HaveCount 1

            # The statements are run, so the server decides whether they are right
            $splatStatement = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = if ($permissionRow[0].Database) { $oddDbName } else { "master" }
                EnableException = $true
            }
            $countQuery = "SELECT (SELECT COUNT(*) FROM sys.database_permissions WHERE USER_NAME(grantee_principal_id) = @role AND permission_name = @permission)"
            $countQuery += " + (SELECT COUNT(*) FROM sys.server_permissions WHERE SUSER_NAME(grantee_principal_id) = @role AND permission_name = @permission) AS permissions"
            $parameters = @{ role = $oddRole; permission = $Permission }

            Invoke-DbaQuery @splatStatement -Query $permissionRow[0].RevokeStatement
            (Invoke-DbaQuery @splatStatement -Query $countQuery -SqlParameter $parameters).permissions | Should -Be 0
            Invoke-DbaQuery @splatStatement -Query $permissionRow[0].GrantStatement
            (Invoke-DbaQuery @splatStatement -Query $countQuery -SqlParameter $parameters).permissions | Should -Be 1
        }

        It "returns a valid statement for a permission with grant option on <Name>" -ForEach @(
            @{ Name = "a table"; Permission = "UPDATE" }
            @{ Name = "a schema"; Permission = "DELETE" }
        ) {
            $permissionRow = @($oddPermissions | Where-Object PermissionName -eq $Permission)
            $permissionRow | Should -HaveCount 1
            $permissionRow[0].PermState | Should -Be "GRANT_WITH_GRANT_OPTION"

            $splatGrantOption = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $oddDbName
                EnableException = $true
            }
            $stateQuery = "SELECT state_desc FROM sys.database_permissions WHERE USER_NAME(grantee_principal_id) = @role AND permission_name = @permission"
            Invoke-DbaQuery @splatGrantOption -Query "$($permissionRow[0].RevokeStatement) CASCADE"
            Invoke-DbaQuery @splatGrantOption -Query $permissionRow[0].GrantStatement
            (Invoke-DbaQuery @splatGrantOption -Query $stateQuery -SqlParameter @{ role = $oddRole; permission = $Permission }).state_desc | Should -Be "GRANT_WITH_GRANT_OPTION"
        }

        It "keeps the column in the statements for the state <State> of a column permission" -ForEach @(
            @{ State = "GRANT"; Permission = "SELECT"; Cascade = "" }
            @{ State = "GRANT_WITH_GRANT_OPTION"; Permission = "UPDATE"; Cascade = " CASCADE" }
            @{ State = "DENY"; Permission = "REFERENCES"; Cascade = "" }
        ) {
            # Both columns have the permission, the statements are only for the first one
            $columnRow = @($columnPermissions | Where-Object { $PSItem.PermissionName -eq $Permission -and $PSItem.GrantStatement.Contains("([odd's]]id])") })
            $columnRow | Should -HaveCount 1
            $columnRow[0].PermState | Should -Be $State

            $splatColumn = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $oddDbName
                EnableException = $true
            }
            $columnQuery = "SELECT state_desc + ' ' + ISNULL(COL_NAME(major_id, minor_id), 'whole table') AS permission FROM sys.database_permissions"
            $columnQuery += " WHERE USER_NAME(grantee_principal_id) = 'columnrole' AND permission_name = '$Permission' ORDER BY minor_id"

            Invoke-DbaQuery @splatColumn -Query "$($columnRow[0].RevokeStatement)$Cascade"
            (Invoke-DbaQuery @splatColumn -Query $columnQuery).permission | Should -Be "$State other"
            Invoke-DbaQuery @splatColumn -Query $columnRow[0].GrantStatement
            (Invoke-DbaQuery @splatColumn -Query $columnQuery).permission | Should -Be "$State odd's]id", "$State other"
        }

        It "returns the type of the securable of a server permission" {
            ($oddPermissions | Where-Object PermissionName -eq "IMPERSONATE").SecurableType | Should -Be "SERVER_PRINCIPAL"

            # Every instance has these endpoints, and their ids are also ids of system tables
            $endpointRows = @(Get-DbaPermission -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName -IncludeServerLevel | Where-Object { $PSItem.Grantee -eq "public" -and $PSItem.Securable -in "TSQL Named Pipes", "TSQL Default VIA" })
            $endpointRows | Should -Not -BeNullOrEmpty
            $endpointRows.SecurableType | Select-Object -Unique | Should -Be "ENDPOINT"
        }

        It "keeps the state <State> of a server permission in the statement" -ForEach @(
            @{ State = "DENY"; Permission = "ALTER ANY LOGIN" }
            @{ State = "GRANT_WITH_GRANT_OPTION"; Permission = "VIEW ANY DEFINITION" }
        ) {
            $permissionRow = @($oddPermissions | Where-Object PermissionName -eq $Permission)
            $permissionRow | Should -HaveCount 1
            $permissionRow[0].PermState | Should -Be $State

            $splatState = @{
                SqlInstance     = $TestConfig.InstanceSingle
                EnableException = $true
            }
            $stateQuery = "SELECT state_desc FROM sys.server_permissions WHERE SUSER_NAME(grantee_principal_id) = @role AND permission_name = @permission"
            Invoke-DbaQuery @splatState -Query "REVOKE $Permission TO $quotedRole CASCADE"
            Invoke-DbaQuery @splatState -Query $permissionRow[0].GrantStatement
            (Invoke-DbaQuery @splatState -Query $stateQuery -SqlParameter @{ role = $oddRole; permission = $Permission }).state_desc | Should -Be $State
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "Statements for the database and for securables that are no objects" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $classDbName = "dbatoolsci_permclass_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $classDbName

            $splatClassQuery = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $classDbName
                EnableException = $true
            }
            $keyPassword = "$(New-Guid)aA1!"
            $classSetupQueries = @(
                "CREATE USER [odd's]]grantee] WITHOUT LOGIN",
                "CREATE USER [odd's]]user] WITHOUT LOGIN",
                "CREATE ROLE [odd's]]role]",
                "CREATE APPLICATION ROLE [odd's]]approle] WITH PASSWORD = '$keyPassword'",
                "CREATE TYPE dbo.[odd's]]type] FROM INT",
                "CREATE XML SCHEMA COLLECTION dbo.[odd's]]xml] AS N'<xsd:schema xmlns:xsd=`"http://www.w3.org/2001/XMLSchema`"><xsd:element name=`"a`" type=`"xsd:string`"/></xsd:schema>'",
                "CREATE MESSAGE TYPE [odd's]]message]",
                "CREATE CONTRACT [odd's]]contract] ([odd's]]message] SENT BY ANY)",
                "CREATE QUEUE dbo.testqueue",
                "CREATE SERVICE [odd's]]service] ON QUEUE dbo.testqueue",
                "CREATE REMOTE SERVICE BINDING [odd's]]binding] TO SERVICE 'remote' WITH USER = [odd's]]user]",
                "CREATE ROUTE [odd's]]route] WITH ADDRESS = 'LOCAL'",
                "CREATE CERTIFICATE [odd's]]cert] ENCRYPTION BY PASSWORD = '$keyPassword' WITH SUBJECT = 'dbatoolsci'",
                "CREATE SYMMETRIC KEY [odd's]]symkey] WITH ALGORITHM = AES_256 ENCRYPTION BY PASSWORD = '$keyPassword'",
                "CREATE ASYMMETRIC KEY [odd's]]asymkey] WITH ALGORITHM = RSA_2048 ENCRYPTION BY PASSWORD = '$keyPassword'",
                "GRANT CREATE PROCEDURE TO [odd's]]grantee]",
                "DENY CREATE TABLE TO [odd's]]grantee]",
                "GRANT CREATE VIEW TO [odd's]]grantee] WITH GRANT OPTION",
                "GRANT IMPERSONATE ON USER::[odd's]]user] TO [odd's]]grantee]",
                "GRANT ALTER ON ROLE::[odd's]]role] TO [odd's]]grantee]",
                "GRANT ALTER ON APPLICATION ROLE::[odd's]]approle] TO [odd's]]grantee]",
                "DENY EXECUTE ON TYPE::dbo.[odd's]]type] TO [odd's]]grantee]",
                "GRANT EXECUTE ON XML SCHEMA COLLECTION::dbo.[odd's]]xml] TO [odd's]]grantee]",
                "GRANT CONTROL ON MESSAGE TYPE::[odd's]]message] TO [odd's]]grantee]",
                "GRANT CONTROL ON CONTRACT::[odd's]]contract] TO [odd's]]grantee]",
                "GRANT SEND ON SERVICE::[odd's]]service] TO [odd's]]grantee]",
                "GRANT CONTROL ON REMOTE SERVICE BINDING::[odd's]]binding] TO [odd's]]grantee]",
                "GRANT CONTROL ON ROUTE::[odd's]]route] TO [odd's]]grantee]",
                "GRANT CONTROL ON CERTIFICATE::[odd's]]cert] TO [odd's]]grantee]",
                "GRANT CONTROL ON SYMMETRIC KEY::[odd's]]symkey] TO [odd's]]grantee]",
                "GRANT CONTROL ON ASYMMETRIC KEY::[odd's]]asymkey] TO [odd's]]grantee]",
                "GRANT CONTROL ON ASSEMBLY::[Microsoft.SqlServer.Types] TO [odd's]]grantee]"
            )
            foreach ($classSetupQuery in $classSetupQueries) {
                $null = Invoke-DbaQuery @splatClassQuery -Query $classSetupQuery
            }

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $classPermissions = Get-DbaPermission -SqlInstance $TestConfig.InstanceSingle -Database $classDbName | Where-Object Grantee -eq "odd's]grantee"
            $classStateQuery = "SELECT CONCAT(class_desc, ' ', major_id, ' ', permission_name, ' ', state_desc) AS permission FROM sys.database_permissions WHERE USER_NAME(grantee_principal_id) = @grantee ORDER BY permission"
            $classParameters = @{ grantee = "odd's]grantee" }
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $classDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "returns the securable and statements that can be run for <Name>" -ForEach @(
            @{ Name = "a granted permission on the database"; Permission = "CREATE PROCEDURE"; Type = "DATABASE"; Securable = $null }
            @{ Name = "a denied permission on the database"; Permission = "CREATE TABLE"; Type = "DATABASE"; Securable = $null }
            @{ Name = "a permission with grant option on the database"; Permission = "CREATE VIEW"; Type = "DATABASE"; Securable = $null }
            @{ Name = "a user"; Permission = "IMPERSONATE"; Type = "DATABASE_PRINCIPAL"; Securable = "odd's]user" }
            @{ Name = "a role"; Permission = "ALTER"; Type = "DATABASE_PRINCIPAL"; Securable = "odd's]role" }
            @{ Name = "an application role"; Permission = "ALTER"; Type = "DATABASE_PRINCIPAL"; Securable = "odd's]approle" }
            @{ Name = "a type"; Permission = "EXECUTE"; Type = "TYPE"; Securable = "dbo.odd's]type" }
            @{ Name = "an XML schema collection"; Permission = "EXECUTE"; Type = "XML_SCHEMA_COLLECTION"; Securable = "dbo.odd's]xml" }
            @{ Name = "a message type"; Permission = "CONTROL"; Type = "MESSAGE_TYPE"; Securable = "odd's]message" }
            @{ Name = "a contract"; Permission = "CONTROL"; Type = "SERVICE_CONTRACT"; Securable = "odd's]contract" }
            @{ Name = "a service"; Permission = "SEND"; Type = "SERVICE"; Securable = "odd's]service" }
            @{ Name = "a remote service binding"; Permission = "CONTROL"; Type = "REMOTE_SERVICE_BINDING"; Securable = "odd's]binding" }
            @{ Name = "a route"; Permission = "CONTROL"; Type = "ROUTE"; Securable = "odd's]route" }
            @{ Name = "a certificate"; Permission = "CONTROL"; Type = "CERTIFICATE"; Securable = "odd's]cert" }
            @{ Name = "a symmetric key"; Permission = "CONTROL"; Type = "SYMMETRIC_KEYS"; Securable = "odd's]symkey" }
            @{ Name = "an asymmetric key"; Permission = "CONTROL"; Type = "ASYMMETRIC_KEY"; Securable = "odd's]asymkey" }
            @{ Name = "an assembly"; Permission = "CONTROL"; Type = "ASSEMBLY"; Securable = "Microsoft.SqlServer.Types" }
        ) {
            $expectedSecurable = if ($Securable) { $Securable } else { $classDbName }
            $classRow = @($classPermissions | Where-Object { $PSItem.PermissionName -eq $Permission -and $PSItem.Securable -eq $expectedSecurable })
            $classRow | Should -HaveCount 1
            $classRow[0].SecurableType | Should -Be $Type

            # SQL Server asks for CASCADE to revoke a permission with grant option
            $cascade = if ($classRow[0].PermState -eq "GRANT_WITH_GRANT_OPTION") { " CASCADE" } else { "" }

            # The statements are run, so the server decides whether they are right
            $permissionsBefore = (Invoke-DbaQuery @splatClassQuery -Query $classStateQuery -SqlParameter $classParameters).permission
            Invoke-DbaQuery @splatClassQuery -Query "$($classRow[0].RevokeStatement)$cascade"
            (Invoke-DbaQuery @splatClassQuery -Query $classStateQuery -SqlParameter $classParameters).permission | Should -HaveCount ($permissionsBefore.Count - 1)
            Invoke-DbaQuery @splatClassQuery -Query $classRow[0].GrantStatement
            (Invoke-DbaQuery @splatClassQuery -Query $classStateQuery -SqlParameter $classParameters).permission | Should -Be $permissionsBefore
        }
    }
}
