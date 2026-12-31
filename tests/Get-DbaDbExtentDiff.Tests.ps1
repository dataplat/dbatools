#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaDbExtentDiff",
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
                "ExcludeDatabase",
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

        # Set variables. They are available in all the It blocks.
        $dbname = "dbatoolsci_test_$(Get-Random)"

        # Create the objects.
        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $server.Query("Create Database [$dbname]")

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created object.
        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbname

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Gets Changed Extents for Multiple Databases" {
        BeforeAll {
            $multiDbResults = Get-DbaDbExtentDiff -SqlInstance $TestConfig.InstanceSingle
        }

        It "Gets results" {
            $multiDbResults | Should -Not -BeNullOrEmpty
        }

        It "Should have extents for each database" {
            foreach ($row in $multiDbResults) {
                $row.ExtentsTotal | Should -BeGreaterThan 0
            }
        }

        It "Should have extents changed for each database" {
            foreach ($row in $multiDbResults) {
                $row.ExtentsChanged | Should -BeGreaterOrEqual 0
            }
        }
    }

    Context "The connection of the caller is left alone (#10554)" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $callerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -NonPooledConnection
            $null = $callerServer.ConnectionContext.ExecuteNonQuery("CREATE TABLE #dbatoolsci_marker (id INT)")

            $null = Get-DbaDbExtentDiff -SqlInstance $callerServer -Database $dbname

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $callerServer | Disconnect-DbaInstance

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "leaves the connection open, so the session survives" {
            { $callerServer.ConnectionContext.ExecuteScalar("SELECT COUNT(*) FROM #dbatoolsci_marker") } | Should -Not -Throw
        }

        It "leaves the connection in the database it was on" {
            $callerServer.ConnectionContext.ExecuteScalar("SELECT DB_NAME()") | Should -Be "master"
        }
    }

    Context "Gets Changed Extents for Single Database" {
        BeforeAll {
            $singleDbResults = Get-DbaDbExtentDiff -SqlInstance $TestConfig.InstanceSingle -Database $dbname
        }

        It "Gets results" {
            $singleDbResults | Should -Not -BeNullOrEmpty
        }

        It "Should have extents for $dbname" {
            $singleDbResults.ExtentsTotal | Should -BeGreaterThan 0
        }

        It "Should have extents changed for $dbname" {
            $singleDbResults.ExtentsChanged | Should -BeGreaterOrEqual 0
        }
    }

    Context "Database name with an apostrophe and a closing bracket" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $oddDbName = "dbatoolsci_odd's]extent"
            $null = $server.Query("CREATE DATABASE [$($oddDbName.Replace("]", "]]"))]")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "returns the extents" {
            $result = @(Get-DbaDbExtentDiff -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName)
            $WarnVar | Should -BeNullOrEmpty
            $result | Should -HaveCount 1
            $result[0].DatabaseName | Should -Be $oddDbName
            $result[0].ExtentsTotal | Should -BeGreaterThan 0
        }

        It "returns the extents with the query for builds before SQL Server 2016 SP2" {
            # No test instance is that old, but DBCC PAGE works on all versions. So only the version of the real server is changed.
            $oldServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            $oldServer | Add-Member -Force -MemberType NoteProperty -Name Version -Value ([version]"13.0.4001")
            Mock -ModuleName dbatools -CommandName Connect-DbaInstance -MockWith { $oldServer }

            $result = @(Get-DbaDbExtentDiff -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName)
            $WarnVar | Should -BeNullOrEmpty
            Should -Invoke -ModuleName dbatools -CommandName Connect-DbaInstance -Times 1 -Exactly
            $result | Should -HaveCount 1
            $result[0].DatabaseName | Should -Be $oddDbName
            $result[0].ExtentsTotal | Should -BeGreaterThan 0
            $result[0].ExtentsChanged | Should -BeGreaterThan 0
        }
    }
}