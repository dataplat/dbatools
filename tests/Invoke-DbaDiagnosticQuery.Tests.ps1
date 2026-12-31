#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Invoke-DbaDiagnosticQuery",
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
                "ExcludeDatabase",
                "ExcludeQuery",
                "SqlCredential",
                "Path",
                "QueryName",
                "UseSelectionHelper",
                "InstanceOnly",
                "DatabaseSpecific",
                "ExcludeQueryTextColumn",
                "ExcludePlanColumn",
                "NoColumnParsing",
                "OutputPath",
                "ExportQueries",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        $PesterOutputPath = "TestDrive:$commandName"
        $database = "dbatoolsci_frk_$(Get-Random)"
        $database2 = "dbatoolsci_frk_$(Get-Random)"
        $database3 = "dbatoolsci_frk_$(Get-Random)"
        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $server.Query("CREATE DATABASE [$database]")
        $server.Query("CREATE DATABASE [$database2]")
        $server.Query("CREATE DATABASE [$database3]")
    }
    AfterAll {
        @($database, $database2, $database3) | ForEach-Object {
            $db = $PSItem
            $server.Query("IF DB_ID('$db') IS NOT NULL
                begin
                    print 'Dropping $db'
                    ALTER DATABASE [$db] SET SINGLE_USER WITH ROLLBACK immediate;
                    DROP DATABASE [$db];
                end")
        }

        Remove-Item $PesterOutputPath -Recurse -ErrorAction SilentlyContinue
    }
    AfterEach {
        Remove-Item $PesterOutputPath -Recurse -ErrorAction SilentlyContinue
    }

    Context "verifying output when running queries" {
        BeforeDiscovery {
            # -TestCases is read while Pester discovers the tests. Built in the BeforeAll below, as
            # it was before, this list was still empty at discovery, so the column test did not exist
            # at all - and with Pester 6 the empty list fails the whole file during discovery.
            $columnnames = "Item", "RowError", "RowState", "Table", "ItemArray", "HasErrors"
            $TestCases = @()
            $columnnames.ForEach{ $TestCases += @{ columnname = $PSItem } }
        }

        BeforeAll {
            $results = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle -QueryName "Memory Clerk Usage"
        }

        It "runs a specific query" {
            $results = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle -QueryName 'Memory Clerk Usage'
            @($results).Count | Should -Be 1
        }
        It "works with DatabaseSpecific" {
            $results = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle -DatabaseSpecific
            @($results).Count | Should -BeGreaterThan 10
        }
        It "works with specific database provided" {
            $results = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle -QueryName 'File Sizes and Space', 'Database-scoped Configurations' -Database $database2, $database3
            @($results | Where-Object { $_.Database -eq $Database }).Count | Should -Be 0
            @($results | Where-Object { $_.Database -eq $Database2 }).Count | Should -Be 2
            @($results | Where-Object { $_.Database -eq $Database3 }).Count | Should -Be 2
        }
        It "works with Exclude Databases provided" {
            $results = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle -DatabaseSpecific -ExcludeDatabase $database2
            @($results | Where-Object { $_.Database -eq $Database }).Count | Should -BeGreaterThan 1
            @($results | Where-Object { $_.Database -eq $Database2 }).Count | Should -Be 0
        }
        It "Correctly excludes queries when QueryName and ExcludeQuery parameters are used" {
            $results = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle -QueryName 'Version Info', 'Core Counts', 'Server Properties' -ExcludeQuery 'Core Counts'
            @($results).Count | Should -Be 2
        }
        It "Correctly excludes queries when only ExcludeQuery parameter is used" {
            $results = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle -ExcludeQuery "Missing Index Warnings", "Buffer Usage"
            @($results).Count | Should -BeGreaterThan 0
            @($results | Where-Object Name -eq "Missing Index Warnings").Count | Should -Be 0
            @($results | Where-Object Name -eq "Buffer Usage").Count | Should -Be 0
        }

        It "correctly excludes default column name <columnname>" -TestCases $TestCases {
            Param($columnname)
            @($results.Result | Get-Member | Where-Object Name -eq $columnname).Count | Should -Be 0
        }
    }

    Context "verifying output when exporting queries as files instead of running" {

        It "exports queries to sql files without running" {
            $null = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle -ExportQueries -QueryName 'Memory Clerk Usage' -OutputPath $PesterOutputPath
            @(Get-ChildItem -path $PesterOutputPath -filter *.sql).Count | Should -Be 1
        }

        It "exports single database specific query against single database" {
            $null = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle  -ExportQueries  -DatabaseSpecific -QueryName 'Database-scoped Configurations' -Database $database -OutputPath $PesterOutputPath
            @(Get-ChildItem -path $PesterOutputPath -filter *.sql | Where-Object { $_.FullName -match "($database)" }).Count | Should -Be 1
        }

        It "exports a database specific query foreach specific database provided" {
            $null = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle  -ExportQueries  -DatabaseSpecific -QueryName 'Database-scoped Configurations' -Database @($database, $database2) -OutputPath $PesterOutputPath
            @(Get-ChildItem -path $PesterOutputPath -filter *.sql | Where-Object { $_.FullName -match "($database)|($database2)" }).Count | Should -Be 2
        }

        It "exports database specific query when multiple specific databases are referenced" {
            $null = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle -ExportQueries -DatabaseSpecific -QueryName 'Database-scoped Configurations' -Database @($database, $database2) -OutputPath $PesterOutputPath
            @(Get-ChildItem -path $PesterOutputPath -filter *.sql | Where-Object { $_.FullName -match "($database)|($database2)" }).Count | Should -Be 2
        }

    }

    Context "verifying output when running database specific queries" {
        It "runs database specific queries against single database only when providing database name" {
            $results = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle -DatabaseSpecific -QueryName 'Database-scoped Configurations' -Database $database
            @($results).Count | Should -Be 1
        }

        It "runs database specific queries against set of databases when provided with multiple database names" {
            $results = Invoke-DbaDiagnosticQuery -SqlInstance $TestConfig.InstanceSingle -DatabaseSpecific -QueryName 'Database-scoped Configurations' -Database @($database, $database2)
            @($results).Count | Should -Be 2
        }
    }

    Context "When a database specific query fails on one of the databases" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The databases are processed in the order of their names. The offline one has to come second,
            # so that there are rows of a previous database that could be returned for it.
            $staleRandom = Get-Random
            $onlineDb = "dbatoolsci_frkstale_a_$staleRandom"
            $offlineDb = "dbatoolsci_frkstale_b_$staleRandom"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $onlineDb, $offlineDb
            $null = Set-DbaDbState -SqlInstance $TestConfig.InstanceSingle -Database $offlineDb -Offline -Force

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatStale = @{
                SqlInstance = $TestConfig.InstanceSingle
                QueryName   = "File Sizes and Space"
                Database    = $onlineDb, $offlineDb
            }
            $staleResults = Invoke-DbaDiagnosticQuery @splatStale
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Dropping an offline database leaves its files on disk, so bring it online first.
            $null = Set-DbaDbState -SqlInstance $TestConfig.InstanceSingle -Database $offlineDb -Online -Force
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $onlineDb, $offlineDb

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Returns the result of the database that can be queried" {
            $onlineResult = @($staleResults | Where-Object Database -eq $onlineDb)
            $onlineResult.Count | Should -Be 1
            $onlineResult[0].Result | Should -Not -BeNullOrEmpty
        }

        It "Does not return the rows of the previous database for the failing database" {
            @($staleResults | Where-Object Database -eq $offlineDb).Count | Should -Be 0
        }
    }

    Context "When the pipeline ends at the first result" {
        BeforeAll {
            # The command runs in a runspace of its own, created by the PowerShell API without a host. There
            # Write-Progress puts every record into Streams.Progress, so a bar that was never completed shows
            # as an Id whose last record is not a completed one. Select-Object -First 1 stops the command at
            # its first result, so its end block never runs. The runspace imports the manifest: an import of
            # the psm1 without a command line skips the type data.
            $splatFirstResult = @{
                SqlInstance = $TestConfig.InstanceSingle
                QueryName   = "Memory Clerk Usage"
            }
            if ($TestConfig.SqlCred) {
                $splatFirstResult.SqlCredential = $TestConfig.SqlCred
            }
            $queryRunspace = [runspacefactory]::CreateRunspace()
            $queryRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $queryRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $queryShell = [powershell]::Create()
            $queryShell.Runspace = $queryRunspace
            $firstResult = $queryShell.AddCommand("Invoke-DbaDiagnosticQuery").AddParameters($splatFirstResult).AddCommand("Select-Object").AddParameter("First", 1).Invoke()
            $queryRecords = @($queryShell.Streams.Progress)
            $queryShell.Dispose()
            $queryRunspace.Dispose()
        }

        It "Returns the result of the query" {
            $firstResult.Name | Should -Be "Memory Clerk Usage"
        }

        It "Completes its progress bar" {
            # An Id stays on screen when its last record is not a completed one. Windows PowerShell completes its
            # own bar for loading modules with Id 0 as well, so a completed record somewhere is not enough.
            $openIds = $queryRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $queryRecords | Where-Object Activity -like "Collecting diagnostic query data from*" | Should -Not -BeNullOrEmpty
            $openIds | Should -BeNullOrEmpty
        }
    }
}