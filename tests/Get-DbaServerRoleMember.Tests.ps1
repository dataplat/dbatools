#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaServerRoleMember",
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
                "Login",
                "ExcludeFixedRole",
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

        $server2 = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti2

        $password1 = ConvertTo-SecureString "password1" -AsPlainText -Force
        $testLogin = "getDbaInstanceRoleMemberLogin"
        $null = New-DbaLogin -SqlInstance $server2 -Login $testLogin -Password $password1
        $null = Set-DbaLogin -SqlInstance $server2 -Login $testLogin -AddRole "dbcreator"

        $server1 = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1
        $null = New-DbaLogin -SqlInstance $server1 -Login $testLogin -Password $password1
        $null = Set-DbaLogin -SqlInstance $server1 -Login $testLogin -AddRole "dbcreator"

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Functionality" {
        It "Returns all role membership for server roles" {
            $result = Get-DbaServerRoleMember -SqlInstance $server2

            # should have at least $testLogin and a sysadmin
            $result.Count | Should -BeGreaterOrEqual 2
        }

        It "Accepts a list of roles" {
            $result = Get-DbaServerRoleMember -SqlInstance $server2 -ServerRole "sysadmin"

            $uniqueRoles = $result.Role | Select-Object -Unique
            $uniqueRoles | Should -Be "sysadmin"
        }

        It "Excludes roles" {
            $result = Get-DbaServerRoleMember -SqlInstance $server2 -ExcludeServerRole "dbcreator"

            $uniqueRoles = $result.Role | Select-Object -Unique
            $uniqueRoles | Should -Not -Contain "dbcreator"
            $uniqueRoles | Should -Contain "sysadmin"
        }

        It "Excludes fixed roles" {
            $result = Get-DbaServerRoleMember -SqlInstance $server2 -ExcludeFixedRole
            $uniqueRoles = $result.Role | Select-Object -Unique
            $uniqueRoles | Should -Not -Contain "sysadmin"
        }

        It "Filters by a specific login" {
            $result = Get-DbaServerRoleMember -SqlInstance $server2 -Login $testLogin

            $uniqueLogins = $result.Name | Select-Object -Unique
            $uniqueLogins.Count | Should -BeExactly 1
            $uniqueLogins | Should -Contain $testLogin
        }

        It "Returns results for all instances" {
            $result = Get-DbaServerRoleMember -SqlInstance $server2, $server1 -Login $testLogin

            $uniqueInstances = $result.SqlInstance | Select-Object -Unique
            $uniqueInstances.Count | Should -BeExactly 2
        }

        It "Takes the names of a role and a login in another case on an instance that is not case sensitive" {
            $splatOtherCase = @{
                SqlInstance = $server2
                ServerRole  = "DBCREATOR"
                Login       = $testLogin.ToUpperInvariant()
            }
            $result = Get-DbaServerRoleMember @splatOtherCase

            @($result).Count | Should -Be 1
            $result.Role | Should -BeExactly "dbcreator"
            $result.Name | Should -BeExactly $testLogin
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Excludes a role given in another case on an instance that is not case sensitive" {
            $result = Get-DbaServerRoleMember -SqlInstance $server2 -ExcludeServerRole "DBCREATOR"

            $result.Role | Should -Not -Contain "dbcreator"
            $result.Role | Should -Contain "sysadmin"
            $WarnVar | Should -BeNullOrEmpty
        }
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        Remove-DbaLogin -SqlInstance $server2 -Login $testLogin -Force -ErrorAction SilentlyContinue
        Remove-DbaLogin -SqlInstance $server1 -Login $testLogin -Force -ErrorAction SilentlyContinue

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # Logins and server roles whose names differ only in case exist on a case sensitive instance only. No CI environment
        # has such an instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Get-DbaDatabase,
        # and these tests skip themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    Context "When logins and server roles differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperLogin = "dbatoolsci_CaseMember_$csRandom"
            $csLowerLogin = $csUpperLogin.ToLowerInvariant()
            $csUpperRole = "dbatoolsci_CaseRole_$csRandom"
            $csLowerRole = $csUpperRole.ToLowerInvariant()
            $csSharedRole = "dbatoolsci_CaseShared_$csRandom"
            $csAllRoles = @(
                $csUpperRole,
                $csLowerRole,
                $csSharedRole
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

            # The logins are only members of the roles, so nobody logs in with them. The two roles whose names differ only
            # in case have the login of their own spelling as their only member, and the shared role has both logins.
            foreach ($csLogin in $csUpperLogin, $csLowerLogin) {
                $splatCsLogin = @{
                    SqlInstance    = $csServer
                    Login          = $csLogin
                    SecurePassword = $csPassword
                    Disabled       = $true
                }
                $null = New-DbaLogin @splatCsLogin
            }
            foreach ($csRole in $csAllRoles) {
                $null = $csServer.Query("CREATE SERVER ROLE [$csRole]")
            }
            $null = $csServer.Query("ALTER SERVER ROLE [$csUpperRole] ADD MEMBER [$csUpperLogin]")
            $null = $csServer.Query("ALTER SERVER ROLE [$csLowerRole] ADD MEMBER [$csLowerLogin]")
            $null = $csServer.Query("ALTER SERVER ROLE [$csSharedRole] ADD MEMBER [$csUpperLogin]")
            $null = $csServer.Query("ALTER SERVER ROLE [$csSharedRole] ADD MEMBER [$csLowerLogin]")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Dropping the logins first ends their memberships, so the roles have no members left when they are dropped.
            foreach ($csLogin in $csUpperLogin, $csLowerLogin) {
                $null = $csServer.Query("IF SUSER_ID(N'$csLogin') IS NOT NULL DROP LOGIN [$csLogin]")
            }
            foreach ($csRole in $csAllRoles) {
                $null = $csServer.Query("IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'$csRole' AND type = N'R') DROP SERVER ROLE [$csRole]")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Runs on an instance that compares names with case" {
            # On any other instance the tests below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "Returns only the role of the name given" {
            $result = Get-DbaServerRoleMember -SqlInstance $csInstance -ServerRole $csUpperRole

            @($result).Count | Should -Be 1
            $result.Role | Should -BeExactly $csUpperRole
            $result.Name | Should -BeExactly $csUpperLogin
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Reports each member of a role with its own login" {
            $result = Get-DbaServerRoleMember -SqlInstance $csInstance -ServerRole $csSharedRole

            @($result).Count | Should -Be 2
            foreach ($row in $result) {
                @($row.SmoLogin).Count | Should -Be 1
                $row.Name | Should -BeExactly $row.SmoLogin.Name
            }
            $result.Name -ccontains $csUpperLogin | Should -BeTrue
            $result.Name -ccontains $csLowerLogin | Should -BeTrue
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Excludes only the role of the name given" {
            $roles = (Get-DbaServerRoleMember -SqlInstance $csInstance -ExcludeServerRole $csUpperRole).Role

            $roles -ccontains $csUpperRole | Should -BeFalse
            $roles -ccontains $csLowerRole | Should -BeTrue
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Returns only the memberships of the login of the name given, also in a role it shares" {
            $result = Get-DbaServerRoleMember -SqlInstance $csInstance -Login $csUpperLogin

            @($result).Count | Should -Be 2
            @($result | Where-Object Name -cne $csUpperLogin).Count | Should -Be 0
            $result.Role -ccontains $csUpperRole | Should -BeTrue
            $result.Role -ccontains $csSharedRole | Should -BeTrue
            $WarnVar | Should -BeNullOrEmpty
        }
    }
}