#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Invoke-DbaDbDataMasking",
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
                "FilePath",
                "Locale",
                "CharacterString",
                "Table",
                "Column",
                "ExcludeTable",
                "ExcludeColumn",
                "MaxValue",
                "ModulusFactor",
                "ExactLength",
                "CommandTimeout",
                "BatchSize",
                "Retry",
                "DictionaryFilePath",
                "DictionaryExportPath",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    Context "WhatIf behavior" {
        BeforeAll {
            Mock Stop-Function { throw "Stop-Function should not be called during WhatIf unit tests" } -ModuleName dbatools
            Mock Test-FunctionInterrupt { $false } -ModuleName dbatools
            Mock Get-DbaRandomizedType {
                [PSCustomObject]@{
                    Type    = "Name"
                    Subtype = "FirstName"
                }
            } -ModuleName dbatools
        }

        BeforeEach {
            $script:lastWhatIfQuery = $null

            $script:mockTables = [PSCustomObject]@{
                Name   = "db1"
                Tables = @(
                    [PSCustomObject]@{
                        Name           = "people"
                        Schema         = "dbo"
                        HasUniqueIndex = $true
                        FilterQuery    = $null
                        Columns        = @(
                            [PSCustomObject]@{
                                Name       = "fname"
                                ColumnType = "varchar"
                                Action     = $null
                                Composite  = $null
                            }
                        )
                    }
                )
            }

            $script:mockTempDbTables = [PSCustomObject]@{
                Name = @()
            }
            $script:mockTempDbTables | Add-Member -MemberType ScriptMethod -Name Refresh -Value { $null } -Force

            $script:mockTempDb = [PSCustomObject]@{
                Tables = $script:mockTempDbTables
            }
            $script:mockTempDb | Add-Member -MemberType ScriptMethod -Name Query -Value {
                param($query)
                $null
            } -Force

            $script:mockIndexes = [PSCustomObject]@{
                Name = @()
            }
            $script:mockIndexes | Add-Member -MemberType ScriptMethod -Name Refresh -Value { $null } -Force

            $script:mockDbTable = [PSCustomObject]@{
                Name    = "people"
                Schema  = "dbo"
                Columns = @(
                    [PSCustomObject]@{
                        Name     = "fname"
                        Identity = $false
                        DataType = "varchar"
                    }
                )
                Indexes = $script:mockIndexes
            }

            $script:mockDatabase = [PSCustomObject]@{
                Name   = "db1"
                Tables = @($script:mockDbTable)
            }
            $script:mockDatabase | Add-Member -MemberType ScriptMethod -Name Query -Value {
                param($query)
                $script:lastWhatIfQuery = $query

                [PSCustomObject]@{
                    RowCount = 2
                }
            } -Force

            $script:mockServer = [PSCustomObject]@{
                VersionMajor = 16
                Databases    = @{
                    tempdb = $script:mockTempDb
                    db1    = $script:mockDatabase
                }
            }

            Mock Invoke-RestMethod { $script:mockTables } -ModuleName dbatools
            Mock Connect-DbaInstance { $script:mockServer } -ModuleName dbatools
            Mock Convert-DbaIndexToTable { [PSCustomObject]@{ } } -ModuleName dbatools
        }

        It "does not prepare unique helper tables when WhatIf is used" {
            $null = Invoke-DbaDbDataMasking -SqlInstance "sql1" -Database "db1" -FilePath "http://masking-config" -WhatIf

            Should -Invoke -CommandName Convert-DbaIndexToTable -Exactly 0 -Scope It -ModuleName dbatools
        }

        It "uses FilterQuery when counting rows for WhatIf" {
            $script:mockTables.Tables[0].HasUniqueIndex = $false
            $script:mockTables.Tables[0].FilterQuery = "SELECT [fname] FROM [dbo].[people] WHERE [fname] LIKE 'J%'"

            $null = Invoke-DbaDbDataMasking -SqlInstance "sql1" -Database "db1" -FilePath "http://masking-config" -WhatIf

            $script:lastWhatIfQuery | Should -Be "SELECT COUNT(*) AS RowCount FROM (SELECT [fname] FROM [dbo].[people] WHERE [fname] LIKE 'J%') AS [dbatools_masking_source]"
        }
    }

    Context "Action filtering" {
        BeforeAll {
            Mock Stop-Function {
                param($Message)
                throw $Message
            } -ModuleName dbatools
            Mock Test-FunctionInterrupt { $false } -ModuleName dbatools
            Mock Get-DbaRandomizedType {
                [PSCustomObject]@{
                    Type    = "Name"
                    Subtype = "FirstName"
                }
            } -ModuleName dbatools
            Mock Write-ProgressHelper { } -ModuleName dbatools
        }

        BeforeEach {
            $script:mockTempDbTables = [PSCustomObject]@{
                Name = @()
            }
            $script:mockTempDbTables | Add-Member -MemberType ScriptMethod -Name Refresh -Value { $null } -Force

            $script:mockTempDb = [PSCustomObject]@{
                Tables = $script:mockTempDbTables
            }
            $script:mockTempDb | Add-Member -MemberType ScriptMethod -Name Query -Value {
                param($query)
                $null
            } -Force

            $script:mockIndexes = [PSCustomObject]@{
                Name = @()
            }
            $script:mockIndexes | Add-Member -MemberType ScriptMethod -Name Refresh -Value { $null } -Force

            $script:mockDbTable = [PSCustomObject]@{
                Name    = "people"
                Schema  = "dbo"
                Columns = @(
                    [PSCustomObject]@{
                        Name     = "PersonId"
                        Identity = $true
                        DataType = "int"
                    },
                    [PSCustomObject]@{
                        Name     = "fname"
                        Identity = $false
                        DataType = "varchar"
                    }
                )
                Indexes = $script:mockIndexes
            }

            $script:mockServer = [DbaInstanceParameter]"sql1"
            $script:mockServer | Add-Member -Force -MemberType NoteProperty -Name ComputerName -Value "sql1"
            $script:mockServer | Add-Member -Force -MemberType NoteProperty -Name ServiceName -Value "MSSQLSERVER"
            $script:mockServer | Add-Member -Force -MemberType NoteProperty -Name DomainInstanceName -Value "sql1"
            $script:mockServer | Add-Member -Force -MemberType NoteProperty -Name VersionMajor -Value 16

            $script:mockDatabase = [PSCustomObject]@{
                Name   = "db1"
                Parent = $script:mockServer
                Tables = @($script:mockDbTable)
            }
            $script:mockDatabase | Add-Member -MemberType ScriptMethod -Name Query -Value {
                param($query)
                @(
                    [PSCustomObject]@{
                        PersonId = 1
                        fname    = "Joe"
                    }
                )
            } -Force

            $script:mockServer | Add-Member -Force -MemberType NoteProperty -Name Databases -Value @{
                tempdb = $script:mockTempDb
                db1    = $script:mockDatabase
            }

            $script:mockTables = [PSCustomObject]@{
                Name   = "db1"
                Tables = @(
                    [PSCustomObject]@{
                        Name           = "people"
                        Schema         = "dbo"
                        HasUniqueIndex = $false
                        FilterQuery    = "SELECT TOP 1 [fname] FROM [dbo].[people] ORDER BY [fname]"
                        Columns        = @(
                            [PSCustomObject]@{
                                Name       = "fname"
                                ColumnType = "varchar"
                                Nullable   = $true
                                Action     = [PSCustomObject]@{
                                    Category = "Column"
                                    Type     = "Set"
                                    Value    = "masked"
                                }
                                Composite  = $null
                            }
                        )
                    }
                )
            }

            Mock Invoke-RestMethod { $script:mockTables } -ModuleName dbatools
            Mock Connect-DbaInstance { $script:mockServer } -ModuleName dbatools
            Mock Invoke-DbaQuery { } -ModuleName dbatools
        }

        It "uses the filtered row set when building action updates" {
            $null = Invoke-DbaDbDataMasking -SqlInstance "sql1" -Database "db1" -FilePath "http://masking-config"

            Should -Invoke -CommandName Invoke-DbaQuery -Exactly 1 -Scope It -ModuleName dbatools -ParameterFilter {
                $Query.Trim() -eq "UPDATE [dbo].[people] SET [fname] = 'masked' WHERE [PersonId] IN (1);"
            }
        }
    }

}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Create unique temporary path for masking config files
        $tempPath = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
        $null = New-Item -Path $tempPath -ItemType Directory

        $dbName = "dbatoolsci_masker"
        $sql = "CREATE TABLE [dbo].[people](
                    [fname] [varchar](50) NULL,
                    [lname] [varchar](50) NULL,
                    [dob] [datetime] NULL,
                    [percenttest] [decimal](15,3) NULL,
                    [bittest] bit NULL
                ) ON [PRIMARY]
                GO
                INSERT INTO people (fname, lname, dob, percenttest,bittest) VALUES ('Joe','Schmoe','2/2/2000',29.53,1)
                INSERT INTO people (fname, lname, dob, percenttest,bittest) VALUES ('Jane','Schmee','2/2/1950',65.38,0)
                GO
                CREATE TABLE [dbo].[people2](
                                    [fname] [varchar](50) NULL,
                                    [lname] [varchar](50) NULL,
                                    [dob] [datetime] NULL,
                                    [percenttest] [decimal](15,3) NULL,
                                    [bittest] bit NULL
                                ) ON [PRIMARY]
                GO
                INSERT INTO people2 (fname, lname, dob, percenttest,bittest) VALUES ('Layla','Schmoe','2/2/2000',29.53,1)
                INSERT INTO people2 (fname, lname, dob, percenttest,bittest) VALUES ('Eric','Schmee','2/2/1950',65.38,0)"

        $splatDatabase = @{
            SqlInstance = $TestConfig.InstanceSingle
            Name        = $dbName
        }
        $null = New-DbaDatabase @splatDatabase

        $splatQuery = @{
            SqlInstance = $TestConfig.InstanceSingle
            Database    = $dbName
            Query       = $sql
        }
        $null = Invoke-DbaQuery @splatQuery

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $splatRemoveDb = @{
            SqlInstance = $TestConfig.InstanceSingle
            Database    = $dbName
        }
        $null = Remove-DbaDatabase @splatRemoveDb -ErrorAction SilentlyContinue

        Remove-Item -Path $tempPath -Recurse -ErrorAction SilentlyContinue

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Command works" {
        It "starts with the right data" {
            $splatQuery1 = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "select * from people where fname = 'Joe'"
            }
            Invoke-DbaQuery @splatQuery1 | Should -Not -Be $null

            $splatQuery2 = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "select * from people where lname = 'Schmee'"
            }
            Invoke-DbaQuery @splatQuery2 | Should -Not -Be $null

            $splatQuery3 = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "select * from people where percenttest = 29.53"
            }
            Invoke-DbaQuery @splatQuery3 | Should -Not -Be $null

            $splatQuery4 = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "select * from people where percenttest = 65.38"
            }
            Invoke-DbaQuery @splatQuery4 | Should -Not -Be $null

            $splatQuery5 = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "select * from people where bittest = 1 AND lname = 'Schmoe'"
            }
            Invoke-DbaQuery @splatQuery5 | Should -Not -Be $null

            $splatQuery6 = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "select * from people where bittest = 0 AND lname = 'Schmee'"
            }
            Invoke-DbaQuery @splatQuery6 | Should -Not -Be $null
        }

        It "returns the proper output" {
            $splatConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Path        = $tempPath
            }
            $configFile = New-DbaDbMaskingConfig @splatConfig

            $splatMasking = @{
                FilePath    = $configFile.FullName
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
            }
            $results = @(Invoke-DbaDbDataMasking @splatMasking)

            $results[0].Rows | Should -Be 2
            $results[0].Database | Should -Contain $dbName

            $results[1].Rows | Should -Be 2
            $results[1].Database | Should -Contain $dbName
        }

        It "masks the data and does not delete it" {
            $splatQueryAll = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "select * from people"
            }
            Invoke-DbaQuery @splatQueryAll | Should -Not -Be $null

            $splatQueryJoe = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "select * from people where fname = 'Joe'"
            }
            Invoke-DbaQuery @splatQueryJoe | Should -Be $null

            $splatQuerySchmee = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "select * from people where lname = 'Schmee'"
            }
            Invoke-DbaQuery @splatQuerySchmee | Should -Be $null

            $splatQueryPercent1 = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "select * from people where percenttest = 29.53"
            }
            Invoke-DbaQuery @splatQueryPercent1 | Should -Be $null

            $splatQueryPercent2 = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "select * from people where percenttest = 65.38"
            }
            Invoke-DbaQuery @splatQueryPercent2 | Should -Be $null

            $splatQueryBit1 = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "select * from people where bittest = 1 AND lname = 'Schmoe'"
            }
            Invoke-DbaQuery @splatQueryBit1 | Should -Be $null

            $splatQueryBit2 = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "select * from people where bittest = 0 AND lname = 'Schmee'"
            }
            Invoke-DbaQuery @splatQueryBit2 | Should -Be $null
        }

    }

    Context "When a table of deterministic values is left over" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $leftoverPath = "$tempPath\leftover"
            $null = New-Item -Path $leftoverPath -ItemType Directory
            $splatLeftoverConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Path        = $leftoverPath
            }
            $leftoverConfigFile = New-DbaDbMaskingConfig @splatLeftoverConfig
            # A run that ended early left its table behind. The command drops it first, and the drop used to put a $null
            # into the output before the results.
            $splatLeftoverTable = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "tempdb"
                Query       = "IF OBJECT_ID(N'dbo.DeterministicValues') IS NULL CREATE TABLE dbo.DeterministicValues ([ValueKey] VARCHAR(900), [NewValue] VARCHAR(900))"
            }
            $null = Invoke-DbaQuery @splatLeftoverTable
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatLeftoverMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $leftoverConfigFile.FullName
            }
            $leftoverResults = @(Invoke-DbaDbDataMasking @splatLeftoverMasking)
            $leftoverWarning = $WarnVar
        }

        It "Returns one result per table and nothing else" {
            $leftoverWarning | Should -BeNullOrEmpty
            $leftoverResults.Count | Should -Be 2
            $leftoverResults.Table | Should -Be @("people", "people2")
        }
    }

    Context "When a column of the config has a composite" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $compositePath = "$tempPath\composite"
            $null = New-Item -Path $compositePath -ItemType Directory
            $splatCompositeConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "people"
                Path        = $compositePath
            }
            $compositeConfigFile = New-DbaDbMaskingConfig @splatCompositeConfig
            $compositeConfig = Get-Content -Path $compositeConfigFile.FullName -Raw | ConvertFrom-Json
            $compositeColumn = $compositeConfig.Tables[0].Columns | Where-Object Name -eq "lname"
            $compositeColumn.Composite = @(
                [PSCustomObject]@{ Type = "Column"; Value = "fname" },
                [PSCustomObject]@{ Type = "Static"; Value = "-composite" }
            )
            $compositeConfigPath = "$compositePath\composite.json"
            $compositeConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $compositeConfigPath
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # The UPDATE statements of the composites used to be written to the pipeline before they were run.
            $splatCompositeMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $compositeConfigPath
            }
            $compositeResults = @(Invoke-DbaDbDataMasking @splatCompositeMasking)
            $compositeWarning = $WarnVar
        }

        It "Returns only the result of the table" {
            $compositeWarning | Should -BeNullOrEmpty
            $compositeResults.Count | Should -Be 1
            $compositeResults[0].Table | Should -Be "people"
        }

        It "Fills the column from the composite" {
            $splatCompositeData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT fname, lname FROM dbo.people"
            }
            foreach ($row in (Invoke-DbaQuery @splatCompositeData)) {
                $row.lname | Should -Be "$($row.fname)-composite"
            }
        }
    }

    Context "When an action of the config fails" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $actionPath = "$tempPath\action"
            $null = New-Item -Path $actionPath -ItemType Directory
            $splatActionConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "people"
                Path        = $actionPath
            }
            $actionConfigFile = New-DbaDbMaskingConfig @splatActionConfig
            $actionConfig = Get-Content -Path $actionConfigFile.FullName -Raw | ConvertFrom-Json
            # A division by zero makes the UPDATE of the action fail on the server.
            $actionColumn = $actionConfig.Tables[0].Columns | Where-Object Name -eq "percenttest"
            $actionColumn.Action = [PSCustomObject]@{
                Category = "Number"
                Type     = "Divide"
                Value    = 0
            }
            $actionConfigPath = "$actionPath\action.json"
            $actionConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $actionConfigPath
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # The failed UPDATE statements used to be written to the pipeline, and the -Continue after the warning skipped
            # the removal of the identity column and the index the command had added to the table.
            $splatActionMasking = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Database      = $dbName
                FilePath      = $actionConfigPath
                WarningAction = "SilentlyContinue"
            }
            $actionResults = @(Invoke-DbaDbDataMasking @splatActionMasking)
            $actionWarning = $WarnVar
        }

        It "Warns about the failed update and returns nothing" {
            ($actionWarning -join " ") | Should -BeLike "*Error updating dbo.people*"
            $actionResults | Should -BeNullOrEmpty
        }

        It "Removes the identity column and the index it added" {
            $splatActionLeftover = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT (SELECT COUNT(*) FROM sys.columns WHERE name = N'MaskingID') + (SELECT COUNT(*) FROM sys.indexes WHERE name LIKE N'NIX[_][_]%[_]Masking') AS Leftovers"
            }
            (Invoke-DbaQuery @splatActionLeftover).Leftovers | Should -Be 0
        }
    }

    Context "When a table of the config has composites and actions" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $bothPath = "$tempPath\both"
            $null = New-Item -Path $bothPath -ItemType Directory
            $splatBothConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "people2"
                Path        = $bothPath
            }
            $bothConfigFile = New-DbaDbMaskingConfig @splatBothConfig
            $bothConfig = Get-Content -Path $bothConfigFile.FullName -Raw | ConvertFrom-Json
            $bothCompositeColumn = $bothConfig.Tables[0].Columns | Where-Object Name -eq "lname"
            $bothCompositeColumn.Composite = @(
                [PSCustomObject]@{ Type = "Static"; Value = "composite" }
            )
            $bothActionColumn = $bothConfig.Tables[0].Columns | Where-Object Name -eq "percenttest"
            $bothActionColumn.Action = [PSCustomObject]@{
                Category = "Number"
                Type     = "Add"
                Value    = 1
            }
            $bothConfigPath = "$bothPath\both.json"
            $bothConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $bothConfigPath
            $splatBothData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT fname, lname, dob, percenttest, bittest FROM dbo.people2 ORDER BY fname"
                As          = "PSObject"
            }
            $bothDataBefore = Invoke-DbaQuery @splatBothData | ConvertTo-Json -Compress
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # The command warned that it cannot use both and then masked the table anyway.
            $splatBothMasking = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Database      = $dbName
                FilePath      = $bothConfigPath
                WarningAction = "SilentlyContinue"
            }
            $bothResults = @(Invoke-DbaDbDataMasking @splatBothMasking)
            $bothWarning = $WarnVar
            $bothDataAfter = Invoke-DbaQuery @splatBothData | ConvertTo-Json -Compress
        }

        It "Warns and returns nothing" {
            ($bothWarning -join " ") | Should -BeLike "*You cannot use both composites and actions*"
            $bothResults | Should -BeNullOrEmpty
        }

        It "Leaves the data of the table as it was" {
            $bothDataAfter | Should -Be $bothDataBefore
        }

        It "Removes the identity column and the index it added" {
            $splatBothLeftover = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT (SELECT COUNT(*) FROM sys.columns WHERE name = N'MaskingID') + (SELECT COUNT(*) FROM sys.indexes WHERE name LIKE N'NIX[_][_]%[_]Masking') AS Leftovers"
            }
            (Invoke-DbaQuery @splatBothLeftover).Leftovers | Should -Be 0
        }
    }

    Context "When a masked column is part of a unique index" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $uniquePath = "$tempPath\unique"
            $null = New-Item -Path $uniquePath -ItemType Directory

            # Random/KeepFormat replaces a digit with another digit and never starts a value with a 0. In region A the
            # codes 1 to 8 are taken, so the row that is masked first can only become a 9. That frees its code for the
            # next row, and so on: every row has exactly one code to go to. Region B has a code of region A, which the
            # index on both columns allows.
            $uniqueSql = @"
CREATE TABLE dbo.Badge
(
    Id     INT IDENTITY PRIMARY KEY,
    Region CHAR(1) NOT NULL,
    Code   CHAR(1) NOT NULL,
    CONSTRAINT UQ_Badge_Region_Code UNIQUE (Region, Code)
);
INSERT INTO dbo.Badge (Region, Code)
VALUES ('A', '1'), ('A', '2'), ('A', '3'), ('A', '4'), ('A', '5'), ('A', '6'), ('A', '7'), ('A', '8'), ('B', '1');
CREATE TABLE dbo.BadgeWatch
(
    PermanentCopies INT NOT NULL,
    TemporaryCopies INT NOT NULL,
    VisibleCopies   INT NOT NULL
);
"@
            $splatUniqueSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $uniqueSql
            }
            $null = Invoke-DbaQuery @splatUniqueSetup

            # The trigger runs in the session that updates a row. For every update it notes what is there of the copy of
            # the unique index, which holds the codes as they were: a table in tempdb.dbo, a temporary table of some
            # session, and whether its own session can see that temporary table.
            $uniqueWatchSql = @"
CREATE TRIGGER dbo.TR_Badge_Watch ON dbo.Badge AFTER UPDATE
AS
INSERT INTO dbo.BadgeWatch (PermanentCopies, TemporaryCopies, VisibleCopies)
SELECT
    (SELECT COUNT(*) FROM tempdb.sys.tables WHERE name LIKE N'dbatools[_]masking[_]' + CONVERT(NVARCHAR(20), DB_ID()) + N'[_]%'),
    (SELECT COUNT(*) FROM tempdb.sys.tables WHERE name LIKE N'#dbatools[_]masking[_]' + CONVERT(NVARCHAR(20), DB_ID()) + N'[_]' + CONVERT(NVARCHAR(20), OBJECT_ID(N'dbo.Badge')) + N'[_]%'),
    CASE WHEN OBJECT_ID(N'tempdb..#dbatools_masking_' + CONVERT(NVARCHAR(20), DB_ID()) + N'_' + CONVERT(NVARCHAR(20), OBJECT_ID(N'dbo.Badge'))) IS NULL THEN 0 ELSE 1 END;
"@
            $splatUniqueWatchSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $uniqueWatchSql
            }
            $null = Invoke-DbaQuery @splatUniqueWatchSetup

            $splatUniqueConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Badge"
                Column      = "Code"
                Path        = $uniquePath
            }
            $uniqueConfigFile = New-DbaDbMaskingConfig @splatUniqueConfig
            $uniqueConfig = Get-Content -Path $uniqueConfigFile.FullName -Raw | ConvertFrom-Json
            $uniqueColumn = $uniqueConfig.Tables[0].Columns | Where-Object Name -eq "Code"
            $uniqueColumn.MaskingType = "Random"
            $uniqueColumn.SubType = "KeepFormat"
            $uniqueConfigPath = "$uniquePath\unique.json"
            $uniqueConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $uniqueConfigPath
            $splatUniqueData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Region, Code FROM dbo.Badge ORDER BY Id"
            }
            $uniqueDataBefore = @(Invoke-DbaQuery @splatUniqueData)
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # The new values used to be checked against an index that had the row number in it as well, which accepted
            # every value. SQL Server then rejected the duplicates in the table itself, the rows kept their codes and
            # the table was reported as masked successfully.
            $splatUniqueMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $uniqueConfigPath
            }
            $uniqueResults = @(Invoke-DbaDbDataMasking @splatUniqueMasking)
            $uniqueWarning = $WarnVar
            $uniqueData = @(Invoke-DbaQuery @splatUniqueData)
        }

        It "Masks the table without a warning" {
            $uniqueWarning | Should -BeNullOrEmpty
            $uniqueResults.Count | Should -Be 1
            $uniqueResults[0].Status | Should -Be "Successful"
            $uniqueResults[0].Rows | Should -Be 9
        }

        It "Gives every row a value that the unique index accepts" {
            # Whatever the order in which the rows are masked: every code changes, no two rows of the region share
            # one, and the row that is masked first takes the 9
            $uniqueData.Count | Should -Be $uniqueDataBefore.Count
            for ($i = 0; $i -lt $uniqueData.Count; $i++) {
                $uniqueData[$i].Code | Should -Not -Be $uniqueDataBefore[$i].Code
            }
            $regionCodes = @(($uniqueData | Where-Object Region -eq "A").Code)
            @($regionCodes | Sort-Object -Unique).Count | Should -Be 8
            $regionCodes | Should -Contain "9"
        }

        It "Checks a new value against the rows with the same key only" {
            ($uniqueData | Where-Object Region -eq "B").Code | Should -Match "^[2-9]$"
        }

        It "Keeps the copy of the unique index in a temporary table that only its own connection sees" {
            # The copy was a table in tempdb.dbo, which other sessions could read and which stayed there when the
            # process was stopped before it could drop the table. SQL Server drops a temporary table with its session.
            $splatUniqueWatch = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT COUNT(*) AS Updates, MAX(PermanentCopies) AS PermanentCopies, MIN(TemporaryCopies) AS TemporaryCopies, MAX(VisibleCopies) AS VisibleCopies FROM dbo.BadgeWatch"
            }
            $uniqueWatch = Invoke-DbaQuery @splatUniqueWatch
            $uniqueWatch.Updates | Should -Be 9
            $uniqueWatch.PermanentCopies | Should -Be 0
            $uniqueWatch.TemporaryCopies | Should -Be 1
            $uniqueWatch.VisibleCopies | Should -Be 0
        }

        It "Drops its table of unique values" {
            $splatUniqueTable = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "tempdb"
                Query       = "SELECT COUNT(*) AS UniqueTables FROM sys.tables WHERE name LIKE N'%dbatools[_]masking[_]' + CONVERT(NVARCHAR(20), DB_ID(N'$dbName')) + N'[_]%'"
            }
            (Invoke-DbaQuery @splatUniqueTable).UniqueTables | Should -Be 0
        }
    }

    Context "When a column of a unique index gets a static value" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $staticPath = "$tempPath\static"
            $null = New-Item -Path $staticPath -ItemType Directory

            # Every row gets the same region, so the codes alone have to tell the rows apart afterwards. All eight rows
            # have the code 1, which Random/KeepFormat replaces with one of the eight digits 2 to 9. The fee of every
            # row is 0 and gets a static value as well.
            $staticSql = @"
CREATE TABLE dbo.Depot
(
    Id     INT IDENTITY PRIMARY KEY,
    Region CHAR(1) NOT NULL,
    Code   CHAR(1) NOT NULL,
    Fee    DECIMAL(9, 2) NOT NULL CONSTRAINT DF_Depot_Fee DEFAULT (0),
    CONSTRAINT UQ_Depot_Region_Code UNIQUE (Region, Code)
);
INSERT INTO dbo.Depot (Region, Code)
VALUES ('A', '1'), ('B', '1'), ('C', '1'), ('D', '1'), ('E', '1'), ('F', '1'), ('G', '1'), ('H', '1');
"@
            $splatStaticSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $staticSql
            }
            $null = Invoke-DbaQuery @splatStaticSetup

            $splatStaticConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Depot"
                Path        = $staticPath
            }
            $staticConfigFile = New-DbaDbMaskingConfig @splatStaticConfig
            $staticConfig = Get-Content -Path $staticConfigFile.FullName -Raw | ConvertFrom-Json
            $staticRegionColumn = $staticConfig.Tables[0].Columns | Where-Object Name -eq "Region"
            $staticRegionColumn.StaticValue = "X"
            $staticCodeColumn = $staticConfig.Tables[0].Columns | Where-Object Name -eq "Code"
            $staticCodeColumn.MaskingType = "Random"
            $staticCodeColumn.SubType = "KeepFormat"
            $staticFeeColumn = $staticConfig.Tables[0].Columns | Where-Object Name -eq "Fee"
            $staticFeeColumn.StaticValue = "5.00"
            $staticConfigPath = "$staticPath\static.json"
            $staticConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $staticConfigPath
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # A new code was only checked against the rows of the region that its row had before. Two rows with the
            # same new code then got the same region, which SQL Server rejected.
            $splatStaticMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $staticConfigPath
            }
            $staticResults = @(Invoke-DbaDbDataMasking @splatStaticMasking)
            $staticWarning = $WarnVar

            $splatStaticData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Region, Code, Fee FROM dbo.Depot ORDER BY Id"
            }
            $staticData = @(Invoke-DbaQuery @splatStaticData)
        }

        It "Masks the table without a warning" {
            $staticWarning | Should -BeNullOrEmpty
            $staticResults.Count | Should -Be 1
            $staticResults[0].Status | Should -Be "Successful"
        }

        It "Checks the new values together with the static value" {
            @($staticData | Where-Object Region -ne "X").Count | Should -Be 0
            ((@($staticData.Code) | Sort-Object) -join "") | Should -BeExactly "23456789"
        }

        It "Writes the static value of a decimal column to a row that has 0" {
            # An amount of 0 counted as an empty value, and such a row got 0.00 instead of the static value
            @($staticData | Where-Object Fee -ne 5).Count | Should -Be 0
        }
    }

    Context "When the table has a column RowNr and a unique column that keeps NULL" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $linePath = "$tempPath\line"
            $null = New-Item -Path $linePath -ItemType Directory

            # The copy of the unique indexes in tempdb tells the rows apart by a column RowNr of its own. This table has
            # a column of that name as well, in a unique index. Token has a unique index for the rows that have a value.
            $lineSql = @"
CREATE TABLE dbo.Line
(
    Id      INT IDENTITY PRIMARY KEY,
    OrderNo INT NOT NULL,
    RowNr   INT NOT NULL,
    Token   INT NULL,
    CONSTRAINT UQ_Line_OrderNo_RowNr UNIQUE (OrderNo, RowNr)
);
CREATE UNIQUE INDEX UX_Line_Token ON dbo.Line (Token) WHERE Token IS NOT NULL;
INSERT INTO dbo.Line (OrderNo, RowNr, Token)
VALUES (1, 1, 1), (1, 2, NULL), (1, 3, 2), (1, 4, NULL), (1, 5, 3), (1, 6, NULL);
"@
            $splatLineSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $lineSql
            }
            $null = Invoke-DbaQuery @splatLineSetup

            $splatLineConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Line"
                Column      = "RowNr", "Token"
                Path        = $linePath
            }
            $lineConfigFile = New-DbaDbMaskingConfig @splatLineConfig
            $lineConfig = Get-Content -Path $lineConfigFile.FullName -Raw | ConvertFrom-Json
            # A generator that does not work on the value of the row. Its numbers start at 1000, so every new value
            # differs from the value that the row had.
            foreach ($lineColumn in $lineConfig.Tables[0].Columns) {
                $lineColumn.MaskingType = "Random"
                $lineColumn.SubType = "Number"
                $lineColumn.MinValue = 1000
                $lineColumn.MaxValue = 100000
            }
            $lineTokenColumn = $lineConfig.Tables[0].Columns | Where-Object Name -eq "Token"
            $lineTokenColumn.KeepNull = $true
            $lineConfigPath = "$linePath\line.json"
            $lineConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $lineConfigPath
            $splatLineData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, OrderNo, RowNr, Token FROM dbo.Line ORDER BY Id"
            }
            $lineDataBefore = @(Invoke-DbaQuery @splatLineData)
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatLineMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $lineConfigPath
            }
            $lineResults = @(Invoke-DbaDbDataMasking @splatLineMasking)
            $lineWarning = $WarnVar
            $lineData = @(Invoke-DbaQuery @splatLineData)
        }

        It "Masks the table without a warning" {
            # The copy could not be created: it had two columns RowNr
            $lineWarning | Should -BeNullOrEmpty
            $lineResults.Count | Should -Be 1
            $lineResults[0].Status | Should -Be "Successful"
            $lineResults[0].Rows | Should -Be 6
        }

        It "Gives the column RowNr of the table a new value in every row" {
            $lineData.Count | Should -Be $lineDataBefore.Count
            foreach ($lineRow in $lineData) {
                $lineRow.OrderNo | Should -Be 1
                $lineRow.RowNr | Should -BeGreaterOrEqual 1000
            }
        }

        It "Keeps NULL in the unique column and gives the other rows a new value" {
            # The value for a unique index is prepared before the rows are updated. A generator that does not work on
            # the value of the row prepared one for a row with NULL as well.
            for ($i = 0; $i -lt $lineData.Count; $i++) {
                if ($lineDataBefore[$i].Token -is [System.DBNull]) {
                    $lineData[$i].Token | Should -BeOfType [System.DBNull]
                } else {
                    $lineData[$i].Token | Should -BeGreaterOrEqual 1000
                }
            }
        }
    }

    Context "When a unique index has a computed column in its key" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $computedPath = "$tempPath\computed"
            $null = New-Item -Path $computedPath -ItemType Directory

            # Both rows get the code 2. Their buckets are then 2 and 1, which the unique index accepts. A copy of the
            # table that holds the bucket as a value keeps 1 for both rows and takes them for duplicates.
            $computedSql = @"
CREATE TABLE dbo.Slot
(
    Id     INT IDENTITY PRIMARY KEY,
    Code   INT NOT NULL,
    Delta  INT NOT NULL,
    Bucket AS (Code + Delta),
    CONSTRAINT UQ_Slot_Code_Bucket UNIQUE (Code, Bucket)
);
INSERT INTO dbo.Slot (Code, Delta)
VALUES (1, 0), (2, -1);
"@
            $splatComputedSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $computedSql
            }
            $null = Invoke-DbaQuery @splatComputedSetup

            $splatComputedConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Slot"
                Column      = "Code"
                Path        = $computedPath
            }
            $computedConfigFile = New-DbaDbMaskingConfig @splatComputedConfig
            $computedConfig = Get-Content -Path $computedConfigFile.FullName -Raw | ConvertFrom-Json
            $computedColumn = $computedConfig.Tables[0].Columns | Where-Object Name -eq "Code"
            $computedColumn.StaticValue = 2
            $computedConfigPath = "$computedPath\computed.json"
            $computedConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $computedConfigPath
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatComputedMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $computedConfigPath
            }
            $computedResults = @(Invoke-DbaDbDataMasking @splatComputedMasking)
            $computedWarning = $WarnVar

            $splatComputedData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Code, Bucket FROM dbo.Slot ORDER BY Id"
            }
            $computedData = @(Invoke-DbaQuery @splatComputedData)
        }

        It "Leaves the unique index to SQL Server and masks the table" {
            $computedWarning | Should -BeNullOrEmpty
            $computedResults.Count | Should -Be 1
            $computedResults[0].Status | Should -Be "Successful"
            $computedData.Code | Should -Be @(2, 2)
            $computedData.Bucket | Should -Be @(2, 1)
        }
    }

    Context "When a column that gets a new value is read by the filter of a unique index" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $lookupPath = "$tempPath\lookup"
            $null = New-Item -Path $lookupPath -ItemType Directory

            # The unique index looks at the open vouchers only. The dictionary of deterministic values gives every
            # category a new value, so no row is open afterwards and all rows can get the same code.
            $lookupSql = @"
CREATE TABLE dbo.Voucher
(
    Id       INT IDENTITY PRIMARY KEY,
    Code     CHAR(1) NOT NULL,
    Category VARCHAR(10) NOT NULL
);
CREATE UNIQUE INDEX UX_Voucher_Code ON dbo.Voucher (Code) WHERE Category = 'Open';
INSERT INTO dbo.Voucher (Code, Category)
VALUES ('1', 'Open'), ('2', 'Open'), ('1', 'Closed');
"@
            $splatLookupSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $lookupSql
            }
            $null = Invoke-DbaQuery @splatLookupSetup

            $splatLookupConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Voucher"
                Path        = $lookupPath
            }
            $lookupConfigFile = New-DbaDbMaskingConfig @splatLookupConfig
            $lookupConfig = Get-Content -Path $lookupConfigFile.FullName -Raw | ConvertFrom-Json
            $lookupCodeColumn = $lookupConfig.Tables[0].Columns | Where-Object Name -eq "Code"
            $lookupCodeColumn.StaticValue = "3"
            $lookupCategoryColumn = $lookupConfig.Tables[0].Columns | Where-Object Name -eq "Category"
            $lookupCategoryColumn.Deterministic = $true
            $lookupConfigPath = "$lookupPath\lookup.json"
            $lookupConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $lookupConfigPath

            $lookupDictionaryPath = "$lookupPath\dictionary.csv"
            $lookupDictionary = @(
                "ValueKey,NewValue",
                "Open,Sealed",
                "Closed,Shut"
            )
            Set-Content -Path $lookupDictionaryPath -Value $lookupDictionary
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # The category of a row is only known when the row is updated. A copy of the index that still has the old
            # categories takes the second open voucher with the code 3 for a duplicate, and a category that was
            # prepared for the copy took the place of the one from the dictionary.
            $splatLookupMasking = @{
                SqlInstance        = $TestConfig.InstanceSingle
                Database           = $dbName
                FilePath           = $lookupConfigPath
                DictionaryFilePath = $lookupDictionaryPath
            }
            $lookupResults = @(Invoke-DbaDbDataMasking @splatLookupMasking)
            $lookupWarning = $WarnVar

            $splatLookupData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Code, Category FROM dbo.Voucher ORDER BY Id"
            }
            $lookupData = @(Invoke-DbaQuery @splatLookupData)
        }

        It "Leaves the unique index to SQL Server and masks the table" {
            $lookupWarning | Should -BeNullOrEmpty
            @($lookupResults | Where-Object Table -eq "Voucher").Status | Should -Be "Successful"
            $lookupData.Code | Should -Be @("3", "3", "3")
        }

        It "Takes the new value of the column in the filter from the dictionary" {
            $lookupData.Category | Should -Be @("Sealed", "Sealed", "Shut")
        }
    }

    Context "When the filter of a unique index spells a column name in another case" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $casePath = "$tempPath\case"
            $null = New-Item -Path $casePath -ItemType Directory

            # A database that does not tell upper and lower case apart, whatever the collation of the instance is: only
            # there a filter can spell a column name in another case. The second database does tell them apart and
            # stands in for a case sensitive tempdb, which no test instance has.
            $caseDbName = "dbatoolsci_masker_case_$(Get-Random)"
            $caseSensitiveDbName = "dbatoolsci_masker_casesensitive_$(Get-Random)"
            $splatCaseDb = @{
                SqlInstance = $TestConfig.InstanceSingle
                Name        = $caseDbName
                Collation   = "Latin1_General_100_CI_AS"
            }
            $null = New-DbaDatabase @splatCaseDb
            $splatCaseDb.Name = $caseSensitiveDbName
            $splatCaseDb.Collation = "Latin1_General_100_CS_AS"
            $null = New-DbaDatabase @splatCaseDb

            # SQL Server stores the filter with the names as the CREATE INDEX spells them, so the filters below read
            # [category] and [code], not [Category] and [Code]. UX_Pass_Code reads a column that is not masked, which
            # the copy of the index needs. UX_Pass_Ref reads Code, which is masked and not in its key, so the index is
            # left to SQL Server. The copy did not find either column, and its index could not be created.
            $caseSql = @"
CREATE TABLE dbo.Pass
(
    Id       INT IDENTITY PRIMARY KEY,
    Code     INT NOT NULL,
    Ref      INT NOT NULL,
    Category VARCHAR(10) NOT NULL
);
CREATE UNIQUE INDEX UX_Pass_Code ON dbo.Pass (Code) WHERE category = 'Open';
CREATE UNIQUE INDEX UX_Pass_Ref ON dbo.Pass (Ref) WHERE code > 0;
INSERT INTO dbo.Pass (Code, Ref, Category)
VALUES (1, 1, 'Open'), (2, 2, 'Open'), (1, 3, 'Closed');
"@
            $splatCaseSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $caseDbName
                Query       = $caseSql
            }
            $null = Invoke-DbaQuery @splatCaseSetup

            $splatCaseConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $caseDbName
                Table       = "Pass"
                Column      = "Code", "Ref"
                Path        = $casePath
            }
            $caseConfigFile = New-DbaDbMaskingConfig @splatCaseConfig
            $caseConfig = Get-Content -Path $caseConfigFile.FullName -Raw | ConvertFrom-Json
            # Numbers from 1000 on, so every new value differs from the value that the row had
            foreach ($caseColumn in $caseConfig.Tables[0].Columns) {
                $caseColumn.MaskingType = "Random"
                $caseColumn.SubType = "Number"
                $caseColumn.MinValue = 1000
                $caseColumn.MaxValue = 100000
            }
            $caseConfigPath = "$casePath\case.json"
            $caseConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $caseConfigPath

            # The copy of UX_Pass_Code is a table of tempdb. A case sensitive tempdb does not find [category] in a
            # table that has the column Category, so the filter of the copy has to spell the name as the table does.
            # The statements of the copy run in the case sensitive database here, for a table of that database in
            # place of the temporary table.
            $splatCaseCopy = @{
                SqlInstance     = $TestConfig.InstanceSingle
                SqlCredential   = $TestConfig.SqlCred
                Database        = $caseDbName
                Table           = "Pass"
                Column          = "Code", "Ref"
                EnableException = $true
            }
            $splatCaseScope = @{
                ModuleName  = "dbatools"
                Parameters  = @{ SplatCopy = $splatCaseCopy }
                ScriptBlock = { Convert-DbaIndexToTable @SplatCopy }
            }
            $caseCopy = @(InModuleScope @splatCaseScope)
            $caseCopySql = "$($caseCopy[0].CreateStatement)`n$($caseCopy[0].UniqueIndexStatement)"
            $caseCopySql = $caseCopySql.Replace("[$($caseCopy[0].TempTableName)]", "[dbo].[PassCopy]")
            $caseCopySql = $caseCopySql.Replace("FROM [dbo].[Pass];", "FROM [$caseDbName].[dbo].[Pass];")
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatCaseMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $caseDbName
                FilePath    = $caseConfigPath
            }
            $caseResults = @(Invoke-DbaDbDataMasking @splatCaseMasking)
            $caseWarning = $WarnVar

            $splatCaseData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $caseDbName
                Query       = "SELECT Id, Code, Ref, Category FROM dbo.Pass ORDER BY Id"
            }
            $caseData = @(Invoke-DbaQuery @splatCaseData)
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $splatCaseRemove = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $caseDbName, $caseSensitiveDbName
            }
            $null = Remove-DbaDatabase @splatCaseRemove -ErrorAction SilentlyContinue
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Masks the table without a warning" {
            $caseWarning | Should -BeNullOrEmpty
            $caseResults.Count | Should -Be 1
            $caseResults[0].Status | Should -Be "Successful"
            $caseResults[0].Rows | Should -Be 3
        }

        It "Gives every row a new value that the unique indexes accept" {
            $caseData.Count | Should -Be 3
            foreach ($caseRow in $caseData) {
                $caseRow.Code | Should -BeGreaterOrEqual 1000
                $caseRow.Ref | Should -BeGreaterOrEqual 1000
            }
            @($caseData | Where-Object Category -eq "Open" | Select-Object -ExpandProperty Code -Unique).Count | Should -Be 2
            @($caseData.Ref | Select-Object -Unique).Count | Should -Be 3
            $caseData.Category | Should -Be @("Open", "Open", "Closed")
        }

        It "Spells the column in the filter of the copy as the table names it" {
            $caseCopy.Count | Should -Be 1
            @($caseCopy[0].UniqueIndexName).Count | Should -Be 1
            $caseCopy[0].UniqueIndexStatement | Should -MatchExactly "WHERE \(\[Category\]='Open'\);$"
        }

        It "Gives the copy an index that a case sensitive database can create" {
            $splatCaseSensitive = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $caseSensitiveDbName
                Query           = $caseCopySql
                EnableException = $true
            }
            { Invoke-DbaQuery @splatCaseSensitive } | Should -Not -Throw

            $splatCaseSensitive.Query = "SELECT filter_definition FROM sys.indexes WHERE object_id = OBJECT_ID(N'dbo.PassCopy') AND has_filter = 1"
            $caseSensitiveIndex = @(Invoke-DbaQuery @splatCaseSensitive)
            $caseSensitiveIndex.Count | Should -Be 1
            $caseSensitiveIndex[0].filter_definition | Should -BeExactly "([Category]='Open')"
        }
    }

    Context "When a deterministic column is part of a unique index" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $mappedPath = "$tempPath\mapped"
            $null = New-Item -Path $mappedPath -ItemType Directory

            # Ticket: the dictionary has a new code for AB and none for CD, which two rows have. Seal: the dictionary gives
            # AB the code that the other row has and keeps. Gauge: a 0 is no key of the dictionary.
            $mappedSql = @"
CREATE TABLE dbo.Ticket
(
    Id   INT IDENTITY PRIMARY KEY,
    Code CHAR(2) NOT NULL,
    Slot INT NOT NULL,
    CONSTRAINT UQ_Ticket_Code_Slot UNIQUE (Code, Slot)
);
INSERT INTO dbo.Ticket (Code, Slot)
VALUES ('AB', 1), ('CD', 1), ('CD', 2), ('EF', 1);
CREATE TABLE dbo.Seal
(
    Id   INT IDENTITY PRIMARY KEY,
    Code CHAR(2) NOT NULL CONSTRAINT UQ_Seal_Code UNIQUE
);
INSERT INTO dbo.Seal (Code)
VALUES ('AB'), ('XY');
CREATE TABLE dbo.Gauge
(
    Id    INT IDENTITY PRIMARY KEY,
    Level INT NOT NULL CONSTRAINT UQ_Gauge_Level UNIQUE
);
INSERT INTO dbo.Gauge (Level)
VALUES (0), (5);
"@
            $splatMappedSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $mappedSql
            }
            $null = Invoke-DbaQuery @splatMappedSetup

            $splatMappedConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Ticket"
                Column      = "Code"
                Path        = $mappedPath
            }
            $mappedConfigFile = New-DbaDbMaskingConfig @splatMappedConfig
            $mappedConfig = Get-Content -Path $mappedConfigFile.FullName -Raw | ConvertFrom-Json
            $mappedColumn = $mappedConfig.Tables[0].Columns | Where-Object Name -eq "Code"
            $mappedColumn.MaskingType = "Random"
            $mappedColumn.SubType = "KeepFormat"
            $mappedColumn.Deterministic = $true
            $mappedConfigPath = "$mappedPath\ticket.json"
            $mappedConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $mappedConfigPath
            $mappedDictionaryPath = "$mappedPath\ticket.csv"
            $mappedDictionary = @(
                "ValueKey,NewValue",
                "AB,XY"
            )
            Set-Content -Path $mappedDictionaryPath -Value $mappedDictionary

            $splatSealConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Seal"
                Column      = "Code"
                Path        = $mappedPath
            }
            $sealConfigFile = New-DbaDbMaskingConfig @splatSealConfig
            $sealConfig = Get-Content -Path $sealConfigFile.FullName -Raw | ConvertFrom-Json
            $sealColumn = $sealConfig.Tables[0].Columns | Where-Object Name -eq "Code"
            $sealColumn.MaskingType = "Random"
            $sealColumn.SubType = "Shuffle"
            $sealColumn.Deterministic = $true
            $sealConfigPath = "$mappedPath\seal.json"
            $sealConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $sealConfigPath
            # Whichever row comes first: XY stays XY, and AB becomes the XY that the other row has
            $sealDictionaryPath = "$mappedPath\seal.csv"
            $sealDictionary = @(
                "ValueKey,NewValue",
                "AB,XY",
                "XY,XY"
            )
            Set-Content -Path $sealDictionaryPath -Value $sealDictionary

            $splatGaugeConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Gauge"
                Column      = "Level"
                Path        = $mappedPath
            }
            $gaugeConfigFile = New-DbaDbMaskingConfig @splatGaugeConfig
            $gaugeConfig = Get-Content -Path $gaugeConfigFile.FullName -Raw | ConvertFrom-Json
            $gaugeColumn = $gaugeConfig.Tables[0].Columns | Where-Object Name -eq "Level"
            $gaugeColumn.Deterministic = $true
            $gaugeConfigPath = "$mappedPath\gauge.json"
            $gaugeConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $gaugeConfigPath
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # A column of a unique index got a generated value without a look at the dictionary: AB did not become XY,
            # the two rows with CD got two different codes, and the dictionary was given a second value for AB.
            $mappedExportPath = "$mappedPath\export"
            $splatMappedMasking = @{
                SqlInstance          = $TestConfig.InstanceSingle
                Database             = $dbName
                FilePath             = $mappedConfigPath
                DictionaryFilePath   = $mappedDictionaryPath
                DictionaryExportPath = $mappedExportPath
            }
            $mappedResults = @(Invoke-DbaDbDataMasking @splatMappedMasking)
            $mappedWarning = $WarnVar
            $mappedExportFile = Get-ChildItem -Path $mappedExportPath -Filter "*.Dictionary.csv"
            $mappedExport = @(Import-Csv -Path $mappedExportFile.FullName)
            $splatMappedData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Code, Slot FROM dbo.Ticket ORDER BY Id"
            }
            $mappedData = @(Invoke-DbaQuery @splatMappedData)

            $splatSealMasking = @{
                SqlInstance        = $TestConfig.InstanceSingle
                Database           = $dbName
                FilePath           = $sealConfigPath
                DictionaryFilePath = $sealDictionaryPath
                WarningAction      = "SilentlyContinue"
            }
            $sealResults = @(Invoke-DbaDbDataMasking @splatSealMasking)
            $sealWarning = $WarnVar
            $splatSealData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Code FROM dbo.Seal ORDER BY Id"
            }
            $sealData = @(Invoke-DbaQuery @splatSealData)

            $splatGaugeMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $gaugeConfigPath
            }
            $gaugeResults = @(Invoke-DbaDbDataMasking @splatGaugeMasking)
            $gaugeWarning = $WarnVar
            $splatGaugeData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Level FROM dbo.Gauge ORDER BY Id"
            }
            $gaugeData = @(Invoke-DbaQuery @splatGaugeData)
        }

        It "Masks the table without a warning" {
            $mappedWarning | Should -BeNullOrEmpty
            @($mappedResults | Where-Object Table -eq "Ticket").Status | Should -Be "Successful"
        }

        It "Takes the new value from the dictionary" {
            $mappedData[0].Code | Should -BeExactly "XY"
        }

        It "Gives the rows with the same value the same new value" {
            $mappedData[1].Code | Should -MatchExactly "^[A-Z]{2}$"
            $mappedData[1].Code | Should -Not -Be "CD"
            $mappedData[2].Code | Should -BeExactly $mappedData[1].Code
            $mappedData[3].Code | Should -Not -Be "EF"
        }

        It "Adds the new values to the dictionary once" {
            $mappedExport.Count | Should -Be 3
            ($mappedExport | Where-Object ValueKey -eq "AB").NewValue | Should -BeExactly "XY"
            ($mappedExport | Where-Object ValueKey -eq "CD").NewValue | Should -BeExactly $mappedData[1].Code
            ($mappedExport | Where-Object ValueKey -eq "EF").NewValue | Should -BeExactly $mappedData[3].Code
        }

        It "Stops after one try when the unique index does not accept the value from the dictionary" {
            ($sealWarning -join " ") | Should -BeLike "*Could not create a unique row after 1 tries*"
            ($sealWarning -join " ") | Should -BeLike "*SQL Server error 2601*"
            ($sealWarning -join " ") | Should -BeLike "*values from the dictionary*"
            $sealResults | Where-Object Table -eq "Seal" | Should -BeNullOrEmpty
        }

        It "Leaves the table as it was when the value from the dictionary is not accepted" {
            ($sealData.Code -join ",") | Should -BeExactly "AB,XY"
        }

        It "Gives a row with 0 a new value without a look at the dictionary" {
            # The masking of the rows takes a 0 for no value and does not look it up. The look at the dictionary for
            # the unique index failed on it for a column that takes no NULL, and the row kept its 0.
            $gaugeWarning | Should -BeNullOrEmpty
            @($gaugeResults | Where-Object Table -eq "Gauge").Status | Should -Be "Successful"
            $gaugeData[0].Level | Should -Not -Be 0
        }
    }

    Context "When the dictionary compares the values of a deterministic column of a unique index" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $equalPath = "$tempPath\equal"
            $null = New-Item -Path $equalPath -ItemType Directory

            # Locker: AB and AB with a trailing space are two values for PowerShell and one key for SQL Server, under two
            # tenants, so the unique index takes both. They got two new values, and the dictionary refused the second
            # one with a warning while the table was masked all the same. Memo: a value longer than the 900 characters
            # of a key of the dictionary cannot be saved there, and the table was masked without it.
            # The key is Unicode now and holds 850 characters from SQL Server 2016 on, so 950 is still too long.
            $equalSql = @"
CREATE TABLE dbo.Locker
(
    Id     INT IDENTITY PRIMARY KEY,
    Tenant INT NOT NULL,
    Code   VARCHAR(5) NOT NULL,
    CONSTRAINT UQ_Locker_Tenant_Code UNIQUE (Tenant, Code)
);
INSERT INTO dbo.Locker (Tenant, Code)
VALUES (1, 'AB'), (2, 'AB ');
CREATE TABLE dbo.Memo
(
    Id   INT IDENTITY PRIMARY KEY,
    Note VARCHAR(1000) NOT NULL CONSTRAINT UQ_Memo_Note UNIQUE
);
INSERT INTO dbo.Memo (Note)
VALUES (REPLICATE('A', 950));
"@
            $splatEqualSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $equalSql
            }
            $null = Invoke-DbaQuery @splatEqualSetup

            $equalConfigPaths = @{ }
            foreach ($equalTable in "Locker", "Memo") {
                $equalColumnName = @{
                    Locker = "Code"
                    Memo   = "Note"
                }[$equalTable]
                $splatEqualConfig = @{
                    SqlInstance = $TestConfig.InstanceSingle
                    Database    = $dbName
                    Table       = $equalTable
                    Column      = $equalColumnName
                    Path        = $equalPath
                }
                $equalConfigFile = New-DbaDbMaskingConfig @splatEqualConfig
                $equalConfig = Get-Content -Path $equalConfigFile.FullName -Raw | ConvertFrom-Json
                $equalColumn = $equalConfig.Tables[0].Columns | Where-Object Name -eq $equalColumnName
                $equalColumn.MaskingType = "Random"
                $equalColumn.SubType = "KeepFormat"
                $equalColumn.Deterministic = $true
                $equalConfigPaths[$equalTable] = "$equalPath\$equalTable.json"
                $equalConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $equalConfigPaths[$equalTable]
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $lockerExportPath = "$equalPath\export"
            $splatLockerMasking = @{
                SqlInstance          = $TestConfig.InstanceSingle
                Database             = $dbName
                FilePath             = $equalConfigPaths["Locker"]
                DictionaryExportPath = $lockerExportPath
            }
            $lockerResults = @(Invoke-DbaDbDataMasking @splatLockerMasking)
            $lockerWarning = $WarnVar
            $lockerExportFile = Get-ChildItem -Path $lockerExportPath -Filter "*.Dictionary.csv"
            $lockerExport = @(Import-Csv -Path $lockerExportFile.FullName)
            $splatLockerData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Tenant, RTRIM(Code) AS Code FROM dbo.Locker ORDER BY Id"
            }
            $lockerData = @(Invoke-DbaQuery @splatLockerData)

            $splatMemoMasking = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Database      = $dbName
                FilePath      = $equalConfigPaths["Memo"]
                WarningAction = "SilentlyContinue"
            }
            $memoResults = @(Invoke-DbaDbDataMasking @splatMemoMasking)
            $memoWarning = $WarnVar
            $splatMemoData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Note FROM dbo.Memo ORDER BY Id"
            }
            $memoData = @(Invoke-DbaQuery @splatMemoData)
        }

        It "Masks the table without a warning" {
            $lockerWarning | Should -BeNullOrEmpty
            @($lockerResults | Where-Object Table -eq "Locker").Status | Should -Be "Successful"
        }

        It "Gives the values that SQL Server takes for the same key the same new value" {
            $lockerData.Count | Should -Be 2
            $lockerData[0].Code | Should -MatchExactly "^[A-Z]{2}$"
            $lockerData[0].Code | Should -Not -Be "AB"
            $lockerData[1].Code | Should -BeExactly $lockerData[0].Code
        }

        It "Adds the key to the dictionary once, with the new value of both rows" {
            $lockerExport.Count | Should -Be 1
            $lockerExport[0].ValueKey | Should -BeExactly "AB"
            $lockerExport[0].NewValue | Should -BeExactly $lockerData[0].Code
        }

        It "Stops before it updates the table when the dictionary does not take a value" {
            ($memoWarning -join " ") | Should -BeLike "*Could not save a deterministic value of *Memo*"
            ($memoWarning -join " ") | Should -BeLike "*SQL Server error*"
            $memoResults | Where-Object Table -eq "Memo" | Should -BeNullOrEmpty
        }

        It "Keeps the value of the row out of the warning" {
            ($memoWarning -join " ") | Should -Not -BeLike "*AAAAAAAAAA*"
        }

        It "Leaves the table as it was when the dictionary does not take a value" {
            $memoData.Count | Should -Be 1
            $memoData[0].Note | Should -BeExactly ("A" * 950)
        }
    }

    Context "When two tenants share the bit of a deterministic column of a unique index" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $bitPath = "$tempPath\bit"
            $null = New-Item -Path $bitPath -ItemType Directory

            # The look up wrote the true bit as varchar, True, and the insert for the column, 1. The second tenant did
            # not find the key of the first one, its insert was refused, and the table was not masked.
            # Banner and Ribbon get a dictionary whose key 1 has no new value, which comes in as NULL: Banner through
            # the preparation of its unique index, Ribbon through the masking of the rows. A NULL counted as no key, and
            # the row tried to add the key again.
            $bitSql = @"
CREATE TABLE dbo.Pennant
(
    Id     INT IDENTITY PRIMARY KEY,
    Tenant INT NOT NULL,
    Flag   BIT NULL,
    CONSTRAINT UQ_Pennant_Tenant_Flag UNIQUE (Tenant, Flag)
);
INSERT INTO dbo.Pennant (Tenant, Flag)
VALUES (1, 1), (2, 1);
CREATE TABLE dbo.Banner
(
    Id     INT IDENTITY PRIMARY KEY,
    Tenant INT NOT NULL,
    Flag   BIT NULL,
    CONSTRAINT UQ_Banner_Tenant_Flag UNIQUE (Tenant, Flag)
);
INSERT INTO dbo.Banner (Tenant, Flag)
VALUES (1, 1), (2, 1);
CREATE TABLE dbo.Ribbon
(
    Id   INT IDENTITY PRIMARY KEY,
    Flag BIT NULL
);
INSERT INTO dbo.Ribbon (Flag)
VALUES (1), (1);
"@
            $splatBitSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $bitSql
            }
            $null = Invoke-DbaQuery @splatBitSetup

            $splatBitConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Pennant"
                Column      = "Flag"
                Path        = $bitPath
            }
            $bitConfigFile = New-DbaDbMaskingConfig @splatBitConfig
            $bitConfig = Get-Content -Path $bitConfigFile.FullName -Raw | ConvertFrom-Json
            $bitColumn = $bitConfig.Tables[0].Columns | Where-Object Name -eq "Flag"
            $bitColumn.MaskingType = "Random"
            $bitColumn.SubType = "Bool"
            $bitColumn.Deterministic = $true
            $bitConfigPath = "$bitPath\pennant.json"
            $bitConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $bitConfigPath

            $splatNullKeyConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Banner", "Ribbon"
                Column      = "Flag"
                Path        = $bitPath
            }
            $nullKeyConfigFile = New-DbaDbMaskingConfig @splatNullKeyConfig
            $nullKeyConfig = Get-Content -Path $nullKeyConfigFile.FullName -Raw | ConvertFrom-Json
            foreach ($nullKeyColumn in ($nullKeyConfig.Tables.Columns | Where-Object Name -eq "Flag")) {
                $nullKeyColumn.MaskingType = "Random"
                $nullKeyColumn.SubType = "Bool"
                $nullKeyColumn.Deterministic = $true
            }
            $nullKeyConfigPath = "$bitPath\nullkey.json"
            $nullKeyConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $nullKeyConfigPath
            $nullKeyDictionaryPath = "$bitPath\nullkey.csv"
            $nullKeyDictionary = @(
                "ValueKey,NewValue",
                "1,"
            )
            Set-Content -Path $nullKeyDictionaryPath -Value $nullKeyDictionary
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $bitExportPath = "$bitPath\export"
            $splatBitMasking = @{
                SqlInstance          = $TestConfig.InstanceSingle
                Database             = $dbName
                FilePath             = $bitConfigPath
                DictionaryExportPath = $bitExportPath
            }
            $bitResults = @(Invoke-DbaDbDataMasking @splatBitMasking)
            $bitWarning = $WarnVar
            $bitExportFile = Get-ChildItem -Path $bitExportPath -Filter "*.Dictionary.csv"
            $bitExport = @(Import-Csv -Path $bitExportFile.FullName)
            $splatBitData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Tenant, Flag FROM dbo.Pennant ORDER BY Id"
            }
            $bitData = @(Invoke-DbaQuery @splatBitData)

            $splatNullKeyMasking = @{
                SqlInstance        = $TestConfig.InstanceSingle
                Database           = $dbName
                FilePath           = $nullKeyConfigPath
                DictionaryFilePath = $nullKeyDictionaryPath
            }
            $nullKeyResults = @(Invoke-DbaDbDataMasking @splatNullKeyMasking)
            $nullKeyWarning = $WarnVar
            $splatNullKeyData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT 'Banner' AS TableName, Id, Flag FROM dbo.Banner UNION ALL SELECT 'Ribbon', Id, Flag FROM dbo.Ribbon ORDER BY TableName, Id"
            }
            $nullKeyData = @(Invoke-DbaQuery @splatNullKeyData)
        }

        It "Masks the table without a warning" {
            $bitWarning | Should -BeNullOrEmpty
            @($bitResults | Where-Object Table -eq "Pennant").Status | Should -Be "Successful"
        }

        It "Gives both tenants the same new value" {
            # The generator gives true or false, and false is written as NULL for a column that takes NULL. Both rows
            # get what the first one got.
            $bitData.Count | Should -Be 2
            "$($bitData[1].Flag)" | Should -BeExactly "$($bitData[0].Flag)"
        }

        It "Adds the key to the dictionary once, as the insert writes a bit" {
            $bitExport.Count | Should -Be 1
            $bitExport[0].ValueKey | Should -BeExactly "1"
        }

        It "Takes a key without a new value for a key, with and without a unique index" {
            $nullKeyWarning | Should -BeNullOrEmpty
            $nullKeyResults.Count | Should -Be 2
            $nullKeyResults.Status | Should -Be @("Successful", "Successful")
        }

        It "Gives every row of such a key NULL as its new value" {
            $nullKeyData.Count | Should -Be 4
            foreach ($nullKeyRow in $nullKeyData) {
                $nullKeyRow.Flag | Should -BeOfType [System.DBNull]
            }
        }
    }

    Context "When a deterministic column holds letters that the code page of tempdb does not have" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $cyrillicPath = "$tempPath\cyrillic"
            $null = New-Item -Path $cyrillicPath -ItemType Directory

            $cyrillicDbName = "dbatoolsci_masker_cyrillic_$(Get-Random)"
            $splatCyrillicDb = @{
                SqlInstance = $TestConfig.InstanceSingle
                Name        = $cyrillicDbName
                Collation   = "Cyrillic_General_CI_AS"
            }
            $null = New-DbaDatabase @splatCyrillicDb

            # Two Cyrillic names of four letters in columns that are not Unicode, the first one twice. NCHAR builds
            # them, so that this file stays ASCII for Windows PowerShell. Courier goes through the preparation of its
            # unique index, under two tenants, and Guest through the masking of the rows. The dictionary was VARCHAR in
            # a tempdb with a Latin code page: both names were the key ????, and the next row with a name got ???? as
            # its new value.
            $cyrillicSql = @"
DECLARE @ivan NVARCHAR(10) = NCHAR(1048) + NCHAR(1074) + NCHAR(1072) + NCHAR(1085);
DECLARE @petr NVARCHAR(10) = NCHAR(1055) + NCHAR(1077) + NCHAR(1090) + NCHAR(1088);
CREATE TABLE dbo.Courier
(
    Id     INT IDENTITY PRIMARY KEY,
    Tenant INT NOT NULL,
    Name   VARCHAR(10) NOT NULL,
    CONSTRAINT UQ_Courier_Tenant_Name UNIQUE (Tenant, Name)
);
INSERT INTO dbo.Courier (Tenant, Name)
VALUES (1, @ivan), (2, @ivan), (1, @petr);
CREATE TABLE dbo.Guest
(
    Id   INT IDENTITY PRIMARY KEY,
    Name VARCHAR(10) NOT NULL
);
INSERT INTO dbo.Guest (Name)
VALUES (@ivan), (@ivan), (@petr);
"@
            $splatCyrillicSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $cyrillicDbName
                Query       = $cyrillicSql
            }
            $null = Invoke-DbaQuery @splatCyrillicSetup

            $splatCyrillicConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $cyrillicDbName
                Table       = "Courier", "Guest"
                Column      = "Name"
                Path        = $cyrillicPath
            }
            $cyrillicConfigFile = New-DbaDbMaskingConfig @splatCyrillicConfig
            $cyrillicConfig = Get-Content -Path $cyrillicConfigFile.FullName -Raw | ConvertFrom-Json
            foreach ($cyrillicColumn in ($cyrillicConfig.Tables.Columns | Where-Object Name -eq "Name")) {
                $cyrillicColumn.MaskingType = "Random"
                $cyrillicColumn.SubType = "Shuffle"
                $cyrillicColumn.Deterministic = $true
            }
            $cyrillicConfigPath = "$cyrillicPath\cyrillic.json"
            $cyrillicConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $cyrillicConfigPath

            $cyrillicDataQuery = @"
SELECT 'Courier' AS TableName, Id, CONVERT(NVARCHAR(10), Name) AS Name FROM dbo.Courier
UNION ALL
SELECT 'Guest', Id, CONVERT(NVARCHAR(10), Name) FROM dbo.Guest
ORDER BY TableName, Id
"@
            $splatCyrillicData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $cyrillicDbName
                Query       = $cyrillicDataQuery
            }
            $cyrillicDataBefore = @(Invoke-DbaQuery @splatCyrillicData)
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatCyrillicMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $cyrillicDbName
                FilePath    = $cyrillicConfigPath
            }
            $cyrillicResults = @(Invoke-DbaDbDataMasking @splatCyrillicMasking)
            $cyrillicWarning = $WarnVar
            $cyrillicData = @(Invoke-DbaQuery @splatCyrillicData)
            $ivanName = -join [char[]](1048, 1074, 1072, 1085)
            $petrName = -join [char[]](1055, 1077, 1090, 1088)
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $splatCyrillicRemove = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $cyrillicDbName
            }
            $null = Remove-DbaDatabase @splatCyrillicRemove -ErrorAction SilentlyContinue
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Masks both tables without a warning" {
            $cyrillicWarning | Should -BeNullOrEmpty
            $cyrillicResults.Count | Should -Be 2
            $cyrillicResults.Status | Should -Be @("Successful", "Successful")
        }

        It "Keeps the letters of every name and writes no question marks" {
            $cyrillicData.Count | Should -Be $cyrillicDataBefore.Count
            for ($i = 0; $i -lt $cyrillicData.Count; $i++) {
                $cyrillicData[$i].Name.Contains("?") | Should -BeFalse
                $lettersAfter = ($cyrillicData[$i].Name.ToCharArray() | Sort-Object) -join ""
                $lettersBefore = ($cyrillicDataBefore[$i].Name.ToCharArray() | Sort-Object) -join ""
                $lettersAfter | Should -BeExactly $lettersBefore
            }
        }

        It "Gives every row with the same name the same new name, in both tables" {
            $ivanRows = @(for ($i = 0; $i -lt $cyrillicDataBefore.Count; $i++) { if ($cyrillicDataBefore[$i].Name -ceq $ivanName) { $cyrillicData[$i].Name } })
            $ivanRows.Count | Should -Be 4
            @($ivanRows | Select-Object -Unique).Count | Should -Be 1
            $ivanRows[0] | Should -Not -BeExactly $ivanName
        }

        It "Gives two names that share a length two new names" {
            $petrRows = @(for ($i = 0; $i -lt $cyrillicDataBefore.Count; $i++) { if ($cyrillicDataBefore[$i].Name -ceq $petrName) { $cyrillicData[$i].Name } })
            $petrRows.Count | Should -Be 2
            @($petrRows | Select-Object -Unique).Count | Should -Be 1
            $lettersOfPetr = ($petrName.ToCharArray() | Sort-Object) -join ""
            (($petrRows[0].ToCharArray() | Sort-Object) -join "") | Should -BeExactly $lettersOfPetr
        }
    }

    Context "When a row has no value for a generator that works on the value" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $emptyPath = "$tempPath\empty"
            $null = New-Item -Path $emptyPath -ItemType Directory

            # Pnr has a unique constraint and one row with NULL and one with an empty text. Alias takes no NULL and
            # has two rows with an empty text.
            $emptySql = @"
CREATE TABLE dbo.Member
(
    Id    INT IDENTITY PRIMARY KEY,
    Pnr   VARCHAR(13) NULL CONSTRAINT UQ_Member_Pnr UNIQUE,
    Alias VARCHAR(13) NOT NULL
);
INSERT INTO dbo.Member (Pnr, Alias)
VALUES ('19650921-3384', 'AB-12'), ('', ''), (NULL, 'CD-34'), ('19700101-1234', '');
"@
            $splatEmptySetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $emptySql
            }
            $null = Invoke-DbaQuery @splatEmptySetup

            $splatEmptyConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Member"
                Path        = $emptyPath
            }
            $emptyConfigFile = New-DbaDbMaskingConfig @splatEmptyConfig
            $emptyConfig = Get-Content -Path $emptyConfigFile.FullName -Raw | ConvertFrom-Json
            foreach ($emptyColumn in $emptyConfig.Tables[0].Columns) {
                $emptyColumn.MaskingType = "Random"
                $emptyColumn.SubType = "KeepFormat"
            }
            $emptyConfigPath = "$emptyPath\empty.json"
            $emptyConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $emptyConfigPath
            $splatEmptyData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Pnr, Alias FROM dbo.Member ORDER BY Id"
            }
            $emptyDataBefore = @(Invoke-DbaQuery @splatEmptyData)
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # A row without a value was given NULL. In Pnr that made the row with the empty text a duplicate of the
            # row with NULL, and no row of the table was masked. In Alias it gave two warnings for every such row.
            $splatEmptyMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $emptyConfigPath
            }
            $emptyResults = @(Invoke-DbaDbDataMasking @splatEmptyMasking)
            $emptyWarning = $WarnVar
            $emptyData = @(Invoke-DbaQuery @splatEmptyData)
        }

        It "Masks the table without a warning" {
            $emptyWarning | Should -BeNullOrEmpty
            $emptyResults.Count | Should -Be 1
            $emptyResults[0].Status | Should -Be "Successful"
            $emptyResults[0].Rows | Should -Be 4
        }

        It "Leaves NULL and an empty text as they are and replaces every other value" {
            $emptyData.Count | Should -Be $emptyDataBefore.Count
            for ($i = 0; $i -lt $emptyData.Count; $i++) {
                foreach ($emptyColumnName in "Pnr", "Alias") {
                    $valueBefore = $emptyDataBefore[$i].$emptyColumnName
                    $valueAfter = $emptyData[$i].$emptyColumnName
                    if ($valueBefore -is [System.DBNull]) {
                        $valueAfter | Should -BeOfType [System.DBNull]
                    } elseif ($valueBefore -eq "") {
                        $valueAfter | Should -BeExactly ""
                    } else {
                        $valueAfter | Should -Not -BeExactly $valueBefore
                        ($valueAfter -creplace "[0-9]", "9" -creplace "[A-Z]", "A") | Should -BeExactly ($valueBefore -creplace "[0-9]", "9" -creplace "[A-Z]", "A")
                    }
                }
            }
        }
    }

    Context "When the database has another code page than tempdb" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $codePagePath = "$tempPath\codepage"
            $null = New-Item -Path $codePagePath -ItemType Directory

            $codePageDbName = "dbatoolsci_masker_codepage_$(Get-Random)"
            $splatCodePageDb = @{
                SqlInstance = $TestConfig.InstanceSingle
                Name        = $codePageDbName
                Collation   = "Cyrillic_General_CI_AS"
            }
            $null = New-DbaDatabase @splatCodePageDb

            # Three words of three Cyrillic letters in a column that is not Unicode. NCHAR builds them, so that this file
            # stays ASCII for Windows PowerShell.
            $codePageSql = @"
CREATE TABLE dbo.Word
(
    Id   INT IDENTITY PRIMARY KEY,
    Name VARCHAR(10) NOT NULL CONSTRAINT UQ_Word_Name UNIQUE
);
INSERT INTO dbo.Word (Name)
VALUES (NCHAR(1072) + NCHAR(1073) + NCHAR(1074)), (NCHAR(1075) + NCHAR(1076) + NCHAR(1077)), (NCHAR(1078) + NCHAR(1079) + NCHAR(1080));
"@
            $splatCodePageSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $codePageDbName
                Query       = $codePageSql
            }
            $null = Invoke-DbaQuery @splatCodePageSetup

            $splatCodePageConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $codePageDbName
                Table       = "Word"
                Column      = "Name"
                Path        = $codePagePath
            }
            $codePageConfigFile = New-DbaDbMaskingConfig @splatCodePageConfig
            $codePageConfig = Get-Content -Path $codePageConfigFile.FullName -Raw | ConvertFrom-Json
            $codePageColumn = $codePageConfig.Tables[0].Columns | Where-Object Name -eq "Name"
            $codePageColumn.MaskingType = "Random"
            $codePageColumn.SubType = "Shuffle"
            $codePageConfigPath = "$codePagePath\codepage.json"
            $codePageConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $codePageConfigPath
            $splatCodePageData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $codePageDbName
                Query       = "SELECT Id, CONVERT(NVARCHAR(10), Name) AS Name FROM dbo.Word ORDER BY Id"
            }
            $codePageDataBefore = @(Invoke-DbaQuery @splatCodePageData)
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # SQL Server reads text that is not Unicode with the code page of the database that a statement runs in.
            # Written from tempdb with its Latin code page, every shuffled word was ??? in the copy of the unique
            # index, so the second row was a duplicate of the first one and the table was not masked.
            $splatCodePageMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $codePageDbName
                FilePath    = $codePageConfigPath
            }
            $codePageResults = @(Invoke-DbaDbDataMasking @splatCodePageMasking)
            $codePageWarning = $WarnVar
            $codePageData = @(Invoke-DbaQuery @splatCodePageData)
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $splatCodePageRemove = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $codePageDbName
            }
            $null = Remove-DbaDatabase @splatCodePageRemove -ErrorAction SilentlyContinue
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Masks the table without a warning" {
            $codePageWarning | Should -BeNullOrEmpty
            $codePageResults.Count | Should -Be 1
            $codePageResults[0].Status | Should -Be "Successful"
            $codePageResults[0].Rows | Should -Be 3
        }

        It "Writes the shuffled letters as they are" {
            $codePageData.Count | Should -Be $codePageDataBefore.Count
            for ($i = 0; $i -lt $codePageData.Count; $i++) {
                $codePageData[$i].Name | Should -Not -Be $codePageDataBefore[$i].Name
                $lettersAfter = ($codePageData[$i].Name.ToCharArray() | Sort-Object) -join ""
                $lettersBefore = ($codePageDataBefore[$i].Name.ToCharArray() | Sort-Object) -join ""
                $lettersAfter | Should -BeExactly $lettersBefore
            }
        }
    }

    Context "When no value fits the unique index of a row" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $digitPath = "$tempPath\digit"
            $null = New-Item -Path $digitPath -ItemType Directory

            # Random/KeepFormat gives the first row one of the digits 2 to 9, and the other rows have all of them
            $digitSql = @"
CREATE TABLE dbo.Digit
(
    Id   INT IDENTITY PRIMARY KEY,
    Code CHAR(1) NOT NULL CONSTRAINT UQ_Digit_Code UNIQUE
);
INSERT INTO dbo.Digit (Code)
VALUES ('1'), ('2'), ('3'), ('4'), ('5'), ('6'), ('7'), ('8'), ('9');
"@
            $splatDigitSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $digitSql
            }
            $null = Invoke-DbaQuery @splatDigitSetup

            $splatDigitConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Digit"
                Column      = "Code"
                Path        = $digitPath
            }
            $digitConfigFile = New-DbaDbMaskingConfig @splatDigitConfig
            $digitConfig = Get-Content -Path $digitConfigFile.FullName -Raw | ConvertFrom-Json
            $digitColumn = $digitConfig.Tables[0].Columns | Where-Object Name -eq "Code"
            $digitColumn.MaskingType = "Random"
            $digitColumn.SubType = "KeepFormat"
            $digitConfigPath = "$digitPath\digit.json"
            $digitConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $digitConfigPath
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatDigitMasking = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Database      = $dbName
                FilePath      = $digitConfigPath
                Retry         = 3
                WarningAction = "SilentlyContinue"
            }
            $digitResults = @(Invoke-DbaDbDataMasking @splatDigitMasking)
            $digitWarning = $WarnVar

            $splatDigitData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Code FROM dbo.Digit ORDER BY Id"
            }
            $digitData = @(Invoke-DbaQuery @splatDigitData)
        }

        It "Warns after the tries of -Retry and returns nothing" {
            ($digitWarning -join " ") | Should -BeLike "*Could not create a unique row after 3 tries*"
            $digitResults | Should -BeNullOrEmpty
        }

        It "Names the error of SQL Server by its number, without the value that was rejected" {
            # 2601 is a duplicate in a unique index. The message of SQL Server names the duplicate value, which can be
            # the value that another row still has.
            ($digitWarning -join " ") | Should -BeLike "*SQL Server error 2601*"
            ($digitWarning -join " ") | Should -Not -BeLike "*duplicate key*"
        }

        It "Leaves the data of the table as it was" {
            ($digitData.Code -join "") | Should -BeExactly "123456789"
        }

        It "Drops its table of unique values and the index it added" {
            $splatDigitTable = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "tempdb"
                Query       = "SELECT COUNT(*) AS UniqueTables FROM sys.tables WHERE name LIKE N'%dbatools[_]masking[_]' + CONVERT(NVARCHAR(20), DB_ID(N'$dbName')) + N'[_]%'"
            }
            (Invoke-DbaQuery @splatDigitTable).UniqueTables | Should -Be 0

            $splatDigitLeftover = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT (SELECT COUNT(*) FROM sys.columns WHERE name = N'MaskingID') + (SELECT COUNT(*) FROM sys.indexes WHERE name LIKE N'NIX[_][_]%[_]Masking') AS Leftovers"
            }
            (Invoke-DbaQuery @splatDigitLeftover).Leftovers | Should -Be 0
        }
    }

    Context "When SQL Server rejects new values" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $rejectPath = "$tempPath\reject"
            $null = New-Item -Path $rejectPath -ItemType Directory

            # The constraint accepts an amount of 100 or more only in the rows 6 to 10
            $rejectSql = @"
CREATE TABLE dbo.Reading
(
    Id     INT IDENTITY PRIMARY KEY,
    Amount INT NOT NULL,
    CONSTRAINT CK_Reading_Amount CHECK (Id > 5 OR Amount < 100)
);
INSERT INTO dbo.Reading (Amount)
VALUES (1), (2), (3), (4), (5), (6), (7), (8), (9), (10);
"@
            $splatRejectSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $rejectSql
            }
            $null = Invoke-DbaQuery @splatRejectSetup

            $splatRejectConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Reading"
                Column      = "Amount"
                Path        = $rejectPath
            }
            $rejectConfigFile = New-DbaDbMaskingConfig @splatRejectConfig
            $rejectConfig = Get-Content -Path $rejectConfigFile.FullName -Raw | ConvertFrom-Json
            $rejectColumn = $rejectConfig.Tables[0].Columns | Where-Object Name -eq "Amount"
            $rejectColumn.MaskingType = "Random"
            $rejectColumn.SubType = "Number"
            $rejectColumn.MinValue = 1000
            $rejectColumn.MaxValue = 2000
            $rejectConfigPath = "$rejectPath\reject.json"
            $rejectConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $rejectConfigPath
            $splatRejectData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Amount FROM dbo.Reading ORDER BY Id"
            }
            $rejectDataBefore = @(Invoke-DbaQuery @splatRejectData)
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # Every row is a batch of its own, so that the order in which the rows are masked does not matter: SQL
            # Server rejects five batches and takes five. A rejected batch used to give a warning only, and the table
            # was reported as masked successfully.
            $splatRejectMasking = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Database      = $dbName
                FilePath      = $rejectConfigPath
                BatchSize     = 1
                WarningAction = "SilentlyContinue"
            }
            $rejectResults = @(Invoke-DbaDbDataMasking @splatRejectMasking)
            $rejectWarning = $WarnVar
            $rejectData = @(Invoke-DbaQuery @splatRejectData)
        }

        It "Warns about the rejected batch and reports the table as failed" {
            ($rejectWarning -join " ") | Should -BeLike "*Error updating dbo.Reading*"
            $rejectResults.Count | Should -Be 1
            $rejectResults[0].Status | Should -Be "Failed"
        }

        It "Keeps the statements of the batch out of the warning" {
            # They hold the new values of every row of the batch
            ($rejectWarning -join " ") | Should -Not -BeLike "*SET *Amount*"
        }

        It "Runs every batch once and goes on after a rejected one" {
            # A rejected batch must not be run again with the batches after it: one warning for each of the five
            @($rejectWarning | Where-Object { "$PSItem" -like "*Error updating dbo.Reading*" }).Count | Should -Be 5

            $rejectData.Count | Should -Be $rejectDataBefore.Count
            for ($i = 0; $i -lt $rejectData.Count; $i++) {
                if ($rejectData[$i].Id -le 5) {
                    $rejectData[$i].Amount | Should -Be $rejectDataBefore[$i].Amount
                } else {
                    $rejectData[$i].Amount | Should -BeGreaterOrEqual 1000
                    $rejectData[$i].Amount | Should -BeLessOrEqual 2000
                }
            }
        }
    }

    Context "When the pipeline is stopped" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $splatStopConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Path        = $tempPath
            }
            $stopConfigFile = New-DbaDbMaskingConfig @splatStopConfig
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # The command runs in a runspace of its own, created by the PowerShell API without a host. There
            # Write-Progress puts every record into Streams.Progress, so a bar that was never completed shows
            # as an Id whose last record is not a completed one. The pipeline is stopped as soon as the first
            # masking record arrives, which is what Ctrl+C does. The runspace imports the manifest: an import of the
            # psm1 without a command line skips the type data, and without it SMO databases have no Query method.
            $splatStopMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $stopConfigFile.FullName
                Confirm     = $false
            }
            if ($TestConfig.SqlCred) {
                $splatStopMasking.SqlCredential = $TestConfig.SqlCred
            }
            $stopRunspace = [runspacefactory]::CreateRunspace()
            $stopRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $stopRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $stopShell = [powershell]::Create()
            $stopShell.Runspace = $stopRunspace
            $null = $stopShell.AddCommand("Invoke-DbaDbDataMasking").AddParameters($splatStopMasking)
            $stopAsync = $stopShell.BeginInvoke()
            $stopWatch = [System.Diagnostics.Stopwatch]::StartNew()
            while (-not ($stopShell.Streams.Progress | Where-Object Activity -like "Masking *") -and -not $stopAsync.IsCompleted -and $stopWatch.Elapsed.TotalSeconds -lt 60) {
                Start-Sleep -Milliseconds 10
            }
            $stopShell.Stop()
            $stopState = $stopShell.InvocationStateInfo.State
            $stopRecords = @($stopShell.Streams.Progress)
            $stopShell.Dispose()
            $stopRunspace.Dispose()
        }

        AfterAll {
            # The stopped run did not get to drop its table of deterministic values.
            # It drops it in a finally now. The drop here keeps a regression from leaving the table to the next test file.
            $splatDropValues = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = "tempdb"
                Query           = "IF OBJECT_ID(N'dbo.DeterministicValues') IS NOT NULL DROP TABLE dbo.DeterministicValues"
                EnableException = $true
            }
            $null = Invoke-DbaQuery @splatDropValues
        }

        It "Was stopped while it was running" {
            $stopState | Should -Be "Stopped"
        }

        It "Completes its progress bar" {
            # An Id stays on screen when its last record is not a completed one. Windows PowerShell completes its
            # own bar for loading modules with Id 0 as well, so a completed record somewhere is not enough.
            $openIds = $stopRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $stopRecords | Where-Object Activity -like "Masking *" | Should -Not -BeNullOrEmpty
            $openIds | Should -BeNullOrEmpty
        }

        It "Drops its table of deterministic values" {
            $splatValuesTable = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "tempdb"
                Query       = "SELECT COUNT(*) AS ValuesTables FROM sys.tables WHERE name = N'DeterministicValues'"
            }
            (Invoke-DbaQuery @splatValuesTable).ValuesTables | Should -Be 0
        }

        It "Removes the identity column and the index it added" {
            $splatStopLeftover = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT (SELECT COUNT(*) FROM sys.columns WHERE name = N'MaskingID') + (SELECT COUNT(*) FROM sys.indexes WHERE name LIKE N'NIX[_][_]%[_]Masking') AS Leftovers"
            }
            (Invoke-DbaQuery @splatStopLeftover).Leftovers | Should -Be 0
        }
    }
}