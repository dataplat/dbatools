#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Invoke-DbaXEReplay",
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
                "Event",
                "InputObject",
                "Raw",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}
<#
    Integration test should appear below and are custom to the command you are writing.
    Read https://github.com/dataplat/dbatools/blob/development/contributing.md#tests
    for more guidence.
#>
Describe $CommandName -Tag IntegrationTests -Skip:(-not (Get-Command -Name sqlcmd -ErrorAction Ignore)) {
    BeforeAll {
        # Tells whether a replay file holds a name that only the batches of one context hold. The file is opened with
        # every sharing mode, so that another replay can still write and remove its own file while a test reads it.
        function Test-OwnReplayFile {
            param($Path, $Name)
            try {
                $stream = [System.IO.File]::Open($Path, "Open", "Read", "ReadWrite, Delete")
            } catch [System.IO.FileNotFoundException] {
                # Removed in the meantime.
                return $false
            }
            try {
                (New-Object System.IO.StreamReader($stream)).ReadToEnd().Contains($Name)
            } finally {
                $stream.Dispose()
            }
        }
    }

    Context "When replaying into a database context" {
        It "Runs the batch in the requested database" {
            # -Database was declared and documented but never handed to sqlcmd, so every replay ran in the default
            # database of the login (#10607).
            $batch = [PSCustomObject]@{
                Name       = "sql_batch_completed"
                batch_text = "SELECT DB_NAME() AS dbatoolsci_replay_db"
            }
            $results = $batch | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle -Database tempdb
            ($results -join " ") | Should -BeLike "*tempdb*"
        }
    }

    Context "When replaying into a database whose name has a space" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The command builds the command line of sqlcmd itself, so an argument with a space has to reach sqlcmd as one.
            $spacedDatabase = "dbatoolsci replay $(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $spacedDatabase

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $batch = [PSCustomObject]@{
                Name       = "sql_batch_completed"
                batch_text = "SELECT DB_NAME() AS dbatoolsci_replay_db"
            }
            $spacedResults = $batch | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle -Database $spacedDatabase
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $spacedDatabase

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs the batch in that database, without a warning" {
            $WarnVar | Should -BeNullOrEmpty
            ($spacedResults -join " ") | Should -BeLike "*$spacedDatabase*"
        }
    }

    Context "Replaying the events it is given" {
        BeforeAll {
            # An event that is not in -Event is skipped, and the events after it are still replayed. The replay runs in a
            # loop of its own, so a skip that leaves the command instead of the event shows as a round that never completed.
            $events = @(
                [PSCustomObject]@{
                    Name      = "rpc_completed"
                    statement = "SELECT 1 AS dbatoolsci_replay_rpc"
                }
                [PSCustomObject]@{
                    Name       = "error_reported"
                    batch_text = "SELECT 1 AS dbatoolsci_replay_skipped"
                }
                [PSCustomObject]@{
                    Name       = "sql_batch_completed"
                    batch_text = "SELECT 1 AS dbatoolsci_replay_batch"
                }
            )
            $roundsCompleted = 0
            foreach ($round in 1..1) {
                $results = $events | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle
                $roundsCompleted++
            }
        }

        It "completes the pipeline of the caller" {
            $roundsCompleted | Should -Be 1
        }

        It "replays rpc_completed events by default" {
            ($results -join " ") | Should -BeLike "*dbatoolsci_replay_rpc*"
        }

        It "replays the events after one that is not in -Event" {
            ($results -join " ") | Should -BeLike "*dbatoolsci_replay_batch*"
        }

        It "does not replay an event that is not in -Event" {
            ($results -join " ") | Should -Not -BeLike "*dbatoolsci_replay_skipped*"
        }
    }

    Context "Filtering the output of sqlcmd" {
        BeforeAll {
            $batch = [PSCustomObject]@{
                Name       = "sql_batch_completed"
                batch_text = "SELECT 1 AS dbatoolsci_first, 2 AS dbatoolsci_second"
            }
            $results = $batch | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle

            # Rows can be dashes as well, and they stay.
            $dashBatch = [PSCustomObject]@{
                Name       = "sql_batch_completed"
                batch_text = "SELECT dbatoolsci_value FROM (VALUES ('a'), ('-'), ('- -')) AS t (dbatoolsci_value)"
            }
            $dashResults = $dashBatch | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle

            # The underline of a column wider than 84 characters is left out.
            $wideBatch = [PSCustomObject]@{
                Name       = "sql_batch_completed"
                batch_text = "SELECT CAST(REPLICATE('x', 100) AS varchar(100)) AS dbatoolsci_wide"
            }
            $wideResults = $wideBatch | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle

            # An empty cell gives an empty line as well, which does not end the result set.
            $emptyCellBatch = [PSCustomObject]@{
                Name       = "sql_batch_completed"
                batch_text = "SELECT v AS dbatoolsci_cell FROM (VALUES (1, 'a'), (2, ''), (3, 'b'), (4, '-')) AS t (n, v) ORDER BY n"
            }
            $emptyCellResults = $emptyCellBatch | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle

            # A message of dashes right after another message.
            $messageBatch = [PSCustomObject]@{
                Name       = "sql_batch_completed"
                batch_text = "PRINT 'dbatoolsci_message'; PRINT '---';"
            }
            $messageResults = $messageBatch | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle
        }

        It "keeps the column headers" {
            ($results -join " ") | Should -BeLike "*dbatoolsci_first*dbatoolsci_second*"
        }

        It "leaves out the underline of a wide column" {
            ($wideResults -join " ") | Should -BeLike "*dbatoolsci_wide*"
            @($wideResults | Where-Object { $PSItem -eq ("x" * 100) }) | Should -HaveCount 1
            $wideResults | Where-Object { $PSItem -match "-{84}" } | Should -BeNullOrEmpty
        }

        It "keeps the rows that are dashes" {
            @($dashResults | Where-Object { $PSItem -eq "-" }) | Should -HaveCount 1
            @($dashResults | Where-Object { $PSItem -eq "- -" }) | Should -HaveCount 1
        }

        It "keeps a row of dashes after an empty cell" {
            @($emptyCellResults | Where-Object { $PSItem -eq "b" }) | Should -HaveCount 1
            @($emptyCellResults | Where-Object { $PSItem -eq "-" }) | Should -HaveCount 1
        }

        It "keeps a message of dashes after another message" {
            @($messageResults | Where-Object { $PSItem -eq "dbatoolsci_message" }) | Should -HaveCount 1
            @($messageResults | Where-Object { $PSItem -eq "---" }) | Should -HaveCount 1
        }
    }

    Context "Stopping the replay when the caller stops reading" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $stopTable = "dbatoolsci_replay_stop_$(Get-Random)"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database tempdb -Query "CREATE TABLE dbo.$stopTable (Id int NOT NULL);"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # sqlcmd hands over the output of a batch as soon as the batch ends, so the lines of the first batch reach the
            # caller while sqlcmd waits in the second batch, which would write a row five seconds later. The first batch
            # writes only a few lines: a sqlcmd that writes more than the pipe holds after the caller stopped reading
            # fails on the full or closed pipe, and would never reach the second batch, with or without the command
            # stopping it.
            # Both batches go into one replay file, and the second one names the table of this context, which no other
            # replay names. By that name the test finds its own replay file and its own sqlcmd, and never removes or stops
            # those of another replay that runs at the same time, in this process or in another one of the same user.
            $stopEvents = @(
                [PSCustomObject]@{
                    Name       = "sql_batch_completed"
                    batch_text = "SELECT TOP (3) REPLICATE('x', 20) AS dbatoolsci_replay_first FROM sys.objects"
                }
                [PSCustomObject]@{
                    Name       = "sql_batch_completed"
                    batch_text = "WAITFOR DELAY '00:00:05'; INSERT tempdb.dbo.$stopTable (Id) VALUES (1);"
                }
            )
            $stopTempPath = ([System.IO.Path]::GetTempPath()).TrimEnd("\")
            $stopStart = Get-Date
            $firstLine = $stopEvents | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle | Select-Object -First 1
            $stopWarn = $WarnVar
            $stopFilesLeft = @(Get-ChildItem -Path $stopTempPath -Filter "dbatools-replay-*.sql" | Where-Object { Test-OwnReplayFile -Path $PSItem.FullName -Name $stopTable })
            # The command stops sqlcmd before it returns, while sqlcmd would still wait in the second batch. The sqlcmd of
            # this replay is a child of this process, started during the call, that reads a replay file with the name of
            # the table, or one that the command removed already; the sqlcmd of another replay that still runs reads a
            # file that is still there.
            $sqlcmdLeft = @(
                foreach ($sqlcmdProcess in Get-CimInstance -ClassName Win32_Process -Filter "ParentProcessId = $PID AND Name = 'sqlcmd.exe'") {
                    $inputFile = [regex]::Match("$($sqlcmdProcess.CommandLine)", "dbatools-replay-[^\s`"]+\.sql").Value
                    if (-not $inputFile -or $sqlcmdProcess.CreationDate -lt $stopStart) {
                        continue
                    }
                    $inputPath = Join-Path -Path $stopTempPath -ChildPath $inputFile
                    if (-not (Test-Path -LiteralPath $inputPath) -or (Test-OwnReplayFile -Path $inputPath -Name $stopTable)) {
                        $sqlcmdProcess
                    }
                }
            )
            # By now the second batch would have written its row.
            Start-Sleep -Seconds 8
            $rowsWritten = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database tempdb -Query "SELECT COUNT(*) AS RowsWritten FROM dbo.$stopTable").RowsWritten
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            foreach ($leftProcess in $sqlcmdLeft) {
                Stop-Process -Id $leftProcess.ProcessId -Force -ErrorAction SilentlyContinue
            }
            if ($stopFilesLeft) {
                Remove-Item -Path $stopFilesLeft.FullName -ErrorAction SilentlyContinue
            }
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database tempdb -Query "IF OBJECT_ID(N'dbo.$stopTable') IS NOT NULL DROP TABLE dbo.$stopTable;"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "returns the first line to the caller" {
            $firstLine | Should -Not -BeNullOrEmpty
        }

        It "stops sqlcmd" {
            $sqlcmdLeft | Should -BeNullOrEmpty
        }

        It "does not run the batches that follow" {
            $rowsWritten | Should -Be 0
        }

        It "removes the replay file without a warning" {
            $stopFilesLeft | Should -BeNullOrEmpty
            $stopWarn | Should -BeNullOrEmpty
        }
    }

    Context "Replaying statements with characters outside ASCII" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Every sqlcmd has to read the replay file as it was written, in both editions of PowerShell. The name of a
            # table carries the characters, so they are read back on the server and not from the console output of
            # sqlcmd. They are built from their code points, so the encoding of this test file plays no part.
            $tablePrefix = "dbatoolsci_replay_$(Get-Random)_"
            $tableName = $tablePrefix + [char]0x00E4 + [char]0x00F6 + [char]0x00FC + [char]0x20AC + [char]0x6F22 + [char]0x5B57
            $lookupParameter = @{
                prefix = "$tablePrefix%"
            }
            $splatTableLookup = @{
                SqlInstance  = $TestConfig.InstanceSingle
                Database     = "tempdb"
                Query        = "SELECT name FROM sys.tables WHERE name LIKE @prefix"
                SqlParameter = $lookupParameter
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $batch = [PSCustomObject]@{
                Name       = "sql_batch_completed"
                batch_text = "CREATE TABLE tempdb.dbo.[$tableName] (Id int);"
            }
            $null = $batch | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle
            $createdTables = @((Invoke-DbaQuery @splatTableLookup).name)
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Whatever name the replay gave the table, it starts with the prefix.
            foreach ($createdTable in (Invoke-DbaQuery @splatTableLookup).name) {
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database tempdb -Query "DROP TABLE dbo.[$createdTable];"
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "creates the table with the name it was given" {
            $createdTables | Should -BeExactly $tableName
        }
    }

    Context "Removing the replay file" {
        BeforeAll {
            # The replay file holds the captured statements, so it is removed also when the replay fails, here because the
            # instance does not exist and -EnableException turns the failure into an exception.
            # The batch names a column that no other replay names. By that name the test finds its own replay file, and
            # never removes the file of another replay that runs at the same time, in this process or in another one.
            $cleanupColumn = "dbatoolsci_replay_cleanup_$(Get-Random)"
            $tempPath = ([System.IO.Path]::GetTempPath()).TrimEnd("\")
            $batch = [PSCustomObject]@{
                Name       = "sql_batch_completed"
                batch_text = "SELECT 1 AS $cleanupColumn"
            }
            $replayError = $null
            try {
                $null = $batch | Invoke-DbaXEReplay -SqlInstance "dbatoolsci-nohost-$(Get-Random)" -EnableException
            } catch {
                $replayError = $PSItem
            }
            $replayFilesLeft = @(Get-ChildItem -Path $tempPath -Filter "dbatools-replay-*.sql" | Where-Object { Test-OwnReplayFile -Path $PSItem.FullName -Name $cleanupColumn })
        }

        AfterAll {
            if ($replayFilesLeft) {
                Remove-Item -Path $replayFilesLeft.FullName -ErrorAction SilentlyContinue
            }
        }

        It "fails for an instance that does not exist" {
            $replayError | Should -Not -BeNullOrEmpty
        }

        It "removes the replay file after the failure" {
            $replayFilesLeft | Should -BeNullOrEmpty
        }
    }

    Context "When the command that sends the events fails" {
        BeforeAll {
            # PowerShell does not run the end block of a command when the command before it fails, so nothing that is written
            # while the events arrive may depend on it (#10926). The source looks for a file with its statement after the
            # command received the event, and then fails. The event names a column that no other replay names. The batch is
            # larger than the buffer of the staging file, so that it is on disk by then.
            $upstreamColumn = "dbatoolsci_replay_upstream_$(Get-Random)"
            $upstreamTempPath = [System.IO.Path]::GetTempPath()
            $upstreamState = @{ FilesDuring = $null }
            $failingSource = {
                [PSCustomObject]@{
                    Name       = "sql_batch_completed"
                    batch_text = "SELECT 1 AS $upstreamColumn /* $("x" * 200000) */"
                }
                $filesDuring = @(Get-ChildItem -Path $upstreamTempPath -Filter "dbatools-replay-*" | Where-Object { Test-OwnReplayFile -Path $PSItem.FullName -Name $upstreamColumn })
                $upstreamState.FilesDuring = $filesDuring.Count
                throw "dbatoolsci_source_failed"
            }
            $upstreamError = $null
            try {
                $null = & $failingSource | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle -EnableException
            } catch {
                $upstreamError = $PSItem
            }
            $upstreamFilesLeft = @(Get-ChildItem -Path $upstreamTempPath -Filter "dbatools-replay-*" | Where-Object { Test-OwnReplayFile -Path $PSItem.FullName -Name $upstreamColumn })
        }

        AfterAll {
            if ($upstreamFilesLeft) {
                Remove-Item -Path $upstreamFilesLeft.FullName -ErrorAction SilentlyContinue
            }
        }

        It "passes on the failure of the source" {
            $upstreamError.Exception.Message | Should -BeLike "*dbatoolsci_source_failed*"
        }

        It "shows no file with the statements while the events arrive" {
            $upstreamState.FilesDuring | Should -Be 0
        }

        It "leaves no file with the statements" {
            $upstreamFilesLeft | Should -BeNullOrEmpty
        }
    }

    Context "When a statement cannot be staged" {
        BeforeAll {
            # The batch text of the second event throws when it is turned into text. The first event creates a table, which
            # shows whether sqlcmd replayed it without the second one.
            $stagingTable = "dbatoolsci_replay_staging_$(Get-Random)"
            $brokenBatch = New-Object -TypeName PSObject
            Add-Member -InputObject $brokenBatch -MemberType ScriptMethod -Name ToString -Value { throw "dbatoolsci_batch_broken" } -Force
            $stagingEvents = @(
                [PSCustomObject]@{
                    Name       = "sql_batch_completed"
                    batch_text = "CREATE TABLE tempdb.dbo.$stagingTable (Id int NOT NULL);"
                },
                [PSCustomObject]@{
                    Name       = "sql_batch_completed"
                    batch_text = $brokenBatch
                }
            )
            $stagingResults = $stagingEvents | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle -WarningAction SilentlyContinue
            $stagingWarnings = @($WarnVar)
            $stagingError = $null
            try {
                $null = $stagingEvents | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle -EnableException
            } catch {
                $stagingError = $PSItem
            }
            $splatStagingTable = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = "tempdb"
                Query           = "SELECT COUNT(*) AS TableCount FROM sys.tables WHERE name = N'$stagingTable'"
                EnableException = $true
            }
            $stagingTableCount = (Invoke-DbaQuery @splatStagingTable).TableCount
            $stagingFilesLeft = @(Get-ChildItem -Path ([System.IO.Path]::GetTempPath()) -Filter "dbatools-replay-*" | Where-Object { Test-OwnReplayFile -Path $PSItem.FullName -Name $stagingTable })
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database tempdb -Query "IF OBJECT_ID(N'dbo.$stagingTable') IS NOT NULL DROP TABLE dbo.$stagingTable;"
            if ($stagingFilesLeft) {
                Remove-Item -Path $stagingFilesLeft.FullName -ErrorAction SilentlyContinue
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "warns that nothing is replayed" {
            $stagingResults | Should -BeNullOrEmpty
            $stagingWarnings.Count | Should -Be 1
            "$stagingWarnings" | Should -BeLike "*Could not stage a statement*so nothing is replayed*"
        }

        It "throws the error of the statement with -EnableException, with the name of the event as the target" {
            $stagingError.Exception.Message | Should -BeLike "*dbatoolsci_batch_broken*"
            # dbatools keeps the target in its error log, where a captured statement does not belong
            $stagingError.TargetObject | Should -Be "sql_batch_completed"
        }

        It "does not replay the other statement and leaves no file with it" {
            $stagingTableCount | Should -Be 0
            $stagingFilesLeft | Should -BeNullOrEmpty
        }
    }

    Context "When sqlcmd is not installed" {
        BeforeAll {
            $pathBefore = $env:PATH
            $noSqlcmdError = $null
            try {
                $env:PATH = ""
                $noSqlcmdBatch = [PSCustomObject]@{
                    Name       = "sql_batch_completed"
                    batch_text = "SELECT 1 AS dbatoolsci_replay_nosqlcmd"
                }
                $splatNoSqlcmd = @{
                    SqlInstance   = $TestConfig.InstanceSingle
                    WarningAction = "SilentlyContinue"
                    ErrorVariable = "noSqlcmdError"
                    ErrorAction   = "SilentlyContinue"
                }
                $noSqlcmdResults = $noSqlcmdBatch | Invoke-DbaXEReplay @splatNoSqlcmd
                $noSqlcmdWarning = $WarnVar
            } finally {
                $env:PATH = $pathBefore
            }
        }

        It "warns about it and stops without another error" {
            $noSqlcmdResults | Should -BeNullOrEmpty
            "$noSqlcmdWarning" | Should -BeLike "*sqlcmd is not installed*"
            $noSqlcmdError | Where-Object { "$PSItem" -notlike "*sqlcmd is not installed*" } | Should -BeNullOrEmpty
        }
    }

    Context "When the statements need more than one staging file" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A staging file takes 64 MB. Each of the 70 batches is a little more than 1 MB of comment lines and one row.
            $manyCount = 70
            $manyTable = "dbatoolsci_replay_many_$(Get-Random)"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database tempdb -Query "CREATE TABLE dbo.$manyTable (Id int IDENTITY(1, 1) NOT NULL, Batch int NOT NULL);"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $manyPadding = ("-- $("x" * 1000)`r`n") * 1050
            $manySource = {
                foreach ($batchNumber in 1..$manyCount) {
                    [PSCustomObject]@{
                        Name       = "sql_batch_completed"
                        batch_text = "$($manyPadding)INSERT INTO tempdb.dbo.$manyTable (Batch) VALUES ($batchNumber);"
                    }
                }
            }
            $null = & $manySource | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle
            $manyWarnings = $WarnVar
            $manyMessage = (Get-DbatoolsLog | Where-Object { $PSItem.FunctionName -eq $CommandName -and "$($PSItem.Message)" -like "Writing the replay file*" } | Select-Object -Last 1).Message
            $splatManyRows = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = "tempdb"
                Query           = "SELECT Batch FROM dbo.$manyTable ORDER BY Id"
                EnableException = $true
            }
            $manyRows = (Invoke-DbaQuery @splatManyRows).Batch
            $manyFilesLeft = @(Get-ChildItem -Path ([System.IO.Path]::GetTempPath()) -Filter "dbatools-replay-*" | Where-Object { Test-OwnReplayFile -Path $PSItem.FullName -Name $manyTable })
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database tempdb -Query "IF OBJECT_ID(N'dbo.$manyTable') IS NOT NULL DROP TABLE dbo.$manyTable;"
            if ($manyFilesLeft) {
                Remove-Item -Path $manyFilesLeft.FullName -ErrorAction SilentlyContinue
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "stages them in two files" {
            $manyMessage | Should -BeLike "* from 2 staging file(s)"
        }

        It "replays every statement once and in order" {
            $manyWarnings | Should -BeNullOrEmpty
            $manyRows | Should -Be (1..$manyCount)
        }

        It "leaves no file with the statements" {
            $manyFilesLeft | Should -BeNullOrEmpty
        }
    }

    Context "When a statement is larger than the room left in a staging file" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A staging file takes 64 MB. The first 60 batches are a little more than 1 MB of comment lines and one row each,
            # which leaves less than 4 MB of the first staging file. The last batch has about 4 MB and does not fit into that
            # room. Small batches, because sqlcmd takes minutes for a single batch of tens of MB.
            $largeCount = 61
            $largeTable = "dbatoolsci_replay_large_$(Get-Random)"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database tempdb -Query "CREATE TABLE dbo.$largeTable (Id int IDENTITY(1, 1) NOT NULL, Batch int NOT NULL);"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $largeLine = "-- $("x" * 1000)`r`n"
            $largeSource = {
                foreach ($batchNumber in 1..$largeCount) {
                    if ($batchNumber -lt $largeCount) {
                        $largePadding = $largeLine * 1050
                    } else {
                        $largePadding = $largeLine * 4000
                    }
                    [PSCustomObject]@{
                        Name       = "sql_batch_completed"
                        batch_text = "$($largePadding)INSERT INTO tempdb.dbo.$largeTable (Batch) VALUES ($batchNumber);"
                    }
                }
            }
            $null = & $largeSource | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle
            $largeWarnings = $WarnVar
            $largeMessage = (Get-DbatoolsLog | Where-Object { $PSItem.FunctionName -eq $CommandName -and "$($PSItem.Message)" -like "Writing the replay file*" } | Select-Object -Last 1).Message
            $splatLargeRows = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = "tempdb"
                Query           = "SELECT Batch FROM dbo.$largeTable ORDER BY Id"
                EnableException = $true
            }
            $largeRows = (Invoke-DbaQuery @splatLargeRows).Batch
            $largeFilesLeft = @(Get-ChildItem -Path ([System.IO.Path]::GetTempPath()) -Filter "dbatools-replay-*" | Where-Object { Test-OwnReplayFile -Path $PSItem.FullName -Name $largeTable })
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database tempdb -Query "IF OBJECT_ID(N'dbo.$largeTable') IS NOT NULL DROP TABLE dbo.$largeTable;"
            if ($largeFilesLeft) {
                Remove-Item -Path $largeFilesLeft.FullName -ErrorAction SilentlyContinue
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "splits it across two staging files" {
            $largeMessage | Should -BeLike "* from 2 staging file(s)"
        }

        It "replays every statement once and in order" {
            $largeWarnings | Should -BeNullOrEmpty
            $largeRows | Should -Be (1..$largeCount)
        }

        It "leaves no file with the statements" {
            $largeFilesLeft | Should -BeNullOrEmpty
        }
    }

    Context "Reporting a replay that sqlcmd cannot run" {
        BeforeAll {
            # Connect-DbaInstance does not open the database, sqlcmd does, so a database that does not exist lets the
            # connection of dbatools succeed and sqlcmd exit with a code other than 0 without replaying anything.
            $missingDatabase = "dbatoolsci_nodb_$(Get-Random)"
            $batch = [PSCustomObject]@{
                Name       = "sql_batch_completed"
                batch_text = "SELECT 1 AS dbatoolsci_replay_nodb"
            }
            $null = $batch | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle -Database $missingDatabase -WarningAction SilentlyContinue
            $replayWarning = $WarnVar
            $replayException = $null
            try {
                $null = $batch | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle -Database $missingDatabase -EnableException
            } catch {
                $replayException = $PSItem
            }
        }

        It "warns that sqlcmd could not replay the file, with the reason that sqlcmd gave" {
            # The ODBC sqlcmd writes the reason to its error output, the Go sqlcmd to its output.
            ($replayWarning -join " ") | Should -BeLike "*sqlcmd could not replay the file*$missingDatabase*exit code*"
            ($replayWarning -join " ") | Should -Match "exit code \d+\. \S"
        }

        It "throws the same with -EnableException" {
            $replayException.Exception.Message | Should -BeLike "*sqlcmd could not replay the file*$missingDatabase*exit code*"
            $replayException.Exception.Message | Should -Match "exit code \d+\. \S"
        }
    }

    Context "Replaying as a SQL login" {
        BeforeAll {
            # Taken before anything here can fail, because AfterAll puts this value back also after a failed setup.
            $sessionPasswordBeforeContext = [Environment]::GetEnvironmentVariable("SQLCMDPASSWORD")

            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # sqlcmd gets the password through the environment variable SQLCMDPASSWORD, so it never shows on the command
            # line of sqlcmd, where every user of the computer can read it. A second runspace collects the command lines of
            # the sqlcmd processes that this process starts, while the replayed batch waits for three seconds.
            $replayLogin = "dbatoolsci_replay_$(Get-Random)"
            $replayPassword = "P@ssw0rd$(Get-Random)!"
            $securePassword = ConvertTo-SecureString -String $replayPassword -AsPlainText -Force
            $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $replayLogin -SecurePassword $securePassword
            $replayCredential = New-Object System.Management.Automation.PSCredential($replayLogin, $securePassword)
            $trustsCertificate = (Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle).ConnectionContext.TrustServerCertificate

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # A value of the caller, which the command has to put back.
            $callerPassword = "dbatoolsci_caller_value"
            [Environment]::SetEnvironmentVariable("SQLCMDPASSWORD", $callerPassword)

            # The environment of this process is the one of all its runspaces, so the watcher also records every value
            # that SQLCMDPASSWORD has in the session while the replay runs.
            $watcher = [powershell]::Create()
            $null = $watcher.AddScript( {
                    param($ParentId)
                    $commandLines = @()
                    $sessionPasswords = @()
                    $waitUntil = (Get-Date).AddSeconds(30)
                    while ((Get-Date) -lt $waitUntil) {
                        $sessionPasswords += [Environment]::GetEnvironmentVariable("SQLCMDPASSWORD")
                        $running = @(Get-CimInstance -ClassName Win32_Process -Filter "ParentProcessId = $ParentId" | Where-Object Name -eq "sqlcmd.exe")
                        foreach ($process in $running) {
                            $commandLines += $process.CommandLine
                        }
                        if ($commandLines.Count -gt 0 -and $running.Count -eq 0) {
                            break
                        }
                        Start-Sleep -Milliseconds 100
                    }
                    [PSCustomObject]@{
                        CommandLines     = @($commandLines | Select-Object -Unique)
                        SessionPasswords = @($sessionPasswords | Select-Object -Unique)
                    }
                }).AddArgument($PID)
            $watcherHandle = $watcher.BeginInvoke()

            $batch = [PSCustomObject]@{
                Name       = "sql_batch_completed"
                batch_text = "DECLARE @delay datetime = DATEADD(SECOND, 3, 0); WAITFOR DELAY @delay; SELECT SUSER_SNAME() AS dbatoolsci_login;"
            }
            $results = $batch | Invoke-DbaXEReplay -SqlInstance $TestConfig.InstanceSingle -SqlCredential $replayCredential
            $passwordAfter = [Environment]::GetEnvironmentVariable("SQLCMDPASSWORD")
            $watcherResult = @($watcher.EndInvoke($watcherHandle))[0]
            $sqlcmdCommandLines = @($watcherResult.CommandLines)
            $sessionPasswords = @($watcherResult.SessionPasswords)
            $watcher.Dispose()
        }

        AfterAll {
            # Back to the value the session had before this context, also when that was one of its own.
            [Environment]::SetEnvironmentVariable("SQLCMDPASSWORD", $sessionPasswordBeforeContext)

            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The command connected as the login through the connection pool, so -Force ends that session first.
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $replayLogin -Force

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "replays as the login" {
            ($results -join " ") | Should -BeLike "*$replayLogin*"
        }

        It "does not put the password on the command line of sqlcmd" {
            $sqlcmdCommandLines | Should -Not -BeNullOrEmpty
            ($sqlcmdCommandLines -join " ") | Should -Not -Match ([regex]::Escape($replayPassword))
        }

        It "lets sqlcmd trust the server certificate exactly when the connection of dbatools does" {
            ($sqlcmdCommandLines -join " ") -match "\s-C(\s|$)" | Should -Be $trustsCertificate
        }

        It "leaves SQLCMDPASSWORD of the session at the value of the caller, also while the replay runs" {
            $sessionPasswords | Should -Not -BeNullOrEmpty
            $sessionPasswords | Where-Object { $PSItem -cne $callerPassword } | Should -BeNullOrEmpty
            $passwordAfter | Should -BeExactly $callerPassword
        }
    }

    Context "Replaying as two SQL logins at the same time" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Two replays in two runspaces of this process, each as a login of its own, whose batches overlap for three
            # seconds. Each sqlcmd has to log in with the password of its own login.
            # Both names are recorded before the first login is created, and AfterAll removes those of them that exist: also
            # the first login when the second one cannot be created, and a login that New-DbaLogin created before it failed.
            $parallelLogins = foreach ($number in 1, 2) {
                "dbatoolsci_replaypar$($number)_$(Get-Random)"
            }
            $parallelCredentials = foreach ($parallelLogin in $parallelLogins) {
                $parallelPassword = ConvertTo-SecureString -String "P@ssw0rd$(Get-Random)!" -AsPlainText -Force
                $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $parallelLogin -SecurePassword $parallelPassword
                New-Object System.Management.Automation.PSCredential($parallelLogin, $parallelPassword)
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $passwordBefore = [Environment]::GetEnvironmentVariable("SQLCMDPASSWORD")
            $modulePath = (Get-Module -Name dbatools | Where-Object ModuleType -eq "Script").Path
            # Every runspace imports dbatools first, which takes a while, so both wait for the start signal, which comes
            # once both are ready.
            $readyReplays = [hashtable]::Synchronized(@{ })
            $startSignal = New-Object System.Threading.ManualResetEvent($false)
            $parallelReplays = foreach ($parallelCredential in $parallelCredentials) {
                $replayShell = [powershell]::Create()
                $null = $replayShell.AddScript( {
                        param($ModulePath, $Instance, $Credential, $Ready, $StartSignal)
                        Import-Module -Name $ModulePath
                        $Ready[$Credential.UserName] = $true
                        $null = $StartSignal.WaitOne(300000)
                        $batch = [PSCustomObject]@{
                            Name       = "sql_batch_completed"
                            batch_text = "DECLARE @delay datetime = DATEADD(SECOND, 3, 0); WAITFOR DELAY @delay; SELECT SUSER_SNAME() AS dbatoolsci_login;"
                        }
                        $replayOutput = $batch | Invoke-DbaXEReplay -SqlInstance $Instance -SqlCredential $Credential -WarningVariable replayWarnings -WarningAction SilentlyContinue
                        [PSCustomObject]@{
                            Output   = $replayOutput -join " "
                            Warnings = $replayWarnings -join " "
                        }
                    })
                $null = $replayShell.AddArgument($modulePath).AddArgument($TestConfig.InstanceSingle).AddArgument($parallelCredential)
                $null = $replayShell.AddArgument($readyReplays).AddArgument($startSignal)
                [PSCustomObject]@{
                    Login  = $parallelCredential.UserName
                    Shell  = $replayShell
                    Handle = $replayShell.BeginInvoke()
                }
            }

            $readyUntil = (Get-Date).AddMinutes(5)
            while ($readyReplays.Count -lt 2 -and (Get-Date) -lt $readyUntil) {
                Start-Sleep -Milliseconds 200
            }
            $null = $startSignal.Set()

            $parallelResults = foreach ($parallelReplay in $parallelReplays) {
                $replayResult = @($parallelReplay.Shell.EndInvoke($parallelReplay.Handle))[0]
                [PSCustomObject]@{
                    Login    = $parallelReplay.Login
                    Output   = $replayResult.Output
                    Warnings = $replayResult.Warnings
                }
                $parallelReplay.Shell.Dispose()
            }
            $startSignal.Dispose()
            $passwordAfterParallel = [Environment]::GetEnvironmentVariable("SQLCMDPASSWORD")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The command connected as the logins through the connection pool, so -Force ends those sessions first.
            $null = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $parallelLogins | Remove-DbaLogin -Force

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "started both replays at the same time" {
            $readyReplays.Count | Should -Be 2
        }

        It "replays each batch as its own login, without a warning" {
            foreach ($parallelResult in $parallelResults) {
                $parallelResult.Warnings | Should -BeNullOrEmpty
                $parallelResult.Output | Should -BeLike "*$($parallelResult.Login)*"
            }
        }

        It "leaves SQLCMDPASSWORD of the session as it was" {
            $passwordAfterParallel | Should -BeExactly $passwordBefore
        }
    }
}
