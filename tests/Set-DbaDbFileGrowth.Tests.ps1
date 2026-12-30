#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Set-DbaDbFileGrowth",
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
                "GrowthType",
                "Growth",
                "FileType",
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

        # Create a test database for file growth operations
        $testDbName = "dbatoolsci_filegrowthtests"
        $splatNewDatabase = @{
            SqlInstance = $TestConfig.InstanceSingle
            Name        = $testDbName
        }
        $newdb = New-DbaDatabase @splatNewDatabase

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Clean up the test database
        $splatRemoveDatabase = @{
            SqlInstance = $TestConfig.InstanceSingle
            Database    = $testDbName
        }
        Remove-DbaDatabase @splatRemoveDatabase

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Should return file information for only test database" {
        BeforeAll {
            $splatSetFileGrowth = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $testDbName
            }
            $allResults = Set-DbaDbFileGrowth @splatSetFileGrowth
            $result = $allResults | Select-Object -First 1
        }

        It "returns the proper info" {
            $result.Database | Should -Be $testDbName
            $result.GrowthType | Should -Be "kb"
        }

        It "returns one result per file" {
            # A $null written by the command would be counted here
            $testDbFiles = Get-DbaDbFile -SqlInstance $TestConfig.InstanceSingle -Database $testDbName
            @($allResults).Count | Should -Be @($testDbFiles).Count
        }
    }

    Context "Supports piping" {
        BeforeAll {
            $result = Get-DbaDatabase $TestConfig.InstanceSingle -Database $testDbName | Set-DbaDbFileGrowth | Select-Object -First 1
        }

        It "returns only test database files" {
            $result.Database | Should -Be $testDbName
        }
    }

    Context "Logical file name with an apostrophe and a closing bracket" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $oddFileName = "dbatoolsci_odd's]file"
            $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            $null = $server.Query("ALTER DATABASE [$testDbName] MODIFY FILE (NAME = N'$testDbName', NEWNAME = N'$($oddFileName.Replace("'", "''"))')")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "sets the growth of the file" {
            $results = @(Set-DbaDbFileGrowth -SqlInstance $TestConfig.InstanceSingle -Database $testDbName -FileType Data -Growth 128)
            $WarnVar | Should -BeNullOrEmpty
            $results | Should -HaveCount 1
            $results[0].File | Should -Be $oddFileName
            # The growth is stored in pages of 8 KB
            $server.Query("SELECT growth FROM sys.database_files WHERE type = 0", $testDbName).growth | Should -Be 16384
        }
    }
}