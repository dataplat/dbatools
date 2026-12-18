#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaSuspectPage",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "SqlInstance",
                "Database",
                "SqlCredential",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # Databases whose names differ only in case exist on a case sensitive instance only. No CI environment has such an
        # instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Copy-DbaLogin, and these
        # tests skip themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    Context "Testing if suspect pages are present" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            # The previous value comes back in finally, so a failing setup does not leak it into later tests.
            $hadEnableException = $PSDefaultParameterValues.ContainsKey("*-Dba*:EnableException")
            $previousEnableException = $PSDefaultParameterValues["*-Dba*:EnableException"]
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            try {
                $dbname = "dbatoolsci_GetSuspectPage"
                $Server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
                $null = $Server.Query("Create Database [$dbname]")
                # Only a checksum makes the read of the corrupted page fail; model may carry another setting.
                $null = $Server.Query("ALTER DATABASE [$dbname] SET PAGE_VERIFY CHECKSUM")
                $db = Get-DbaDatabase -SqlInstance $Server -Database $dbname
                # A unique name, passed to Invoke-DbaDbCorruption, so a table the database inherits from model is never the one corrupted.
                $tableName = "dbatoolsci_SuspectPageTable"

                $null = $db.Query("
                CREATE TABLE dbo.[$tableName] (id int);
                INSERT dbo.[$tableName]
                SELECT top 1000 1
                FROM sys.objects")

                # make darn sure suspect pages show up, run twice
                # One deterministic pass replaces the two runs. SQL Server records a page in
                # suspect_pages only when it reads the corrupted copy from disk, so the good copy
                # must neither be served from memory nor be written back over the corruption.
                # Write the dirty pages of the table to disk first, so no later checkpoint overwrites the corruption.
                $null = $db.Query("CHECKPOINT")
                $splatCorruption = @{
                    SqlInstance = $TestConfig.InstanceSingle
                    Database    = $dbname
                    Table       = $tableName
                }
                $null = Invoke-DbaDbCorruption @splatCorruption
                # Taking the database offline drops its pages from the buffer pool, so the next read comes from disk.
                # Set-DbaDbState reports a failed transition in Notes instead of throwing, so check both.
                foreach ($transition in "Offline", "Online") {
                    $splatTransition = @{
                        SqlInstance = $Server
                        Database    = $dbname
                        $transition = $true
                        Force       = $true
                    }
                    $state = Set-DbaDbState @splatTransition
                    if ($state.Status -ne $transition.ToUpper()) {
                        throw "Could not set $dbname $transition, it is $($state.Status): $($state.Notes)"
                    }
                }

                $splatReadCorruptedPage = @{
                    SqlInstance = $Server
                    Database    = $dbname
                    Query       = "SELECT COUNT(*) FROM dbo.[$tableName]"
                }
                $readError = $null
                try {
                    $null = Invoke-DbaQuery @splatReadCorruptedPage
                } catch {
                    $readError = $PSItem
                } # should fail
            } finally {
                if ($hadEnableException) {
                    $PSDefaultParameterValues["*-Dba*:EnableException"] = $previousEnableException
                } else {
                    $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
                }
            }

            # The SQL error number and the event type do not depend on the language of the server.
            $readErrorNumbers = @()
            $exception = $readError.Exception
            while ($exception) {
                if ($exception.PSObject.Properties["Number"] -and $exception.PSObject.Properties["Class"]) {
                    $readErrorNumbers += $exception.Number
                }
                $exception = $exception.InnerException
            }

            $results = Get-DbaSuspectPage -SqlInstance $server
        }

        AfterAll {
            Remove-DbaDatabase -SqlInstance $Server -Database $dbname
        }

        It "reads the corrupted page from disk" {
            # Without the failed read nothing is recorded, and the next test could not tell why.
            $readError | Should -Not -BeNullOrEmpty
            $readErrorNumbers | Should -Contain 824
        }

        It "function should find at least one record in suspect_pages table" {
            $results.Database -contains $dbname | Should -Be $true
        }

        It "reports the page of the fixture database as a bad checksum" {
            @($results | Where-Object { $PSItem.Database -eq $dbname -and $PSItem.EventType -eq "Bad Checksum" }).Count | Should -BeGreaterThan 0
        }

        It "returns the rows of every instance it is given" {
            # The rows were written after the loop over the instances, so only those of the last instance came out.
            $singleRows = @(Get-DbaSuspectPage -SqlInstance $TestConfig.InstanceSingle -Database $dbname)
            $twiceRows = @(Get-DbaSuspectPage -SqlInstance $TestConfig.InstanceSingle, $TestConfig.InstanceSingle -Database $dbname)
            $singleRows.Count | Should -BeGreaterThan 0
            $twiceRows.Count | Should -Be (2 * $singleRows.Count)
            $WarnVar | Should -BeNullOrEmpty
        }

        It "finds the database by its name in another case on an instance that is not case sensitive" {
            $upperRows = @(Get-DbaSuspectPage -SqlInstance $TestConfig.InstanceSingle -Database $dbname.ToUpperInvariant())
            $upperRows.Count | Should -BeGreaterThan 0
            @($upperRows | Where-Object { $PSItem.Database -cne $dbname }) | Should -BeNullOrEmpty
            $WarnVar | Should -BeNullOrEmpty
        }
    }

    Context "When a row belongs to a database that does not exist any more" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The rows of a dropped database stay in suspect_pages, and DB_NAME gives NULL for their database id. A page number
            # of its own lets the cleanup delete only this row.
            $orphanDatabaseId = 32000
            $orphanPageId = Get-Random -Minimum 100000000 -Maximum 999999999
            $orphanServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            if ($orphanServer.Query("SELECT COUNT(*) AS DatabaseCount FROM sys.databases WHERE database_id = $orphanDatabaseId").DatabaseCount -gt 0) {
                throw "A database has the id $orphanDatabaseId, so it cannot stand for a dropped database"
            }
            $orphanInsert = "INSERT msdb.dbo.suspect_pages (database_id, file_id, page_id, event_type, error_count, last_update_date) VALUES ($orphanDatabaseId, 1, $orphanPageId, 1, 1, GETDATE())"
            $null = $orphanServer.Query($orphanInsert)
            $orphanInserted = $true

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            if ($orphanInserted) {
                $null = $orphanServer.Query("DELETE msdb.dbo.suspect_pages WHERE database_id = $orphanDatabaseId AND file_id = 1 AND page_id = $orphanPageId")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "filters by database without an error and without the row" {
            # The NULL name comes as DBNull, which the comparer of the server cannot cast to a string.
            $splatOrphanFilter = @{
                SqlInstance     = $orphanServer
                Database        = "master"
                EnableException = $true
            }
            $results = @(Get-DbaSuspectPage @splatOrphanFilter)
            @($results | Where-Object { $PSItem.Database -cne "master" }) | Should -BeNullOrEmpty
            $WarnVar | Should -BeNullOrEmpty
        }
    }

    Context "When databases differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperDb = "dbatoolsci_CaseDb_$csRandom"
            $csLowerDb = $csUpperDb.ToLowerInvariant()

            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive")

            # The file names follow the database name, and the file system ignores case. So the second database gets a name
            # of its own first and is then renamed.
            $null = New-DbaDatabase -SqlInstance $csServer -Name $csUpperDb
            $null = New-DbaDatabase -SqlInstance $csServer -Name "$($csLowerDb)_tmp"
            $null = $csServer.Query("ALTER DATABASE [$($csLowerDb)_tmp] MODIFY NAME = [$csLowerDb]")
            # One row for each of the two databases, as SQL Server writes them for a page with a bad checksum.
            $csInsert = "INSERT msdb.dbo.suspect_pages (database_id, file_id, page_id, event_type, error_count, last_update_date) VALUES (DB_ID(N'$csUpperDb'), 1, 100, 2, 1, GETDATE()), (DB_ID(N'$csLowerDb'), 1, 200, 2, 1, GETDATE())"
            $null = $csServer.Query($csInsert)

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $csServer.Query("DELETE msdb.dbo.suspect_pages WHERE database_id IN (DB_ID(N'$csUpperDb'), DB_ID(N'$csLowerDb'))")
            foreach ($csDb in $csUpperDb, $csLowerDb, "$($csLowerDb)_tmp") {
                $null = $csServer.Query("IF DB_ID(N'$csDb') IS NOT NULL DROP DATABASE [$csDb]")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Runs on an instance that compares names with case" {
            # On any other instance the test below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "Returns only the pages of the database of the name given" {
            $results = Get-DbaSuspectPage -SqlInstance $csInstance -Database $csUpperDb
            @($results).Count | Should -Be 1
            $results.Database | Should -BeExactly $csUpperDb
            $results.PageId | Should -Be 100
            $WarnVar | Should -BeNullOrEmpty
        }
    }
}