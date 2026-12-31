#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaDbDbccOpenTran",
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
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "Gets results for Open Transactions" {
        BeforeAll {
            $props = @(
                "ComputerName",
                "InstanceName",
                "SqlInstance",
                "Database",
                "Cmd",
                "Output",
                "Field",
                "Data"
            )
        }

        It "returns results for DBCC OPENTRAN" {
            $result = Get-DbaDbDbccOpenTran -SqlInstance $TestConfig.InstanceSingle
            $result | Should -Not -BeNullOrEmpty
        }

        It "returns multiple results" {
            $result = Get-DbaDbDbccOpenTran -SqlInstance $TestConfig.InstanceSingle
            $result.Count | Should -BeGreaterThan 0
        }

        It "Should return all expected properties" {
            $result = Get-DbaDbDbccOpenTran -SqlInstance $TestConfig.InstanceSingle
            foreach ($prop in $props) {
                $result[0].PSObject.Properties[$prop].Name | Should -Be $prop
            }
        }

        It "returns results for a specific database" {
            $result = Get-DbaDbDbccOpenTran -SqlInstance $TestConfig.InstanceSingle -Database tempDB
            $tempDB = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database tempDB

            $result | Should -Not -BeNullOrEmpty
            $result.Database | Get-Unique | Should -Be "tempDB"
            $result.DatabaseId | Get-Unique | Should -Be $tempDB.Id
        }
    }

    Context "Database name with an apostrophe and a closing bracket" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $oddDbName = "dbatoolsci_odd's]opentran_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $oddDbName

            # A transaction that stays open while the command runs, on a connection of its own
            $tranServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -NonPooledConnection
            $quotedDbName = "[$($oddDbName.Replace("]", "]]"))]"
            $null = $tranServer.Query("CREATE TABLE $quotedDbName.dbo.opentran (id INT)")
            $tranServer.ConnectionContext.BeginTransaction()
            $null = $tranServer.Query("INSERT INTO $quotedDbName.dbo.opentran VALUES (1)")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $tranServer.ConnectionContext.RollBackTransaction()
            $null = $tranServer | Disconnect-DbaInstance
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "returns the open transaction" {
            $result = @(Get-DbaDbDbccOpenTran -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName)
            $WarnVar | Should -BeNullOrEmpty
            $result.Database | Select-Object -Unique | Should -BeExactly $oddDbName
            $result.Output | Select-Object -Unique | Should -Be "Oldest active transaction"
        }
    }
}