#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Copy-DbaServerRole",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "Source",
                "SourceSqlCredential",
                "Destination",
                "DestinationSqlCredential",
                "ServerRole",
                "ExcludeServerRole",
                "Force",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $testRoleName = "dbatoolsci_ServerRole_$(Get-Random)"
        $sourceServerConn = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCopy1
        $sourceServerConn.Query("IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'$testRoleName' AND type = 'R') DROP SERVER ROLE [$testRoleName]")
        $sourceServerConn.Query("CREATE SERVER ROLE [$testRoleName]")
        $sourceServerConn.Query("GRANT CONNECT ANY DATABASE TO [$testRoleName]")

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $serversToCleanup = @($TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2)
        foreach ($serverInstance in $serversToCleanup) {
            $cleanupServerConn = Connect-DbaInstance -SqlInstance $serverInstance
            $cleanupServerConn.Query("IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'$testRoleName' AND type = 'R') DROP SERVER ROLE [$testRoleName]") | Out-Null
        }

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "When copying server roles" {
        BeforeEach {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $destServerConn = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCopy2
            $destServerConn.Query("IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'$testRoleName' AND type = 'R') DROP SERVER ROLE [$testRoleName]")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should successfully copy custom server roles" {
            $splatCopyRole = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy2
                ServerRole  = $testRoleName
            }
            $copyResults = Copy-DbaServerRole @splatCopyRole
            # Counts the output itself, $copyResults.Status.Count would skip a $null written by the command
            @($copyResults).Count | Should -Be 1
            $copyResults.Name | Should -Be $testRoleName
            $copyResults.Status | Should -Be "Successful"
        }

        It "Should skip existing server roles" {
            $splatFirstCopy = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy2
                ServerRole  = $testRoleName
            }
            Copy-DbaServerRole @splatFirstCopy

            $splatSecondCopy = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy2
                ServerRole  = $testRoleName
            }
            $skipResults = Copy-DbaServerRole @splatSecondCopy
            $skipResults.Name | Should -Be $testRoleName
            $skipResults.Status | Should -Be "Skipped"
        }

        It "Should verify server role exists on destination" {
            $splatCopy = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy2
                ServerRole  = $testRoleName
            }
            Copy-DbaServerRole @splatCopy

            $splatGetRole = @{
                SqlInstance = $TestConfig.InstanceCopy2
                ServerRole  = $testRoleName
            }
            $roleResults = Get-DbaServerRole @splatGetRole
            $roleResults.Name | Should -Contain $testRoleName
        }
    }

    Context "When copying the permissions of server roles" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $oddRoleName = "dbatoolsci_odd's]role_$(Get-Random)"
            $quotedOddRole = "[$($oddRoleName.Replace("]", "]]"))]"
            $sameRoleName = "dbatoolsci_samename_$(Get-Random)"
            $denyRoleName = "dbatoolsci_deny_$(Get-Random)"
            $securableRoleName = "dbatoolsci_securable_$(Get-Random)"
            $securableLogin = "dbatoolsci_login_$(Get-Random)"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Query "CREATE LOGIN $securableLogin WITH PASSWORD = N'$(New-Guid)aA1!'"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query "CREATE SERVER ROLE $securableRoleName; DENY IMPERSONATE ON LOGIN::$securableLogin TO $securableRoleName; GRANT CONNECT ON ENDPOINT::[TSQL Default TCP] TO $securableRoleName"
            $permissionDbName = "dbatoolsci_serverrole_$(Get-Random)"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query "CREATE SERVER ROLE $quotedOddRole; GRANT CONNECT ANY DATABASE TO $quotedOddRole"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query "CREATE SERVER ROLE $sameRoleName; GRANT CONNECT ANY DATABASE TO $sameRoleName"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query "CREATE SERVER ROLE $denyRoleName; DENY ALTER ANY LOGIN TO $denyRoleName; GRANT VIEW SERVER STATE TO $denyRoleName"

            # A database role with the name of the server role, and a permission that only makes sense in this database
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Name $permissionDbName
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Database $permissionDbName -Query "CREATE ROLE $sameRoleName; CREATE TABLE dbo.dbatoolsci_table (id INT); GRANT SELECT ON dbo.dbatoolsci_table TO $sameRoleName"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $permissionQuery = "SELECT permission_name FROM sys.server_permissions WHERE SUSER_NAME(grantee_principal_id) = @role"
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database $permissionDbName
            foreach ($instance in $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2) {
                foreach ($quotedRole in $quotedOddRole, "[$sameRoleName]", "[$denyRoleName]", "[$securableRoleName]") {
                    $dropQuery = "IF EXISTS (SELECT 1 FROM sys.server_principals WHERE QUOTENAME(name) = N'$($quotedRole.Replace("'", "''"))') DROP SERVER ROLE $quotedRole"
                    $null = Invoke-DbaQuery -SqlInstance $instance -Query $dropQuery
                }
                $null = Invoke-DbaQuery -SqlInstance $instance -Query "DROP LOGIN $securableLogin"
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should copy the permission of a role with a closing bracket in its name" {
            $results = Copy-DbaServerRole -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -ServerRole $oddRoleName
            $WarnVar | Should -BeNullOrEmpty
            $results.Status | Should -Be "Successful"
            $permissions = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Query $permissionQuery -SqlParameter @{ role = $oddRoleName }
            $permissions.permission_name | Should -Be "CONNECT ANY DATABASE"
        }

        It "Should copy a denied permission as denied" {
            $results = Copy-DbaServerRole -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -ServerRole $denyRoleName
            $WarnVar | Should -BeNullOrEmpty
            $results.Status | Should -Be "Successful"
            $stateQuery = "SELECT state_desc + ' ' + permission_name AS permission FROM sys.server_permissions WHERE SUSER_NAME(grantee_principal_id) = @role ORDER BY permission_name"
            $permissions = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Query $stateQuery -SqlParameter @{ role = $denyRoleName }
            $permissions.permission | Should -Be @("DENY ALTER ANY LOGIN", "GRANT VIEW SERVER STATE")
        }

        It "Should copy the permissions on a login and on an endpoint" {
            $results = Copy-DbaServerRole -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -ServerRole $securableRoleName
            $WarnVar | Should -BeNullOrEmpty
            $results.Status | Should -Be "Successful"
            $securableQuery = "SELECT state_desc, permission_name, CASE class WHEN 101 THEN SUSER_NAME(major_id) ELSE (SELECT name FROM sys.endpoints WHERE endpoint_id = major_id) END AS securable FROM sys.server_permissions WHERE SUSER_NAME(grantee_principal_id) = @role ORDER BY permission_name"
            $permissions = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Query $securableQuery -SqlParameter @{ role = $securableRoleName }
            $permissions.permission_name | Should -Be @("CONNECT", "IMPERSONATE")
            $permissions.state_desc | Should -Be @("GRANT", "DENY")
            $permissions.securable | Should -Be @("TSQL Default TCP", $securableLogin)
        }

        It "Should not use the permissions of a database role with the same name" {
            $results = Copy-DbaServerRole -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -ServerRole $sameRoleName
            $WarnVar | Should -BeNullOrEmpty
            $results.Status | Should -Be "Successful"
            $permissions = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Query $permissionQuery -SqlParameter @{ role = $sameRoleName }
            $permissions.permission_name | Should -Be "CONNECT ANY DATABASE"
        }
    }
}
