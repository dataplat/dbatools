#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Remove-DbaServerRole",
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
                "InputObject",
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

    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Set variables. They are available in all the It blocks.
        $testInstance = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $testRoleExecutor = "serverExecuter"
        $null = New-DbaServerRole -SqlInstance $testInstance -ServerRole $testRoleExecutor

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created objects.
        $null = Remove-DbaServerRole -SqlInstance $testInstance -ServerRole $testRoleExecutor

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Command actually works" {
        It "It returns info about server-role removed" {
            $results = Remove-DbaServerRole -SqlInstance $testInstance -ServerRole $testRoleExecutor
            $results.ServerRole | Should -Be $testRoleExecutor
        }

        It "Should not return server-role" {
            $results = Get-DbaServerRole -SqlInstance $testInstance -ServerRole $testRoleExecutor
            $results | Should -Be $null
        }
    }

    Context "When the server role cannot be dropped" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A server role that owns another server role cannot be dropped. A member does not stop the drop: SMO
            # removes the members first.
            $failRandom = Get-Random
            $failRole = "dbatoolsci_failrole_$failRandom"
            $ownedRole = "dbatoolsci_ownedrole_$failRandom"
            $null = New-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $failRole
            $null = $testInstance.Query("CREATE SERVER ROLE [$ownedRole] AUTHORIZATION [$failRole]", "master")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The owned role first, so that the other one owns nothing when it is dropped.
            $null = Remove-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $ownedRole
            $null = Remove-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $failRole

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "warns and returns the failure as a row" {
            $splatFailingRemove = @{
                SqlInstance   = $TestConfig.InstanceSingle
                ServerRole    = $failRole
                WarningAction = "SilentlyContinue"
            }
            $results = Remove-DbaServerRole @splatFailingRemove
            @($results).Count | Should -Be 1
            $results.ServerRole | Should -Be $failRole
            $results.Status | Should -Be "Failed"
            ($WarnVar -join " ") | Should -BeLike "*Failed to drop server-role named $failRole on $($testInstance.DomainInstanceName).*"
            Get-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $failRole | Should -Not -BeNullOrEmpty
        }
    }

    Context "When server roles differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperRole = "dbatoolsci_DropCase_$(Get-Random)"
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
            # On any other instance the test below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "drops only the role of the name given" {
            $results = Remove-DbaServerRole -SqlInstance $csInstance -ServerRole $csUpperRole
            @($results).Count | Should -Be 1
            $results.ServerRole | Should -BeExactly $csUpperRole
            $WarnVar | Should -BeNullOrEmpty
            $remainingRoles = @($csServer.Query("SELECT name FROM sys.server_principals WHERE type = 'R'", "master").name)
            $remainingRoles -ccontains $csUpperRole | Should -BeFalse
            $remainingRoles -ccontains $csLowerRole | Should -BeTrue
        }
    }
}