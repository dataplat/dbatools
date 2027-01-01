#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Revoke-DbaAgPermission",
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
                "AvailabilityGroup",
                "Type",
                "Permission",
                "InputObject",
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

        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceHadr -InputFile "$($TestConfig.appveyorlabrepo)\sql2008-scripts\logins.sql" -ErrorAction SilentlyContinue
        $agname = "dbatoolsci_ag_revoke"

        $splatAvailabilityGroup = @{
            Primary      = $TestConfig.InstanceHadr
            Name         = $agname
            ClusterType  = "None"
            FailoverMode = "Manual"
            Certificate  = "dbatoolsci_AGCert"
        }
        $null = New-DbaAvailabilityGroup @splatAvailabilityGroup

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }
    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $null = Remove-DbaAvailabilityGroup -SqlInstance $TestConfig.InstanceHadr -AvailabilityGroup $agname
        $null = Get-DbaEndpoint -SqlInstance $TestConfig.InstanceHadr -Type DatabaseMirroring | Remove-DbaEndpoint
        $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceHadr -Login "claudio", "port", "tester"

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }
    Context "revokes big perms" {
        It "returns results with proper data" {
            $results = Get-DbaLogin -SqlInstance $TestConfig.InstanceHadr -Login tester | Revoke-DbaAgPermission -Type EndPoint
            $results.Status | Should -Be "Success"
        }
    }

    Context "revokes CreateAnyDatabase on an availability group" {
        BeforeAll {
            # No catalog view shows the permission, so the statements the command sends are recorded while they run
            $agServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceHadr
            $agServer.ConnectionContext.SqlExecutionModes = [Microsoft.SqlServer.Management.Common.SqlExecutionModes]::ExecuteAndCaptureSql
            $splatRevokeCreate = @{
                SqlInstance       = $agServer
                Type              = "AvailabilityGroup"
                AvailabilityGroup = $agname
                Permission        = "CreateAnyDatabase"
            }
            $null = Revoke-DbaAgPermission @splatRevokeCreate
            $capturedSql = @($agServer.ConnectionContext.CapturedSql.Text)
            $agServer.ConnectionContext.SqlExecutionModes = [Microsoft.SqlServer.Management.Common.SqlExecutionModes]::ExecuteSql
        }

        It "denies CREATE ANY DATABASE on the availability group" {
            $capturedSql | Where-Object { $PSItem -match "ALTER AVAILABILITY GROUP \[$agname\] DENY CREATE ANY DATABASE" } | Should -Not -BeNullOrEmpty
        }
    }

    Context "When a login does not exist" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A Windows group that every computer has, so a login could be created for it
            $missingGroup = "BUILTIN\Guests"
            if (Get-DbaLogin -SqlInstance $TestConfig.InstanceHadr -Login $missingGroup) {
                throw "The instance already has a login for $missingGroup"
            }
            $endpointPermission = @"
SELECT COUNT(*)
FROM sys.server_permissions AS p
JOIN sys.server_principals AS l ON l.principal_id = p.grantee_principal_id
WHERE p.class_desc = 'ENDPOINT' AND p.type = 'CO' AND l.name = 'tester'
"@

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        BeforeEach {
            $null = Grant-DbaAgPermission -SqlInstance $TestConfig.InstanceHadr -Login tester -Type Endpoint -Permission Connect -EnableException
        }

        AfterEach {
            Get-DbaLogin -SqlInstance $TestConfig.InstanceHadr -Login $missingGroup | Remove-DbaLogin -EnableException
        }

        It "Warns and does not create the login" {
            $results = Revoke-DbaAgPermission -SqlInstance $TestConfig.InstanceHadr -Login $missingGroup -Type Endpoint -WarningAction SilentlyContinue
            $WarnVar | Should -BeLike "*Login $missingGroup does not exist*"
            $results | Should -BeNullOrEmpty
            Get-DbaLogin -SqlInstance $TestConfig.InstanceHadr -Login $missingGroup | Should -BeNullOrEmpty
        }

        It "Still revokes the permission from the logins that exist" {
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceHadr -Query $endpointPermission -As SingleValue | Should -Be 1
            $results = Revoke-DbaAgPermission -SqlInstance $TestConfig.InstanceHadr -Login $missingGroup, tester -Type Endpoint -WarningAction SilentlyContinue
            $WarnVar | Should -BeLike "*Login $missingGroup does not exist*"
            $results.Name | Should -Be "tester"
            $results.Status | Should -Be "Success"
            Get-DbaLogin -SqlInstance $TestConfig.InstanceHadr -Login $missingGroup | Should -BeNullOrEmpty
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceHadr -Query $endpointPermission -As SingleValue | Should -Be 0
        }

        It "Throws with -EnableException and does not create the login" {
            { Revoke-DbaAgPermission -SqlInstance $TestConfig.InstanceHadr -Login $missingGroup -Type Endpoint -EnableException } | Should -Throw "*does not exist*"
            Get-DbaLogin -SqlInstance $TestConfig.InstanceHadr -Login $missingGroup | Should -BeNullOrEmpty
        }
    }
}