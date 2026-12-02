#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "New-DbaDbMaskingConfig",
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
                "Column",
                "Path",
                "Locale",
                "CharacterString",
                "SampleCount",
                "KnownNameFilePath",
                "PatternFilePath",
                "ExcludeDefaultKnownName",
                "ExcludeDefaultPattern",
                "Force",
                "InputObject",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    InModuleScope dbatools {
        Context "Known names" {
            BeforeAll {
                function New-MockMaskingDatabase {
                    param(
                        [string]$ColumnName,
                        [string]$DataTypeName = "nvarchar",
                        [int]$MaximumLength = 20
                    )

                    $mockServer = [PSCustomObject]@{
                        Name               = "sql1"
                        ComputerName       = "sql1"
                        ServiceName        = "MSSQLSERVER"
                        DomainInstanceName = "sql1"
                        VersionMajor       = 15
                    }
                    [PSCustomObject]@{
                        Name   = "db1"
                        Parent = $mockServer
                        Tables = @(
                            [PSCustomObject]@{
                                Name    = "Customer"
                                Schema  = "dbo"
                                Indexes = @()
                                Columns = @(
                                    [PSCustomObject]@{
                                        Name                = $ColumnName
                                        Identity            = $false
                                        IsForeignKey        = $false
                                        Computed            = $false
                                        GeneratedAlwaysType = "None"
                                        InPrimaryKey        = $false
                                        Nullable            = $true
                                        DataType            = [PSCustomObject]@{
                                            Name          = $DataTypeName
                                            SqlDataType   = $DataTypeName
                                            MaximumLength = $MaximumLength
                                            NumericScale  = 0
                                        }
                                    }
                                )
                            }
                        )
                    }
                }

                function Get-MockMaskingColumn {
                    param(
                        [object]$File
                    )

                    (Get-Content -Path $File.FullName -Raw | ConvertFrom-Json).Tables.Columns
                }
            }

            It "uses the custom known names in -KnownNameFilePath next to the default ones" {
                $customKnownNameFile = Join-Path -Path $TestDrive -ChildPath "custom-knownnames.json"
                Set-Content -Path $customKnownNameFile -Value '[{ "Name": "Shoe size", "Category": "Personal", "Pattern": ["^ShoeSize$"], "MaskingType": "Lorem", "MaskingSubType": "Word" }]'
                $mockDatabase = New-MockMaskingDatabase -ColumnName "ShoeSize"
                Mock Get-DbaDatabase { $mockDatabase }

                # -ExcludeDefaultPattern, so that no rows are read
                $splatConfig = @{
                    SqlInstance           = "sql1"
                    Database              = "db1"
                    Path                  = $TestDrive
                    KnownNameFilePath     = $customKnownNameFile
                    ExcludeDefaultPattern = $true
                }
                $file = New-DbaDbMaskingConfig @splatConfig
                $column = Get-MockMaskingColumn -File $file

                $column.MaskingType | Should -Be "Lorem"
                $column.SubType | Should -Be "Word"
            }

            It "finds the column name <ColumnName> with a non-ASCII letter as <ExpectedSubType>" -ForEach @(
                # Built from code points, so that the test file itself stays ASCII for Windows PowerShell
                @{ ColumnName = "K$([char]0x00F6)n"; ExpectedSubType = "Gender" }
                @{ ColumnName = "F$([char]0x00F6)rnamn"; ExpectedSubType = "FirstName" }
            ) {
                $mockDatabase = New-MockMaskingDatabase -ColumnName $ColumnName
                Mock Get-DbaDatabase { $mockDatabase }

                $splatConfig = @{
                    SqlInstance           = "sql1"
                    Database              = "db1"
                    Path                  = $TestDrive
                    ExcludeDefaultPattern = $true
                }
                $file = New-DbaDbMaskingConfig @splatConfig
                $column = Get-MockMaskingColumn -File $file

                $column.Name | Should -Be $ColumnName
                $column.SubType | Should -Be $ExpectedSubType
            }

            It "masks the <DataTypeName> column <ColumnName> as <ExpectedType>/<ExpectedSubType>" -ForEach @(
                # Person/Gender, Phone/PhoneNumber and Person/DateOfBirth do not produce numbers, so the data type decides
                @{ ColumnName = "Kon"; DataTypeName = "tinyint"; MaximumLength = 1; ExpectedType = "Random"; ExpectedSubType = "Number" }
                @{ ColumnName = "K$([char]0x00F6)n"; DataTypeName = "tinyint"; MaximumLength = 1; ExpectedType = "Random"; ExpectedSubType = "Number" }
                @{ ColumnName = "Gender"; DataTypeName = "bit"; MaximumLength = 1; ExpectedType = "Random"; ExpectedSubType = "Bool" }
                # Random/Number takes Int32 bounds, so a bigint gets Random/Long
                @{ ColumnName = "Telefon"; DataTypeName = "bigint"; MaximumLength = 8; ExpectedType = "Random"; ExpectedSubType = "Long" }
                @{ ColumnName = "Fodelsedatum"; DataTypeName = "int"; MaximumLength = 4; ExpectedType = "Random"; ExpectedSubType = "Number" }
                # Random/Int produces numbers within the int bounds, so the National ID recommendation stays
                @{ ColumnName = "Personnummer"; DataTypeName = "int"; MaximumLength = 4; ExpectedType = "Random"; ExpectedSubType = "Int" }
                # but Random/Int cannot take the bigint MaxValue
                @{ ColumnName = "Personnummer"; DataTypeName = "bigint"; MaximumLength = 8; ExpectedType = "Random"; ExpectedSubType = "Long" }
                # Finance/CreditcardNumber generates a formatted string
                @{ ColumnName = "CreditCardNumber"; DataTypeName = "bigint"; MaximumLength = 8; ExpectedType = "Random"; ExpectedSubType = "Long" }
                # Invoke-DbaDbDataMasking shuffles the digits of a numeric column for Random/String, so the Other recommendation stays
                @{ ColumnName = "LegacyGuid"; DataTypeName = "int"; MaximumLength = 4; ExpectedType = "Random"; ExpectedSubType = "String" }
            ) {
                $mockDatabase = New-MockMaskingDatabase -ColumnName $ColumnName -DataTypeName $DataTypeName -MaximumLength $MaximumLength
                Mock Get-DbaDatabase { $mockDatabase }

                $splatConfig = @{
                    SqlInstance           = "sql1"
                    Database              = "db1"
                    Path                  = $TestDrive
                    ExcludeDefaultPattern = $true
                }
                $file = New-DbaDbMaskingConfig @splatConfig
                $column = Get-MockMaskingColumn -File $file

                $column.Name | Should -Be $ColumnName
                $column.ColumnType | Should -Be $DataTypeName
                $column.MaskingType | Should -Be $ExpectedType
                $column.SubType | Should -Be $ExpectedSubType
            }

            It "masks the <DataTypeName> column with the custom rule <MaskingType>/<MaskingSubType> as <ExpectedType>/<ExpectedSubType>" -ForEach @(
                # A shuffle of the existing digits and the generators that take decimal bounds can write the column
                @{ DataTypeName = "int"; MaskingType = "Random"; MaskingSubType = "Shuffle"; ExpectedType = "Random"; ExpectedSubType = "Shuffle" }
                @{ DataTypeName = "tinyint"; MaskingType = "Random"; MaskingSubType = "String2"; ExpectedType = "Random"; ExpectedSubType = "String2" }
                @{ DataTypeName = "bigint"; MaskingType = "Finance"; MaskingSubType = "Amount"; ExpectedType = "Finance"; ExpectedSubType = "Amount" }
                @{ DataTypeName = "money"; MaskingType = "Commerce"; MaskingSubType = "Price"; ExpectedType = "Commerce"; ExpectedSubType = "Price" }
                # Finance/Account generates digits that are not bound by the column
                @{ DataTypeName = "smallint"; MaskingType = "Finance"; MaskingSubType = "Account"; ExpectedType = "Random"; ExpectedSubType = "Number" }
            ) {
                $customKnownNameFile = Join-Path -Path $TestDrive -ChildPath "custom-numeric-knownnames.json"
                Set-Content -Path $customKnownNameFile -Value "[{ ""Name"": ""Code"", ""Category"": ""Personal"", ""Pattern"": [""^Code$""], ""MaskingType"": ""$MaskingType"", ""MaskingSubType"": ""$MaskingSubType"" }]"
                $mockDatabase = New-MockMaskingDatabase -ColumnName "Code" -DataTypeName $DataTypeName -MaximumLength 4
                Mock Get-DbaDatabase { $mockDatabase }

                $splatConfig = @{
                    SqlInstance             = "sql1"
                    Database                = "db1"
                    Path                    = $TestDrive
                    KnownNameFilePath       = $customKnownNameFile
                    ExcludeDefaultKnownName = $true
                    ExcludeDefaultPattern   = $true
                }
                $file = New-DbaDbMaskingConfig @splatConfig
                $column = Get-MockMaskingColumn -File $file

                $column.MaskingType | Should -Be $ExpectedType
                $column.SubType | Should -Be $ExpectedSubType
            }
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # For all the backups that we want to clean up after the test, we create a directory that we can delete at the end.
        # Other files can be written there as well, maybe we change the name of that variable later. But for now we focus on backups.
        $backupPath = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
        $null = New-Item -Path $backupPath -ItemType Directory

        $maskingDbName = "dbatoolsci_maskconfig"
        $createPeopleTableSql = "CREATE TABLE [dbo].[people](
                    [fname] [varchar](50) NULL,
                    [lname] [varchar](50) NULL,
                    [dob] [datetime] NULL
                ) ON [PRIMARY]"
        $testDatabase = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $maskingDbName
        $testDatabase.Query($createPeopleTableSql)
        $insertPeopleDataSql = "INSERT INTO people (fname, lname, dob) VALUES ('Joe','Schmoe','2/2/2000')
                INSERT INTO people (fname, lname, dob) VALUES ('Jane','Schmee','2/2/1950')"
        $testDatabase.Query($insertPeopleDataSql)

        # bug 6934
        $testDatabase.Query("
                CREATE TABLE dbo.DbConfigTest
                (
                    id              SMALLINT      NOT NULL,
                    IPAddress       VARCHAR(100)  NOT NULL,
                    Address         VARCHAR(100)  NOT NULL,
                    StreetAddress   VARCHAR(100)  NOT NULL,
                    Street          VARCHAR(100)  NOT NULL
                );
                INSERT INTO dbo.DbConfigTest (id, IPAddress, Address, StreetAddress, Street)
                VALUES
                (1, '127.0.0.1', '123 Fake Street', '123 Fake Street', '123 Fake Street'),
                (2, '', '123 Fake Street', '123 Fake Street', '123 Fake Street'),
                (3, 'fe80::7df3:7015:89e9:fbed%15', '123 Fake Street', '123 Fake Street', '123 Fake Street')")

        # A gender code in a numeric column with a Nordic name, which matches the Gender known name
        $testDatabase.Query("
                CREATE TABLE dbo.Person
                (
                    Id  INT IDENTITY PRIMARY KEY,
                    Kon TINYINT NOT NULL
                );
                INSERT INTO dbo.Person (Kon)
                SELECT 1 + (n % 2) FROM (SELECT TOP (20) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n FROM sys.all_objects) AS numbers;")

        # bigint columns, one with a known name that takes the bigint bounds and two that cannot
        $testDatabase.Query("
                CREATE TABLE dbo.Account
                (
                    Id           INT IDENTITY PRIMARY KEY,
                    Balance      BIGINT NOT NULL,
                    Personnummer BIGINT NOT NULL,
                    Telefon      BIGINT NOT NULL
                );
                INSERT INTO dbo.Account (Balance, Personnummer, Telefon)
                SELECT -n, -1000 - n, -2000 - n FROM (SELECT TOP (20) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n FROM sys.all_objects) AS numbers;")

        # A four digit code that a constraint keeps at four digits, with distinct digits so that every shuffle fits
        $testDatabase.Query("
                CREATE TABLE dbo.Door
                (
                    Id  INT IDENTITY PRIMARY KEY,
                    Pin INT NOT NULL CONSTRAINT CK_Door_Pin CHECK (Pin BETWEEN 1000 AND 9999)
                );
                INSERT INTO dbo.Door (Pin)
                VALUES (1234), (5678), (1357), (2468), (9876), (4321), (8765), (7531), (8642), (6789),
                    (3456), (6543), (1928), (3746), (5162), (7384), (9152), (2635), (4817), (6293);")

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }
    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created objects.
        Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $maskingDbName

        # Remove the backup directory.
        Remove-Item -Path $backupPath -Recurse

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Command works" {
        It "Should output a file with specific content" {
            $splatMaskingConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Path        = $backupPath
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig

            $configResults.Directory.Name | Should -Match $CommandName
            $configResults.FullName | Should -FileContentMatch $maskingDbName
            $configResults.FullName | Should -FileContentMatch "fname"
        }

        It "Bug 6934: matching IPAddress, Address, and StreetAddress on known names" {
            $splatMaskingConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Table       = "DbConfigTest"
                Path        = $backupPath
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $jsonOutput = Get-Content $configResults.FullName | ConvertFrom-Json

            $jsonOutput.Tables.Columns[1].Name | Should -Be "IPAddress"
            $jsonOutput.Tables.Columns[1].MaskingType | Should -Be "Internet"
            $jsonOutput.Tables.Columns[1].SubType | Should -Be "Ip"

            $jsonOutput.Tables.Columns[2].Name | Should -Be "Address"
            $jsonOutput.Tables.Columns[2].MaskingType | Should -Be "Address"
            $jsonOutput.Tables.Columns[2].SubType | Should -Be "StreetAddress"

            $jsonOutput.Tables.Columns[3].Name | Should -Be "StreetAddress"
            $jsonOutput.Tables.Columns[3].MaskingType | Should -Be "Address"
            $jsonOutput.Tables.Columns[3].SubType | Should -Be "StreetAddress"

            $jsonOutput.Tables.Columns[4].Name | Should -Be "Street"
            $jsonOutput.Tables.Columns[4].MaskingType | Should -Be "Address"
            $jsonOutput.Tables.Columns[4].SubType | Should -Be "StreetAddress"
        }

        It "Generates a configuration that masks a gender code in a tinyint column" {
            $splatQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Query       = "SELECT Id, Kon FROM dbo.Person ORDER BY Id"
            }
            $before = @(Invoke-DbaQuery @splatQuery)

            $splatMaskingConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Table       = "Person"
                Path        = $backupPath
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $jsonOutput = Get-Content $configResults.FullName | ConvertFrom-Json
            $konColumn = $jsonOutput.Tables.Columns | Where-Object Name -eq "Kon"

            # Person/Gender would generate Male or Female, which cannot be written to a tinyint
            $konColumn.MaskingType | Should -Be "Random"
            $konColumn.SubType | Should -Be "Number"

            $splatMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                FilePath    = $configResults.FullName
            }
            $maskingResults = @(Invoke-DbaDbDataMasking @splatMasking)

            # Only the conversion warnings matter here. A table whose only unique index is on an identity column
            # also gets "The table does not have any indexes", which does not stop the masking.
            $WarnVar | Where-Object { "$PSItem" -match "convert" } | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Rows | Should -Be 20

            # Each of the 20 values stays the same by chance with a probability of 1 in 255
            $after = @(Invoke-DbaQuery @splatQuery)
            $changed = @(for ($i = 0; $i -lt $before.Count; $i++) {
                    if ($after[$i].Kon -ne $before[$i].Kon) {
                        $after[$i].Id
                    }
                })
            $changed.Count | Should -BeGreaterThan 0
        }

        It "Generates a configuration that masks bigint columns whether or not their known names fit the bigint bounds" {
            $splatQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Query       = "SELECT Id, Balance, Personnummer, Telefon FROM dbo.Account ORDER BY Id"
            }
            $before = @(Invoke-DbaQuery @splatQuery)

            # Finance/Amount takes decimal bounds, Random/Int (the National ID rule) takes Int32 bounds and
            # Phone/PhoneNumber generates a formatted string
            $customKnownNameFile = Join-Path -Path $backupPath -ChildPath "bigint-knownnames.json"
            Set-Content -Path $customKnownNameFile -Value '[
                { "Name": "Balance", "Category": "Financial", "Pattern": ["^Balance$"], "MaskingType": "Finance", "MaskingSubType": "Amount" },
                { "Name": "National ID", "Category": "Personal", "Pattern": ["^Personnummer$"], "MaskingType": "Random", "MaskingSubType": "Int" },
                { "Name": "Phone", "Category": "Communication", "Pattern": ["^Telefon$"], "MaskingType": "Phone", "MaskingSubType": "PhoneNumber" }
            ]'

            $splatMaskingConfig = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $maskingDbName
                Table                   = "Account"
                Path                    = $backupPath
                KnownNameFilePath       = $customKnownNameFile
                ExcludeDefaultKnownName = $true
                ExcludeDefaultPattern   = $true
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $jsonOutput = Get-Content $configResults.FullName | ConvertFrom-Json

            $balanceColumn = $jsonOutput.Tables.Columns | Where-Object Name -eq "Balance"
            $balanceColumn.MaskingType | Should -Be "Finance"
            $balanceColumn.SubType | Should -Be "Amount"
            $balanceColumn.MaxValue | Should -Be 9223372036854775807

            foreach ($columnName in "Personnummer", "Telefon") {
                $column = $jsonOutput.Tables.Columns | Where-Object Name -eq $columnName
                $column.MaskingType | Should -Be "Random"
                $column.SubType | Should -Be "Long"
                $column.MaxValue | Should -Be 9223372036854775807
            }

            # No -MaxValue, so the bigint bound from the configuration reaches the generator
            $splatMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                FilePath    = $configResults.FullName
            }
            $maskingResults = @(Invoke-DbaDbDataMasking @splatMasking)

            # A generator that cannot take the bounds gives "Failure" and leaves the column unmasked
            $WarnVar | Where-Object { "$PSItem" -match "Failure|convert" } | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Rows | Should -Be 20

            # The originals are negative and both generators start from the MinValue 1, so every value changes
            $after = @(Invoke-DbaQuery @splatQuery)
            $after.Count | Should -Be $before.Count
            for ($i = 0; $i -lt $before.Count; $i++) {
                $after[$i].Balance | Should -Not -Be $before[$i].Balance
                $after[$i].Personnummer | Should -Not -Be $before[$i].Personnummer
                $after[$i].Telefon | Should -Not -Be $before[$i].Telefon
                $after[$i].Balance | Should -BeGreaterThan 0
                $after[$i].Personnummer | Should -BeGreaterThan 0
                $after[$i].Telefon | Should -BeGreaterThan 0
            }
        }

        It "Generates a configuration that keeps a custom shuffle for a constrained int column" {
            $splatQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Query       = "SELECT Id, Pin FROM dbo.Door ORDER BY Id"
            }
            $before = @(Invoke-DbaQuery @splatQuery)

            $customKnownNameFile = Join-Path -Path $backupPath -ChildPath "shuffle-knownnames.json"
            Set-Content -Path $customKnownNameFile -Value '[{ "Name": "Pin", "Category": "Personal", "Pattern": ["^Pin$"], "MaskingType": "Random", "MaskingSubType": "Shuffle" }]'

            $splatMaskingConfig = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $maskingDbName
                Table                   = "Door"
                Path                    = $backupPath
                KnownNameFilePath       = $customKnownNameFile
                ExcludeDefaultKnownName = $true
                ExcludeDefaultPattern   = $true
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $jsonOutput = Get-Content $configResults.FullName | ConvertFrom-Json
            $pinColumn = $jsonOutput.Tables.Columns | Where-Object Name -eq "Pin"

            # Random/Number up to 2147483647 would break the constraint and leave the row unmasked
            $pinColumn.MaskingType | Should -Be "Random"
            $pinColumn.SubType | Should -Be "Shuffle"

            $splatMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                FilePath    = $configResults.FullName
            }
            $maskingResults = @(Invoke-DbaDbDataMasking @splatMasking)

            $WarnVar | Where-Object { "$PSItem" -match "Failure|convert|constraint|Error" } | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Rows | Should -Be 20

            # Every value is a shuffle of its own digits. Each one stays the same by chance with a probability of 1 in 24.
            $after = @(Invoke-DbaQuery @splatQuery)
            $after.Count | Should -Be $before.Count
            $changed = 0
            for ($i = 0; $i -lt $before.Count; $i++) {
                (("$($after[$i].Pin)".ToCharArray() | Sort-Object) -join "") | Should -Be (("$($before[$i].Pin)".ToCharArray() | Sort-Object) -join "")
                if ($after[$i].Pin -ne $before[$i].Pin) {
                    $changed++
                }
            }
            $changed | Should -BeGreaterThan 0
        }
    }
}