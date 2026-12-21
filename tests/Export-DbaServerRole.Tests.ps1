#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Export-DbaServerRole",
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
                "InputObject",
                "ScriptingOptionsObject",
                "ServerRole",
                "ExcludeServerRole",
                "ExcludeFixedRole",
                "IncludeRoleMember",
                "Path",
                "FilePath",
                "Passthru",
                "BatchSeparator",
                "NoClobber",
                "Append",
                "NoPrefix",
                "Encoding",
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

        # Create a directory for test output files
        $AltExportPath = "$env:USERPROFILE\Documents"
        $outputFile = "$AltExportPath\Dbatoolsci_ServerRole.sql"

        # Create test objects
        $random = Get-Random
        $login1 = "dbatoolsci_exportdbaserverrole_login1$random"
        $svRole = "dbatoolsci_ScriptPermissions$random"

        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $null = $server.Query("CREATE LOGIN [$login1] WITH PASSWORD = 'GoodPass1234!'")
        $null = $server.Query("CREATE SERVER ROLE [$svRole] AUTHORIZATION [$login1]")
        $null = $server.Query("ALTER SERVER ROLE [dbcreator] ADD MEMBER [$svRole]")
        $null = $server.Query("GRANT CREATE TRACE EVENT NOTIFICATION TO [$svRole]")
        $null = $server.Query("DENY SELECT ALL USER SECURABLES TO [$svRole]")
        $null = $server.Query("GRANT VIEW ANY DEFINITION TO [$svRole]")
        $null = $server.Query("GRANT VIEW ANY DATABASE TO [$svRole]")

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created objects.
        $null = Remove-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $svRole
        $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login1

        # Remove test files
        Remove-Item -Path $outputFile -ErrorAction SilentlyContinue

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Check if output file was created" {
        BeforeAll {
            $null = Export-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -FilePath $outputFile
        }

        It "Exports results to one sql file" {
            @(Get-ChildItem $outputFile).Count | Should -BeExactly 1
        }

        It "Exported file is bigger than 0" {
            (Get-ChildItem $outputFile).Length | Should -BeGreaterThan 0
        }
    }

    Context "Check using piped input created" {
        BeforeAll {
            $role = Get-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $svRole
            $null = $role | Export-DbaServerRole -FilePath $outputFile
            $results = $role | Export-DbaServerRole -Passthru
        }

        It "Exports results to one sql file" {
            @(Get-ChildItem $outputFile).Count | Should -BeExactly 1
        }

        It "Exported file is bigger than 0" {
            (Get-ChildItem $outputFile).Length | Should -BeGreaterThan 0
        }

        It "should include the defined BatchSeparator" {
            $results -match "GO" | Should -BeTrue
        }

        It "should include the role" {
            $results -match "CREATE SERVER ROLE \[$svRole\]" | Should -BeTrue
        }

        It "should include ADD MEMBER" {
            $results -match "ALTER SERVER ROLE \[dbcreator\] ADD MEMBER \[$svRole\]" | Should -BeTrue
        }

        It "should include GRANT CREATE TRACE EVENT" {
            $results -match "GRANT CREATE TRACE EVENT NOTIFICATION TO \[$svRole\]" | Should -BeTrue
        }

        It "should include DENY SELECT ALL USER SECURABLES" {
            $results -match "DENY SELECT ALL USER SECURABLES TO \[$svRole\]" | Should -BeTrue
        }

        It "should include VIEW ANY DEFINITION" {
            $results -match "GRANT VIEW ANY DEFINITION TO \[$svRole\];" | Should -BeTrue
        }

        It "should include GRANT VIEW ANY DATABASE" {
            $results -match "GRANT VIEW ANY DATABASE TO \[$svRole\];" | Should -BeTrue
        }
    }

    Context "Names that have to be quoted" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $quotedRole = "dbatoolsci_ro'le]$random"
            $quotedLogin = "dbatoolsci_lo'gin]$random"
            $roleIdentifier = "[" + $quotedRole.Replace("]", "]]") + "]"
            $loginIdentifier = "[" + $quotedLogin.Replace("]", "]]") + "]"

            $null = $server.Query("CREATE LOGIN $loginIdentifier WITH PASSWORD = 'GoodPass1234!'")
            $null = $server.Query("CREATE SERVER ROLE $roleIdentifier")
            $null = $server.Query("ALTER SERVER ROLE $roleIdentifier ADD MEMBER $loginIdentifier")
            $null = $server.Query("GRANT VIEW ANY DEFINITION TO $roleIdentifier")
            $null = $server.Query("DENY ALTER TRACE TO $roleIdentifier")

            $splatRoleState = @{
                SqlInstance  = $server
                SqlParameter = @{ roleName = $quotedRole }
                Query        = @"
SELECT (state_desc + N' ' + permission_name) COLLATE DATABASE_DEFAULT AS Entry
FROM sys.server_permissions
WHERE SUSER_NAME(grantee_principal_id) = @roleName
UNION ALL
SELECT N'MEMBER ' + SUSER_NAME(member_principal_id)
FROM sys.server_role_members
WHERE SUSER_NAME(role_principal_id) = @roleName
ORDER BY Entry
"@
            }
            $stateBefore = (Invoke-DbaQuery @splatRoleState).Entry

            $splatExport = @{
                SqlInstance       = $TestConfig.InstanceSingle
                ServerRole        = $quotedRole
                IncludeRoleMember = $true
                Passthru          = $true
            }
            $exportedScript = (Export-DbaServerRole @splatExport) -join [Environment]::NewLine

            $null = $server.Query("ALTER SERVER ROLE $roleIdentifier DROP MEMBER $loginIdentifier")
            $null = $server.Query("DROP SERVER ROLE $roleIdentifier")
            $stateDropped = (Invoke-DbaQuery @splatRoleState).Entry

            $null = Invoke-DbaQuery -SqlInstance $server -Query $exportedScript
            $stateAfter = (Invoke-DbaQuery @splatRoleState).Entry

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaServerRole -SqlInstance $TestConfig.InstanceSingle -ServerRole $quotedRole
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $quotedLogin

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "exports a script that recreates the role with its permissions and members" {
            @($stateBefore).Count | Should -Be 3
            $stateDropped | Should -BeNullOrEmpty
            $stateAfter | Should -Be $stateBefore
        }
    }
}