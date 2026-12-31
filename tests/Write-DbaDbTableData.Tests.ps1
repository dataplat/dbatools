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

    Context "Three-part table names" {
        It "writes to the database of a three-part name without -Database" {
            $splatThreePart = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Table           = "$dbName.dbo.threepart"
                AutoCreateTable = $true
            }
            $result = [PSCustomObject]@{ Id = 1 } | Write-DbaDbTableData @splatThreePart

            @($result).Count | Should -Be 0
            $WarnVar | Should -BeNullOrEmpty
            $server.Databases[$dbName].Query("SELECT COUNT(*) AS RowTotal FROM dbo.threepart").RowTotal | Should -Be 1
        }

        It "writes to the database of a three-part name in another case on an instance that is not case sensitive" {
            $splatOtherCase = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $dbName
                Table           = "$($dbName.ToUpperInvariant()).dbo.othercase"
                AutoCreateTable = $true
            }
            $result = [PSCustomObject]@{ Id = 1 } | Write-DbaDbTableData @splatOtherCase

            @($result).Count | Should -Be 0
            $WarnVar | Should -BeNullOrEmpty
            $server.Databases[$dbName].Query("SELECT COUNT(*) AS RowTotal FROM dbo.othercase").RowTotal | Should -Be 1
        }

        It "closes its connection when the table of a three-part name without -Database does not exist" {
            # The command connects to the database of the name, finds no table and stops. The sessions are counted before and
            # after, because the pool can keep sessions of earlier tests in the database. The session of a closed connection
            # vanishes from the server a moment after the close. sys.sysprocesses, because sys.dm_exec_sessions has no
            # database_id before SQL Server 2012.
            $sessionQuery = "SELECT COUNT(*) AS sessions FROM sys.sysprocesses WHERE dbid = DB_ID(N'$dbName') AND hostprocess = $PID"
            $sessionsBefore = $server.Query($sessionQuery).sessions
            $splatMissingTable = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Table         = "$dbName.dbo.dbatoolsci_missing"
                WarningAction = "SilentlyContinue"
            }
            $result = [PSCustomObject]@{ Id = 1 } | Write-DbaDbTableData @splatMissingTable

            @($result).Count | Should -Be 0
            $WarnVar | Should -BeLike "*Table does not exist*"
            Start-Sleep -Milliseconds 500
            $server.Query($sessionQuery).sessions | Should -Be $sessionsBefore
        }
    }

    Context "When the table does not exist for a SqlConnection of the caller" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Connect-DbaInstance wraps a SqlConnection of the caller instead of opening a connection of its own, so the stop
            # at the missing table must not close it. It is built from the connection string of the server of the tests.
            $rawBuilder = New-Object Microsoft.Data.SqlClient.SqlConnectionStringBuilder -ArgumentList $server.ConnectionContext.ConnectionString
            $rawBuilder["Initial Catalog"] = $dbName
            $rawConnection = New-Object Microsoft.Data.SqlClient.SqlConnection -ArgumentList $rawBuilder.ConnectionString
            $rawConnection.Open()

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatRawMissing = @{
                SqlInstance   = $rawConnection
                Database      = $dbName
                Table         = "dbo.dbatoolsci_rawmissing"
                WarningAction = "SilentlyContinue"
            }
            $rawResult = [PSCustomObject]@{ Id = 1 } | Write-DbaDbTableData @splatRawMissing
            $rawWarnings = @($WarnVar)
            $rawStateAfter = $rawConnection.State
        }

        AfterAll {
            if ($rawConnection) {
                $rawConnection.Dispose()
            }
        }

        It "warns that the table does not exist and leaves the connection of the caller open" {
            @($rawResult).Count | Should -Be 0
            ($rawWarnings -join " ") | Should -BeLike "*Table does not exist*"
            $rawStateAfter | Should -Be "Open"
        }
    }

    Context "When the table cannot be created or written on the connection of the command" {
        BeforeDiscovery {
            # A stop after the connection skips the disconnect at the end, and under EnableException end does not run at
            # all. A DataTable, a DataSet and piped objects are written at three different places, and a table that does not
            # exist fails at its creation, one that exists at the bulk copy. Without EnableException a failed creation only
            # warns, and the bulk copy into the missing table fails.
            $failCases = @(
                @{ Shape = "DataTable"; TableName = "failmissing"; UseEnableException = $true }
                @{ Shape = "DataTable"; TableName = "failmissing"; UseEnableException = $false }
                @{ Shape = "DataSet"; TableName = "failmissing"; UseEnableException = $true }
                @{ Shape = "DataSet"; TableName = "failexisting"; UseEnableException = $true }
                @{ Shape = "Piped"; TableName = "failmissing"; UseEnableException = $true }
                @{ Shape = "Piped"; TableName = "failexisting"; UseEnableException = $true }
            )
        }

        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A login that may read in the database, but neither create a table nor insert. The login has master as its
            # default database, so the command connects to the database of the three-part name with a connection of its own.
            $failRandom = Get-Random
            $failLogin = "dbatoolsci_writefail_$failRandom"
            $failPassword = ConvertTo-SecureString -String "Write$($failRandom)!dbatools" -AsPlainText -Force
            $failCred = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList $failLogin, $failPassword
            $splatFailLogin = @{
                SqlInstance    = $server
                Login          = $failLogin
                SecurePassword = $failPassword
            }
            $null = New-DbaLogin @splatFailLogin
            $splatFailUser = @{
                SqlInstance = $server
                Database    = $dbName
                Login       = $failLogin
            }
            $null = New-DbaDbUser @splatFailUser
            $splatFailRole = @{
                SqlInstance = $server
                Database    = $dbName
                Role        = "db_datareader"
                Member      = $failLogin
            }
            $null = Add-DbaDbRoleMember @splatFailRole
            $null = $server.Databases[$dbName].Query("CREATE TABLE dbo.failexisting (Id INT)")

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # -Force ends the sessions that the connection pool keeps for the login.
            $splatRemoveFailLogin = @{
                SqlInstance = $server
                Login       = $failLogin
                Force       = $true
            }
            $null = Remove-DbaLogin @splatRemoveFailLogin

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "closes its connection after a failed write: <Shape>, table <TableName>, EnableException <UseEnableException>" -ForEach $failCases {
            # Only sessions that logged in from here on count, because the pool keeps earlier ones of the login, in master.
            # sys.sysprocesses, because sys.dm_exec_sessions has no database_id before SQL Server 2012.
            $caseStart = $server.Query("SELECT CONVERT(varchar(27), SYSDATETIME(), 121) AS now").now
            $sessionQuery = "SELECT COUNT(*) AS sessions FROM sys.sysprocesses WHERE dbid = DB_ID(N'$dbName') AND loginame = N'$failLogin' AND login_time > CONVERT(datetime2, N'$caseStart', 121)"
            $splatFailingWrite = @{
                SqlInstance     = $TestConfig.InstanceSingle
                SqlCredential   = $failCred
                Table           = "$dbName.dbo.$TableName"
                AutoCreateTable = $true
                EnableException = $UseEnableException
                WarningAction   = "SilentlyContinue"
            }
            $failTable = New-Object -TypeName System.Data.DataTable
            $null = $failTable.Columns.Add("Id", [int])
            $null = $failTable.Rows.Add(1)

            $result = @()
            $threw = $false
            try {
                if ($Shape -eq "DataTable") {
                    $result = Write-DbaDbTableData @splatFailingWrite -InputObject $failTable
                } elseif ($Shape -eq "DataSet") {
                    $failSet = New-Object -TypeName System.Data.DataSet
                    $failSet.Tables.Add($failTable)
                    $result = Write-DbaDbTableData @splatFailingWrite -InputObject $failSet
                } else {
                    $result = [PSCustomObject]@{ Id = 1 } | Write-DbaDbTableData @splatFailingWrite
                }
            } catch {
                $threw = $true
            }

            @($result).Count | Should -Be 0
            $threw | Should -Be $UseEnableException
            ($WarnVar -join " ") | Should -BeLike "*Failed to*"
            # The session of a closed connection can stay on the server for a moment, one that was left open stays.
            $sessions = $server.Query($sessionQuery).sessions
            $waitedSeconds = 0
            while ($sessions -gt 0 -and $waitedSeconds -lt 10) {
                Start-Sleep -Seconds 1
                $waitedSeconds++
                $sessions = $server.Query($sessionQuery).sessions
            }
            $sessions | Should -Be 0
        }
    }

    BeforeDiscovery {
        # Databases whose names differ only in case exist on a case sensitive instance only. No CI environment has such an
        # instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Get-DbaDatabase, and these
        # tests skip themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
        # Azure SQL Database writes to the database of the connection only. No CI environment has one, so it comes from a
        # lab configuration through AzureSqlDbServer, as for the tests of Connect-DbaInstance.
        $hasAzureSqlDb = -not [string]::IsNullOrWhiteSpace($TestConfig.AzureSqlDbServer)
    }

    Context "When databases differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperDb = "dbatoolsci_CaseWrite_$csRandom"
            $csLowerDb = $csUpperDb.ToLowerInvariant()
            $csTable = "dbatoolsci_casewrite"

            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive, CASE WHEN N'e' = NCHAR(233) THEN 1 ELSE 0 END AS IsAccentInsensitive")

            # The file names follow the database name, and the file system ignores case. So the second database gets a name
            # of its own first and is then renamed.
            $null = New-DbaDatabase -SqlInstance $csServer -Name $csUpperDb
            $null = New-DbaDatabase -SqlInstance $csServer -Name "$($csLowerDb)_tmp"
            $null = $csServer.Query("ALTER DATABASE [$($csLowerDb)_tmp] MODIFY NAME = [$csLowerDb]")
            $csUpperDbId = $csServer.Query("SELECT DB_ID(N'$csUpperDb') AS id").id

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Remove-DbaDatabase ends the sessions that the connection pool still keeps in the databases.
            $null = Get-DbaDatabase -SqlInstance $csServer -Database $csUpperDb, $csLowerDb, "$($csLowerDb)_tmp" | Remove-DbaDatabase

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs on an instance that compares names with case" {
            # On any other instance the tests below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "refuses a three-part name whose database differs from -Database only in case, and closes its connection" {
            $splatCaseMismatch = @{
                SqlInstance     = $csInstance
                Database        = $csUpperDb
                Table           = "$csLowerDb.dbo.$csTable"
                AutoCreateTable = $true
            }
            $null = [PSCustomObject]@{ Id = 1 } | Write-DbaDbTableData @splatCaseMismatch

            $WarnVar | Should -BeLike "*differs from value from the fully qualified table name*"
            $csServer.Query("SELECT name FROM [$csUpperDb].sys.tables").name -ccontains $csTable | Should -BeFalse
            $csServer.Query("SELECT name FROM [$csLowerDb].sys.tables").name -ccontains $csTable | Should -BeFalse
            # The command connects to the database of -Database before it can ask the server whether the two names are one
            # database. The session of a closed connection vanishes from the server a moment after the close.
            # sys.sysprocesses, because sys.dm_exec_sessions has no database_id before SQL Server 2012.
            Start-Sleep -Milliseconds 500
            $csServer.Query("SELECT COUNT(*) AS sessions FROM sys.sysprocesses WHERE dbid = $csUpperDbId AND hostprocess = $PID").sessions | Should -Be 0
        }

        It "writes to the database of -Database when the server takes both spellings for one database" {
            if ($csBehaviour.IsAccentInsensitive -ne 1) {
                Set-ItResult -Skipped -Because "the instance compares names with accents"
            }
            # The table name spells the database with an accent that it does not have.
            $splatAccent = @{
                SqlInstance     = $csInstance
                Database        = $csUpperDb
                Table           = "$($csUpperDb.Replace("Write", "Writ$([char]0x00E9)")).dbo.accenttable"
                AutoCreateTable = $true
            }
            $null = [PSCustomObject]@{ Id = 1 } | Write-DbaDbTableData @splatAccent

            $WarnVar | Should -BeNullOrEmpty
            $csServer.Query("SELECT name FROM [$csUpperDb].sys.tables").name -ccontains "accenttable" | Should -BeTrue
        }

        It "writes to the database of a three-part name without -Database" {
            $splatCaseThreePart = @{
                SqlInstance     = $csInstance
                Table           = "$csLowerDb.dbo.$csTable"
                AutoCreateTable = $true
            }
            $null = [PSCustomObject]@{ Id = 1 } | Write-DbaDbTableData @splatCaseThreePart

            $WarnVar | Should -BeNullOrEmpty
            $csServer.Query("SELECT name FROM [$csLowerDb].sys.tables").name -ccontains $csTable | Should -BeTrue
            $csServer.Query("SELECT name FROM [$csUpperDb].sys.tables").name -ccontains $csTable | Should -BeFalse
        }
    }

    Context "When the connection of the caller is on another database of Azure SQL Database" -Skip:(-not $hasAzureSqlDb) {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A serverless database that has been idle takes up to a minute to resume, and Azure answers every attempt in the
            # meantime with error 40613 "is not currently available". So the first connection is retried until the database
            # is up, as in the tests of Connect-DbaInstance, and only an error that says something else is thrown at once.
            $splatAzureConnect = @{
                SqlInstance         = $TestConfig.AzureSqlDbServer
                Database            = $TestConfig.AzureSqlDbName
                SqlCredential       = $TestConfig.AzureSqlDbCred
                ConnectTimeout      = 120
                NonPooledConnection = $true
            }
            $azureServer = $null
            $azureResumeAttempt = 0
            while ($null -eq $azureServer) {
                $azureResumeAttempt++
                try {
                    $azureServer = Connect-DbaInstance @splatAzureConnect
                } catch {
                    if ($azureResumeAttempt -ge 10 -or $PSItem.Exception.Message -notmatch "is not currently available") {
                        throw
                    }
                    Start-Sleep -Seconds 15
                }
            }
            $azureTable = "dbatoolsci_azurewrite_$(Get-Random)"

            # A SqlConnection of the caller on the user database, where a table of the name exists. Connect-DbaInstance
            # wraps it as it is, and a table in another database would be written into this one.
            $azureRawTable = "dbatoolsci_azureraw_$(Get-Random)"
            $null = $azureServer.ConnectionContext.ExecuteNonQuery("CREATE TABLE dbo.[$azureRawTable] (Id INT)")
            $azureRawConnection = New-Object -TypeName Microsoft.Data.SqlClient.SqlConnection -ArgumentList $azureServer.ConnectionContext.ConnectionString
            $azureRawConnection.Open()

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The BeforeAll can fail before the connection exists, and the table exists only if the refusal failed.
            if ($azureServer) {
                $null = $azureServer.ConnectionContext.ExecuteNonQuery("IF OBJECT_ID(N'dbo.$azureTable') IS NOT NULL DROP TABLE dbo.[$azureTable]")
                $null = $azureServer.ConnectionContext.ExecuteNonQuery("IF OBJECT_ID(N'dbo.$azureRawTable') IS NOT NULL DROP TABLE dbo.[$azureRawTable]")
                $null = $azureServer | Disconnect-DbaInstance
            }
            if ($azureRawConnection) {
                $azureRawConnection.Dispose()
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs on Azure SQL Database" {
            # On any other engine the connection could write to another database, and the test below would prove nothing.
            $azureServer.DatabaseEngineEdition | Should -Be "SqlDatabase"
        }

        It "refuses a table in another database instead of writing it into the database of the connection" {
            $splatAzureOtherDatabase = @{
                SqlInstance     = $azureServer
                Table           = "master.dbo.$azureTable"
                AutoCreateTable = $true
            }
            $null = [PSCustomObject]@{ Id = 1 } | Write-DbaDbTableData @splatAzureOtherDatabase

            $WarnVar | Should -BeLike "*Azure SQL Database cannot write*"
            $azureServer.Query("SELECT name FROM sys.tables").name -ccontains $azureTable | Should -BeFalse
        }

        It "refuses a table in another database for a SqlConnection of the caller and leaves the connection open" {
            $splatAzureRawOtherDatabase = @{
                SqlInstance = $azureRawConnection
                Table       = "master.dbo.$azureRawTable"
            }
            $null = [PSCustomObject]@{ Id = 1 } | Write-DbaDbTableData @splatAzureRawOtherDatabase

            $WarnVar | Should -BeLike "*Azure SQL Database cannot write*"
            $azureServer.ConnectionContext.ExecuteScalar("SELECT COUNT(*) FROM dbo.[$azureRawTable]") | Should -Be 0
            $azureRawConnection.State | Should -Be "Open"
        }

        It "writes to the database of a SqlConnection of the caller when the table is in that database" {
            # The refusal above must not stop the usual case. After a write the end block closes the SqlConnection of the
            # caller, so this test comes last.
            $null = [PSCustomObject]@{ Id = 1 } | Write-DbaDbTableData -SqlInstance $azureRawConnection -Table "dbo.$azureRawTable"

            $WarnVar | Should -BeNullOrEmpty
            $azureServer.ConnectionContext.ExecuteScalar("SELECT COUNT(*) FROM dbo.[$azureRawTable]") | Should -Be 1
        }
    }
}