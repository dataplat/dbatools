#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaServerRole",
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
                "ServerRole",
                "ExcludeServerRole",
                "ExcludeFixedRole",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # Server roles whose names differ only in case exist on a case sensitive instance only. No CI environment has such an
        # instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Get-DbaLogin, and these
        # tests skip themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    Context "Command actually works" {
        BeforeAll {
            $results = Get-DbaServerRole -SqlInstance $TestConfig.InstanceSingle
        }

        It "Should have correct properties" {
            $expectedProps = "ComputerName,DatabaseEngineEdition,DatabaseEngineType,DateCreated,DateModified,Events,ExecutionManager,ID,InstanceName,IsFixedRole,Login,Name,Owner,Parent,ParentCollection,Properties,Role,ServerRole,ServerVersion,SqlInstance,State,Urn,UserData".Split(",")
            ($results[0].PsObject.Properties.Name | Sort-Object) | Should -Be ($expectedProps | Sort-Object)
        }

        It "Shows only one value with ServerRole parameter" {
            $singleResult = Get-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole sysadmin
            $singleResult[0].Role | Should -Be "sysadmin"
        }

        It "Should exclude sysadmin from output" {
            $excludeResults = Get-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ExcludeServerRole sysadmin
            "sysadmin" -NotIn $excludeResults.Role | Should -Be $true
        }

        It "Should exclude fixed server-level roles" {
            $excludeFixedResults = Get-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ExcludeFixedRole
            "sysadmin" -NotIn $excludeFixedResults.Role | Should -Be $true
        }
    }

    Context "When a name is given in another case on an instance that is not case sensitive" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $ciRole = "dbatoolsci_CaseRole_$(Get-Random)"
            $null = New-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $ciRole

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $ciRole

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "finds the role" {
            $results = Get-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $ciRole.ToUpperInvariant()
            @($results).Count | Should -Be 1
            $results.Name | Should -BeExactly $ciRole
            $WarnVar | Should -BeNullOrEmpty
        }

        It "excludes the role" {
            $results = Get-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ExcludeServerRole $ciRole.ToUpperInvariant()
            $results | Should -Not -BeNullOrEmpty
            $results.Name | Should -Not -Contain $ciRole
            $WarnVar | Should -BeNullOrEmpty
        }
    }

    Context "When server roles differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperRole = "dbatoolsci_RoleCase_$(Get-Random)"
            $csLowerRole = $csUpperRole.ToLowerInvariant()

            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            # In master, whose collation is the collation of the server, whatever the default database of the login is.
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive", "master")
            foreach ($csRole in $csUpperRole, $csLowerRole) {
                $null = $csServer.Query("CREATE SERVER ROLE [$csRole]", "master")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            foreach ($csRole in $csUpperRole, $csLowerRole) {
                $null = $csServer.Query("IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'$csRole' AND type = 'R') DROP SERVER ROLE [$csRole]", "master")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs on an instance that compares names with case" {
            # On any other instance the tests below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "returns only the role of the name given" {
            $results = Get-DbaServerRole -SqlInstance $csInstance -ServerRole $csUpperRole
            @($results).Count | Should -Be 1
            $results.Name | Should -BeExactly $csUpperRole
            $WarnVar | Should -BeNullOrEmpty
        }

        It "excludes only the role of the name given" {
            $results = Get-DbaServerRole -SqlInstance $csInstance -ExcludeServerRole $csUpperRole
            $results.Name -ccontains $csUpperRole | Should -BeFalse
            $results.Name -ccontains $csLowerRole | Should -BeTrue
            $WarnVar | Should -BeNullOrEmpty
        }
    }
}