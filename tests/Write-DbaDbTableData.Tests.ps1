#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Write-DbaDbTableData",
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
                "Table",
                "Schema",
                "BatchSize",
                "NotifyAfter",
                "AutoCreateTable",
                "NoTableLock",
                "CheckConstraints",
                "FireTriggers",
                "KeepIdentity",
                "KeepNulls",
                "Truncate",
                "BulkCopyTimeOut",
                "ColumnMap",
                "EnableException",
                "UseDynamicStringLength"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $random = Get-Random
        $dbName = "dbatoolsci_writedbadaatable$random"
        $server.Query("CREATE DATABASE $dbName")

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $null = Get-DbaDatabase -SqlInstance $server -Database $dbName | Remove-DbaDatabase

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    # calling random function to throw data into a table
    It "defaults to dbo if no schema is specified" {
        Get-ChildItem | Select-Object -First 5 Name, Length, LastWriteTime | Write-DbaDbTableData -SqlInstance $TestConfig.InstanceSingle -Database $dbName -Table "childitem" -AutoCreateTable

        # Refresh tables to ensure we see the newly created objects
        $server.Databases[$dbName].Tables.Refresh()

        ($server.Databases[$dbName].Tables | Where-Object { $PSItem.Schema -eq "dbo" -and $PSItem.Name -eq "childitem" }).Count | Should -Be 1
    }

    It "automatically creates schema when using AutoCreateTable" {
        $schemaName = "testschema$random"
        $tableName = "testtable$random"

        $splatWrite = @{
            SqlInstance     = $TestConfig.InstanceSingle
            Database        = $dbName
            Schema          = $schemaName
            Table           = $tableName
            AutoCreateTable = $true
        }
        Get-ChildItem | Select-Object -First 5 Name, Length, LastWriteTime | Write-DbaDbTableData @splatWrite

        # Refresh schemas and tables to ensure we see the newly created objects
        $server.Databases[$dbName].Schemas.Refresh()
        $server.Databases[$dbName].Tables.Refresh()

        # Verify schema was created
        $server.Databases[$dbName].Schemas.Name | Should -Contain $schemaName

        # Verify table was created in the correct schema
        ($server.Databases[$dbName].Tables | Where-Object { $PSItem.Schema -eq $schemaName -and $PSItem.Name -eq $tableName }).Count | Should -Be 1

        # Verify data is accessible and was written successfully
        $query = "SELECT COUNT(*) as RowTotal FROM [$schemaName].[$tableName]"
        $result = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $dbName -Query $query
        $result.RowTotal | Should -Be 5
    }

    It "skips schema creation for temp tables" {
        $tableName = "##globaltemptest$random"

        $splatWrite = @{
            SqlInstance     = $TestConfig.InstanceSingle
            Database        = "tempdb"
            Table           = $tableName
            AutoCreateTable = $true
        }
        Get-ChildItem | Select-Object -First 5 Name, Length, LastWriteTime | Write-DbaDbTableData @splatWrite

        # If the table exists and was created successfully, we should be able to query it
        $query = "SELECT TOP 1 * FROM [$tableName]"
        { Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database tempdb -Query $query -EnableException } | Should -Not -Throw
    }

    It "writes nothing to the output after a global temp table on a connected server" {
        $tableName = "##outputtest$random"
        $serverMaster = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -Database master

        $splatWrite = @{
            SqlInstance     = $serverMaster
            Table           = $tableName
            AutoCreateTable = $true
        }
        $results = Get-ChildItem | Select-Object -First 5 Name, Length | Write-DbaDbTableData @splatWrite

        @($results).Count | Should -Be 0
        $result = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database tempdb -Query "SELECT COUNT(*) AS RowTotal FROM [$tableName]"
        $result.RowTotal | Should -Be 5
    }

    It "does not fail after a global temp table in another database than tempdb on an instance name" {
        $tableName = "##instancenametest$random"

        $splatWrite = @{
            SqlInstance     = $TestConfig.InstanceSingle
            Database        = "master"
            Table           = $tableName
            AutoCreateTable = $true
            # The failure was an error of PowerShell itself and not a warning of dbatools, so only ErrorAction makes it fail the test.
            ErrorAction     = "Stop"
        }
        $results = Get-ChildItem | Select-Object -First 5 Name, Length | Write-DbaDbTableData @splatWrite

        @($results).Count | Should -Be 0
        $result = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database tempdb -Query "SELECT COUNT(*) AS RowTotal FROM [$tableName]"
        $result.RowTotal | Should -Be 5
    }

    Context "When the bulk import fails after the first rows" {
        BeforeAll {
            # The primary key refuses the second 4. With a batch size and a notification of one row, the row
            # handler has drawn its bar by then, so the bar is on the screen when WriteToServer throws.
            $null = $server.Databases[$dbName].Query("CREATE TABLE dbo.progresstest (id INT PRIMARY KEY)")
            $progressTable = New-Object -TypeName System.Data.DataTable
            $null = $progressTable.Columns.Add("id", [int])
            foreach ($id in 1, 2, 3, 4, 4, 5) {
                $null = $progressTable.Rows.Add($id)
            }

            # The command runs in a runspace of its own, created by the PowerShell API without a host. There
            # Write-Progress puts every record into Streams.Progress, so a bar that was never completed shows
            # as an Id whose last record is not a completed one. The runspace imports the manifest: an import
            # of the psm1 without a command line skips the type data.
            $splatFailingImport = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "dbo.progresstest"
                InputObject = $progressTable
                BatchSize   = 1
                NotifyAfter = 1
            }
            if ($TestConfig.SqlCred) {
                $splatFailingImport.SqlCredential = $TestConfig.SqlCred
            }
            $progressRunspace = [runspacefactory]::CreateRunspace()
            $progressRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $progressRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Where-Object ModuleType -eq "Script" | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $progressShell = [powershell]::Create()
            $progressShell.Runspace = $progressRunspace
            $progressResult = $progressShell.AddCommand("Write-DbaDbTableData").AddParameters($splatFailingImport).Invoke()
            $progressRecords = @($progressShell.Streams.Progress)
            $progressWarnings = @($progressShell.Streams.Warning)
            $progressShell.Dispose()
            $progressRunspace.Dispose()
        }

        It "Warns about the failed import" {
            @($progressResult).Count | Should -Be 0
            ($progressWarnings -join " ") | Should -BeLike "*Failed to bulk import*"
        }

        It "Completes the bar of the row handler" {
            # An Id stays on screen when its last record is not a completed one. Windows PowerShell completes its
            # own bar for loading modules with Id 0 as well, so a completed record somewhere is not enough.
            $progressRecords | Where-Object { $PSItem.ActivityId -eq 1 -and $PSItem.RecordType -eq "Processing" } | Should -Not -BeNullOrEmpty
            $openIds = $progressRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $openIds | Should -BeNullOrEmpty
        }
    }

    Context "When two tables are imported one after the other" {
        BeforeAll {
            # Every table piped in is a WriteToServer call of its own, and the bulk copy counts the rows of each
            # call from zero again. The second bar has to be completed as well, whatever the running total says.
            $null = $server.Databases[$dbName].Query("CREATE TABLE dbo.progressrepeat (id INT)")
            $repeatTables = foreach ($tableNumber in 1, 2) {
                $repeatTable = New-Object -TypeName System.Data.DataTable
                $null = $repeatTable.Columns.Add("id", [int])
                foreach ($id in 1, 2, 3) {
                    $null = $repeatTable.Rows.Add($id)
                }
                , $repeatTable
            }

            $splatRepeatImport = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "dbo.progressrepeat"
                BatchSize   = 1
                NotifyAfter = 1
            }
            if ($TestConfig.SqlCred) {
                $splatRepeatImport.SqlCredential = $TestConfig.SqlCred
            }
            $repeatRunspace = [runspacefactory]::CreateRunspace()
            $repeatRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $repeatRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Where-Object ModuleType -eq "Script" | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $repeatShell = [powershell]::Create()
            $repeatShell.Runspace = $repeatRunspace
            $null = $repeatShell.AddCommand("Write-DbaDbTableData").AddParameters($splatRepeatImport).Invoke($repeatTables)
            $repeatRecords = @($repeatShell.Streams.Progress)
            $repeatWarnings = @($repeatShell.Streams.Warning)
            $repeatShell.Dispose()
            $repeatRunspace.Dispose()
        }

        It "Imports both tables" {
            $repeatWarnings | Should -BeNullOrEmpty
            $server.Databases[$dbName].Query("SELECT COUNT(*) AS RowTotal FROM dbo.progressrepeat").RowTotal | Should -Be 6
        }

        It "Completes the bar of each import" {
            @($repeatRecords | Where-Object RecordType -eq "Completed").Count | Should -BeGreaterOrEqual 2
            $openIds = $repeatRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $openIds | Should -BeNullOrEmpty
        }
    }

    Context "Temp tables and the connection of the caller" {
        It "leaves a non-pooled connection of the caller in its own database" {
            $tableName = "#sessiontemp$random"
            $splatCallerConnection = @{
                SqlInstance         = $TestConfig.InstanceSingle
                Database            = "master"
                NonPooledConnection = $true
            }
            $callerServer = Connect-DbaInstance @splatCallerConnection
            try {
                # The target database differs from the database of the connection on purpose.
                $splatSessionTable = @{
                    SqlInstance     = $callerServer
                    Database        = $dbName
                    Table           = $tableName
                    AutoCreateTable = $true
                }
                $result = [PSCustomObject]@{ Id = 1 } | Write-DbaDbTableData @splatSessionTable

                @($result).Count | Should -Be 0
                $WarnVar | Should -BeNullOrEmpty
                $callerServer.ConnectionContext.CurrentDatabase | Should -Be "master"
                $callerServer.ConnectionContext.ExecuteScalar("SELECT COUNT(*) FROM [$tableName]") | Should -Be 1
            } finally {
                $null = $callerServer | Disconnect-DbaInstance
            }
        }
    }
}