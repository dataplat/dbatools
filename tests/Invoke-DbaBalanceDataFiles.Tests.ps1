#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Invoke-DbaBalanceDataFiles",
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
                "Table",
                "TargetFileGroup",
                "RebuildOffline",
                "Force",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    InModuleScope dbatools {
        Context "Table name normalization" {
            BeforeAll {
                if (-not ("InvokeDbaBalanceDataFilesTest.MockCollection[System.Object]" -as [type])) {
                    Add-Type -TypeDefinition @"
using System;
using System.Collections;
using System.Collections.Generic;

namespace InvokeDbaBalanceDataFilesTest {
    public class MockCollection<T> : IEnumerable {
        private Dictionary<string, T> items = new Dictionary<string, T>(StringComparer.OrdinalIgnoreCase);

        public void Add(string name, T item) {
            items[name] = item;
        }

        public T this[string name] {
            get {
                T value;
                items.TryGetValue(name, out value);
                return value;
            }
        }

        public IEnumerator GetEnumerator() {
            return items.Values.GetEnumerator();
        }
    }
}
"@
                }

                function Write-Message { }

                function New-MockBalanceIndex {
                    param(
                        [string]$Schema,
                        [string]$Name
                    )

                    $index = [PSCustomObject]@{
                        Name                 = "PK_${Schema}_$Name"
                        TableSchema          = $Schema
                        IndexType            = "ClusteredIndex"
                        OnlineIndexOperation = $false
                        FileGroup            = "PRIMARY"
                    }
                    $index | Add-Member -Force -MemberType ScriptMethod -Name Rebuild -Value {
                        $script:rebuiltSchemas += $this.TableSchema
                    }

                    $index
                }

                function New-MockBalanceTable {
                    param(
                        [object]$Database,
                        [string]$Schema,
                        [string]$Name
                    )

                    [PSCustomObject]@{
                        Name    = $Name
                        Schema  = $Schema
                        Parent  = $Database
                        Indexes = @(New-MockBalanceIndex -Schema $Schema -Name $Name)
                    }
                }
            }

            It "honors schema-qualified -Table input" {
                $script:rebuiltSchemas = @()
                $fileGroups = New-Object "InvokeDbaBalanceDataFilesTest.MockCollection[System.Object]"
                $fileGroups.Add("PRIMARY", [PSCustomObject]@{
                        Name     = "PRIMARY"
                        Readonly = $false
                        Files    = @(
                            [PSCustomObject]@{
                                Name = "primaryfile"
                            }
                        )
                    })

                $mockDatabase = [PSCustomObject]@{
                    Name       = "db1"
                    FileGroups = $fileGroups
                }
                $mockDatabase | Add-Member -Force -MemberType ScriptMethod -Name ToString -Value {
                    $this.Name
                }
                $mockDatabase | Add-Member -Force -MemberType NoteProperty -Name Tables -Value @(
                    (New-MockBalanceTable -Database $mockDatabase -Schema "dbo" -Name "Customer"),
                    (New-MockBalanceTable -Database $mockDatabase -Schema "sales" -Name "Customer")
                )

                $mockDatabases = New-Object "InvokeDbaBalanceDataFilesTest.MockCollection[System.Object]"
                $mockDatabases.Add("db1", $mockDatabase)

                $mockServer = [DbaInstanceParameter]"sql1"
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name ComputerName -Value "sql1"
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name ServiceName -Value "MSSQLSERVER"
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name DomainInstanceName -Value "sql1"
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name Databases -Value $mockDatabases
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name Version -Value ([PSCustomObject]@{
                        Major = 16
                    })
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name Edition -Value "Enterprise"
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name HostPlatform -Value "Linux"
                $mockServer | Add-Member -Force -MemberType ScriptMethod -Name GetStringComparer -Value { [System.StringComparer]::OrdinalIgnoreCase }
                $mockDataFiles = @(
                    [PSCustomObject]@{
                        ID              = 1
                        LogicalName     = "db1"
                        PhysicalName    = "C:\db1.mdf"
                        Size            = 10
                        UsedSpace       = 5
                        AvailableSpace  = 5
                        TypeDescription = "ROWS"
                    },
                    [PSCustomObject]@{
                        ID              = 2
                        LogicalName     = "db1_2"
                        PhysicalName    = "C:\db1_2.ndf"
                        Size            = 10
                        UsedSpace       = 5
                        AvailableSpace  = 5
                        TypeDescription = "ROWS"
                    }
                )

                Mock Connect-DbaInstance { $mockServer }
                Mock Get-DbaDbFile { $mockDataFiles }
                Mock Stop-Function { throw $Message }

                $results = @(Invoke-DbaBalanceDataFiles -SqlInstance "sql1" -Database "db1" -Table "sales.Customer" -TargetFileGroup "PRIMARY" -RebuildOffline -Force)

                $results.Count | Should -Be 1
                $results[0].Success | Should -BeTrue
                $script:rebuiltSchemas | Should -Be @("sales")
            }
        }

        Context "Target filegroup validation" {
            It "fails when the target filegroup does not contain any data files" {
                $fileGroups = New-Object "InvokeDbaBalanceDataFilesTest.MockCollection[System.Object]"
                $fileGroups.Add("EMPTYFG", [PSCustomObject]@{
                        Name     = "EMPTYFG"
                        Readonly = $false
                        Files    = @()
                    })

                $mockDatabase = [PSCustomObject]@{
                    Name       = "db1"
                    FileGroups = $fileGroups
                    Tables     = @()
                }
                $mockDatabase | Add-Member -Force -MemberType ScriptMethod -Name ToString -Value {
                    $this.Name
                }

                $mockDatabases = New-Object "InvokeDbaBalanceDataFilesTest.MockCollection[System.Object]"
                $mockDatabases.Add("db1", $mockDatabase)

                $mockServer = [DbaInstanceParameter]"sql1"
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name Databases -Value $mockDatabases
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name Version -Value ([PSCustomObject]@{
                        Major = 16
                    })
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name Edition -Value "Enterprise"
                $mockServer | Add-Member -Force -MemberType NoteProperty -Name HostPlatform -Value "Linux"
                $mockServer | Add-Member -Force -MemberType ScriptMethod -Name GetStringComparer -Value { [System.StringComparer]::OrdinalIgnoreCase }
                $mockDataFiles = @(
                    [PSCustomObject]@{
                        ID              = 1
                        LogicalName     = "db1"
                        PhysicalName    = "C:\db1.mdf"
                        Size            = 10
                        UsedSpace       = 5
                        AvailableSpace  = 5
                        TypeDescription = "ROWS"
                    },
                    [PSCustomObject]@{
                        ID              = 2
                        LogicalName     = "db1_2"
                        PhysicalName    = "C:\db1_2.ndf"
                        Size            = 10
                        UsedSpace       = 5
                        AvailableSpace  = 5
                        TypeDescription = "ROWS"
                    }
                )

                Mock Connect-DbaInstance { $mockServer }
                Mock Get-DbaDbFile { $mockDataFiles }
                Mock Stop-Function { throw $Message }

                {
                    Invoke-DbaBalanceDataFiles -SqlInstance "sql1" -Database "db1" -TargetFileGroup "EMPTYFG" -RebuildOffline -Force
                } | Should -Throw "*does not contain any data files*"
            }
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # Create the server object
        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle

        # Get the default data directory to create the additional data file
        $defaultdata = (Get-DbaDefaultPath -SqlInstance $server).Data

        # Set the database name
        $dbname = "dbatoolscsi_balance"

        # Create the database
        $server.Query("CREATE DATABASE [$dbname]")

        # Refresh the database to get all the latest changes
        $server.Databases.Refresh()

        # retrieve the database object for later
        $db = Get-DbaDatabase -SqlInstance $server -Database $dbname

        # Create the tables
        $db.Query("CREATE TABLE table1 (ID1 INT IDENTITY PRIMARY KEY, Name1 char(100))")
        $db.Query("CREATE TABLE table2 (ID1 INT IDENTITY PRIMARY KEY, Name2 char(100))")

        # Generate the values
        $sqlvalues = New-Object System.Collections.ArrayList
        1 .. 1000 | ForEach-Object { $null = $sqlvalues.Add("('some value')") }

        $db.Query("insert into table1 (Name1) Values $($sqlvalues -join ',')")
        $db.Query("insert into table1 (Name1) Values $($sqlvalues -join ',')")
        $db.Query("insert into table1 (Name1) Values $($sqlvalues -join ',')")
        $db.Query("insert into table1 (Name1) Values $($sqlvalues -join ',')")
        $db.Query("insert into table1 (Name1) Values $($sqlvalues -join ',')")
        $db.Query("insert into table2 (Name2) Values $($sqlvalues -join ',')")
        $db.Query("insert into table2 (Name2) Values $($sqlvalues -join ',')")
        $db.Query("insert into table2 (Name2) Values $($sqlvalues -join ',')")
        $db.Query("insert into table2 (Name2) Values $($sqlvalues -join ',')")
        $db.Query("insert into table2 (Name2) Values $($sqlvalues -join ',')")

        $db.Query("ALTER DATABASE [$dbname] ADD FILEGROUP [EMPTYFG]")
        $db.Query("ALTER DATABASE $dbname ADD FILE (NAME = secondfile, FILENAME = '$defaultdata\$dbname-secondaryfg.ndf') TO FILEGROUP [PRIMARY]")

    }
    AfterAll {
        Remove-DbaDatabase -SqlInstance $server -Database $dbname
    }

    Context "Data is balanced among data files" {
        BeforeAll {
            $results = Invoke-DbaBalanceDataFiles -SqlInstance $server -Database $dbname -RebuildOffline -Force
        }

        It "Result returns success" {
            $results.Success | Should -BeTrue
        }

        It "New used space should be less" {
            $sizeUsedBefore = $results.DataFilesStart[0].UsedSpace.Kilobyte
            $sizeUsedAfter = $results.DataFilesEnd[0].UsedSpace.Kilobyte

            $sizeUsedAfter | Should -BeLessThan $sizeUsedBefore
        }
    }

    Context "Target filegroup validation" {
        It "warns when the target filegroup does not contain any data files" {
            $warningMessages = $null
            $results = Invoke-DbaBalanceDataFiles -SqlInstance $server -Database $dbname -TargetFileGroup "EMPTYFG" -RebuildOffline -Force -WarningAction SilentlyContinue -WarningVariable warningMessages

            $results | Should -BeNullOrEmpty
            ($warningMessages | Out-String) | Should -Match "does not contain any data files"
        }
    }

    Context "When databases differ only in case on a case sensitive instance" {
        BeforeDiscovery {
            # Databases whose names differ only in case exist on a case sensitive instance only. No CI environment has such
            # an instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Copy-DbaLogin, and
            # these tests skip themselves everywhere else.
            $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
        }

        BeforeAll {
            if ($TestConfig.InstanceCaseSensitive) {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

                $caseRandom = Get-Random
                $caseServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCaseSensitive
                $upperName = "dbatoolsci_Orders_$caseRandom"
                $lowerName = "dbatoolsci_orders_$caseRandom"
                $ledgerName = "dbatoolsci_Ledger_$caseRandom"
                $casePath = $caseServer.DefaultFile.TrimEnd("\")
                $caseNumber = 0
                foreach ($caseName in $upperName, $lowerName, $ledgerName) {
                    # The file names differ by a number, because the file system ignores case
                    $caseNumber++
                    $caseFile = "$casePath\dbatoolsci_case$($caseNumber)_$caseRandom"
                    $null = $caseServer.Query("CREATE DATABASE [$caseName] ON (NAME = data1, FILENAME = '$caseFile.mdf') LOG ON (NAME = log1, FILENAME = '$caseFile.ldf')")
                    $null = $caseServer.Query("CREATE TABLE [$caseName].dbo.Balance (ID int IDENTITY PRIMARY KEY, Filler char(4000))")
                    $null = $caseServer.Query("INSERT INTO [$caseName].dbo.Balance (Filler) SELECT TOP 1000 'x' FROM sys.all_columns")
                    $null = $caseServer.Query("ALTER DATABASE [$caseName] ADD FILE (NAME = data2, FILENAME = '$($caseFile)_2.ndf')")
                }

                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }
        }

        AfterAll {
            if ($TestConfig.InstanceCaseSensitive) {
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceCaseSensitive -Database $upperName, $lowerName, $ledgerName -EnableException
            }
        }

        It "Does nothing when one of the names exists only in another case" -Skip:(-not $hasCaseSensitive) {
            $splatAbsent = @{
                SqlInstance    = $TestConfig.InstanceCaseSensitive
                Database       = $ledgerName, $upperName.ToUpperInvariant()
                RebuildOffline = $true
                Force          = $true
                WarningAction  = "SilentlyContinue"
            }
            $results = Invoke-DbaBalanceDataFiles @splatAbsent
            $WarnVar | Should -BeLike "*databases cannot be found*"
            $results | Should -BeNullOrEmpty
        }

        It "Balances only the databases that were named, each of them once" -Skip:(-not $hasCaseSensitive) {
            $splatNamed = @{
                SqlInstance    = $TestConfig.InstanceCaseSensitive
                Database       = $upperName, $ledgerName, $upperName
                RebuildOffline = $true
                Force          = $true
            }
            $results = Invoke-DbaBalanceDataFiles @splatNamed
            $WarnVar | Should -BeNullOrEmpty
            @($results).Count | Should -Be 2
            $results.Database | Should -Contain $ledgerName
            @($results | Where-Object Database -ceq $upperName).Count | Should -Be 1
            @($results | Where-Object Database -ceq $lowerName).Count | Should -Be 0
            $results.Success | Should -Not -Contain $false
        }
    }

    Context "When the database name contains special characters and when more than one database is given" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $balanceRandom = Get-Random
            $specialName = "dbatoolsci_it's]balance_$balanceRandom"
            # The databases are processed in the order of their names, so the one that fails is the first one
            $heapName = "dbatoolsci_heap_$balanceRandom"
            $tableSql = @{
                $specialName = "CREATE TABLE dbo.Balance (ID int IDENTITY PRIMARY KEY, Filler char(4000))"
                $heapName    = "CREATE TABLE dbo.Balance (ID int IDENTITY, Filler char(4000))"
            }
            foreach ($newName in $specialName, $heapName) {
                $newDb = New-DbaDatabase -SqlInstance $server -Name $newName
                $null = $newDb.Query($tableSql[$newName])
                $null = $newDb.Query("INSERT INTO dbo.Balance (Filler) SELECT TOP 1000 'x' FROM sys.all_columns")
                $null = $newDb.Query("ALTER DATABASE [$($newName.Replace("]", "]]"))] ADD FILE (NAME = secondfile, FILENAME = '$defaultdata\$($newName.Replace("'", "''"))_2.ndf')")
            }
            $server.Databases.Refresh()

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $null = Remove-DbaDatabase -SqlInstance $server -Database $specialName, $heapName -EnableException
        }

        It "Checks the disk space and balances the database" {
            $results = Invoke-DbaBalanceDataFiles -SqlInstance $server -Database $specialName -RebuildOffline
            $WarnVar | Should -BeNullOrEmpty
            $results.Database | Should -Be $specialName
            $results.Success | Should -BeTrue
            $results.DataFilesEnd[1].UsedSpace.Kilobyte | Should -BeGreaterThan $results.DataFilesStart[1].UsedSpace.Kilobyte
        }

        It "Processes every database and reports the result of each" {
            $results = Invoke-DbaBalanceDataFiles -SqlInstance $server -Database $specialName, $heapName -RebuildOffline -Force -WarningAction SilentlyContinue
            $WarnVar | Should -BeLike "*does not contain any indexes*"
            $results.Count | Should -Be 2
            ($results | Where-Object Database -eq $heapName).Success | Should -BeFalse
            ($results | Where-Object Database -eq $specialName).Success | Should -BeTrue
        }

        It "Warns when one of the databases does not exist" {
            $results = Invoke-DbaBalanceDataFiles -SqlInstance $server -Database $specialName, "dbatoolsci_missing_$balanceRandom" -RebuildOffline -Force -WarningAction SilentlyContinue
            $WarnVar | Should -BeLike "*databases cannot be found*"
            $results | Should -BeNullOrEmpty
        }
    }
}
