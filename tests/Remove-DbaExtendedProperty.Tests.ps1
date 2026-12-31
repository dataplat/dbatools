#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Remove-DbaExtendedProperty",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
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

        $random = Get-Random
        $InstanceSingle = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $null = Get-DbaProcess -SqlInstance $InstanceSingle | Where-Object Program -match dbatools | Stop-DbaProcess -WarningAction SilentlyContinue
        $newDbName = "dbatoolsci_newdb_$random"
        $db = New-DbaDatabase -SqlInstance $InstanceSingle -Name $newDbName

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $null = $db | Remove-DbaDatabase

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "commands work as expected" {
        It "works" {
            $ep = $db | Add-DbaExtendedProperty -Name "Test_Database_Name" -Value $newDbName
            $results = $ep | Remove-DbaExtendedProperty
            $results.Name | Should -Be "Test_Database_Name"
            $results.Status | Should -Be "Dropped"
        }
    }

    Context "Properties of a table" {
        BeforeAll {
            $propertyQuery = "SELECT class_desc, name FROM sys.extended_properties"
        }

        BeforeEach {
            $setupQuery = "
                IF SCHEMA_ID(N'odd''s]schema') IS NULL EXEC(N'CREATE SCHEMA [odd''s]]schema]');
                DROP TABLE IF EXISTS [odd's]]schema].[odd's]]table];
                CREATE TABLE [odd's]]schema].[odd's]]table] (id INT);
                IF NOT EXISTS (SELECT 1 FROM sys.extended_properties WHERE class = 0 AND name = N'shared')
                    EXEC sp_addextendedproperty @name = N'shared', @value = N'database';
                EXEC sp_addextendedproperty @name = N'shared', @value = N'table', @level0type = N'SCHEMA', @level0name = N'odd''s]schema', @level1type = N'TABLE', @level1name = N'odd''s]table';
                EXEC sp_addextendedproperty @name = N'odd''s]property', @value = N'table', @level0type = N'SCHEMA', @level0name = N'odd''s]schema', @level1type = N'TABLE', @level1name = N'odd''s]table';"
            $null = Invoke-DbaQuery -SqlInstance $InstanceSingle -Database $newDbName -Query $setupQuery -EnableException
            $oddTable = Get-DbaDbTable -SqlInstance $InstanceSingle -Database $newDbName | Where-Object Name -eq "odd's]table"
        }

        It "drops the property of the table and not the one of the database" {
            $results = @($oddTable | Get-DbaExtendedProperty -Name shared | Remove-DbaExtendedProperty)
            $WarnVar | Should -BeNullOrEmpty
            $results | Should -HaveCount 1
            $results[0].ParentName | Should -Be "odd's]table"

            $left = @(Invoke-DbaQuery -SqlInstance $InstanceSingle -Database $newDbName -Query $propertyQuery)
            ($left | Where-Object name -eq "shared").class_desc | Should -Be "DATABASE"
        }

        It "drops all properties of the table in one pipeline" {
            $results = @($oddTable | Get-DbaExtendedProperty | Remove-DbaExtendedProperty)
            $WarnVar | Should -BeNullOrEmpty
            $results | Should -HaveCount 2
            $results.Name | Should -Contain "odd's]property"

            $left = @(Invoke-DbaQuery -SqlInstance $InstanceSingle -Database $newDbName -Query $propertyQuery)
            $left | Where-Object class_desc -eq "OBJECT_OR_COLUMN" | Should -BeNullOrEmpty
            $left | Where-Object class_desc -eq "DATABASE" | Should -HaveCount 1
        }
    }
}
