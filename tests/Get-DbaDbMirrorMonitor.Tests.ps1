#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaDbMirrorMonitor",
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
                "InputObject",
                "Update",
                "LimitResults",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # Every row is calculated with the one before it, so 1002 rows of history give 1001 results.
        $limitCases = @(
            @{ Limit = "Last100Rows"; Expected = 100 }
            @{ Limit = "Last500Rows"; Expected = 500 }
            @{ Limit = "Last1000Rows"; Expected = 1000 }
            @{ Limit = "Last1000000Rows"; Expected = 1001 }
        )
    }

    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # The table can hold the history of other databases, so it is only dropped when this test is known to have created it.
        $tableCreated = $false
        $dbName = "dbatoolsci_odd's]monitor_$(Get-Random)"
        $dbNameLiteral = $dbName.Replace("'", "''")
        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $null = New-DbaDatabase -SqlInstance $server -Name $dbName

        # The history is all that the command reads, so no mirroring is needed. SQL Server creates the table of the history
        # with the first update, also when it then refuses the update because the database is not mirrored.
        $tableExisted = $server.Query("SELECT OBJECT_ID(N'msdb.dbo.dbm_monitor_data') AS id").id -isnot [System.DBNull]
        try {
            $null = $server.Query("EXEC msdb.sys.sp_dbmmonitorupdate N'$dbNameLiteral'")
        } catch {
            # The insert below fails if the table is missing for another reason.
        }
        $tableCreated = -not $tableExisted
        $insertHistory = "
            WITH numbers AS (SELECT TOP (1002) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n FROM sys.all_columns a CROSS JOIN sys.all_columns b)
            INSERT INTO msdb.dbo.dbm_monitor_data
                (database_id, role, status, witness_status, log_flush_rate, send_queue_size, send_rate, redo_queue_size, redo_rate, transaction_delay, transactions_per_sec, time, end_of_log_lsn, failover_lsn, local_time)
            SELECT DB_ID(N'$dbNameLiteral'), 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, DATEADD(SECOND, -n, GETUTCDATE()), 1, 1, DATEADD(SECOND, -n, GETDATE())
            FROM numbers;"
        $null = $server.Query($insertHistory)

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        if ($tableCreated) {
            $null = $server.Query("IF OBJECT_ID(N'msdb.dbo.dbm_monitor_data') IS NOT NULL DROP TABLE msdb.dbo.dbm_monitor_data")
        } else {
            $null = $server.Query("IF OBJECT_ID(N'msdb.dbo.dbm_monitor_data') IS NOT NULL DELETE FROM msdb.dbo.dbm_monitor_data WHERE database_id = DB_ID(N'$dbNameLiteral')")
        }
        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    It "returns the last row of a database with a special name" {
        $results = @(Get-DbaDbMirrorMonitor -SqlInstance $TestConfig.InstanceSingle -Database $dbName -LimitResults LastRow)
        $WarnVar | Should -BeNullOrEmpty
        $results | Should -HaveCount 1
        $results[0].DatabaseName | Should -BeExactly $dbName
        $results[0].Role | Should -Be 1
        $results[0].MirroringState | Should -Be 4
    }

    It "returns <Expected> rows for <Limit>" -ForEach $limitCases {
        $results = @(Get-DbaDbMirrorMonitor -SqlInstance $TestConfig.InstanceSingle -Database $dbName -LimitResults $Limit)
        $WarnVar | Should -BeNullOrEmpty
        $results | Should -HaveCount $Expected
    }
}
