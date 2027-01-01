#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaUserPermission",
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
                "ExcludeSystemDatabase",
                "IncludePublicGuest",
                "IncludeSystemObjects",
                "ExcludeSecurables",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests -Skip:$env:appveyor {
    # Skip IntegrationTests on AppVeyor because they fail for unknown reasons.

    Context "Command returns proper info" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $dbName = "dbatoolsci_UserPermission"
            $sql = @"
create user alice without login;
create user bob without login;
create role userrole AUTHORIZATION dbo;
exec sp_addrolemember 'userrole','alice';
exec sp_addrolemember 'userrole','bob';
"@

            $db = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbName
            $db.ExecuteNonQuery($sql)

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            $results = Get-DbaUserPermission -SqlInstance $TestConfig.InstanceSingle -Database $dbName
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "returns results" {
            $results.Status.Count -gt 0 | Should -Be $true
        }

        It "returns only $dbName or server results" {
            foreach ($result in $results) {
                $result.Object | Should -BeIn $dbName, "SERVER"
            }
        }

        It "returns correct securable" {
            foreach ($result in $results) {
                if ($result.Object -eq $dbName -and $result.RoleSecurableClass -eq "DATABASE") {
                    $result.Securable | Should -Be $dbName
                }
            }
        }
    }

    Context "Command do not return error when database as different collation" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $dbName = "dbatoolsci_UserPermissionDiffCollation"
            $dbCollation = "Latin1_General_CI_AI"

            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbName -Collation $dbCollation

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            $results = Get-DbaUserPermission -SqlInstance $TestConfig.InstanceSingle -Database $dbName -WarningVariable warnvar 3> $null
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should not warn about collation conflict" {
            $warnvar | Should -Be $null
        }

        It "returns results" {
            $results.Status.Count -gt 0 | Should -Be $true
        }
    }

    Context "Database name with an apostrophe and a closing bracket" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $oddDbName = "dbatoolsci_odd's]permission"
            $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            $null = $server.Query("CREATE DATABASE [$($oddDbName.Replace("]", "]]"))]")
            $null = $server.Query("CREATE USER alice WITHOUT LOGIN; CREATE ROLE userrole; ALTER ROLE userrole ADD MEMBER alice; GRANT VIEW DEFINITION TO alice", $oddDbName)

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "returns the role member and the permission of the database" {
            $results = @(Get-DbaUserPermission -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName)
            $WarnVar | Should -BeNullOrEmpty
            $dbResults = @($results | Where-Object Object -eq $oddDbName)
            @($dbResults | Where-Object { $PSItem.Type -eq "DB ROLE MEMBERS" -and $PSItem.Member -eq "alice" -and $PSItem.RoleSecurableClass -eq "userrole" }) | Should -HaveCount 1
            $permission = @($dbResults | Where-Object { $PSItem.Grantee -eq "alice" -and $PSItem.Permission -eq "VIEW DEFINITION" })
            $permission | Should -HaveCount 1
            $permission[0].Securable | Should -Be $oddDbName
        }
    }
}