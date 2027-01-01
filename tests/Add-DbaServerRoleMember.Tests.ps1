#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Add-DbaServerRoleMember",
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
                "Login",
                "Role",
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

        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $login1 = "dbatoolsci_login1_$(Get-Random)"
        $login2 = "dbatoolsci_login2_$(Get-Random)"
        $login3 = "dbatoolsci_login3_$(Get-Random)"
        $customServerRole = "dbatoolsci_customrole_$(Get-Random)"
        $customServerRole2 = "dbatoolsci_customrole2_$(Get-Random)"
        $fixedServerRoles = @(
            "dbcreator",
            "processadmin"
        )
        $splatNewLogin = @{
            SqlInstance = $TestConfig.InstanceSingle
            Password    = ("Password1234!" | ConvertTo-SecureString -asPlainText -Force)
        }
        $null = New-DbaLogin @splatNewLogin -Login $login1
        $null = New-DbaLogin @splatNewLogin -Login $login2
        $null = New-DbaLogin @splatNewLogin -Login $login3
        $null = New-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $customServerRole, $customServerRole2 -Owner sa

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }
    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $splatRemoveLogin = @{
            SqlInstance = $TestConfig.InstanceSingle
            Login       = $login1, $login2, $login3
        }
        $null = Remove-DbaLogin @splatRemoveLogin
        $null = Remove-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $customServerRole, $customServerRole2

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Functionality" {
        It "Adds Login to Role" {
            $splatAddRole = @{
                SqlInstance = $TestConfig.InstanceSingle
                ServerRole  = $fixedServerRoles[0]
                Login       = $login1
            }
            Add-DbaServerRoleMember @splatAddRole
            $roleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles[0]

            $roleAfter.Role | Should -Be $fixedServerRoles[0]
            $roleAfter.EnumMemberNames() | Should -Contain $login1
        }

        It "Adds Login to Multiple Roles" {
            $serverRoles = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles
            $splatAddRoles = @{
                SqlInstance = $TestConfig.InstanceSingle
                ServerRole  = $fixedServerRoles
                Login       = $login2
            }
            Add-DbaServerRoleMember @splatAddRoles

            $roleDBAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles
            $roleDBAfter.Count | Should -Be $serverRoles.Count
            foreach ($roleAfter in $roleDBAfter) {
                $roleAfter.EnumMemberNames() | Should -Contain $login2
            }
        }

        It "Adds Customer Server-Level Role Membership" {
            $splatAddCustomRole = @{
                SqlInstance = $TestConfig.InstanceSingle
                ServerRole  = $customServerRole
                Role        = $fixedServerRoles[-1]
            }
            Add-DbaServerRoleMember @splatAddCustomRole
            $roleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles[-1]

            $roleAfter.Role | Should -Be $fixedServerRoles[-1]
            $roleAfter.EnumMemberNames() | Should -Contain $customServerRole
        }

        It "Adds Login to Roles via piped input from Get-DbaServerRole" {
            $serverRole = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles[1]
            $serverRole | Add-DbaServerRoleMember -Login $login1

            $roleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles[1]
            $roleAfter.EnumMemberNames() | Should -Contain $login1
        }

        It "Adds a piped server role to the role of -Role" {
            $serverRole = Get-DbaServerRole -SqlInstance $server -ServerRole $customServerRole2
            $serverRole | Add-DbaServerRoleMember -Role $fixedServerRoles[1]

            $WarnVar | Should -BeNullOrEmpty
            $roleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles[1]
            $roleAfter.EnumMemberNames() | Should -Contain $customServerRole2
        }

        It "Adds the login and the role of -Role for a piped server role" {
            $serverRole = Get-DbaServerRole -SqlInstance $server -ServerRole $customServerRole2
            $serverRole | Add-DbaServerRoleMember -Login $login3 -Role $fixedServerRoles[0]

            $WarnVar | Should -BeNullOrEmpty
            $roleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $customServerRole2
            $roleAfter.EnumMemberNames() | Should -Contain $login3
            $fixedRoleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles[0]
            $fixedRoleAfter.EnumMemberNames() | Should -Contain $customServerRole2
        }

        It "Processes every server role of -InputObject once" {
            $serverRoles = Get-DbaServerRole -SqlInstance $server -ServerRole $customServerRole, $customServerRole2
            $output = Add-DbaServerRoleMember -InputObject $serverRoles -Login $login1 -Verbose 4>&1

            $WarnVar | Should -BeNullOrEmpty
            @($output | Where-Object { "$PSItem" -match "\] Adding login $login1 to server-level role" }).Count | Should -Be 2
            $rolesAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $customServerRole, $customServerRole2
            foreach ($roleAfter in $rolesAfter) {
                $roleAfter.EnumMemberNames() | Should -Contain $login1
            }
        }

        It "Warns when the login is already a member of the server role" {
            $splatAddAgain = @{
                SqlInstance = $TestConfig.InstanceSingle
                ServerRole  = $fixedServerRoles[0]
                Login       = $login1
            }
            Add-DbaServerRoleMember @splatAddAgain -WarningAction SilentlyContinue

            $WarnVar | Should -Match "Login $login1 is already a member in server-level role"
        }

        It "Adds Login to Role for a piped instance name" {
            "$($TestConfig.InstanceSingle)" | Add-DbaServerRoleMember -ServerRole $customServerRole -Login $login2

            $WarnVar | Should -BeNullOrEmpty
            $roleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $customServerRole
            $roleAfter.EnumMemberNames() | Should -Contain $login2
        }

        It "Adds Login to Role for a piped role name with -SqlInstance" {
            $fixedServerRoles[1] | Add-DbaServerRoleMember -SqlInstance $TestConfig.InstanceSingle -Login $login3

            $WarnVar | Should -BeNullOrEmpty
            $roleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles[1]
            $roleAfter.EnumMemberNames() | Should -Contain $login3
        }
    }

    Context "When -ServerRole names no server role" {
        BeforeDiscovery {
            # What a lookup of the server roles to change gives when it found none. Get-DbaServerRole takes each of them for
            # every server role.
            $emptyRoleCases = @(
                @{
                    CaseName  = "empty"
                    RoleValue = @()
                },
                @{
                    CaseName  = "an empty string"
                    RoleValue = ""
                },
                @{
                    CaseName  = "`$null"
                    RoleValue = $null
                }
            )
        }

        # With -WhatIf, because a regression would add the login to every server role, sysadmin included. -WhatIf keeps it to
        # the message, and the missing warning fails the test.
        It "changes no membership for -ServerRole <CaseName> and a piped instance name" -ForEach $emptyRoleCases {
            "$($TestConfig.InstanceSingle)" | Add-DbaServerRoleMember -ServerRole $RoleValue -Login $login1 -WhatIf -WarningAction SilentlyContinue

            ($WarnVar -join " ") | Should -BeLike "*-ServerRole names no server role*"
        }

        It "changes no membership for -ServerRole <CaseName> and -SqlInstance" -ForEach $emptyRoleCases {
            $splatEmptyRole = @{
                SqlInstance   = $TestConfig.InstanceSingle
                ServerRole    = $RoleValue
                Login         = $login1
                WhatIf        = $true
                WarningAction = "SilentlyContinue"
            }
            Add-DbaServerRoleMember @splatEmptyRole

            ($WarnVar -join " ") | Should -BeLike "*-ServerRole names no server role*"
        }
    }

    Context "When server roles differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperRole = "dbatoolsci_MemberCase_$csRandom"
            $csLowerRole = $csUpperRole.ToLowerInvariant()
            $csLogin = "dbatoolsci_casemember_$csRandom"
            $csPipedLogin = "dbatoolsci_casepiped_$csRandom"

            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            # In master, whose collation is the collation of the server, whatever the default database of the login is.
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive", "master")
            foreach ($csRole in $csUpperRole, $csLowerRole) {
                $null = $csServer.Query("CREATE SERVER ROLE [$csRole]", "master")
            }
            $splatCsLogin = @{
                SqlInstance = $csServer
                Login       = $csLogin, $csPipedLogin
                Password    = ("Password1234!" | ConvertTo-SecureString -AsPlainText -Force)
            }
            $null = New-DbaLogin @splatCsLogin

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The login first, so that the roles have no member left when they are dropped.
            foreach ($csMember in $csLogin, $csPipedLogin) {
                $null = $csServer.Query("IF SUSER_ID(N'$csMember') IS NOT NULL DROP LOGIN [$csMember]", "master")
            }
            foreach ($csRole in $csUpperRole, $csLowerRole) {
                $null = $csServer.Query("IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'$csRole' AND type = 'R') DROP SERVER ROLE [$csRole]", "master")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs on an instance that compares names with case" {
            # On any other instance the test below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "adds the login only to the role of the name given" {
            $splatAddCaseRole = @{
                SqlInstance = $csInstance
                ServerRole  = $csUpperRole
                Login       = $csLogin
            }
            Add-DbaServerRoleMember @splatAddCaseRole
            $WarnVar | Should -BeNullOrEmpty
            $membershipQuery = @"
SELECT r.name AS RoleName
FROM sys.server_role_members AS m
JOIN sys.server_principals AS r ON r.principal_id = m.role_principal_id
JOIN sys.server_principals AS l ON l.principal_id = m.member_principal_id
WHERE l.name = N'$csLogin'
"@
            $memberOf = @($csServer.Query($membershipQuery, "master").RoleName)
            $memberOf -ccontains $csUpperRole | Should -BeTrue
            $memberOf -ccontains $csLowerRole | Should -BeFalse
        }

        It "adds the login only to the role of the name given for a piped instance name" {
            "$csInstance" | Add-DbaServerRoleMember -ServerRole $csLowerRole -Login $csPipedLogin
            $WarnVar | Should -BeNullOrEmpty
            $membershipQuery = @"
SELECT r.name AS RoleName
FROM sys.server_role_members AS m
JOIN sys.server_principals AS r ON r.principal_id = m.role_principal_id
JOIN sys.server_principals AS l ON l.principal_id = m.member_principal_id
WHERE l.name = N'$csPipedLogin'
"@
            @($csServer.Query($membershipQuery, "master").RoleName) | Should -BeExactly $csLowerRole
        }
    }
}