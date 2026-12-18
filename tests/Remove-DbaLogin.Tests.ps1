#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Remove-DbaLogin",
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
                "Login",
                "InputObject",
                "Force",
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

        # Set variables for test login creation and cleanup
        $testLogin = "dbatoolsci_removelogin"
        $testPassword = "MyV3ry`$ecur3P@ssw0rd"
        $securePassword = ConvertTo-SecureString $testPassword -AsPlainText -Force

        # Create test login for removal testing
        $splatLogin = @{
            SqlInstance = $TestConfig.InstanceSingle
            Login       = $testLogin
            Password    = $securePassword
        }
        $newLogin = New-DbaLogin @splatLogin

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Clean up any remaining test login
        $null = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $testLogin | Remove-DbaLogin

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "When removing a login" {
        It "Should successfully remove the login" {
            $results = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $testLogin
            $results.Status | Should -Be "Dropped"

            # Verify the login was actually removed
            $verifyLogin = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $testLogin
            $verifyLogin | Should -BeNullOrEmpty
        }
    }

    Context "Regression test for issue #9163 - Warn when login not found" {
        It "Should warn when specified login does not exist" {
            $result = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "nonexistentlogin" -WarningVariable warn -WarningAction SilentlyContinue
            $result | Should -BeNullOrEmpty
            $warn | Should -Not -BeNullOrEmpty
            $warn | Should -BeLike "*nonexistentlogin*not found*"
        }

        It "Should warn for each non-existent login when multiple are specified" {
            $result = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "nonexistent1", "nonexistent2" -WarningVariable warn -WarningAction SilentlyContinue
            $result | Should -BeNullOrEmpty
            $warn.Count | Should -Be 2
            $warn[0] | Should -BeLike "*nonexistent1*not found*"
            $warn[1] | Should -BeLike "*nonexistent2*not found*"
        }

        It "Should not warn when login exists" {
            # Create a test login first
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $tempLogin = "dbatoolsci_temptest"
            $tempPassword = ConvertTo-SecureString "MyV3ry`$ecur3P@ssw0rd" -AsPlainText -Force
            $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $tempLogin -Password $tempPassword
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # Now try to remove it and check for warnings
            $result = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $tempLogin -WarningVariable warn -WarningAction SilentlyContinue
            $result.Status | Should -Be "Dropped"
            $warn | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # Logins whose names differ only in case exist on a case sensitive instance only. No CI environment has such an
        # instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Get-DbaDatabase, and these
        # tests skip themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    Context "When a name is given in another case on an instance that is not case sensitive" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $ciLogin = "dbatoolsci_CaseRemove_$(Get-Random)"
            $splatCiPassword = @{
                String      = "dbatools.IO!$(Get-Random)"
                AsPlainText = $true
                Force       = $true
            }
            $splatCiLogin = @{
                SqlInstance    = $TestConfig.InstanceSingle
                Login          = $ciLogin
                SecurePassword = ConvertTo-SecureString @splatCiPassword
                Disabled       = $true
            }
            $null = New-DbaLogin @splatCiLogin
            $ciServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $ciServer.Query("IF SUSER_ID(N'$ciLogin') IS NOT NULL DROP LOGIN [$ciLogin]")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Removes the login" {
            $results = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $ciLogin.ToUpperInvariant()
            @($results).Count | Should -Be 1
            $results.Login | Should -BeExactly $ciLogin
            $results.Status | Should -Be "Dropped"
            $ciServer.Query("SELECT SUSER_ID(N'$ciLogin') AS LoginId").LoginId | Should -BeOfType [System.DBNull]
            $WarnVar | Should -BeNullOrEmpty
        }
    }

    Context "When logins differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperLogin = "dbatoolsci_CaseOps_$csRandom"
            $csLowerLogin = $csUpperLogin.ToLowerInvariant()
            $csUpperForce = "dbatoolsci_CaseForce_$csRandom"
            $csLowerForce = $csUpperForce.ToLowerInvariant()
            $csAllLogins = @(
                $csUpperLogin,
                $csLowerLogin,
                $csUpperForce,
                $csLowerForce
            )
            $splatCsPassword = @{
                String      = "dbatools.IO!$(Get-Random)"
                AsPlainText = $true
                Force       = $true
            }
            $csPassword = ConvertTo-SecureString @splatCsPassword

            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            # In master, whose collation is the collation of the server, whatever the default database of the login is.
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive", "master")

            foreach ($csLogin in $csAllLogins) {
                $splatCsLogin = @{
                    SqlInstance    = $csServer
                    Login          = $csLogin
                    SecurePassword = $csPassword
                }
                $null = New-DbaLogin @splatCsLogin
            }

            # Both logins of the Force test log in. The connections are not pooled, so their sessions stay open until the
            # command kills them or AfterAll closes them.
            $csSessionServers = @()
            foreach ($csLogin in $csUpperForce, $csLowerForce) {
                $csCredential = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList $csLogin, $csPassword
                $splatSession = @{
                    SqlInstance         = $csInstance
                    SqlCredential       = $csCredential
                    NonPooledConnection = $true
                }
                $csSessionServer = Connect-DbaInstance @splatSession
                $null = $csSessionServer.Query("SELECT 1")
                $csSessionServers += $csSessionServer
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A login with an open session cannot be dropped.
            foreach ($csSessionServer in $csSessionServers) {
                $null = $csSessionServer | Disconnect-DbaInstance
            }
            foreach ($csLogin in $csAllLogins) {
                $null = $csServer.Query("IF SUSER_ID(N'$csLogin') IS NOT NULL DROP LOGIN [$csLogin]")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Runs on an instance that compares names with case" {
            # On any other instance the tests below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "Removes only the login of the name given and warns about a name that differs only in case" {
            $missingLogin = $csUpperLogin.ToUpperInvariant()
            $splatRemoveCase = @{
                SqlInstance   = $csInstance
                Login         = $csUpperLogin, $missingLogin
                WarningAction = "SilentlyContinue"
            }
            $results = Remove-DbaLogin @splatRemoveCase
            @($results).Count | Should -Be 1
            $results.Login | Should -BeExactly $csUpperLogin
            $results.Status | Should -Be "Dropped"
            $remaining = $csServer.Query("SELECT name FROM sys.server_principals WHERE name IN (N'$csUpperLogin', N'$csLowerLogin')").name
            $remaining | Should -BeExactly $csLowerLogin
            @($WarnVar).Count | Should -Be 1
            $WarnVar | Should -BeLikeExactly "*$missingLogin*not found*"
        }

        It "Kills only the sessions of the login that is removed" {
            # The login comes in through the pipeline, so that this test does not depend on how -Login compares the names.
            $upperForceLogin = Get-DbaLogin -SqlInstance $csInstance -Type SQL | Where-Object Name -ceq $csUpperForce
            $results = $upperForceLogin | Remove-DbaLogin -Force
            @($results).Count | Should -Be 1
            $results.Login | Should -BeExactly $csUpperForce
            # The login can only be dropped once its own session is gone.
            $results.Status | Should -Be "Dropped"
            $csServer.Query("SELECT COUNT(*) AS SessionCount FROM sys.dm_exec_sessions WHERE login_name = N'$csLowerForce'").SessionCount | Should -Be 1
            $WarnVar | Should -BeNullOrEmpty
        }
    }
}