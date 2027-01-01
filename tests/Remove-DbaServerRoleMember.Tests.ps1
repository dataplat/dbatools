#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Remove-DbaServerRoleMember",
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
        # instance, so InstanceCaseSensitive comes from a lab configuration, and these tests skip themselves everywhere else.
        # The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $login1 = "dbatoolsci_login1_$(Get-Random)"
        $login2 = "dbatoolsci_login2_$(Get-Random)"
        $customServerRole = "dbatoolsci_customrole_$(Get-Random)"
        $customServerRole2 = "dbatoolsci_customrole2_$(Get-Random)"
        $fixedServerRoles = "dbcreator", "processadmin"

        $splatPassword = @{
            String      = "Password1234!"
            AsPlainText = $true
            Force       = $true
        }
        $password = ConvertTo-SecureString @splatPassword

        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login1 -Password $password
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login2 -Password $password
        $null = New-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $customServerRole, $customServerRole2 -Owner sa
        Add-DbaServerRoleMember -SqlInstance $server -ServerRole $fixedServerRoles -Login $login1, $login2
        Add-DbaServerRoleMember -SqlInstance $server -ServerRole $customServerRole, $customServerRole2 -Login $login1, $login2
        Add-DbaServerRoleMember -SqlInstance $server -ServerRole $customServerRole2 -Role $fixedServerRoles

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login1, $login2
        $null = Remove-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $customServerRole, $customServerRole2

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Functionality" {
        It "Removes Login from Role" {
            Remove-DbaServerRoleMember -SqlInstance $TestConfig.InstanceSingle -ServerRole $fixedServerRoles[0] -Login $login1
            $roleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles[0]

            $roleAfter.Role | Should -Be $fixedServerRoles[0]
            $roleAfter.EnumMemberNames().Contains($login1) | Should -Be $false
            $roleAfter.EnumMemberNames().Contains($login2) | Should -Be $true
        }

        It "Removes Login from Multiple Roles" {
            $serverRoles = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles
            Remove-DbaServerRoleMember -SqlInstance $TestConfig.InstanceSingle -ServerRole $fixedServerRoles -Login $login1

            $roleDBAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles
            $roleDBAfter.Count | Should -Be $serverRoles.Count
            $roleDBAfter.Login -contains $login1 | Should -Be $false
            $roleDBAfter.Login -contains $login2 | Should -Be $true
        }

        It "Removes Custom Server-Level Role Membership" {
            Remove-DbaServerRoleMember -SqlInstance $TestConfig.InstanceSingle -ServerRole $customServerRole -Role $fixedServerRoles[-1]
            $roleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles[-1]

            $roleAfter.Role | Should -Be $fixedServerRoles[-1]
            $roleAfter.EnumMemberNames().Contains($customServerRole) | Should -Be $false
        }

        It "Removes Login from Roles via piped input from Get-DbaServerRole" {
            $serverRole = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles[0]
            $serverRole | Remove-DbaServerRoleMember -Login $login2

            $roleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles[0]
            $roleAfter.EnumMemberNames().Contains($login2) | Should -Be $false
        }

        It "Removes a piped server role from the role of -Role" {
            $serverRole = Get-DbaServerRole -SqlInstance $server -ServerRole $customServerRole2
            $serverRole | Remove-DbaServerRoleMember -Role $fixedServerRoles[1]

            $WarnVar | Should -BeNullOrEmpty
            $roleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles[1]
            $roleAfter.EnumMemberNames() | Should -Not -Contain $customServerRole2
        }

        It "Removes the login and the role of -Role for a piped server role" {
            $serverRole = Get-DbaServerRole -SqlInstance $server -ServerRole $customServerRole2
            $serverRole | Remove-DbaServerRoleMember -Login $login2 -Role $fixedServerRoles[0]

            $WarnVar | Should -BeNullOrEmpty
            $roleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $customServerRole2
            $roleAfter.EnumMemberNames() | Should -Not -Contain $login2
            $roleAfter.EnumMemberNames() | Should -Contain $login1
            $fixedRoleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $fixedServerRoles[0]
            $fixedRoleAfter.EnumMemberNames() | Should -Not -Contain $customServerRole2
        }

        It "Processes every server role of -InputObject once" {
            $serverRoles = Get-DbaServerRole -SqlInstance $server -ServerRole $customServerRole, $customServerRole2
            $output = Remove-DbaServerRoleMember -InputObject $serverRoles -Login $login1 -Verbose 4>&1

            $WarnVar | Should -BeNullOrEmpty
            @($output | Where-Object { "$PSItem" -match "\] Removing login $login1 from server-level role" }).Count | Should -Be 2
            $rolesAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $customServerRole, $customServerRole2
            foreach ($roleAfter in $rolesAfter) {
                $roleAfter.EnumMemberNames() | Should -Not -Contain $login1
            }
        }

        It "Removes Login from Role for a piped instance name" {
            "$($TestConfig.InstanceSingle)" | Remove-DbaServerRoleMember -ServerRole $customServerRole -Login $login2

            $WarnVar | Should -BeNullOrEmpty
            $roleAfter = Get-DbaServerRole -SqlInstance $server -ServerRole $customServerRole
            $roleAfter.EnumMemberNames() | Should -Not -Contain $login2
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

        # With -WhatIf, because a regression would remove the login from every server role. -WhatIf keeps it to the message,
        # and the missing warning fails the test.
        It "changes no membership for -ServerRole <CaseName> and a piped instance name" -ForEach $emptyRoleCases {
            "$($TestConfig.InstanceSingle)" | Remove-DbaServerRoleMember -ServerRole $RoleValue -Login $login1 -WhatIf -WarningAction SilentlyContinue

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
            Remove-DbaServerRoleMember @splatEmptyRole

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
            $splatCsLogin = @{
                SqlInstance = $csServer
                Login       = $csLogin, $csPipedLogin
                Password    = $password
            }
            $null = New-DbaLogin @splatCsLogin
            foreach ($csRole in $csUpperRole, $csLowerRole) {
                $null = $csServer.Query("CREATE SERVER ROLE [$csRole]", "master")
                foreach ($csMember in $csLogin, $csPipedLogin) {
                    $null = $csServer.Query("ALTER SERVER ROLE [$csRole] ADD MEMBER [$csMember]", "master")
                }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The logins first, so that the roles have no member left when they are dropped.
            foreach ($csMember in $csLogin, $csPipedLogin) {
                $null = $csServer.Query("IF SUSER_ID(N'$csMember') IS NOT NULL DROP LOGIN [$csMember]", "master")
            }
            foreach ($csRole in $csUpperRole, $csLowerRole) {
                $null = $csServer.Query("IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'$csRole' AND type = 'R') DROP SERVER ROLE [$csRole]", "master")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs on an instance that compares names with case" {
            # On any other instance the tests below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "removes the login only from the role of the name given" {
            $splatRemoveCaseRole = @{
                SqlInstance = $csInstance
                ServerRole  = $csUpperRole
                Login       = $csLogin
            }
            Remove-DbaServerRoleMember @splatRemoveCaseRole
            $WarnVar | Should -BeNullOrEmpty
            $membershipQuery = @"
SELECT r.name AS RoleName
FROM sys.server_role_members AS m
JOIN sys.server_principals AS r ON r.principal_id = m.role_principal_id
JOIN sys.server_principals AS l ON l.principal_id = m.member_principal_id
WHERE l.name = N'$csLogin'
"@
            @($csServer.Query($membershipQuery, "master").RoleName) | Should -BeExactly $csLowerRole
        }

        It "removes the login only from the role of the name given for a piped instance name" {
            "$csInstance" | Remove-DbaServerRoleMember -ServerRole $csLowerRole -Login $csPipedLogin
            $WarnVar | Should -BeNullOrEmpty
            $membershipQuery = @"
SELECT r.name AS RoleName
FROM sys.server_role_members AS m
JOIN sys.server_principals AS r ON r.principal_id = m.role_principal_id
JOIN sys.server_principals AS l ON l.principal_id = m.member_principal_id
WHERE l.name = N'$csPipedLogin'
"@
            @($csServer.Query($membershipQuery, "master").RoleName) | Should -BeExactly $csUpperRole
        }
    }
}