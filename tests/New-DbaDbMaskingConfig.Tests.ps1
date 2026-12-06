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
            BeforeDiscovery {
                $nonAsciiColumnCases = @(
                    # Built from code points, so that the test file itself stays ASCII for Windows PowerShell
                    @{ ColumnName = "K$([char]0x00F6)n"; ExpectedSubType = "Gender" }
                    @{ ColumnName = "F$([char]0x00F6)rnamn"; ExpectedSubType = "FirstName" }
                )

                $dataTypeCases = @(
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
                )

                $customRuleCases = @(
                    # A shuffle of the existing digits and the generators that take decimal bounds can write the column
                    @{ DataTypeName = "int"; MaskingType = "Random"; MaskingSubType = "Shuffle"; ExpectedType = "Random"; ExpectedSubType = "Shuffle" }
                    @{ DataTypeName = "tinyint"; MaskingType = "Random"; MaskingSubType = "String2"; ExpectedType = "Random"; ExpectedSubType = "String2" }
                    @{ DataTypeName = "bigint"; MaskingType = "Finance"; MaskingSubType = "Amount"; ExpectedType = "Finance"; ExpectedSubType = "Amount" }
                    @{ DataTypeName = "money"; MaskingType = "Commerce"; MaskingSubType = "Price"; ExpectedType = "Commerce"; ExpectedSubType = "Price" }
                    # Finance/Account generates digits that are not bound by the column
                    @{ DataTypeName = "smallint"; MaskingType = "Finance"; MaskingSubType = "Account"; ExpectedType = "Random"; ExpectedSubType = "Number" }
                )
            }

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

            It "finds the column name <ColumnName> with a non-ASCII letter as <ExpectedSubType>" -ForEach $nonAsciiColumnCases {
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

            It "masks the <DataTypeName> column <ColumnName> as <ExpectedType>/<ExpectedSubType>" -ForEach $dataTypeCases {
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

            It "masks the <DataTypeName> column with the custom rule <MaskingType>/<MaskingSubType> as <ExpectedType>/<ExpectedSubType>" -ForEach $customRuleCases {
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

        # Synthetic National IDs in text columns that a constraint keeps at their length. Henkilotunnus matches the National
        # ID known name and has a unique index, the others match by their values: Finnish IDs in Reference, French IDs with
        # spaces in Insured and Swiss IDs with dots in Pension. Personnummer matches the known name as an nvarchar column with
        # Swedish IDs. Guardian has Finnish IDs in half of the rows and NULL in the others, with a unique index on the IDs.
        # Medborgarskap holds two letter nationality codes. Every Finnish ID has 11 different characters.
        $citizenSql = @"
CREATE TABLE dbo.Citizen
(
    Id            INT IDENTITY PRIMARY KEY,
    Henkilotunnus VARCHAR(11) NOT NULL CONSTRAINT UQ_Citizen_Henkilotunnus UNIQUE CONSTRAINT CK_Citizen_Henkilotunnus CHECK (LEN(Henkilotunnus) = 11),
    Reference     VARCHAR(20) NOT NULL CONSTRAINT CK_Citizen_Reference CHECK (LEN(Reference) = 11),
    Insured       VARCHAR(30) NOT NULL CONSTRAINT CK_Citizen_Insured CHECK (LEN(Insured) = 21),
    Pension       VARCHAR(20) NOT NULL CONSTRAINT CK_Citizen_Pension CHECK (LEN(Pension) = 16),
    Personnummer  NVARCHAR(13) NOT NULL CONSTRAINT CK_Citizen_Personnummer CHECK (LEN(Personnummer) = 13),
    Guardian      VARCHAR(11) NULL CONSTRAINT CK_Citizen_Guardian CHECK (LEN(Guardian) = 11),
    Medborgarskap NVARCHAR(50) NOT NULL
);
CREATE UNIQUE INDEX UX_Citizen_Guardian ON dbo.Citizen (Guardian) WHERE Guardian IS NOT NULL;
INSERT INTO dbo.Citizen (Henkilotunnus, Reference, Insured, Pension, Personnummer, Guardian, Medborgarskap)
VALUES ('241087A695D', '140357-628D', '2 72 11 53 089 166 41', '756.3130.5925.22', '19870312-4521', '210475A693F', 'SE'),
    ('240618A579M', '091237-854K', '2 54 08 75 201 361 24', '756.3557.8786.12', '19650921-3384', NULL, 'FI'),
    ('170962-483T', '210475A693F', '1 43 12 49 265 959 25', '756.9159.3211.05', '19920105-7716', '260531-798J', 'NO'),
    ('210976A534M', '140865A793U', '1 74 04 63 609 361 15', '756.5403.1610.46', '19781130-2259', NULL, 'DK'),
    ('170425A839P', '260531-798J', '1 96 09 37 768 493 55', '756.9296.6890.76', '19590614-8843', '091237-854K', 'SE'),
    ('260531-798J', '170425A839P', '1 90 12 78 557 107 89', '756.5808.7470.43', '20010227-6672', NULL, 'FI'),
    ('140865A793U', '210976A534M', '1 50 08 48 724 313 04', '756.8696.2269.59', '19830718-1195', '240618A579M', 'IS'),
    ('210475A693F', '170962-483T', '2 76 11 11 121 678 89', '756.8678.0250.75', '19961003-5538', NULL, 'SE'),
    ('091237-854K', '240618A579M', '1 54 02 16 905 857 34', '756.7487.9864.47', '19740409-9067', '170425A839P', 'FI'),
    ('140357-628D', '241087A695D', '1 60 02 45 876 506 81', '756.1107.9678.47', '19681222-3401', NULL, 'NO');
"@
        $null = $testDatabase.Query($citizenSql)

        # Finnish IDs in half of the rows and NULL in the others, with a unique index on the IDs. A table of its own, so
        # that the masking of dbo.Citizen does not change what the scan finds here.
        $dependantSql = @"
CREATE TABLE dbo.Dependant
(
    Id       INT IDENTITY PRIMARY KEY,
    Guardian VARCHAR(11) NULL CONSTRAINT CK_Dependant_Guardian CHECK (LEN(Guardian) = 11)
);
CREATE UNIQUE INDEX UX_Dependant_Guardian ON dbo.Dependant (Guardian) WHERE Guardian IS NOT NULL;
INSERT INTO dbo.Dependant (Guardian)
VALUES ('210475A693F'), (NULL), ('260531-798J'), (NULL), ('091237-854K'), (NULL), ('240618A579M'), (NULL), ('170425A839P'), (NULL);
"@
        $null = $testDatabase.Query($dependantSql)

        # Custom rules that recommend a number for a text column and claim to be built in, which a custom file cannot do.
        # They carry the name of the built-in National ID rules, the only ones whose recommendation is adjusted.
        $customKnownNameFile = Join-Path -Path $backupPath -ChildPath "custom-knownnames.json"
        $customKnownNameJson = @"
[{ "Name": "National ID", "Category": "Personal", "Pattern": ["^Henkilotunnus$"], "MaskingType": "Random", "MaskingSubType": "Int", "IsDefaultRule": true }]
"@
        Set-Content -Path $customKnownNameFile -Value $customKnownNameJson
        $customPatternFile = Join-Path -Path $backupPath -ChildPath "custom-patterns.json"
        $customPatternJson = @"
[{ "Name": "National ID", "Category": "Personal", "Pattern": "^[0-9]{6}[-A][0-9]{3}[0-9A-Z]$", "MaskingType": "Random", "MaskingSubType": "Int", "IsDefaultRule": true }]
"@
        Set-Content -Path $customPatternFile -Value $customPatternJson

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

        It "Generates a configuration that uses a custom pattern for a text column as configured" {
            # The values match the custom pattern, which claims to be built in. Only a built-in rule is adjusted to the column.
            $splatMaskingConfig = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $maskingDbName
                Table                   = "Citizen"
                Column                  = "Reference"
                Path                    = $backupPath
                PatternFilePath         = $customPatternFile
                ExcludeDefaultKnownName = $true
                ExcludeDefaultPattern   = $true
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $jsonOutput = Get-Content $configResults.FullName | ConvertFrom-Json
            $referenceColumn = $jsonOutput.Tables.Columns | Where-Object Name -eq "Reference"

            $referenceColumn.MaskingType | Should -Be "Random"
            $referenceColumn.SubType | Should -Be "Int"
        }

        It "Generates a configuration that uses a custom known name for a text column as configured" {
            # The column name matches the custom known name, which claims to be built in. Only a built-in rule is adjusted to the column.
            $splatMaskingConfig = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $maskingDbName
                Table                   = "Citizen"
                Column                  = "Henkilotunnus"
                Path                    = $backupPath
                KnownNameFilePath       = $customKnownNameFile
                ExcludeDefaultKnownName = $true
                ExcludeDefaultPattern   = $true
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $jsonOutput = Get-Content $configResults.FullName | ConvertFrom-Json
            $henkilotunnusColumn = $jsonOutput.Tables.Columns | Where-Object Name -eq "Henkilotunnus"

            $henkilotunnusColumn.MaskingType | Should -Be "Random"
            $henkilotunnusColumn.SubType | Should -Be "Int"
        }

        It "Generates a configuration that keeps the length of National IDs in text columns" {
            $splatQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Query       = "SELECT Id, Henkilotunnus, Reference, Insured, Pension, Personnummer, Guardian FROM dbo.Citizen ORDER BY Id"
            }
            $before = @(Invoke-DbaQuery @splatQuery)

            # The default rules: Henkilotunnus, Personnummer and Medborgarskap match by their column names, the others by
            # their values
            $splatMaskingConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Table       = "Citizen"
                Path        = $backupPath
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $jsonOutput = Get-Content $configResults.FullName | ConvertFrom-Json

            # Random/Int would write a number between the length bounds, such as 6 to 11, which the constraint rejects
            foreach ($columnName in "Henkilotunnus", "Reference", "Insured", "Pension", "Personnummer", "Guardian") {
                $column = $jsonOutput.Tables.Columns | Where-Object Name -eq $columnName
                $column.MaskingType | Should -Be "Random"
                $column.SubType | Should -Be "Shuffle"
            }

            # A two letter nationality code has a single other order, so only National IDs are shuffled
            $nationalityColumn = $jsonOutput.Tables.Columns | Where-Object Name -eq "Medborgarskap"
            $nationalityColumn.MaskingType | Should -Be "Random"
            $nationalityColumn.SubType | Should -Be "Int"

            $splatMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                FilePath    = $configResults.FullName
            }
            $maskingResults = @(Invoke-DbaDbDataMasking @splatMasking)

            # The unique indexes on Henkilotunnus and Guardian make the masking prepare their values in advance, which has to
            # shuffle too. A NULL in Guardian has nothing to shuffle and used to give a warning on every such row.
            $WarnVar | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Rows | Should -Be 10

            # A shuffle returns another order of the characters whenever there is one, so every value changes
            $after = @(Invoke-DbaQuery @splatQuery)
            $after.Count | Should -Be $before.Count
            for ($i = 0; $i -lt $before.Count; $i++) {
                foreach ($columnName in "Henkilotunnus", "Reference", "Insured", "Pension", "Personnummer", "Guardian") {
                    if ($before[$i].$columnName -is [System.DBNull]) {
                        $after[$i].$columnName | Should -BeOfType [System.DBNull]
                        continue
                    }
                    $after[$i].$columnName | Should -Not -BeExactly $before[$i].$columnName
                    $after[$i].$columnName.Length | Should -Be $before[$i].$columnName.Length
                }
                # The spaces and dots stay where they were, so none of them ends up at the end, where LEN does not count it
                ($after[$i].Insured -replace "[0-9]", "#") | Should -Be ($before[$i].Insured -replace "[0-9]", "#")
                ($after[$i].Pension -replace "[0-9]", "#") | Should -Be ($before[$i].Pension -replace "[0-9]", "#")
            }
        }

        It "Keeps NULL in a shuffled column with a unique index when the configuration does not keep NULL" {
            # Without KeepNull a NULL row takes the value prepared for the unique index, which a shuffle leaves empty. That
            # came back as DBNull and was written as an empty string, which the constraint on the length rejects.
            $splatMaskingConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Table       = "Dependant"
                Path        = $backupPath
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $maskingConfig = Get-Content -Path $configResults.FullName -Raw | ConvertFrom-Json
            $guardianColumn = $maskingConfig.Tables.Columns | Where-Object Name -eq "Guardian"
            $guardianColumn.SubType | Should -Be "Shuffle"
            $guardianColumn.KeepNull = $false
            $maskingConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $configResults.FullName

            $splatQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Query       = "SELECT Id, Guardian FROM dbo.Dependant ORDER BY Id"
            }
            $before = @(Invoke-DbaQuery @splatQuery)

            $splatMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                FilePath    = $configResults.FullName
            }
            $maskingResults = @(Invoke-DbaDbDataMasking @splatMasking)

            $WarnVar | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $after = @(Invoke-DbaQuery @splatQuery)
            $after.Count | Should -Be $before.Count
            for ($i = 0; $i -lt $before.Count; $i++) {
                if ($before[$i].Guardian -is [System.DBNull]) {
                    $after[$i].Guardian | Should -BeOfType [System.DBNull]
                } else {
                    $after[$i].Guardian | Should -Not -BeExactly $before[$i].Guardian
                    $after[$i].Guardian.Length | Should -Be 11
                }
            }
        }
    }
}