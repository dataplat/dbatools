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

    Context "When a composite generates its own value" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $generatedPath = Join-Path $tempPath "generated"
            $null = New-Item -Path $generatedPath -ItemType Directory
            $splatGeneratedQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = @"
CREATE TABLE dbo.GeneratedCode (
    Id INT IDENTITY PRIMARY KEY,
    PlainCode VARCHAR(4) NOT NULL,
    CombinedCode VARCHAR(4) NOT NULL,
    Letters VARCHAR(3) NOT NULL
);
INSERT INTO dbo.GeneratedCode (PlainCode, CombinedCode, Letters) VALUES ('ABCD', 'EFGH', 'abc');
"@
            }
            $null = Invoke-DbaQuery @splatGeneratedQuery
            $splatGeneratedConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "GeneratedCode"
                Path        = $generatedPath
            }
            $generatedFile = New-DbaDbMaskingConfig @splatGeneratedConfig
            $generatedConfig = Get-Content -Path $generatedFile.FullName -Raw | ConvertFrom-Json
            foreach ($generatedColumn in $generatedConfig.Tables[0].Columns) {
                $generatedColumn.MaskingType = "Random"
                $generatedColumn.SubType = "Digits"
                $generatedColumn.MinValue = 4
                $generatedColumn.MaxValue = 4
                if ($generatedColumn.Name -ne "PlainCode") {
                    $generatedColumn.Composite = @(@{ Type = "Random" })
                }
                if ($generatedColumn.Name -eq "Letters") {
                    $generatedColumn.SubType = "String2"
                    $generatedColumn.MinValue = 3
                    $generatedColumn.MaxValue = 3
                    $generatedColumn.CharacterString = "Z"
                }
            }
            $generatedConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $generatedFile.FullName
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatGeneratedMask = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $generatedFile.FullName
            }
            $generatedResult = @(Invoke-DbaDbDataMasking @splatGeneratedMask)
            $generatedWarning = $WarnVar
            $splatGeneratedQuery.Query = "SELECT PlainCode, CombinedCode, Letters FROM dbo.GeneratedCode"
            $generatedRow = Invoke-DbaQuery @splatGeneratedQuery
        }

        It "Masks both four-digit codes and uses the other composite's own length and alphabet" {
            $generatedRow.PlainCode | Should -Match "^[0-9]{4}$"
            $generatedRow.CombinedCode | Should -Match "^[0-9]{4}$"
            $generatedRow.Letters | Should -BeExactly "ZZZ"
            $generatedWarning | Should -BeNullOrEmpty
            $generatedResult.Count | Should -Be 1
            $generatedResult[0].Status | Should -Be "Successful"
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
                Table       = @("people", "people2")
                Path        = $actionPath
            }
            $actionConfigFile = New-DbaDbMaskingConfig @splatActionConfig
            $actionConfig = Get-Content -Path $actionConfigFile.FullName -Raw | ConvertFrom-Json
            # One value for every row shows which updates SQL Server took.
            foreach ($actionTable in $actionConfig.Tables) {
                ($actionTable.Columns | Where-Object Name -eq "lname").StaticValue = "action"
            }
            # A division by zero makes the UPDATE of the action fail on the server.
            $actionColumn = $actionConfig.Tables[0].Columns | Where-Object Name -eq "percenttest"
            $actionColumn.Action = [PSCustomObject]@{
                Category = "Number"
                Type     = "Divide"
                Value    = 0
            }
            $actionConfigPath = "$actionPath\action.json"
            $actionConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $actionConfigPath
            $splatActionData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT percenttest FROM dbo.people ORDER BY percenttest"
            }
            $actionDataBefore = @(Invoke-DbaQuery @splatActionData)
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

        It "Warns about the failed update and reports the table as failed" {
            # The standard updates were committed before the action failed, but the table was missing from the output.
            @($actionWarning | Where-Object { "$PSItem" -like "*Error updating dbo.people:*" }).Count | Should -Be 1
            @($actionResults | Where-Object Table -eq "people").Count | Should -Be 1
            ($actionResults | Where-Object Table -eq "people").Status | Should -Be "Failed"
        }

        It "Keeps the committed updates of the table and leaves the column of the action as it was" {
            @((Invoke-DbaQuery @splatActionData).percenttest) | Should -Be @($actionDataBefore.percenttest)
            $splatActionData.Query = "SELECT DISTINCT lname FROM dbo.people"
            @((Invoke-DbaQuery @splatActionData).lname) | Should -BeExactly @("action")
        }

        It "Goes on with the next table" {
            $actionResults.Count | Should -Be 2
            ($actionResults | Where-Object Table -eq "people2").Status | Should -Be "Successful"
            $splatActionData.Query = "SELECT DISTINCT lname FROM dbo.people2"
            @((Invoke-DbaQuery @splatActionData).lname) | Should -BeExactly @("action")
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

    Context "When a composite of the config fails" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $failedCompositePath = "$tempPath\failedcomposite"
            $null = New-Item -Path $failedCompositePath -ItemType Directory
            $splatFailedCompositeConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = @("people", "people2")
                Path        = $failedCompositePath
            }
            $failedCompositeConfigFile = New-DbaDbMaskingConfig @splatFailedCompositeConfig
            $failedCompositeConfig = Get-Content -Path $failedCompositeConfigFile.FullName -Raw | ConvertFrom-Json
            # One value for every row shows which updates SQL Server took.
            foreach ($failedCompositeTable in $failedCompositeConfig.Tables) {
                ($failedCompositeTable.Columns | Where-Object Name -eq "lname").StaticValue = "composite"
            }
            # The value does not fit into the 50 characters of the column, so the UPDATE of the composite fails on the server.
            $failedCompositeColumn = $failedCompositeConfig.Tables[0].Columns | Where-Object Name -eq "fname"
            $failedCompositeColumn.Composite = @(
                [PSCustomObject]@{ Type = "Static"; Value = ("x" * 60) }
            )
            $failedCompositeConfigPath = "$failedCompositePath\failedcomposite.json"
            $failedCompositeConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $failedCompositeConfigPath
            $splatFailedCompositeData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT fname FROM dbo.people ORDER BY fname"
            }
            $failedCompositeDataBefore = @(Invoke-DbaQuery @splatFailedCompositeData)
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatFailedCompositeMasking = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Database      = $dbName
                FilePath      = $failedCompositeConfigPath
                WarningAction = "SilentlyContinue"
            }
            $failedCompositeResults = @(Invoke-DbaDbDataMasking @splatFailedCompositeMasking)
            $failedCompositeWarning = $WarnVar
        }

        It "Warns about the failed update and reports the table as failed" {
            @($failedCompositeWarning | Where-Object { "$PSItem" -like "*Error updating dbo.people:*" }).Count | Should -Be 1
            @($failedCompositeResults | Where-Object Table -eq "people").Count | Should -Be 1
            ($failedCompositeResults | Where-Object Table -eq "people").Status | Should -Be "Failed"
        }

        It "Keeps the committed updates of the table and leaves the column of the composite as it was" {
            @((Invoke-DbaQuery @splatFailedCompositeData).fname) | Should -BeExactly @($failedCompositeDataBefore.fname)
            $splatFailedCompositeData.Query = "SELECT DISTINCT lname FROM dbo.people"
            @((Invoke-DbaQuery @splatFailedCompositeData).lname) | Should -BeExactly @("composite")
        }

        It "Goes on with the next table" {
            $failedCompositeResults.Count | Should -Be 2
            ($failedCompositeResults | Where-Object Table -eq "people2").Status | Should -Be "Successful"
            $splatFailedCompositeData.Query = "SELECT DISTINCT lname FROM dbo.people2"
            @((Invoke-DbaQuery @splatFailedCompositeData).lname) | Should -BeExactly @("composite")
        }

        It "Removes the identity column and the index it added" {
            $splatFailedCompositeLeftover = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT (SELECT COUNT(*) FROM sys.columns WHERE name = N'MaskingID') + (SELECT COUNT(*) FROM sys.indexes WHERE name LIKE N'NIX[_][_]%[_]Masking') AS Leftovers"
            }
            (Invoke-DbaQuery @splatFailedCompositeLeftover).Leftovers | Should -Be 0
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

    BeforeDiscovery {
        # For a number, both sub types are a shuffle of its digits, like Random/Shuffle
        $pinCases = @(
            @{ PinSubType = "String" }
            @{ PinSubType = "String2" }
        )
    }

    Context "When Random/<PinSubType> masks an integer PIN" -ForEach $pinCases {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $pinPath = "$tempPath\pin$PinSubType"
            $null = New-Item -Path $pinPath -ItemType Directory

            # The masking of the rows shuffles the digits of a number for both sub types. The preparation for a unique
            # index did not: it gave the indexed PIN four letters, which an int column does not take, and the PIN
            # stayed as it was. A text in the key of a unique index is not shuffled: it gets a new text from the
            # characters of its CharacterString, as it always did. A shuffle of AAAAAAAA is AAAAAAAA.
            $pinTable = "Pin$PinSubType"
            $pinSql = @"
CREATE TABLE dbo.$pinTable
(
    Id       INT IDENTITY PRIMARY KEY,
    Pin      INT NOT NULL UNIQUE CHECK (Pin BETWEEN 1000 AND 9999),
    OtherPin INT NOT NULL CHECK (OtherPin BETWEEN 1000 AND 9999),
    Label    VARCHAR(8) NOT NULL UNIQUE
);
INSERT INTO dbo.$pinTable (Pin, OtherPin, Label)
VALUES (1234, 1234, 'AAAAAAAA'), (5678, 5678, 'BBBBBBBB');
"@
            $splatPinSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $pinSql
            }
            $null = Invoke-DbaQuery @splatPinSetup

            $splatPinConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = $pinTable
                Path        = $pinPath
            }
            $pinConfigFile = New-DbaDbMaskingConfig @splatPinConfig
            $pinConfig = Get-Content -Path $pinConfigFile.FullName -Raw | ConvertFrom-Json
            foreach ($pinColumn in $pinConfig.Tables[0].Columns) {
                $pinColumn.MaskingType = "Random"
                $pinColumn.SubType = $PinSubType
                $pinColumn.CharacterString = "X"
                $pinColumn.MinValue = 4
                $pinColumn.MaxValue = 4
                if ($pinColumn.Name -eq "Label") {
                    $pinColumn.CharacterString = "xyz"
                    $pinColumn.MinValue = 6
                    $pinColumn.MaxValue = 8
                }
            }
            $pinConfigPath = "$pinPath\pin.json"
            $pinConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $pinConfigPath
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatPinMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $pinConfigPath
            }
            $pinResults = @(Invoke-DbaDbDataMasking @splatPinMasking)
            $pinWarning = $WarnVar

            $splatPinData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Pin, OtherPin, Label FROM dbo.$pinTable ORDER BY Id"
            }
            $pinData = @(Invoke-DbaQuery @splatPinData)
        }

        It "Masks the table without a warning" {
            $pinWarning | Should -BeNullOrEmpty
            $pinResults.Count | Should -Be 1
            $pinResults[0].Status | Should -Be "Successful"
        }

        It "Shuffles the digits of the indexed column and of the other column" {
            $pinData.Count | Should -Be 2
            $pinBefore = @("1234", "5678")
            for ($pinRow = 0; $pinRow -lt $pinData.Count; $pinRow++) {
                foreach ($pinName in "Pin", "OtherPin") {
                    $pinDigits = [string]$pinData[$pinRow].$pinName
                    $pinDigits | Should -Not -Be $pinBefore[$pinRow]
                    (($pinDigits.ToCharArray() | Sort-Object) -join "") | Should -Be $pinBefore[$pinRow]
                }
            }
        }

        It "Gives the indexed text column a new text from its character string" {
            foreach ($pinRow in $pinData) {
                $pinRow.Label | Should -MatchExactly "^[xyz]{6,8}$"
            }
            @($pinData.Label | Sort-Object -Unique).Count | Should -Be 2
        }
    }

    Context "When indexed and other columns get the NULLs of -ModulusFactor" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $periodicPath = "$tempPath\periodic"
            $null = New-Item -Path $periodicPath -ItemType Directory

            # Code is in the key of a unique index, OtherCode and ThirdCode are in none. All three are nullable and do
            # not keep NULL. Every third value of OtherCode and ThirdCode becomes NULL, counted over these two columns
            # row by row: OtherCode in the rows 1 and 4, ThirdCode in the rows 2 and 5. Code gets no NULL, because its
            # unique index takes a NULL only once in a region.
            $periodicSql = @"
CREATE TABLE dbo.PeriodicCode
(
    Id        INT IDENTITY PRIMARY KEY,
    Region    INT NOT NULL,
    Code      VARCHAR(4) NULL,
    OtherCode VARCHAR(4) NULL,
    ThirdCode VARCHAR(4) NULL,
    CONSTRAINT UQ_PeriodicCode_Region_Code UNIQUE (Region, Code)
);
INSERT INTO dbo.PeriodicCode (Region, Code, OtherCode, ThirdCode)
VALUES (1, 'ABCD', 'WXYZ', 'STUV'), (2, 'ABCD', 'WXYZ', 'STUV'), (3, 'ABCD', 'WXYZ', 'STUV'),
       (4, 'ABCD', 'WXYZ', 'STUV'), (5, 'ABCD', 'WXYZ', 'STUV'), (6, 'ABCD', 'WXYZ', 'STUV');
"@
            $splatPeriodicSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $periodicSql
            }
            $null = Invoke-DbaQuery @splatPeriodicSetup

            $splatPeriodicConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "PeriodicCode"
                Column      = "Code", "OtherCode", "ThirdCode"
                Path        = $periodicPath
            }
            $periodicConfigFile = New-DbaDbMaskingConfig @splatPeriodicConfig
            $periodicConfig = Get-Content -Path $periodicConfigFile.FullName -Raw | ConvertFrom-Json
            $periodicConfig.Tables[0].FilterQuery = "SELECT Id, Code, OtherCode, ThirdCode FROM dbo.PeriodicCode ORDER BY Id"
            $periodicConfig.Tables[0].Columns = @($periodicConfig.Tables[0].Columns | Sort-Object Name)
            foreach ($periodicColumn in $periodicConfig.Tables[0].Columns) {
                $periodicColumn.MaskingType = "Random"
                $periodicColumn.SubType = "Shuffle"
                $periodicColumn.KeepNull = $false
                $periodicColumn.Deterministic = $true
            }
            $periodicConfigPath = "$periodicPath\periodic.json"
            $periodicConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $periodicConfigPath
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # The batches of two rows make sure that a new batch does not start the count again
            $splatPeriodicMasking = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Database      = $dbName
                FilePath      = $periodicConfigPath
                ModulusFactor = 3
                BatchSize     = 2
            }
            $periodicResults = @(Invoke-DbaDbDataMasking @splatPeriodicMasking)
            $periodicWarning = $WarnVar

            $splatPeriodicData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Region, Code, OtherCode, ThirdCode FROM dbo.PeriodicCode ORDER BY Id"
            }
            $periodicData = @(Invoke-DbaQuery @splatPeriodicData)

            # Now every row is in the same region and every value is to become NULL. The unique index takes one NULL
            # for the region, so a NULL in every Code would be rejected. Code keeps getting a new value in every
            # row, and the two columns that are in no unique index become NULL in every row.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $splatPeriodicReset = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "UPDATE dbo.PeriodicCode SET Region = 1, Code = CONVERT(VARCHAR(4), 1000 + Id), OtherCode = 'WXYZ', ThirdCode = 'STUV';"
            }
            $null = Invoke-DbaQuery @splatPeriodicReset
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatPeriodicMasking.ModulusFactor = 1
            $everyNullResults = @(Invoke-DbaDbDataMasking @splatPeriodicMasking)
            $everyNullWarning = $WarnVar
            $everyNullData = @(Invoke-DbaQuery @splatPeriodicData)
        }

        It "Masks the table without a warning" {
            $periodicWarning | Should -BeNullOrEmpty
            $periodicResults.Count | Should -Be 1
            $periodicResults[0].Status | Should -Be "Successful"
        }

        It "Writes every third value as NULL, counted over the columns that are in no unique index and across the batches" {
            (($periodicData | Where-Object { $PSItem.OtherCode -is [System.DBNull] }).Id -join ",") | Should -Be "1,4"
            (($periodicData | Where-Object { $PSItem.ThirdCode -is [System.DBNull] }).Id -join ",") | Should -Be "2,5"
            @($periodicData | Where-Object { $PSItem.Code -is [System.DBNull] }).Count | Should -Be 0
        }

        It "Gives the other rows the same new value, from the dictionary" {
            foreach ($periodicName in "Code", "OtherCode", "ThirdCode") {
                $periodicValues = @($periodicData.$periodicName | Where-Object { $PSItem -isnot [System.DBNull] } | Select-Object -Unique)
                $periodicValues.Count | Should -Be 1
                $periodicValues[0] | Should -Not -BeIn "ABCD", "WXYZ", "STUV", ""
            }
        }

        It "Gives the column of the unique index a value in every row when every value is to become NULL" {
            $everyNullWarning | Should -BeNullOrEmpty
            $everyNullResults.Count | Should -Be 1
            $everyNullResults[0].Status | Should -Be "Successful"

            $everyNullData.Count | Should -Be 6
            foreach ($everyNullRow in $everyNullData) {
                # A shuffle of the digits of the code that the row had
                $codeBefore = [string](1000 + $everyNullRow.Id)
                $everyNullRow.Code | Should -Not -Be $codeBefore
                ((([string]$everyNullRow.Code).ToCharArray() | Sort-Object) -join "") | Should -Be ((($codeBefore.ToCharArray()) | Sort-Object) -join "")
                $everyNullRow.OtherCode | Should -BeOfType [System.DBNull]
                $everyNullRow.ThirdCode | Should -BeOfType [System.DBNull]
            }
        }
    }

    Context "When a generated value is a 0 or a false" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $zeroPath = "$tempPath\zero"
            $null = New-Item -Path $zeroPath -ItemType Directory

            # A 0 and a false were taken for no value: they were written as NULL, and refused with a warning for a
            # column that takes no NULL, whose row then kept its value. State is in the key of a unique index and
            # becomes 0 or 1, so the two rows of every group need both of them. IsOn and Dim are in no unique index.
            $zeroSql = @"
CREATE TABLE dbo.Lamp
(
    Id    INT IDENTITY PRIMARY KEY,
    Grp   INT NOT NULL,
    State TINYINT NOT NULL,
    IsOn  BIT NOT NULL,
    Dim   INT NULL,
    CONSTRAINT UQ_Lamp_Grp_State UNIQUE (Grp, State)
);
INSERT INTO dbo.Lamp (Grp, State, IsOn, Dim)
SELECT (n + 1) / 2, 5 + n % 2, 1, 5
FROM (SELECT TOP (20) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n FROM sys.all_objects) AS numbers;
"@
            $splatZeroSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $zeroSql
            }
            $null = Invoke-DbaQuery @splatZeroSetup

            $splatZeroConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Lamp"
                Column      = "State", "IsOn", "Dim"
                Path        = $zeroPath
            }
            $zeroConfigFile = New-DbaDbMaskingConfig @splatZeroConfig
            $zeroConfig = Get-Content -Path $zeroConfigFile.FullName -Raw | ConvertFrom-Json
            foreach ($zeroColumn in $zeroConfig.Tables[0].Columns) {
                $zeroColumn.MaskingType = "Random"
                if ($zeroColumn.Name -eq "IsOn") {
                    $zeroColumn.SubType = "Bool"
                } else {
                    $zeroColumn.SubType = "Number"
                    $zeroColumn.MinValue = 0
                    $zeroColumn.MaxValue = 1
                }
                # With KeepNull, Dim gets none of the NULLs of -ModulusFactor: every NULL in it would be a 0 that was lost
                $zeroColumn.KeepNull = $true
            }
            $zeroConfigPath = "$zeroPath\zero.json"
            $zeroConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $zeroConfigPath
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatZeroMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $zeroConfigPath
            }
            $zeroResults = @(Invoke-DbaDbDataMasking @splatZeroMasking)
            $zeroWarning = $WarnVar

            $splatZeroData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Grp, State, IsOn, Dim FROM dbo.Lamp ORDER BY Id"
            }
            $zeroData = @(Invoke-DbaQuery @splatZeroData)
        }

        It "Masks the table without a warning" {
            $zeroWarning | Should -BeNullOrEmpty
            $zeroResults.Count | Should -Be 1
            $zeroResults[0].Status | Should -Be "Successful"
            $zeroData.Count | Should -Be 20
        }

        It "Writes a 0 to a column of a unique index that takes no NULL" {
            foreach ($zeroGroup in ($zeroData | Group-Object Grp)) {
                (($zeroGroup.Group.State | Sort-Object) -join ",") | Should -Be "0,1"
            }
        }

        It "Writes a false to a bit column that takes no NULL" {
            # One of 20 rows gets a false in all but one of a million runs
            @($zeroData | Where-Object IsOn -eq $false).Count | Should -BeGreaterThan 0
            @($zeroData | Where-Object IsOn -eq $true).Count | Should -BeGreaterThan 0
        }

        It "Writes a 0 as 0 and not as NULL to a column that takes NULL" {
            @($zeroData | Where-Object { $PSItem.Dim -is [System.DBNull] }).Count | Should -Be 0
            @($zeroData | Where-Object Dim -eq 0).Count | Should -BeGreaterThan 0
            @($zeroData | Where-Object Dim -notin 0, 1).Count | Should -Be 0
        }
    }

    Context "When a generated value cannot be written to a column of a unique index" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $unwritablePath = "$tempPath\unwritable"
            $null = New-Item -Path $unwritablePath -ItemType Directory

            # A number from 0 to 3 for a bit column: a 2 and a 3 cannot be written. Half of the tries end that way, so
            # without another try at least one of the twelve rows runs into it. The group is not masked and makes
            # every row unique.
            $unwritableSql = @"
CREATE TABLE dbo.Switch
(
    Id   INT IDENTITY PRIMARY KEY,
    Grp  INT NOT NULL,
    IsOn BIT NOT NULL,
    CONSTRAINT UQ_Switch_Grp_IsOn UNIQUE (Grp, IsOn)
);
INSERT INTO dbo.Switch (Grp, IsOn)
VALUES (1, 1), (2, 1), (3, 1), (4, 1), (5, 1), (6, 1), (7, 1), (8, 1), (9, 1), (10, 1), (11, 1), (12, 1);
"@
            $splatUnwritableSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $unwritableSql
            }
            $null = Invoke-DbaQuery @splatUnwritableSetup

            $splatUnwritableConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Switch"
                Column      = "IsOn"
                Path        = $unwritablePath
            }
            $unwritableConfigFile = New-DbaDbMaskingConfig @splatUnwritableConfig
            $unwritableConfig = Get-Content -Path $unwritableConfigFile.FullName -Raw | ConvertFrom-Json
            $unwritableColumn = $unwritableConfig.Tables[0].Columns | Where-Object Name -eq "IsOn"
            $unwritableColumn.MaskingType = "Random"
            $unwritableColumn.SubType = "Number"
            $unwritableColumn.MinValue = 0
            $unwritableColumn.MaxValue = 3
            $unwritableConfigPath = "$unwritablePath\unwritable.json"
            $unwritableConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $unwritableConfigPath

            # A first name is a bit in no try
            $unwritableColumn.MaskingType = "Name"
            $unwritableColumn.SubType = "FirstName"
            $neverWritableConfigPath = "$unwritablePath\neverwritable.json"
            $unwritableConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $neverWritableConfigPath
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatUnwritableMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $unwritableConfigPath
            }
            $unwritableResults = @(Invoke-DbaDbDataMasking @splatUnwritableMasking)
            $unwritableWarning = $WarnVar

            $splatUnwritableData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Grp, IsOn FROM dbo.Switch ORDER BY Id"
            }
            $unwritableData = @(Invoke-DbaQuery @splatUnwritableData)

            $splatNeverWritableMasking = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Database      = $dbName
                FilePath      = $neverWritableConfigPath
                Retry         = 3
                WarningAction = "SilentlyContinue"
            }
            $neverWritableResults = @(Invoke-DbaDbDataMasking @splatNeverWritableMasking)
            $neverWritableWarning = $WarnVar
            $neverWritableData = @(Invoke-DbaQuery @splatUnwritableData)
        }

        It "Tries another value and masks the table without a warning" {
            $unwritableWarning | Should -BeNullOrEmpty
            $unwritableResults.Count | Should -Be 1
            $unwritableResults[0].Status | Should -Be "Successful"
            $unwritableData.Count | Should -Be 12
        }

        It "Stops after the tries of -Retry and names the column when no value can be written" {
            $neverWritableResults.Count | Should -Be 0
            $neverWritableWarning | Should -BeLike "*Could not create a unique row after 3 tries*The last value for ?IsOn? could not be written as bit.*"
            (($neverWritableData.IsOn | ForEach-Object { [int]$PSItem }) -join "") | Should -Be (($unwritableData.IsOn | ForEach-Object { [int]$PSItem }) -join "")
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
    Code VARCHAR(3) NOT NULL,
    OtherCode VARCHAR(3) NOT NULL,
    Slot INT NOT NULL,
    CONSTRAINT UQ_Ticket_Code_Slot UNIQUE (Code, Slot),
    CONSTRAINT UQ_Ticket_OtherCode_Slot UNIQUE (OtherCode, Slot)
);
INSERT INTO dbo.Ticket (Code, OtherCode, Slot)
VALUES ('AB', 'AB ', 1), ('CD', 'CD ', 1), ('CD ', 'CD', 2), ('EF', 'EF ', 1);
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
                Column      = @("Code", "OtherCode")
                Path        = $mappedPath
            }
            $mappedConfigFile = New-DbaDbMaskingConfig @splatMappedConfig
            $mappedConfig = Get-Content -Path $mappedConfigFile.FullName -Raw | ConvertFrom-Json
            $mappedConfig.Tables[0].FilterQuery = "SELECT Id, Code, OtherCode FROM dbo.Ticket ORDER BY Id"
            $mappedConfig.Tables[0].Columns = @($mappedConfig.Tables[0].Columns | Sort-Object Name)
            foreach ($mappedColumn in $mappedConfig.Tables[0].Columns) {
                $mappedColumn.MaskingType = "Random"
                $mappedColumn.SubType = "KeepFormat"
                $mappedColumn.Deterministic = $true
            }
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
                Query       = "SELECT Id, Code, OtherCode, Slot FROM dbo.Ticket ORDER BY Id"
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
            foreach ($ticket in $mappedData) {
                $ticket.OtherCode | Should -BeExactly $ticket.Code
            }
        }

        It "Adds the new values to the dictionary once" {
            $mappedExport.Count | Should -Be 3
            ($mappedExport | Where-Object ValueKey -eq "AB").NewValue | Should -BeExactly "XY"
            ($mappedExport | Where-Object { $_.ValueKey.TrimEnd() -eq "CD" }).NewValue | Should -BeExactly $mappedData[1].Code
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

        Context "When the exported mapping is replayed for a row" {
            BeforeAll {
                $splatResetTicket = @{
                    SqlInstance     = $TestConfig.InstanceSingle
                    Database        = $dbName
                    Query           = "UPDATE dbo.Ticket SET Code = 'CD ', OtherCode = 'CD' WHERE Id = 3;"
                    EnableException = $true
                }
                $null = Invoke-DbaQuery @splatResetTicket
                $mappedConfig.Tables[0].FilterQuery = "SELECT Id, Code, OtherCode FROM dbo.Ticket WHERE Id = 3 AND Code COLLATE Latin1_General_BIN2 = 'CD'"
                $mappedConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $mappedConfigPath
                $splatReplay = @{
                    SqlInstance        = $TestConfig.InstanceSingle
                    Database           = $dbName
                    FilePath           = $mappedConfigPath
                    DictionaryFilePath = $mappedExportFile.FullName
                }
                $replayed = @(Invoke-DbaDbDataMasking @splatReplay)
                $replayWarning = $WarnVar
                $afterReplay = @(Invoke-DbaQuery @splatMappedData)
            }

            It "Preserves the case of the filter and replays the mapping for both indexed columns" {
                $replayWarning | Should -BeNullOrEmpty
                ($replayed | Where-Object Table -eq "Ticket").Status | Should -Be "Successful"
                $afterReplay[2].Code | Should -BeExactly $mappedData[1].Code
                $afterReplay[2].OtherCode | Should -BeExactly $mappedData[1].Code
            }
        }

        Context "When the unique index rejects every candidate of a new dictionary entry" {
            BeforeAll {
                $splatResetSeal = @{
                    SqlInstance     = $TestConfig.InstanceSingle
                    Database        = $dbName
                    Query           = "UPDATE dbo.Seal SET Code = 'BA' WHERE Id = 2;"
                    EnableException = $true
                }
                $null = Invoke-DbaQuery @splatResetSeal
                # AB can only shuffle to BA, which belongs to a row outside the filter.
                $sealConfig.Tables[0].FilterQuery = "SELECT Id, Code FROM dbo.Seal WHERE Id = 1"
                $sealConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $sealConfigPath
                $splatRetrySeal = @{
                    SqlInstance   = $TestConfig.InstanceSingle
                    Database      = $dbName
                    FilePath      = $sealConfigPath
                    Retry         = 3
                    WarningAction = "SilentlyContinue"
                }
                $retryResult = Invoke-DbaDbDataMasking @splatRetrySeal
                $retryWarning = $WarnVar
                $retrySealData = @(Invoke-DbaQuery @splatSealData)
            }

            It "Discards a generated dictionary entry when the unique index rejects the candidate" {
                $retryResult | Should -BeNullOrEmpty
                ($retryWarning -join " ") | Should -BeLike "*after 3 tries*SQL Server error 2601*"
                ($retrySealData.Code -join ",") | Should -BeExactly "AB,BA"
            }
        }

        It "Rejects duplicate keys across imports before masking the table" {
            $beforeDuplicate = @(Invoke-DbaQuery @splatSealData)
            $splatDuplicate = $splatSealMasking.Clone()
            $splatDuplicate.DictionaryFilePath = @($mappedDictionaryPath, $sealDictionaryPath)
            $duplicateResult = @(Invoke-DbaDbDataMasking @splatDuplicate)
            ($WarnVar -join " ") | Should -BeLike "*dictionary contains duplicate keys*"
            $duplicateResult | Where-Object Table -eq "Seal" | Should -BeNullOrEmpty
            @(Invoke-DbaQuery @splatSealData).Code | Should -BeExactly $beforeDuplicate.Code
        }

        Context "When new keys differ by case, by an accent or by a space at their end" {
            BeforeAll {
                $splatVariants = @{
                    SqlInstance     = $TestConfig.InstanceSingle
                    Database        = $dbName
                    Query           = "INSERT INTO dbo.Ticket (Code, OtherCode, Slot) VALUES ('QA', 'qa', 3), (N'Q' + NCHAR(193), 'QA ', 4), ('Q-A', 'QA', 5);"
                    EnableException = $true
                }
                $null = Invoke-DbaQuery @splatVariants
                $mappedConfig.Tables[0].FilterQuery = "SELECT Id, Code, OtherCode FROM dbo.Ticket WHERE Slot >= 3 ORDER BY Id"
                $mappedConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $mappedConfigPath
                $splatMaskVariants = @{
                    SqlInstance          = $TestConfig.InstanceSingle
                    Database             = $dbName
                    FilePath             = $mappedConfigPath
                    DictionaryExportPath = $mappedExportPath
                }
                $variantResult = @(Invoke-DbaDbDataMasking @splatMaskVariants)
                $variantWarning = $WarnVar
                $splatVariants.Database = "tempdb"
                $splatVariants.Query = @"
DECLARE @accent nvarchar(3) = N'Q' + NCHAR(193);
SELECT COUNT(DISTINCT k) AS KeyCount,
       CASE WHEN N'QA' = N'qa' THEN 1 ELSE 0 END AS SameCaseKey,
       CASE WHEN N'QA' = @accent THEN 1 ELSE 0 END AS SameAccentKey
FROM (VALUES (N'QA'), (N'qa'), (@accent), (N'QA '), (N'Q-A')) AS variants(k);
"@
                $comparison = Invoke-DbaQuery @splatVariants
                $variantExport = @(Import-Csv -Path $mappedExportFile.FullName)
                $variants = @(Invoke-DbaQuery @splatMappedData | Where-Object Slot -ge 3)
            }

            It "Uses tempdb's case and accent comparisons for new keys" {
                $variantWarning | Should -BeNullOrEmpty
                ($variantResult | Where-Object Table -eq "Ticket").Status | Should -Be "Successful"
                $variantExport.Count | Should -Be $comparison.KeyCount
                $variants[1].OtherCode | Should -BeExactly $variants[0].Code
                if ($comparison.SameCaseKey) {
                    $variants[0].OtherCode | Should -BeExactly $variants[0].Code
                }
                if ($comparison.SameAccentKey) {
                    $variants[1].Code | Should -BeExactly $variants[0].Code
                }
            }

            It "Distinguishes QA from Q-A even though the checksum ignores the dash" {
                $variants[2].OtherCode | Should -BeExactly $variants[0].Code
                ($variantExport | Where-Object ValueKey -eq "Q-A").NewValue | Should -BeExactly $variants[2].Code
                $variants[2].Code | Should -Not -BeExactly $variants[0].Code
            }
        }
    }

    Context "When the dictionary has the key of a date and a deterministic column has a static value" {
        BeforeAll {
            $splatEvent = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $dbName
                Query           = "CREATE TABLE dbo.MaskedEvent (Id int IDENTITY PRIMARY KEY, EventDate date NOT NULL UNIQUE, Label varchar(20) NOT NULL); INSERT dbo.MaskedEvent VALUES ('20100405', 'original');"
                EnableException = $true
            }
            $null = Invoke-DbaQuery @splatEvent
            $splatEventConfig = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $dbName
                Table           = "MaskedEvent"
                Path            = $tempPath
                EnableException = $true
            }
            $eventFile = New-DbaDbMaskingConfig @splatEventConfig
            $eventConfig = Get-Content -Raw -Path $eventFile.FullName | ConvertFrom-Json
            $splatStaticValue = @{
                Force             = $true
                NotePropertyName  = "StaticValue"
                NotePropertyValue = "masked"
            }
            foreach ($eventColumn in $eventConfig.Tables[0].Columns) {
                $eventColumn.Deterministic = $true
                if ($eventColumn.Name -eq "Label") {
                    $eventColumn | Add-Member @splatStaticValue
                }
            }
            $eventConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $eventFile.FullName
            $eventDictionary = Join-Path $tempPath "event.csv"
            Set-Content -Path $eventDictionary -Value @("ValueKey,NewValue", "2010-04-05,2020-01-15")
            $splatMaskEvent = @{
                SqlInstance          = $TestConfig.InstanceSingle
                Database             = $dbName
                FilePath             = $eventFile.FullName
                DictionaryFilePath   = $eventDictionary
                DictionaryExportPath = (Join-Path $tempPath "event-export")
            }
            $eventResult = @(Invoke-DbaDbDataMasking @splatMaskEvent)
            $eventWarning = $WarnVar
            $splatEvent.Query = "SELECT CONVERT(char(10), EventDate, 23) AS DayMasked, Label FROM dbo.MaskedEvent"
            $maskedEvent = Invoke-DbaQuery @splatEvent
            $eventExport = @(Import-Csv -Path (Get-ChildItem -Path $splatMaskEvent.DictionaryExportPath -Filter "*.Dictionary.csv").FullName)
        }

        It "Imports a date key in the exported SQL format and still exports an ordinary deterministic static value" {
            $eventWarning | Should -BeNullOrEmpty
            ($eventResult | Where-Object Table -eq "MaskedEvent").Status | Should -Be "Successful"
            $maskedEvent.DayMasked | Should -Be "2020-01-15"
            $maskedEvent.Label | Should -Be "masked"
            $eventExport.Count | Should -Be 2
            ($eventExport | Where-Object ValueKey -eq "original").NewValue | Should -Be "masked"
        }
    }

    Context "When a text column gets the masking of its data type" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $memoPath = "$tempPath\memo"
            $null = New-Item -Path $memoPath -ItemType Directory

            # The configuration for a text column asks for Random/String with up to 2147483647 characters, and the one
            # for an ntext column for Random/String2. Neither got a generator: every row of Body became NULL, and
            # OtherBody, which takes no NULL, kept its values, with warnings and a table that was reported as masked.
            $memoSql = @"
CREATE TABLE dbo.Memo
(
    Id        INT IDENTITY PRIMARY KEY,
    Body      TEXT NULL,
    OtherBody NTEXT NOT NULL
);
INSERT INTO dbo.Memo (Body, OtherBody)
VALUES ('first memo', N'first other'), ('second memo', N'second other'), ('third memo', N'third other');
"@
            $splatMemoSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $memoSql
            }
            $null = Invoke-DbaQuery @splatMemoSetup

            $splatMemoConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Memo"
                Path        = $memoPath
            }
            $memoConfigFile = New-DbaDbMaskingConfig @splatMemoConfig
            $memoConfig = Get-Content -Path $memoConfigFile.FullName -Raw | ConvertFrom-Json

            $splatMemoData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, Body, OtherBody FROM dbo.Memo ORDER BY Id"
            }
            $memoBefore = @(Invoke-DbaQuery @splatMemoData)
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatMemoMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                FilePath    = $memoConfigFile.FullName
            }
            $memoResults = @(Invoke-DbaDbDataMasking @splatMemoMasking)
            $memoWarning = $WarnVar
            $memoData = @(Invoke-DbaQuery @splatMemoData)
        }

        It "Masks the table without a warning" {
            ($memoConfig.Tables[0].Columns | Where-Object Name -eq "Body").SubType | Should -Be "String"
            ($memoConfig.Tables[0].Columns | Where-Object Name -eq "OtherBody").SubType | Should -Be "String2"
            $memoWarning | Should -BeNullOrEmpty
            $memoResults.Count | Should -Be 1
            $memoResults[0].Status | Should -Be "Successful"
        }

        It "Shuffles the characters of every value" {
            $memoData.Count | Should -Be 3
            for ($i = 0; $i -lt $memoData.Count; $i++) {
                foreach ($memoName in "Body", "OtherBody") {
                    $memoAfter = [string]$memoData[$i].$memoName
                    $memoAfter | Should -Not -BeExactly $memoBefore[$i].$memoName
                    (($memoAfter.ToCharArray() | Sort-Object) -join "") | Should -BeExactly ((($memoBefore[$i].$memoName).ToCharArray() | Sort-Object) -join "")
                }
            }
        }
    }

    Context "When the key of a deterministic value is a time or longer than the dictionary takes" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $shiftPath = "$tempPath\shift"
            $null = New-Item -Path $shiftPath -ItemType Directory

            # StartsAt gets its new values from a dictionary. SQL Server returns a time as a TimeSpan, which the lookup
            # took for a date and refused, so the column kept its values. The note of the second row is longer than
            # the 900 bytes of a key of the dictionary. The row is masked all the same: only the dictionary does not
            # learn its new value, which the warning says.
            $shiftSql = @"
CREATE TABLE dbo.Shift
(
    Id       INT IDENTITY PRIMARY KEY,
    StartsAt TIME NOT NULL,
    Note     VARCHAR(1000) NOT NULL
);
INSERT INTO dbo.Shift (StartsAt, Note)
VALUES ('08:00:00', 'short note'), ('08:00:00', REPLICATE('long note ', 95)), ('16:30:00', 'other note');
"@
            $splatShiftSetup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = $shiftSql
            }
            $null = Invoke-DbaQuery @splatShiftSetup

            $splatShiftConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Shift"
                Path        = $shiftPath
            }
            $shiftConfigFile = New-DbaDbMaskingConfig @splatShiftConfig
            $shiftConfig = Get-Content -Path $shiftConfigFile.FullName -Raw | ConvertFrom-Json
            foreach ($shiftColumn in $shiftConfig.Tables[0].Columns) {
                $shiftColumn.Deterministic = $true
            }
            $shiftConfigPath = "$shiftPath\shift.json"
            $shiftConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $shiftConfigPath

            $shiftDictionaryPath = "$shiftPath\dictionary.csv"
            $shiftDictionary = @(
                "ValueKey,NewValue",
                "08:00:00,09:15:00",
                "16:30:00,17:45:00"
            )
            Set-Content -Path $shiftDictionaryPath -Value $shiftDictionary

            $splatShiftData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "SELECT Id, CONVERT(VARCHAR(8), StartsAt) AS StartsAt, Note FROM dbo.Shift ORDER BY Id"
            }
            $shiftBefore = @(Invoke-DbaQuery @splatShiftData)
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatShiftMasking = @{
                SqlInstance        = $TestConfig.InstanceSingle
                Database           = $dbName
                FilePath           = $shiftConfigPath
                DictionaryFilePath = $shiftDictionaryPath
                WarningAction      = "SilentlyContinue"
            }
            $shiftResults = @(Invoke-DbaDbDataMasking @splatShiftMasking)
            $shiftWarning = @($WarnVar)
            $shiftData = @(Invoke-DbaQuery @splatShiftData)
        }

        It "Takes the new value of a time from the dictionary" {
            $shiftData.StartsAt | Should -Be @("09:15:00", "09:15:00", "17:45:00")
        }

        It "Masks a row whose value is too long for a key of the dictionary and warns about the dictionary" {
            $shiftData.Count | Should -Be 3
            for ($i = 0; $i -lt $shiftData.Count; $i++) {
                $shiftData[$i].Note | Should -Not -BeExactly $shiftBefore[$i].Note
                $shiftData[$i].Note.Length | Should -Be $shiftBefore[$i].Note.Length
            }
            $shiftWarning.Count | Should -Be 1
            $shiftWarning[0] | Should -BeLike "*Could not save a deterministic value for ?Note?*"
            # This used to need a filter for the table.
            # The import of the dictionary writes to the output as well, so the result of the table is picked by its name
            # The import result must now stay out of the pipeline.
            $shiftResults.Count | Should -Be 1
            $shiftResults[0].Table | Should -Be "Shift"
            $shiftResults[0].Status | Should -Be "Failed"
        }
    }

    Context "When a fixed-width column pads a short dictionary key past 900 characters" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $paddedPath = Join-Path $tempPath "padded"
            $null = New-Item -Path $paddedPath -ItemType Directory
            $splatPaddedQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = @"
CREATE TABLE dbo.Padded (Id INT IDENTITY PRIMARY KEY, Code CHAR(1000) NOT NULL);
INSERT INTO dbo.Padded (Code) VALUES ('AB'), ('AB');
"@
            }
            $null = Invoke-DbaQuery @splatPaddedQuery
            $splatPaddedConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Padded"
                Column      = "Code"
                Path        = $paddedPath
            }
            $paddedFile = New-DbaDbMaskingConfig @splatPaddedConfig
            $paddedConfig = Get-Content -Path $paddedFile.FullName -Raw | ConvertFrom-Json
            $paddedColumn = $paddedConfig.Tables[0].Columns[0]
            $paddedColumn.MaskingType = "Random"
            $paddedColumn.SubType = "Number"
            $paddedColumn.MinValue = 100
            $paddedColumn.MaxValue = 999
            $paddedColumn.Deterministic = $true
            $paddedConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $paddedFile.FullName
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatPaddedMask = @{
                SqlInstance          = $TestConfig.InstanceSingle
                Database             = $dbName
                FilePath             = $paddedFile.FullName
                DictionaryExportPath = $paddedPath
                WarningAction        = "SilentlyContinue"
            }
            $paddedResults = @(Invoke-DbaDbDataMasking @splatPaddedMask)
            $paddedWarnings = @($WarnVar)
            $splatPaddedQuery.Query = "SELECT RTRIM(Code) AS Code FROM dbo.Padded ORDER BY Id"
            $paddedRows = @(Invoke-DbaQuery @splatPaddedQuery -EnableException)
        }

        It "Uses one mapping and exports the same 900-character key as an NVARCHAR(900) dictionary" {
            $paddedWarnings | Should -BeNullOrEmpty
            ($paddedResults | Where-Object Table -eq "Padded").Status | Should -Be "Successful"
            $paddedRows.Count | Should -Be 2
            $paddedRows[0].Code | Should -Match "^[0-9]{3}$"
            $paddedRows[1].Code | Should -BeExactly $paddedRows[0].Code
            $paddedFileInfo = Get-ChildItem -Path $paddedPath -Filter "*.Dictionary.csv"
            $paddedDictionary = @(Import-Csv -Path $paddedFileInfo.FullName)
            $paddedDictionary.Count | Should -Be 1
            $paddedDictionary[0].ValueKey | Should -BeExactly ("AB".PadRight(900))
            $paddedDictionary[0].NewValue | Should -BeExactly $paddedRows[0].Code
        }
    }

    Context "When a unique nonclustered index accepts a longer key than the dictionary" {
        BeforeAll {
            $supportsWideIndex = (Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle).VersionMajor -ge 13
            if (-not $supportsWideIndex) {
                return
            }

            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $widePath = Join-Path $tempPath "wide"
            $null = New-Item -Path $widePath -ItemType Directory
            $splatWideQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = @"
CREATE TABLE dbo.WideCode (Id INT IDENTITY PRIMARY KEY, Code VARCHAR(1000) NOT NULL UNIQUE NONCLUSTERED);
CREATE TABLE dbo.WideCopy (Id INT IDENTITY PRIMARY KEY, Code VARCHAR(1000) NOT NULL, Qty INT NOT NULL DEFAULT (8));
INSERT INTO dbo.WideCode (Code) VALUES (REPLICATE('B', 900)), (REPLICATE('A', 901));
INSERT INTO dbo.WideCopy (Code) VALUES (REPLICATE('B', 900));
"@
            }
            $null = Invoke-DbaQuery @splatWideQuery
            $splatWideConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = @("WideCode", "WideCopy")
                Column      = @("Code", "Qty")
                Path        = $widePath
            }
            $wideFile = New-DbaDbMaskingConfig @splatWideConfig
            $wideConfig = Get-Content -Path $wideFile.FullName -Raw | ConvertFrom-Json
            $wideConfig.Tables = @($wideConfig.Tables | Sort-Object Name)
            $quantityColumn = $wideConfig.Tables[1].Columns | Where-Object Name -eq "Qty"
            $wideConfig.Tables[1].Columns = @($wideConfig.Tables[1].Columns | Where-Object Name -eq "Code")
            $wideConfig.Tables[0].FilterQuery = "SELECT Id, Code FROM dbo.WideCode ORDER BY Id"
            foreach ($wideColumn in $wideConfig.Tables.Columns) {
                $wideColumn.MaskingType = "Random"
                $wideColumn.SubType = "Number"
                $wideColumn.MinValue = 1
                $wideColumn.MaxValue = 100
                $wideColumn.Deterministic = $true
            }
            # The replacement can be longer than the key in both the pending and exported dictionaries.
            $wideCodeColumn = $wideConfig.Tables[0].Columns | Where-Object Name -eq "Code"
            $wideCodeColumn.SubType = "String"
            $wideCodeColumn.MinValue = 950
            $wideCodeColumn.MaxValue = 950
            $wideCodeColumn.CharacterString = "XY"
            $wideConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $wideFile.FullName
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatWideMask = @{
                SqlInstance          = $TestConfig.InstanceSingle
                Database             = $dbName
                FilePath             = $wideFile.FullName
                DictionaryExportPath = $widePath
                WarningAction        = "SilentlyContinue"
            }
            $wideResults = @(Invoke-DbaDbDataMasking @splatWideMask)
            $wideWarnings = @($WarnVar)
            $splatWideQuery.Query = "SELECT Code FROM dbo.WideCode ORDER BY Id"
            $wideRows = @(Invoke-DbaQuery @splatWideQuery)
            $splatWideQuery.Query = "SELECT Code FROM dbo.WideCopy"
            $wideCopy = Invoke-DbaQuery @splatWideQuery
        }

        It "Stops before updating either table when the second key is too long and keeps it out of the warning" {
            if (-not $supportsWideIndex) {
                Set-ItResult -Skipped -Because "Nonclustered keys over 900 bytes require SQL Server 2016 or later"
                return
            }
            $wideWarnings.Count | Should -Be 1
            # A check violation (547) keeps the key out of SQL Server's error text even in a transcript.
            $wideWarnings[0] | Should -BeLike "*Could not save a deterministic value for ?Code?*WideCode*SQL Server error 547*"
            $wideWarnings[0] | Should -Not -BeLike "*AAAAAAAAAA*"
            $wideResults.Count | Should -Be 0
            $wideRows.Code | Should -BeExactly @(("B" * 900), ("A" * 901))
            $wideCopy.Code | Should -BeExactly ("B" * 900)
            Get-ChildItem -Path $widePath -Filter "*.Dictionary.csv" | Should -BeNullOrEmpty
        }

        Context "When the failing table comes after a masked table" {
            BeforeDiscovery {
                $failureModes = @(
                    @{ Mode = "warning mode"; ThrowOnError = $false; FailAction = $false }
                    @{ Mode = "exception mode"; ThrowOnError = $true; FailAction = $false }
                    @{ Mode = "warning mode after an action fails"; ThrowOnError = $false; FailAction = $true }
                )
            }

            BeforeAll {
                if (-not $supportsWideIndex) {
                    return
                }
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
                $splatEarlierMask = $splatWideMask.Clone()
                $splatEarlierMask.FilePath = Join-Path $widePath "earlier.json"
                $earlierConfig = Get-Content -Path $wideFile.FullName -Raw | ConvertFrom-Json
                $earlierConfig.Tables = @($earlierConfig.Tables | Sort-Object Name -Descending)
                $earlierConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $splatEarlierMask.FilePath
                # The standard update commits before this action fails. There is still a mapping to export.
                $quantityColumn.Action = [PSCustomObject]@{
                    Category = "Number"
                    Type     = "Divide"
                    Value    = 0
                }
                $earlierConfig.Tables[0].Columns = @($earlierConfig.Tables[0].Columns) + $quantityColumn
                $earlierActionPath = Join-Path $widePath "earlier-action.json"
                $earlierConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $earlierActionPath
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            BeforeEach {
                if ($supportsWideIndex) {
                    $splatEarlierQuery = $splatWideQuery.Clone()
                    $splatEarlierQuery.Query = "UPDATE dbo.WideCopy SET Code = 'earlier'"
                    $null = Invoke-DbaQuery @splatEarlierQuery -EnableException
                }
            }

            It "Exports only the earlier table's mapping in <Mode>" -ForEach $failureModes {
                if (-not $supportsWideIndex) {
                    Set-ItResult -Skipped -Because "Nonclustered keys over 900 bytes require SQL Server 2016 or later"
                    return
                }
                $splatCaseMask = $splatEarlierMask.Clone()
                $splatCaseMask.DictionaryExportPath = Join-Path $widePath $Mode
                if ($ThrowOnError) {
                    { Invoke-DbaDbDataMasking @splatCaseMask -EnableException } | Should -Throw "*Could not save a deterministic value*WideCode*SQL Server error*"
                } else {
                    if ($FailAction) {
                        $splatCaseMask.FilePath = $earlierActionPath
                    }
                    $earlierResults = @(Invoke-DbaDbDataMasking @splatCaseMask)
                    ($WarnVar -join " ") | Should -BeLike "*Could not save a deterministic value*WideCode*SQL Server error*"
                    if ($FailAction) {
                        ($WarnVar -join " ") | Should -BeLike "*Error updating dbo.WideCopy*"
                        ($earlierResults | Where-Object Table -eq "WideCopy").Status | Should -Be "Failed"
                    } else {
                        ($earlierResults | Where-Object Table -eq "WideCopy").Status | Should -Be "Successful"
                    }
                }
                $splatEarlierQuery.Query = "SELECT Code FROM dbo.WideCode ORDER BY Id"
                @(Invoke-DbaQuery @splatEarlierQuery).Code | Should -BeExactly @(("B" * 900), ("A" * 901))
                $splatEarlierQuery.Query = "SELECT Code FROM dbo.WideCopy"
                $earlierValue = (Invoke-DbaQuery @splatEarlierQuery).Code
                $earlierValue | Should -Match "^[0-9]{1,3}$"
                $earlierFile = Get-ChildItem -Path $splatCaseMask.DictionaryExportPath -Filter "*.Dictionary.csv"
                $earlierFile | Should -Not -BeNullOrEmpty
                $earlierDictionary = @(Import-Csv -Path $earlierFile.FullName)
                $earlierDictionary.Count | Should -Be 1
                $earlierDictionary[0].ValueKey | Should -BeExactly "earlier"
                $earlierDictionary[0].NewValue | Should -BeExactly $earlierValue
            }

            Context "When SQL Server rejects both the standard update and the action" {
                BeforeDiscovery {
                    $mixedCases = @(
                        @{ Scenario = "a separate update without a key"; OtherCode = ""; RowsPerBatch = 1 }
                        @{ Scenario = "a separate update with a key"; OtherCode = "accepted"; RowsPerBatch = 1 }
                        @{ Scenario = "a committed update in the rejected batch"; OtherCode = "accepted"; RowsPerBatch = 2 }
                        @{ Scenario = "reusing a key from a rejected row"; OtherCode = "original"; RowsPerBatch = 1 }
                        @{ Scenario = "using an imported key"; OtherCode = "imported"; RowsPerBatch = 2 }
                        @{ Scenario = "preparing keys for a unique index"; OtherCode = "indexed"; RowsPerBatch = 2 }
                    )
                }

                BeforeEach {
                    if (-not $supportsWideIndex) {
                        return
                    }
                    # Save a real export for a different key at the same destination.
                    $splatRejectedMask = $splatEarlierMask.Clone()
                    $splatRejectedMask.DictionaryExportPath = Join-Path $widePath "rejected"
                    $null = Invoke-DbaDbDataMasking @splatRejectedMask -ExcludeTable "WideCode" -EnableException

                    $splatEarlierQuery.Query = @"
UPDATE dbo.WideCopy SET Code = 'original';
ALTER TABLE dbo.WideCopy ADD CONSTRAINT CK_WideCopy_Code CHECK (Qty <> 8 OR Code = 'original');
"@
                    $null = Invoke-DbaQuery @splatEarlierQuery -EnableException
                    $splatRejectedMask.FilePath = $earlierActionPath
                }

                AfterEach {
                    if ($supportsWideIndex) {
                        $splatEarlierQuery.Query = @"
DROP INDEX IF EXISTS IX_WideCopy_Code ON dbo.WideCopy;
ALTER TABLE dbo.WideCopy DROP CONSTRAINT CK_WideCopy_Code;
DELETE FROM dbo.WideCopy WHERE Qty = 9;
"@
                        $null = Invoke-DbaQuery @splatEarlierQuery -EnableException -ErrorAction SilentlyContinue
                    }
                }

                It "Preserves the previous export when no update committed before the dictionary failure" {
                    if (-not $supportsWideIndex) {
                        Set-ItResult -Skipped -Because "Nonclustered keys over 900 bytes require SQL Server 2016 or later"
                        return
                    }
                    $savedFile = Get-ChildItem -Path $splatRejectedMask.DictionaryExportPath -Filter "*.Dictionary.csv"
                    $savedCsv = Get-Content -Path $savedFile.FullName -Raw
                    $null = Invoke-DbaDbDataMasking @splatRejectedMask
                    @($WarnVar | Where-Object { "$PSItem" -like "*Error updating dbo.WideCopy*" }).Count | Should -Be 2
                    ($WarnVar -join " ") | Should -BeLike "*Could not save a deterministic value*WideCode*SQL Server error*"
                    $splatEarlierQuery.Query = "SELECT Code FROM dbo.WideCopy"
                    (Invoke-DbaQuery @splatEarlierQuery -EnableException).Code | Should -BeExactly "original"
                    Get-Content -Path $savedFile.FullName -Raw | Should -BeExactly $savedCsv
                }

                It "Exports only applied mappings after <Scenario>" -ForEach $mixedCases {
                    if (-not $supportsWideIndex) {
                        Set-ItResult -Skipped -Because "Nonclustered keys over 900 bytes require SQL Server 2016 or later"
                        return
                    }
                    $savedFile = Get-ChildItem -Path $splatRejectedMask.DictionaryExportPath -Filter "*.Dictionary.csv"
                    $savedCsv = Get-Content -Path $savedFile.FullName -Raw
                    $splatEarlierQuery.Query = "INSERT dbo.WideCopy (Code, Qty) VALUES ('$OtherCode', 9)"
                    $null = Invoke-DbaQuery @splatEarlierQuery -EnableException
                    # In a shared batch the first statement commits before the second fails.
                    # For a repeated key, make the rejected statement generate the mapping.
                    $mixedConfig = Get-Content -Path $earlierActionPath -Raw | ConvertFrom-Json
                    $rowOrder = if ($OtherCode -eq "original") { "ASC" } else { "DESC" }
                    $mixedConfig.Tables[0].FilterQuery = "SELECT Id, Code, Qty FROM dbo.WideCopy ORDER BY Qty $rowOrder"
                    if ($OtherCode -eq "imported") {
                        $splatRejectedMask.DictionaryFilePath = Join-Path $widePath "imported.csv"
                        @("ValueKey,NewValue", "imported,777") | Set-Content -Path $splatRejectedMask.DictionaryFilePath
                    } elseif ($OtherCode -eq "indexed") {
                        $splatEarlierQuery.Query = "CREATE UNIQUE NONCLUSTERED INDEX IX_WideCopy_Code ON dbo.WideCopy (Code, Id)"
                        $null = Invoke-DbaQuery @splatEarlierQuery -EnableException
                        $mixedConfig.Tables[0].HasUniqueIndex = $true
                    }
                    $splatRejectedMask.FilePath = Join-Path $widePath "mixed.json"
                    $mixedConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $splatRejectedMask.FilePath
                    $splatRejectedMask.BatchSize = $RowsPerBatch

                    $null = Invoke-DbaDbDataMasking @splatRejectedMask
                    @($WarnVar | Where-Object { "$PSItem" -like "*Error updating dbo.WideCopy*" }).Count | Should -Be 2
                    ($WarnVar -join " ") | Should -BeLike "*Could not save a deterministic value*WideCode*SQL Server error*"
                    $splatEarlierQuery.Query = "SELECT Code FROM dbo.WideCopy ORDER BY Qty DESC"
                    $mixedRows = @(Invoke-DbaQuery @splatEarlierQuery -EnableException)
                    $mixedRows.Count | Should -Be 2
                    $mixedRows[0].Code | Should -Match "^[0-9]{1,3}$"
                    $mixedRows[1].Code | Should -BeExactly "original"
                    if ($OtherCode -eq "imported") {
                        $mixedRows[0].Code | Should -BeExactly "777"
                    }
                    if ($OtherCode) {
                        $mixedExport = @(Import-Csv -Path $savedFile.FullName)
                        $mixedExport.Count | Should -Be 1
                        $mixedExport[0].ValueKey | Should -BeExactly $OtherCode
                        $mixedExport[0].NewValue | Should -BeExactly $mixedRows[0].Code
                    } else {
                        Get-Content -Path $savedFile.FullName -Raw | Should -BeExactly $savedCsv
                    }
                }
            }
        }

        Context "When only the 900-character key remains" {
            BeforeAll {
                if (-not $supportsWideIndex) {
                    return
                }
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
                $splatWideQuery.Query = "DELETE FROM dbo.WideCode WHERE LEN(Code) = 901; UPDATE dbo.WideCopy SET Code = REPLICATE('B', 900)"
                $null = Invoke-DbaQuery @splatWideQuery
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

                $fittingResults = @(Invoke-DbaDbDataMasking @splatWideMask)
                $fittingWarnings = $WarnVar
                $splatWideQuery.Query = "SELECT Code FROM dbo.WideCode UNION ALL SELECT Code FROM dbo.WideCopy"
                $fittingRows = @(Invoke-DbaQuery @splatWideQuery)
                $wideDictionary = @(Import-Csv -Path (Get-ChildItem -Path $widePath -Filter "*.Dictionary.csv").FullName)
            }

            It "Reuses and exports the 900-character key across tables" {
                if (-not $supportsWideIndex) {
                    Set-ItResult -Skipped -Because "Nonclustered keys over 900 bytes require SQL Server 2016 or later"
                    return
                }
                $fittingWarnings | Should -BeNullOrEmpty
                ($fittingResults | Where-Object Table -in "WideCode", "WideCopy").Status | Should -Be @("Successful", "Successful")
                $fittingRows.Count | Should -Be 2
                $fittingRows[0].Code | Should -MatchExactly "^[XY]{950}$"
                $fittingRows[1].Code | Should -BeExactly $fittingRows[0].Code
                $wideDictionary.Count | Should -Be 1
                $wideDictionary[0].ValueKey | Should -BeExactly ("B" * 900)
                $wideDictionary[0].NewValue | Should -BeExactly $fittingRows[0].Code
            }
        }
    }

    Context "When distinct float keys have the same default SQL text" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $floatPath = Join-Path $tempPath "float"
            $null = New-Item -Path $floatPath -ItemType Directory
            $floatInsert = "INSERT INTO dbo.FloatReading (Measurement) VALUES (1.2345671E-10), (1.2345672E-10)"
            $splatFloatQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = "CREATE TABLE dbo.FloatReading (Id INT IDENTITY PRIMARY KEY, Measurement FLOAT NOT NULL UNIQUE); $floatInsert"
            }
            $null = Invoke-DbaQuery @splatFloatQuery
            $splatFloatQuery.Query = "SELECT Measurement FROM dbo.FloatReading ORDER BY Id"
            $floatBefore = @(Invoke-DbaQuery @splatFloatQuery)
            $splatFloatConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "FloatReading"
                Column      = "Measurement"
                Path        = $floatPath
            }
            $floatFile = New-DbaDbMaskingConfig @splatFloatConfig
            $floatConfig = Get-Content -Path $floatFile.FullName -Raw | ConvertFrom-Json
            $floatColumn = $floatConfig.Tables[0].Columns | Where-Object Name -eq "Measurement"
            $floatColumn.MaskingType = "Random"
            $floatColumn.SubType = "Number"
            $floatColumn.MinValue = 1
            $floatColumn.MaxValue = 100
            $floatColumn.Deterministic = $true
            $floatConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $floatFile.FullName
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatFloatMask = @{
                SqlInstance          = $TestConfig.InstanceSingle
                Database             = $dbName
                FilePath             = $floatFile.FullName
                DictionaryExportPath = $floatPath
            }
            $floatResult = @(Invoke-DbaDbDataMasking @splatFloatMask)
            $floatWarning = $WarnVar
            $floatAfter = @(Invoke-DbaQuery @splatFloatQuery)
            $floatCsv = Get-ChildItem -Path $floatPath -Filter "*.Dictionary.csv"
            $floatDictionary = @(Import-Csv -Path $floatCsv.FullName)

            # A different range makes a missing mapping visible on every run.
            $splatResetFloat = $splatFloatQuery.Clone()
            $splatResetFloat.Query = "TRUNCATE TABLE dbo.FloatReading; $floatInsert"
            $null = Invoke-DbaQuery @splatResetFloat -EnableException
            $floatColumn.MinValue = 101
            $floatColumn.MaxValue = 200
            $floatConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $floatFile.FullName
            $splatFloatMask.Remove("DictionaryExportPath")
            $splatFloatMask.DictionaryFilePath = $floatCsv.FullName
            $floatReplay = @(Invoke-DbaDbDataMasking @splatFloatMask)
            $floatReplayWarning = $WarnVar
            $floatReplayed = @(Invoke-DbaQuery @splatFloatQuery)
        }

        It "Exports both exact source values with their replacements" {
            $floatWarning | Should -BeNullOrEmpty
            ($floatResult | Where-Object Table -eq "FloatReading").Status | Should -Be "Successful"
            $floatDictionary.Count | Should -Be 2
            for ($i = 0; $i -lt $floatBefore.Count; $i++) {
                $measurement = $floatBefore[$i].Measurement
                $mapping = $floatDictionary | Where-Object { [double]::Parse($PSItem.ValueKey, [cultureinfo]::InvariantCulture) -eq $measurement }
                $floatAfter[$i].Measurement | Should -BeGreaterOrEqual 1
                $floatAfter[$i].Measurement | Should -Be ([double]$mapping.NewValue)
            }
        }

        It "Replays the same two float mappings from CSV" {
            $floatReplayWarning | Should -BeNullOrEmpty
            ($floatReplay | Where-Object Table -eq "FloatReading").Status | Should -Be "Successful"
            $floatReplayed.Measurement | Should -Be $floatAfter.Measurement
        }
    }

    Context "When a CSV has legacy float keys" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $legacyPath = Join-Path $tempPath "legacy-float"
            $null = New-Item -Path $legacyPath -ItemType Directory
            $splatLegacyQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = @"
CREATE TABLE dbo.LegacyFloat (
    Id INT IDENTITY PRIMARY KEY,
    IndexedValue FLOAT NOT NULL UNIQUE,
    PlainValue FLOAT NOT NULL
);
INSERT INTO dbo.LegacyFloat (IndexedValue, PlainValue)
VALUES (0.1, 0.1), (0.2, 0.2), (1E-05, 1E-05), (0.3, 0.3),
       (1.2345671E-10, 1.2345671E-10), (1.2345672E-10, 1.2345672E-10);
"@
            }
            $null = Invoke-DbaQuery @splatLegacyQuery
            $splatLegacyConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "LegacyFloat"
                Path        = $legacyPath
            }
            $legacyFile = New-DbaDbMaskingConfig @splatLegacyConfig
            $legacyConfig = Get-Content -Path $legacyFile.FullName -Raw | ConvertFrom-Json
            foreach ($legacyColumn in $legacyConfig.Tables[0].Columns) {
                $legacyColumn.MaskingType = "Random"
                $legacyColumn.SubType = "Number"
                $legacyColumn.MinValue = 101
                $legacyColumn.MaxValue = 200
                $legacyColumn.Deterministic = $true
            }
            $legacyConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $legacyFile.FullName
            $legacyCsv = Join-Path $legacyPath "legacy.csv"
            Set-Content -Path $legacyCsv -Value @(
                "ValueKey,NewValue",
                "0.1,42",
                "0.2,43",
                "0.20000000000000001,44",
                "1e-005,45",
                "0.3,46",
                "0.30,47",
                "1.23457e-010,48",
                "other,49"
            )
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatLegacyMask = @{
                SqlInstance        = $TestConfig.InstanceSingle
                Database           = $dbName
                FilePath           = $legacyFile.FullName
                DictionaryFilePath = $legacyCsv
            }
            $legacyResult = @(Invoke-DbaDbDataMasking @splatLegacyMask)
            $legacyWarning = $WarnVar
            $splatLegacyQuery.Query = "SELECT IndexedValue, PlainValue FROM dbo.LegacyFloat ORDER BY Id"
            $legacyRows = @(Invoke-DbaQuery @splatLegacyQuery)
        }

        It "Uses an exact key first and accepts an unambiguous decimal or exponent on a miss" {
            $legacyWarning | Should -BeNullOrEmpty
            ($legacyResult | Where-Object Table -eq "LegacyFloat").Status | Should -Be "Successful"
            $legacyRows.Count | Should -Be 6
            $legacyRows[0].IndexedValue | Should -Be 42
            $legacyRows[1].IndexedValue | Should -Be 44
            $legacyRows[2].IndexedValue | Should -Be 45
            $legacyRows.PlainValue | Should -Be $legacyRows.IndexedValue
        }

        It "Generates new values for ambiguous spellings and rounded keys that do not round-trip" {
            foreach ($legacyRow in $legacyRows[3..5]) {
                $legacyRow.IndexedValue | Should -BeGreaterOrEqual 101
            }
        }
    }

    Context "When a CSV has text codes that parse as floats" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $mixedPath = Join-Path $tempPath "mixed-keys"
            $null = New-Item -Path $mixedPath -ItemType Directory
            $splatMixedQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = @"
CREATE TABLE dbo.MixedKeys (
    Id INT IDENTITY PRIMARY KEY,
    Code VARCHAR(12) NOT NULL,
    IndexedValue FLOAT NOT NULL UNIQUE,
    PlainValue FLOAT NOT NULL
);
INSERT INTO dbo.MixedKeys (Code, IndexedValue, PlainValue)
VALUES ('00123', 123, 456), ('00456', 456, 123), ('0.40', 0.4, 12), ('1.2e+001', 12, 0.4);
"@
            }
            $null = Invoke-DbaQuery @splatMixedQuery
            $splatMixedConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "MixedKeys"
                Path        = $mixedPath
            }
            $mixedFile = New-DbaDbMaskingConfig @splatMixedConfig
            $mixedConfig = Get-Content -Path $mixedFile.FullName -Raw | ConvertFrom-Json
            foreach ($mixedColumn in $mixedConfig.Tables[0].Columns) {
                $mixedColumn.Deterministic = $true
                if ($mixedColumn.ColumnType -eq "float") {
                    $mixedColumn.MaskingType = "Random"
                    $mixedColumn.SubType = "Number"
                    $mixedColumn.MinValue = 201
                    $mixedColumn.MaxValue = 300
                }
            }
            $mixedConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $mixedFile.FullName
            $mixedCsv = Join-Path $mixedPath "codes.csv"
            Set-Content -Path $mixedCsv -Value @(
                "ValueKey,NewValue",
                "00123,ABCDE",
                "00456,98765",
                "0.40,87654",
                "1.2e+001,76543"
            )
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatMixedMask = @{
                SqlInstance        = $TestConfig.InstanceSingle
                Database           = $dbName
                FilePath           = $mixedFile.FullName
                DictionaryFilePath = $mixedCsv
            }
            $mixedResult = @(Invoke-DbaDbDataMasking @splatMixedMask)
            $mixedWarning = $WarnVar
            $splatMixedQuery.Query = "SELECT Code, IndexedValue, PlainValue FROM dbo.MixedKeys ORDER BY Id"
            $mixedRows = @(Invoke-DbaQuery @splatMixedQuery)
        }

        It "Keeps the text mappings separate from indexed and ordinary float values" {
            $mixedWarning | Should -BeNullOrEmpty
            ($mixedResult | Where-Object Table -eq "MixedKeys").Status | Should -Be "Successful"
            $mixedRows.Code | Should -BeExactly @("ABCDE", "98765", "87654", "76543")
            foreach ($mixedRow in $mixedRows) {
                $mixedRow.IndexedValue | Should -BeGreaterOrEqual 201
                $mixedRow.IndexedValue | Should -BeLessOrEqual 300
            }
            $mixedRows.PlainValue | Should -Be $mixedRows[1, 0, 3, 2].IndexedValue
        }
    }

    Context "When importing deterministic mappings for a unique index" {
        BeforeDiscovery {
            $importModes = @(
                @{ Mode = "warning"; ThrowOnError = $false }
                @{ Mode = "exception"; ThrowOnError = $true }
            )
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $lockerPath = Join-Path $tempPath "locker"
            $null = New-Item -Path $lockerPath -ItemType Directory
            $splatLockerQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Query       = @"
CREATE TABLE dbo.Locker (
    Id INT IDENTITY PRIMARY KEY,
    Tenant INT NOT NULL,
    Code VARCHAR(5) NOT NULL,
    CONSTRAINT UQ_Locker_Tenant_Code UNIQUE (Tenant, Code)
);
INSERT INTO dbo.Locker (Tenant, Code) VALUES (1, 'AB'), (2, 'AB ');
"@
            }
            $null = Invoke-DbaQuery @splatLockerQuery
            $splatLockerConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Table       = "Locker"
                Column      = "Code"
                Path        = $lockerPath
            }
            $lockerFile = New-DbaDbMaskingConfig @splatLockerConfig
            $lockerConfig = Get-Content -Path $lockerFile.FullName -Raw | ConvertFrom-Json
            $lockerColumn = $lockerConfig.Tables[0].Columns | Where-Object Name -eq "Code"
            $lockerColumn.MaskingType = "Random"
            $lockerColumn.SubType = "Shuffle"
            $lockerColumn.Deterministic = $true
            $lockerConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $lockerFile.FullName
            $lockerCsv = Join-Path $lockerPath "locker.csv"
            $splatLockerMask = @{
                SqlInstance        = $TestConfig.InstanceSingle
                Database           = $dbName
                FilePath           = $lockerFile.FullName
                DictionaryFilePath = $lockerCsv
                WarningAction      = "SilentlyContinue"
            }
            $splatLockerQuery.Query = "SELECT Code FROM dbo.Locker ORDER BY Id"
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        BeforeEach {
            $splatResetLocker = $splatLockerQuery.Clone()
            $splatResetLocker.Query = "UPDATE dbo.Locker SET Code = CASE WHEN Tenant = 1 THEN 'AB' ELSE 'AB ' END"
            $null = Invoke-DbaQuery @splatResetLocker -EnableException
        }

        It "Uses the supplied mapping alongside a 900-character legacy key in <Mode> mode" -ForEach $importModes {
            # Losing the file to a narrower key would shuffle AB to BA instead of using XY.
            $legacyDictionary = @(
                "ValueKey,NewValue",
                "AB,XY",
                "$("L" * 900),$("Z" * 4000)"
            )
            Set-Content -Path $lockerCsv -Value $legacyDictionary
            $lockerResults = @(Invoke-DbaDbDataMasking @splatLockerMask -EnableException:$ThrowOnError)
            $WarnVar | Should -BeNullOrEmpty
            $lockerResults.Count | Should -Be 1
            $lockerResults[0].Status | Should -Be "Successful"
            @(Invoke-DbaQuery @splatLockerQuery).Code | Should -BeExactly @("XY", "XY")
        }

        It "Leaves both tenants unchanged when a 901-character key rolls back the file in <Mode> mode" -ForEach $importModes {
            $oversizeDictionary = @(
                "ValueKey,NewValue",
                "AB,XY",
                "$("L" * 901),ZZ"
            )
            Set-Content -Path $lockerCsv -Value $oversizeDictionary
            if ($ThrowOnError) {
                { Invoke-DbaDbDataMasking @splatLockerMask -EnableException } | Should -Throw "*Could not import dictionary file*SQL Server error 547*"
            } else {
                $lockerResults = @(Invoke-DbaDbDataMasking @splatLockerMask)
                $lockerWarnings = @($WarnVar)
                $lockerResults.Count | Should -Be 0
                $lockerWarnings.Count | Should -Be 1
                $lockerWarnings[0] | Should -BeLike "*Could not import dictionary file*SQL Server error 547*"
                $lockerWarnings[0] | Should -Not -BeLike "*LLLLLLLLLL*"
            }
            @(Invoke-DbaQuery @splatLockerQuery).Code | Should -BeExactly @("AB", "AB ")
        }

        It "Stops before masking when a supplied dictionary is missing" {
            $splatMissing = $splatLockerMask.Clone()
            Set-Content -Path $lockerCsv -Value @("ValueKey,NewValue", "AB,XY")
            $splatMissing.DictionaryFilePath = @(
                $lockerCsv,
                (Join-Path $lockerPath "missing.csv")
            )
            $missingResults = @(Invoke-DbaDbDataMasking @splatMissing)
            $missingWarnings = @($WarnVar)
            $missingResults.Count | Should -Be 0
            ($missingWarnings -join " ") | Should -BeLike "*Could not import dictionary file*missing.csv*"
            @(Invoke-DbaQuery @splatLockerQuery).Code | Should -BeExactly @("AB", "AB ")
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
            # A generated false must survive as a bit just like a generated true.
            $bitData.Count | Should -Be 2
            $bitData[0].Flag | Should -BeOfType [bool]
            $bitData[1].Flag | Should -Be $bitData[0].Flag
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

        Context "When all three Cyrillic keys are deterministic" {
            BeforeAll {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
                $splatCodePageSetup.Query = "SELECT Id, Name INTO dbo.OriginalWord FROM dbo.Word"
                $null = Invoke-DbaQuery @splatCodePageSetup
                $codePageColumn.Deterministic = $true
                $codePageConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $codePageConfigPath
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

                $splatCodePageMasking.DictionaryExportPath = $codePagePath
                $wordResult = @(Invoke-DbaDbDataMasking @splatCodePageMasking)
                $wordWarning = $WarnVar
                $written = @(Invoke-DbaQuery @splatCodePageData)
                $wordFile = Get-ChildItem -Path $codePagePath -Filter "*.Dictionary.csv"
                $dictionary = @(Import-Csv -Path $wordFile.FullName)

                $splatCodePageSetup.Query = "UPDATE w SET Name = o.Name FROM dbo.Word w JOIN dbo.OriginalWord o ON o.Id = w.Id"
                $null = Invoke-DbaQuery @splatCodePageSetup -EnableException
                $codePageColumn.SubType = "Number"
                $codePageConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $codePageConfigPath
                $splatCodePageMasking.Remove("DictionaryExportPath")
                $splatCodePageMasking.DictionaryFilePath = $wordFile.FullName
                $wordReplay = @(Invoke-DbaDbDataMasking @splatCodePageMasking)
                $wordReplayWarning = $WarnVar
                $replayedWords = @(Invoke-DbaQuery @splatCodePageData)
            }

            It "Exports each word with its own replacement" {
                $wordWarning | Should -BeNullOrEmpty
                ($wordResult | Where-Object Table -eq "Word").Status | Should -Be "Successful"
                $dictionary.Count | Should -Be 3
                for ($i = 0; $i -lt $codePageData.Count; $i++) {
                    $sourceWord = $codePageData[$i].Name
                    ($dictionary | Where-Object ValueKey -ceq $sourceWord).NewValue | Should -BeExactly $written[$i].Name
                    $written[$i].Name | Should -Not -BeExactly $sourceWord
                    ($written[$i].Name.ToCharArray() | Sort-Object) -join "" | Should -BeExactly (($sourceWord.ToCharArray() | Sort-Object) -join "")
                }
            }

            It "Replays all Cyrillic keys and replacements from CSV" {
                $wordReplayWarning | Should -BeNullOrEmpty
                ($wordReplay | Where-Object Table -eq "Word").Status | Should -Be "Successful"
                $replayedWords.Name | Should -BeExactly $written.Name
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
