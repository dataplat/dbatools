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
                    # Random/Int produces numbers, so the National ID recommendation stays for a numeric column.
                    # Get-DbaRandomizedValue brings the MaxValue of a bigint column into the Int32 bounds of Random/Int.
                    @{ ColumnName = "Personnummer"; DataTypeName = "int"; MaximumLength = 4; ExpectedType = "Random"; ExpectedSubType = "Int" }
                    @{ ColumnName = "Personnummer"; DataTypeName = "bigint"; MaximumLength = 8; ExpectedType = "Random"; ExpectedSubType = "Int" }
                    # In a text column Random/Int would write a number between the length bounds, so the built-in rules
                    # that recommend it get Random/KeepFormat there
                    @{ ColumnName = "Personnummer"; DataTypeName = "nvarchar"; MaximumLength = 13; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Medborgarskap"; DataTypeName = "char"; MaximumLength = 2; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Personnummer"; DataTypeName = "ntext"; MaximumLength = 16; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Personnummer"; DataTypeName = "text"; MaximumLength = 16; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    # Finance/CreditcardNumber generates a formatted string
                    @{ ColumnName = "CreditCardNumber"; DataTypeName = "bigint"; MaximumLength = 8; ExpectedType = "Random"; ExpectedSubType = "Long" }
                    # Invoke-DbaDbDataMasking shuffles the digits of a numeric column for Random/String, so the Other recommendation stays
                    @{ ColumnName = "LegacyGuid"; DataTypeName = "int"; MaximumLength = 4; ExpectedType = "Random"; ExpectedSubType = "String" }
                    # A text column that is shorter than the values of the recommended generator keeps the format of
                    # its values instead: SQL Server rejects the whole batch for one Female in a char(1)
                    @{ ColumnName = "K$([char]0x00F6)n"; DataTypeName = "nchar"; MaximumLength = 1; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Gender"; DataTypeName = "char"; MaximumLength = 1; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Fodelsedatum"; DataTypeName = "char"; MaximumLength = 8; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Telefon"; DataTypeName = "varchar"; MaximumLength = 15; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Postnummer"; DataTypeName = "char"; MaximumLength = 6; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Fornamn"; DataTypeName = "varchar"; MaximumLength = 10; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "MidName"; DataTypeName = "char"; MaximumLength = 1; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "StreetNo"; DataTypeName = "varchar"; MaximumLength = 5; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Street"; DataTypeName = "nvarchar"; MaximumLength = 29; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "WebAddr"; DataTypeName = "varchar"; MaximumLength = 23; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    # One that is long enough keeps the recommendation, and so does a column of the maximum length
                    @{ ColumnName = "Gender"; DataTypeName = "varchar"; MaximumLength = 6; ExpectedType = "Person"; ExpectedSubType = "Gender" }
                    @{ ColumnName = "Telefon"; DataTypeName = "nvarchar"; MaximumLength = 21; ExpectedType = "Phone"; ExpectedSubType = "PhoneNumber" }
                    @{ ColumnName = "Postnummer"; DataTypeName = "varchar"; MaximumLength = 10; ExpectedType = "Address"; ExpectedSubType = "Zipcode" }
                    @{ ColumnName = "Fodelsedatum"; DataTypeName = "nvarchar"; MaximumLength = -1; ExpectedType = "Person"; ExpectedSubType = "DateOfBirth" }
                    @{ ColumnName = "Fornamn"; DataTypeName = "varchar"; MaximumLength = 11; ExpectedType = "Name"; ExpectedSubType = "FirstName" }
                    @{ ColumnName = "Street"; DataTypeName = "nvarchar"; MaximumLength = 30; ExpectedType = "Address"; ExpectedSubType = "StreetAddress" }
                    @{ ColumnName = "WebAddr"; DataTypeName = "varchar"; MaximumLength = 24; ExpectedType = "Internet"; ExpectedSubType = "Url" }
                    # None of the known names generates a GUID, so the data type decides
                    @{ ColumnName = "AccountNumber"; DataTypeName = "uniqueidentifier"; MaximumLength = 16; ExpectedType = "Random"; ExpectedSubType = "Guid" }
                    @{ ColumnName = "BirthDate"; DataTypeName = "uniqueidentifier"; MaximumLength = 16; ExpectedType = "Random"; ExpectedSubType = "Guid" }
                    # A date column takes a date of birth, but no account number, phone number or address
                    @{ ColumnName = "AccountNumberValidFrom"; DataTypeName = "date"; MaximumLength = 3; ExpectedType = "Date"; ExpectedSubType = "Past" }
                    @{ ColumnName = "StreetChanged"; DataTypeName = "datetime"; MaximumLength = 8; ExpectedType = "Date"; ExpectedSubType = "Past" }
                    @{ ColumnName = "TelNoSince"; DataTypeName = "datetime2"; MaximumLength = 8; ExpectedType = "Date"; ExpectedSubType = "Past" }
                    @{ ColumnName = "BirthDate"; DataTypeName = "date"; MaximumLength = 3; ExpectedType = "Person"; ExpectedSubType = "DateOfBirth" }
                    @{ ColumnName = "BirthDate"; DataTypeName = "smalldatetime"; MaximumLength = 4; ExpectedType = "Person"; ExpectedSubType = "DateOfBirth" }
                    # An account number gets as many digits as the column takes, which are too many for a text column
                    @{ ColumnName = "AccountNumber"; DataTypeName = "text"; MaximumLength = 16; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "AccountNumber"; DataTypeName = "varchar"; MaximumLength = 5; ExpectedType = "Finance"; ExpectedSubType = "Account" }
                    @{ ColumnName = "StreetNo"; DataTypeName = "text"; MaximumLength = 16; ExpectedType = "Address"; ExpectedSubType = "StreetAddress" }
                    # The longest value of every other generator, and a column that is one character shorter
                    @{ ColumnName = "Efternamn"; DataTypeName = "varchar"; MaximumLength = 12; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Efternamn"; DataTypeName = "varchar"; MaximumLength = 13; ExpectedType = "Name"; ExpectedSubType = "LastName" }
                    @{ ColumnName = "NomComplet"; DataTypeName = "varchar"; MaximumLength = 24; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "NomComplet"; DataTypeName = "varchar"; MaximumLength = 25; ExpectedType = "Name"; ExpectedSubType = "FullName" }
                    @{ ColumnName = "City"; DataTypeName = "nvarchar"; MaximumLength = 23; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "City"; DataTypeName = "nvarchar"; MaximumLength = 24; ExpectedType = "Address"; ExpectedSubType = "City" }
                    @{ ColumnName = "CompanyName"; DataTypeName = "nvarchar"; MaximumLength = 45; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "CompanyName"; DataTypeName = "nvarchar"; MaximumLength = 46; ExpectedType = "Company"; ExpectedSubType = "CompanyName" }
                    @{ ColumnName = "EMail"; DataTypeName = "varchar"; MaximumLength = 38; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "EMail"; DataTypeName = "varchar"; MaximumLength = 39; ExpectedType = "Internet"; ExpectedSubType = "Email" }
                    @{ ColumnName = "Username"; DataTypeName = "varchar"; MaximumLength = 26; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Username"; DataTypeName = "varchar"; MaximumLength = 27; ExpectedType = "Internet"; ExpectedSubType = "Username" }
                    @{ ColumnName = "Country"; DataTypeName = "nvarchar"; MaximumLength = 50; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Country"; DataTypeName = "nvarchar"; MaximumLength = 51; ExpectedType = "Address"; ExpectedSubType = "Country" }
                    @{ ColumnName = "State"; DataTypeName = "char"; MaximumLength = 2; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "State"; DataTypeName = "varchar"; MaximumLength = 14; ExpectedType = "Address"; ExpectedSubType = "State" }
                    @{ ColumnName = "County"; DataTypeName = "varchar"; MaximumLength = 14; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "County"; DataTypeName = "varchar"; MaximumLength = 15; ExpectedType = "Address"; ExpectedSubType = "County" }
                    @{ ColumnName = "Location"; DataTypeName = "varchar"; MaximumLength = 5; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Location"; DataTypeName = "varchar"; MaximumLength = 9; ExpectedType = "Address"; ExpectedSubType = "Latitude" }
                    @{ ColumnName = "IPAddress"; DataTypeName = "varchar"; MaximumLength = 14; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "IPAddress"; DataTypeName = "varchar"; MaximumLength = 15; ExpectedType = "Internet"; ExpectedSubType = "Ip" }
                    @{ ColumnName = "CreditCard"; DataTypeName = "varchar"; MaximumLength = 16; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "CreditCard"; DataTypeName = "varchar"; MaximumLength = 24; ExpectedType = "Finance"; ExpectedSubType = "CreditcardNumber" }
                    @{ ColumnName = "Cvv"; DataTypeName = "char"; MaximumLength = 3; ExpectedType = "Finance"; ExpectedSubType = "CreditcardCvv" }
                    # A password and a resume get as many characters as the column takes, which for a text column are more
                    # than the PowerShell process survives
                    @{ ColumnName = "Password"; DataTypeName = "text"; MaximumLength = 16; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Resume"; DataTypeName = "text"; MaximumLength = 16; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "Password"; DataTypeName = "varchar"; MaximumLength = 5; ExpectedType = "Internet"; ExpectedSubType = "Password" }
                    # Commerce/Categories generates a list, which no text column takes, however long it is
                    @{ ColumnName = "ProductName"; DataTypeName = "nvarchar"; MaximumLength = 40; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "ProductName"; DataTypeName = "varchar"; MaximumLength = -1; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    @{ ColumnName = "ProductName"; DataTypeName = "ntext"; MaximumLength = 16; ExpectedType = "Random"; ExpectedSubType = "KeepFormat" }
                    # The letters of ip in another word are no IP address
                    @{ ColumnName = "Zipcode"; DataTypeName = "varchar"; MaximumLength = 15; ExpectedType = "Address"; ExpectedSubType = "Zipcode" }
                    @{ ColumnName = "ShipAddress"; DataTypeName = "nvarchar"; MaximumLength = 60; ExpectedType = "Address"; ExpectedSubType = "StreetAddress" }
                    @{ ColumnName = "HomeAddress"; DataTypeName = "nvarchar"; MaximumLength = 60; ExpectedType = "Address"; ExpectedSubType = "StreetAddress" }
                    @{ ColumnName = "BillingAddressId"; DataTypeName = "int"; MaximumLength = 4; ExpectedType = "Random"; ExpectedSubType = "Number" }
                    @{ ColumnName = "Description"; DataTypeName = "nvarchar"; MaximumLength = 60; ExpectedType = "Random"; ExpectedSubType = "String2" }
                    @{ ColumnName = "IPAdresse"; DataTypeName = "varchar"; MaximumLength = 45; ExpectedType = "Internet"; ExpectedSubType = "Ip" }
                    # Names that match nothing, so the data type decides. Random/Date is no valid combination.
                    @{ ColumnName = "Opened"; DataTypeName = "smalldatetime"; MaximumLength = 4; ExpectedType = "Date"; ExpectedSubType = "Past" }
                    @{ ColumnName = "Opened"; DataTypeName = "time"; MaximumLength = 5; ExpectedType = "Date"; ExpectedSubType = "Past" }
                )

                # A known name that recommends Random/Int: a whole number only fits a column without decimals
                $scaleCases = @(
                    @{ ColumnName = "CPR"; DataTypeName = "numeric"; Precision = 3; Scale = 3; ExpectedSubType = "Decimal" }
                    @{ ColumnName = "Personnummer"; DataTypeName = "decimal"; Precision = 3; Scale = 2; ExpectedSubType = "Decimal" }
                    @{ ColumnName = "Personnummer"; DataTypeName = "decimal"; Precision = 12; Scale = 0; ExpectedSubType = "Int" }
                )

                # Without a MaxValue the masking generates numbers up to 10
                $decimalCases = @(
                    @{ DataTypeName = "decimal"; Precision = 10; Scale = 2; InPrimaryKey = $false; ExpectedMin = 1.1; ExpectedMax = $null }
                    @{ DataTypeName = "numeric"; Precision = 10; Scale = 2; InPrimaryKey = $false; ExpectedMin = 1.1; ExpectedMax = $null }
                    @{ DataTypeName = "numeric"; Precision = 10; Scale = 2; InPrimaryKey = $true; ExpectedMin = 2; ExpectedMax = $null }
                    @{ DataTypeName = "decimal"; Precision = 3; Scale = 2; InPrimaryKey = $false; ExpectedMin = 1.1; ExpectedMax = 9.99 }
                    @{ DataTypeName = "numeric"; Precision = 1; Scale = 0; InPrimaryKey = $false; ExpectedMin = 1.1; ExpectedMax = 9 }
                    @{ DataTypeName = "numeric"; Precision = 3; Scale = 3; InPrimaryKey = $false; ExpectedMin = 0; ExpectedMax = 0.999 }
                    @{ DataTypeName = "decimal"; Precision = 3; Scale = 3; InPrimaryKey = $true; ExpectedMin = 0; ExpectedMax = 0.999 }
                )

                # A custom rule is used as configured, whatever the data type of the column. Only the recommendation of a
                # built-in rule is adjusted to the column.
                $customRuleCases = @(
                    @{ DataTypeName = "int"; MaskingType = "Random"; MaskingSubType = "Shuffle" }
                    @{ DataTypeName = "tinyint"; MaskingType = "Random"; MaskingSubType = "String2" }
                    @{ DataTypeName = "bigint"; MaskingType = "Finance"; MaskingSubType = "Amount" }
                    @{ DataTypeName = "money"; MaskingType = "Commerce"; MaskingSubType = "Price" }
                    @{ DataTypeName = "smallint"; MaskingType = "Finance"; MaskingSubType = "Account" }
                    # Random/Even takes Int32 bounds, which the MaxValue of a bigint column is outside of. The rule still
                    # works, for example with -MaxValue 100, so it is not replaced by Random/Long.
                    @{ DataTypeName = "bigint"; MaskingType = "Random"; MaskingSubType = "Even" }
                    @{ DataTypeName = "nvarchar"; MaskingType = "Random"; MaskingSubType = "Int" }
                    @{ DataTypeName = "bit"; MaskingType = "Person"; MaskingSubType = "Gender" }
                )
            }

            BeforeAll {
                function New-MockMaskingDatabase {
                    param(
                        [string]$ColumnName,
                        [string]$DataTypeName = "nvarchar",
                        [int]$MaximumLength = 20,
                        [int]$NumericPrecision = 0,
                        [int]$NumericScale = 0,
                        [bool]$InPrimaryKey = $false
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
                                        InPrimaryKey        = $InPrimaryKey
                                        Nullable            = $true
                                        DataType            = [PSCustomObject]@{
                                            Name             = $DataTypeName
                                            SqlDataType      = $DataTypeName
                                            MaximumLength    = $MaximumLength
                                            NumericPrecision = $NumericPrecision
                                            NumericScale     = $NumericScale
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

            It "masks the <DataTypeName>(<Precision>,<Scale>) column <ColumnName> as Random/<ExpectedSubType>" -ForEach $scaleCases {
                $splatDatabase = @{
                    ColumnName       = $ColumnName
                    DataTypeName     = $DataTypeName
                    NumericPrecision = $Precision
                    NumericScale     = $Scale
                }
                $mockDatabase = New-MockMaskingDatabase @splatDatabase
                Mock Get-DbaDatabase { $mockDatabase }

                $splatConfig = @{
                    SqlInstance           = "sql1"
                    Database              = "db1"
                    Path                  = $TestDrive
                    ExcludeDefaultPattern = $true
                }
                $file = New-DbaDbMaskingConfig @splatConfig
                $column = Get-MockMaskingColumn -File $file

                $column.MaskingType | Should -Be "Random"
                $column.SubType | Should -Be $ExpectedSubType
            }

            It "writes the bounds <ExpectedMin> and <ExpectedMax> for a <DataTypeName>(<Precision>,<Scale>) column, primary key <InPrimaryKey>" -ForEach $decimalCases {
                $splatDatabase = @{
                    ColumnName       = "Ratio"
                    DataTypeName     = $DataTypeName
                    NumericPrecision = $Precision
                    NumericScale     = $Scale
                    InPrimaryKey     = $InPrimaryKey
                }
                $mockDatabase = New-MockMaskingDatabase @splatDatabase
                Mock Get-DbaDatabase { $mockDatabase }

                $splatConfig = @{
                    SqlInstance           = "sql1"
                    Database              = "db1"
                    Path                  = $TestDrive
                    ExcludeDefaultPattern = $true
                }
                $file = New-DbaDbMaskingConfig @splatConfig
                $column = Get-MockMaskingColumn -File $file

                $column.MaskingType | Should -Be "Random"
                $column.SubType | Should -Be "Decimal"
                $column.MinValue | Should -Be $ExpectedMin
                $column.MaxValue | Should -Be $ExpectedMax
            }

            It "uses the custom rule <MaskingType>/<MaskingSubType> for a <DataTypeName> column as configured" -ForEach $customRuleCases {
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

                $column.MaskingType | Should -Be $MaskingType
                $column.SubType | Should -Be $MaskingSubType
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

        # bigint columns: Balance gets a custom rule, Personnummer matches a built-in rule that generates a number and
        # Telefon one that does not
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

        # Short text columns with Nordic names that match the Gender, Phone and Zipcode known names. The generators that
        # those rules recommend write longer values than the columns take.
        $memberSql = @"
CREATE TABLE dbo.Member
(
    Id         INT IDENTITY PRIMARY KEY,
    Kon        CHAR(1) NOT NULL,
    Telefon    VARCHAR(15) NOT NULL,
    Postnummer CHAR(5) NOT NULL
);
INSERT INTO dbo.Member (Kon, Telefon, Postnummer)
SELECT CASE n % 2 WHEN 0 THEN 'K' ELSE 'M' END, '070-123 45 ' + CAST(10 + n AS VARCHAR(2)), CAST(11100 + n AS CHAR(5))
FROM (SELECT TOP (20) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n FROM sys.all_objects) AS numbers;
"@
        $null = $testDatabase.Query($memberSql)

        # National IDs by their names, in columns that take numbers with decimals only
        $readingSql = @"
CREATE TABLE dbo.Reading
(
    Id           INT IDENTITY PRIMARY KEY,
    CPR          NUMERIC(3, 3) NOT NULL,
    Personnummer DECIMAL(3, 2) NOT NULL,
    City         VARCHAR(10) NOT NULL
);
INSERT INTO dbo.Reading (CPR, Personnummer, City)
SELECT -0.001 * n, -0.01 * n, 'Town' + CAST(100 + n AS VARCHAR(3))
FROM (SELECT TOP (80) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n FROM sys.all_objects) AS numbers;
"@
        $null = $testDatabase.Query($readingSql)

        # Columns that match a known name whose generator cannot write to them: too short for a street address, a first
        # name or a URL, a GUID, a date, and a text column, for which an account number takes more memory than there is
        $subscriberSql = @"
CREATE TABLE dbo.Subscriber
(
    Id                     INT IDENTITY PRIMARY KEY,
    StreetNo               VARCHAR(5) NOT NULL,
    MidName                CHAR(1) NOT NULL,
    WebAddr                VARCHAR(10) NOT NULL,
    AccountNumber          UNIQUEIDENTIFIER NOT NULL,
    AccountNumberValidFrom DATE NOT NULL,
    Account_Number         TEXT NOT NULL
);
INSERT INTO dbo.Subscriber (StreetNo, MidName, WebAddr, AccountNumber, AccountNumberValidFrom, Account_Number)
SELECT CAST(10 + n AS VARCHAR(2)) + 'A', CHAR(65 + n), 'a' + CAST(10 + n AS VARCHAR(2)) + '.test', NEWID(), DATEADD(DAY, n, '20000101'), 'DE-' + CAST(1000000 + n AS VARCHAR(7))
FROM (SELECT TOP (20) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n FROM sys.all_objects) AS numbers;
"@
        $null = $testDatabase.Query($subscriberSql)

        # Data types whose values have to fit, and known names whose generators write too much for their column. The
        # numbers are negative and the generated ones are not, so every value changes.
        $shipmentSql = @"
CREATE TABLE dbo.Shipment
(
    Id          INT IDENTITY PRIMARY KEY,
    Opened      SMALLDATETIME NOT NULL,
    Closes      TIME NOT NULL,
    Weight      NUMERIC(10, 2) NOT NULL,
    Score       DECIMAL(3, 2) NOT NULL,
    Ratio       NUMERIC(3, 3) NOT NULL,
    LegacyGuid  NUMERIC(8, 2) NOT NULL,
    City        VARCHAR(10) NOT NULL,
    Country     VARCHAR(20) NOT NULL,
    EMail       VARCHAR(20) NOT NULL,
    CreditCard  CHAR(16) NOT NULL,
    Password    TEXT NOT NULL,
    Resume      TEXT NOT NULL,
    ProductName NVARCHAR(40) NOT NULL
);
INSERT INTO dbo.Shipment (Opened, Closes, Weight, Score, Ratio, LegacyGuid, City, Country, EMail, CreditCard, Password, Resume, ProductName)
SELECT DATEADD(DAY, n, '20000101'), DATEADD(NANOSECOND, 100 * n, CAST('11:22:33.1' AS TIME)), -100 - n, -1 - n / 100.0, -n / 1000.0, 123456.70 + n / 100.0,
    'Ulm', 'Peru', 'ab' + CAST(10 + n AS VARCHAR(2)) + '@test.de', '41111111111111' + CAST(10 + n AS VARCHAR(2)), 'Secret-' + CAST(10 + n AS VARCHAR(2)), 'Ten years', N'Chair 7'
FROM (SELECT TOP (20) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n FROM sys.all_objects) AS numbers;
"@
        $null = $testDatabase.Query($shipmentSql)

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

        # Synthetic National IDs in text columns that a constraint keeps at their length or in their format, such as the
        # hyphen at position 9 of a Personnummer. Henkilotunnus matches the National
        # ID known name and has a unique index, the others match by their values: Finnish IDs in Reference, French IDs with
        # spaces in Insured and Swiss IDs with dots in Pension. Personnummer matches the known name as an nvarchar column with
        # Swedish IDs. Guardian has Finnish IDs in half of the rows and NULL in the others, with a unique index on the IDs.
        # The constraint on Henkilotunnus takes every upper case letter as the century sign and as the check character:
        # the masking keeps the kind of every character, it does not know which letters a Finnish ID can have there.
        # Medborgarskap holds two letter nationality codes. Every Finnish ID has 11 different characters.
        $citizenSql = @"
CREATE TABLE dbo.Citizen
(
    Id            INT IDENTITY PRIMARY KEY,
    Henkilotunnus VARCHAR(11) NOT NULL CONSTRAINT UQ_Citizen_Henkilotunnus UNIQUE CONSTRAINT CK_Citizen_Henkilotunnus CHECK (Henkilotunnus LIKE '[0-9][0-9][0-9][0-9][0-9][0-9][-A-Z][0-9][0-9][0-9][0-9A-Z]'),
    Reference     VARCHAR(20) NOT NULL CONSTRAINT CK_Citizen_Reference CHECK (LEN(Reference) = 11),
    Insured       VARCHAR(30) NOT NULL CONSTRAINT CK_Citizen_Insured CHECK (LEN(Insured) = 21),
    Pension       VARCHAR(20) NOT NULL CONSTRAINT CK_Citizen_Pension CHECK (LEN(Pension) = 16),
    Personnummer  NVARCHAR(13) NOT NULL CONSTRAINT CK_Citizen_Personnummer CHECK (Personnummer LIKE '[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9]'),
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

        # Even numbers that a constraint keeps even, in a bigint column
        $parcelSql = @"
CREATE TABLE dbo.Parcel
(
    Id   INT IDENTITY PRIMARY KEY,
    Code BIGINT NOT NULL CONSTRAINT CK_Parcel_Code CHECK (Code % 2 = 0)
);
INSERT INTO dbo.Parcel (Code)
SELECT 1000 + 2 * n FROM (SELECT TOP (20) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n FROM sys.all_objects) AS numbers;
"@
        $null = $testDatabase.Query($parcelSql)

        # Custom rules that recommend a number for a text column and claim to be built in, which a custom file cannot do.
        # They carry the name of the built-in National ID rules, whose recommendation is adjusted for a text column.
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

            # A table whose only unique index is on its identity column used to get "The table does not have any indexes"
            $WarnVar | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Status | Should -Be "Successful"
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

        It "Generates a configuration that masks short forms of known names and leaves names that only look like one" {
            # The first rule that finds a name decides about the masking, so a wrong match changes it
            $splatContactTable = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $maskingDbName
                Query           = "CREATE TABLE dbo.Contact (Id INT IDENTITY PRIMARY KEY, BirthDate DATE NOT NULL, Contact_Number VARCHAR(30) NOT NULL, AccountNumber INT NOT NULL, Account_Number VARCHAR(20) NOT NULL, Item_Name VARCHAR(50) NOT NULL, Job_Date DATE NOT NULL, AcctNoPaidTo VARCHAR(32) NOT NULL, AcctNo_Individual VARCHAR(32) NOT NULL, AcctId VARCHAR(32) NOT NULL, AcctNo_Plaid VARCHAR(32) NOT NULL, AcctType VARCHAR(32) NOT NULL, AccountNumberId VARCHAR(32) NOT NULL); INSERT dbo.Contact VALUES ('19800101', 'a', 1, 'b', 'c', '20200101', 'g', 'h', 'i', 'm', 'n', 'o'), ('19810101', 'd', 2, 'e', 'f', '20210101', 'j', 'k', 'l', 'p', 'q', 'r');"
                EnableException = $true
            }
            $null = Invoke-DbaQuery @splatContactTable

            $splatMaskingConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Table       = "Contact"
                Path        = $backupPath
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $contactColumns = (Get-Content $configResults.FullName | ConvertFrom-Json).Tables.Columns
            $contactMasking = @{ }
            foreach ($contactColumn in $contactColumns) {
                $contactMasking[$contactColumn.Name] = "$($contactColumn.MaskingType)/$($contactColumn.SubType)"
            }

            $contactMasking["BirthDate"] | Should -Be "Person/DateOfBirth"
            $contactMasking["Contact_Number"] | Should -Be "Phone/PhoneNumber"
            $contactMasking["Account_Number"] | Should -Be "Finance/Account"
            # A bank account does not fit into an int, so its masking follows the data type
            $contactMasking["AccountNumber"] | Should -Be "Random/Number"
            $contactMasking["Item_Name"] | Should -Be "Random/String2"
            $contactMasking["Job_Date"] | Should -Be "Date/Past"
            # The letters of ID in Paid and Individual are no ID
            $contactMasking["AcctNoPaidTo"] | Should -Be "Finance/Account"
            $contactMasking["AcctNo_Individual"] | Should -Be "Finance/Account"
            $contactMasking["AcctNo_Plaid"] | Should -Be "Finance/Account"
            $contactMasking["AcctId"] | Should -Be "Random/String2"
            $contactMasking["AcctType"] | Should -Be "Random/String2"
            $contactMasking["AccountNumberId"] | Should -Be "Random/String2"

            $splatMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                FilePath    = $configResults.FullName
            }
            $maskingResults = @(Invoke-DbaDbDataMasking @splatMasking)
            $WarnVar | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Status | Should -Be "Successful"
        }

        It "Generates a configuration that masks bigint columns whether or not their known names generate a number" {
            $splatQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Query       = "SELECT Id, Balance, Personnummer, Telefon FROM dbo.Account ORDER BY Id"
            }
            $before = @(Invoke-DbaQuery @splatQuery)

            # Balance matches no built-in rule. Its custom rule is used as configured: Finance/Amount takes decimal bounds.
            $customKnownNameFile = Join-Path -Path $backupPath -ChildPath "bigint-knownnames.json"
            $customKnownNameJson = @"
[{ "Name": "Balance", "Category": "Financial", "Pattern": ["^Balance$"], "MaskingType": "Finance", "MaskingSubType": "Amount" }]
"@
            Set-Content -Path $customKnownNameFile -Value $customKnownNameJson

            # The built-in known names: Personnummer matches National ID and Telefon matches Phone
            $splatMaskingConfig = @{
                SqlInstance           = $TestConfig.InstanceSingle
                Database              = $maskingDbName
                Table                 = "Account"
                Path                  = $backupPath
                KnownNameFilePath     = $customKnownNameFile
                ExcludeDefaultPattern = $true
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $jsonOutput = Get-Content $configResults.FullName | ConvertFrom-Json

            $balanceColumn = $jsonOutput.Tables.Columns | Where-Object Name -eq "Balance"
            $balanceColumn.MaskingType | Should -Be "Finance"
            $balanceColumn.SubType | Should -Be "Amount"
            $balanceColumn.MaxValue | Should -Be 9223372036854775807

            # Random/Int generates a number, so the recommendation of the National ID rule stays
            $personnummerColumn = $jsonOutput.Tables.Columns | Where-Object Name -eq "Personnummer"
            $personnummerColumn.MaskingType | Should -Be "Random"
            $personnummerColumn.SubType | Should -Be "Int"
            $personnummerColumn.MaxValue | Should -Be 9223372036854775807

            # Phone/PhoneNumber generates a formatted string, so the column is masked by its data type
            $telefonColumn = $jsonOutput.Tables.Columns | Where-Object Name -eq "Telefon"
            $telefonColumn.MaskingType | Should -Be "Random"
            $telefonColumn.SubType | Should -Be "Long"
            $telefonColumn.MaxValue | Should -Be 9223372036854775807

            # No -MaxValue, so the bigint bound from the configuration reaches the generators. Random/Int takes Int32
            # bounds and used to throw on it, which gave "Failure" and left the column unmasked.
            $splatMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                FilePath    = $configResults.FullName
            }
            $maskingResults = @(Invoke-DbaDbDataMasking @splatMasking)

            $WarnVar | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Status | Should -Be "Successful"
            $maskingResults[0].Rows | Should -Be 20

            # The originals are negative and the generators start from the MinValue 1, so every value changes
            $after = @(Invoke-DbaQuery @splatQuery)
            $after.Count | Should -Be $before.Count
            for ($i = 0; $i -lt $before.Count; $i++) {
                $after[$i].Balance | Should -Not -Be $before[$i].Balance
                $after[$i].Personnummer | Should -Not -Be $before[$i].Personnummer
                $after[$i].Telefon | Should -Not -Be $before[$i].Telefon
                $after[$i].Balance | Should -BeGreaterThan 0
                $after[$i].Personnummer | Should -BeGreaterThan 0
                $after[$i].Personnummer | Should -BeLessOrEqual 2147483647
                $after[$i].Telefon | Should -BeGreaterThan 0
            }
        }

        It "Generates a configuration that masks text columns that are shorter than the values of their known names" {
            $splatQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Query       = "SELECT Id, Kon, Telefon, Postnummer FROM dbo.Member ORDER BY Id"
            }
            $before = @(Invoke-DbaQuery @splatQuery)

            # The built-in known names: Kon matches Gender, Telefon matches Phone and Postnummer matches Zipcode
            $splatMaskingConfig = @{
                SqlInstance           = $TestConfig.InstanceSingle
                Database              = $maskingDbName
                Table                 = "Member"
                Path                  = $backupPath
                ExcludeDefaultPattern = $true
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $jsonOutput = Get-Content $configResults.FullName | ConvertFrom-Json

            # Person/Gender writes Male or Female, Phone/PhoneNumber up to 21 characters and Address/Zipcode up to 10.
            # SQL Server rejects the whole batch for one value that is longer than the column, which left the table
            # unmasked, so these columns keep the format of their values.
            foreach ($columnName in "Kon", "Telefon", "Postnummer") {
                $memberColumn = $jsonOutput.Tables.Columns | Where-Object Name -eq $columnName
                $memberColumn.MaskingType | Should -Be "Random"
                $memberColumn.SubType | Should -Be "KeepFormat"
            }

            $splatMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                FilePath    = $configResults.FullName
            }
            $maskingResults = @(Invoke-DbaDbDataMasking @splatMasking)

            $WarnVar | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Status | Should -Be "Successful"
            $maskingResults[0].Rows | Should -Be 20

            # Every row has another value in every column, also in the single letter of Kon, which a shuffle would
            # leave as it is. The values look as they did: one capital letter, a phone number with its hyphen and
            # its spaces, and five digits.
            $after = @(Invoke-DbaQuery @splatQuery)
            $after.Count | Should -Be 20
            for ($i = 0; $i -lt $before.Count; $i++) {
                $after[$i].Id | Should -Be $before[$i].Id
                $after[$i].Kon | Should -Not -BeExactly $before[$i].Kon
                $after[$i].Kon | Should -MatchExactly "^[A-Z]$"
                $after[$i].Telefon | Should -Not -BeExactly $before[$i].Telefon
                $after[$i].Telefon | Should -MatchExactly "^[0-9]{3}-[0-9]{3} [0-9]{2} [0-9]{2}$"
                $after[$i].Postnummer | Should -Not -BeExactly $before[$i].Postnummer
                $after[$i].Postnummer | Should -MatchExactly "^[0-9]{5}$"
            }
        }

        It "Generates a configuration that masks columns that the generator of their known name cannot write to" {
            $splatQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Query       = "SELECT Id, StreetNo, MidName, WebAddr, AccountNumber, AccountNumberValidFrom, Account_Number FROM dbo.Subscriber ORDER BY Id"
            }
            $before = @(Invoke-DbaQuery @splatQuery)

            $splatMaskingConfig = @{
                SqlInstance           = $TestConfig.InstanceSingle
                Database              = $maskingDbName
                Table                 = "Subscriber"
                Path                  = $backupPath
                ExcludeDefaultPattern = $true
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig

            # All columns of a row are written by one UPDATE, so one value that does not fit leaves the whole row unmasked
            $splatMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                FilePath    = $configResults.FullName
            }
            $maskingResults = @(Invoke-DbaDbDataMasking @splatMasking)

            $WarnVar | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Status | Should -Be "Successful"
            $maskingResults[0].Rows | Should -Be 20

            $after = @(Invoke-DbaQuery @splatQuery)
            $after.Count | Should -Be 20
            for ($i = 0; $i -lt $before.Count; $i++) {
                $after[$i].Id | Should -Be $before[$i].Id
                $after[$i].StreetNo | Should -Not -BeExactly $before[$i].StreetNo
                $after[$i].StreetNo | Should -MatchExactly "^[0-9]{2}[A-Z]$"
                $after[$i].MidName | Should -Not -BeExactly $before[$i].MidName
                $after[$i].MidName | Should -MatchExactly "^[A-Z]$"
                $after[$i].WebAddr | Should -Not -BeExactly $before[$i].WebAddr
                $after[$i].WebAddr | Should -MatchExactly "^[a-z][0-9]{2}\.[a-z]{4}$"
                $after[$i].AccountNumber | Should -Not -Be $before[$i].AccountNumber
                $after[$i].AccountNumberValidFrom | Should -Not -Be $before[$i].AccountNumberValidFrom
                $after[$i].Account_Number | Should -Not -BeExactly $before[$i].Account_Number
                $after[$i].Account_Number | Should -MatchExactly "^[A-Z]{2}-[0-9]{7}$"
            }
        }

        It "Generates a configuration that masks every row when a National ID is a number with decimals" {
            $splatQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Query       = "SELECT Id, CPR, Personnummer, City FROM dbo.Reading ORDER BY Id"
            }
            $before = @(Invoke-DbaQuery @splatQuery)

            $splatMaskingConfig = @{
                SqlInstance           = $TestConfig.InstanceSingle
                Database              = $maskingDbName
                Table                 = "Reading"
                Path                  = $backupPath
                ExcludeDefaultPattern = $true
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $configColumns = (Get-Content -Path $configResults.FullName -Raw | ConvertFrom-Json).Tables.Columns
            ($configColumns | Where-Object Name -eq "CPR").SubType | Should -Be "Decimal"
            ($configColumns | Where-Object Name -eq "Personnummer").SubType | Should -Be "Decimal"

            $splatMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                FilePath    = $configResults.FullName
            }
            $maskingResults = @(Invoke-DbaDbDataMasking @splatMasking)
            $WarnVar | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Status | Should -Be "Successful"
            $maskingResults[0].Rows | Should -Be 80

            $after = @(Invoke-DbaQuery @splatQuery)
            $after.Count | Should -Be 80
            for ($i = 0; $i -lt $before.Count; $i++) {
                $after[$i].City | Should -Not -BeExactly $before[$i].City
                # Every value was negative and the bounds are not
                $after[$i].CPR | Should -BeGreaterOrEqual 0
                $after[$i].Personnummer | Should -BeGreaterThan 0
            }
        }

        It "Generates a configuration whose values fit the data type and the length of every column" {
            $splatQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Query       = "SELECT * FROM dbo.Shipment ORDER BY Id"
            }
            $before = @(Invoke-DbaQuery @splatQuery)

            $splatMaskingConfig = @{
                SqlInstance           = $TestConfig.InstanceSingle
                Database              = $maskingDbName
                Table                 = "Shipment"
                Path                  = $backupPath
                ExcludeDefaultPattern = $true
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            Test-DbaDbDataMaskingConfig -FilePath $configResults.FullName | Should -BeNullOrEmpty

            # All columns of a row are written by one UPDATE, so one value that does not fit leaves the whole row unmasked
            $splatMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                FilePath    = $configResults.FullName
            }
            $maskingResults = @(Invoke-DbaDbDataMasking @splatMasking)

            $WarnVar | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Status | Should -Be "Successful"
            $maskingResults[0].Rows | Should -Be 20

            $after = @(Invoke-DbaQuery @splatQuery)
            $after.Count | Should -Be 20
            for ($i = 0; $i -lt $before.Count; $i++) {
                $after[$i].Id | Should -Be $before[$i].Id
                foreach ($columnName in "Opened", "Closes", "Weight", "Score", "Ratio", "City", "Country", "EMail", "CreditCard", "Password", "Resume", "ProductName") {
                    $after[$i].$columnName | Should -Not -BeExactly $before[$i].$columnName -Because "$columnName is masked"
                }
                $after[$i].Ratio | Should -BeGreaterOrEqual 0
                $after[$i].EMail | Should -MatchExactly "^[a-z]{2}[0-9]{2}@[a-z]{4}\.[a-z]{2}$"
                $after[$i].CreditCard | Should -MatchExactly "^[0-9]{16}$"
                $after[$i].Password | Should -MatchExactly "^[A-Z][a-z]{5}-[0-9]{2}$"
                $after[$i].ProductName | Should -MatchExactly "^[A-Z][a-z]{4} [0-9]$"
            }
            # A shuffle of the digits of the value: it can hit the value itself in one row, but not in all of them
            ($after.LegacyGuid -join ";") | Should -Not -Be ($before.LegacyGuid -join ";")
        }

        It "Generates a configuration that uses a custom number rule for a bigint column as configured" {
            # Random/Even takes Int32 bounds, which the MaxValue of a bigint column is outside of. The rule was replaced
            # by Random/Long for that reason, whose odd numbers the constraint rejects, although the rule works with
            # -MaxValue.
            $customKnownNameFile = Join-Path -Path $backupPath -ChildPath "even-knownnames.json"
            $customKnownNameJson = @"
[{ "Name": "Code", "Category": "Personal", "Pattern": ["^Code$"], "MaskingType": "Random", "MaskingSubType": "Even" }]
"@
            Set-Content -Path $customKnownNameFile -Value $customKnownNameJson

            $splatMaskingConfig = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $maskingDbName
                Table                   = "Parcel"
                Path                    = $backupPath
                KnownNameFilePath       = $customKnownNameFile
                ExcludeDefaultKnownName = $true
                ExcludeDefaultPattern   = $true
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $jsonOutput = Get-Content $configResults.FullName | ConvertFrom-Json
            $codeColumn = $jsonOutput.Tables.Columns | Where-Object Name -eq "Code"

            $codeColumn.MaskingType | Should -Be "Random"
            $codeColumn.SubType | Should -Be "Even"

            $splatMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                FilePath    = $configResults.FullName
                MaxValue    = 100
            }
            $maskingResults = @(Invoke-DbaDbDataMasking @splatMasking)

            $WarnVar | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Status | Should -Be "Successful"
            $maskingResults[0].Rows | Should -Be 20

            # The originals are 1002 and up, so every value changed
            $splatQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Query       = "SELECT Id, Code FROM dbo.Parcel ORDER BY Id"
            }
            $after = @(Invoke-DbaQuery @splatQuery)
            $after.Count | Should -Be 20
            foreach ($row in $after) {
                $row.Code % 2 | Should -Be 0
                $row.Code | Should -BeGreaterThan 0
                $row.Code | Should -BeLessOrEqual 100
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

            $WarnVar | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Status | Should -Be "Successful"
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

        It "Generates a configuration that keeps the format of National IDs in text columns" {
            $splatQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Query       = "SELECT Id, Henkilotunnus, Reference, Insured, Pension, Personnummer, Guardian, Medborgarskap FROM dbo.Citizen ORDER BY Id"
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

            # Random/Int would write a number between the length bounds, such as 6 to 11, and a shuffle of the characters
            # can move the hyphen of a Personnummer. The constraints reject both, which leaves the IDs unmasked.
            $maskedColumnNames = @(
                "Henkilotunnus",
                "Reference",
                "Insured",
                "Pension",
                "Personnummer",
                "Guardian",
                "Medborgarskap"
            )
            foreach ($columnName in $maskedColumnNames) {
                $column = $jsonOutput.Tables.Columns | Where-Object Name -eq $columnName
                $column.MaskingType | Should -Be "Random"
                $column.SubType | Should -Be "KeepFormat"
            }

            $splatMasking = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                FilePath    = $configResults.FullName
            }
            $maskingResults = @(Invoke-DbaDbDataMasking @splatMasking)

            # The unique indexes on Henkilotunnus and Guardian make the masking prepare their values in advance. A NULL in
            # Guardian has no format to keep and used to give a warning on every such row.
            $WarnVar | Should -BeNullOrEmpty
            $maskingResults.Count | Should -Be 1
            $maskingResults[0].Status | Should -Be "Successful"
            $maskingResults[0].Rows | Should -Be 10

            # Every digit became another digit and every letter another letter, so every value changed. All other
            # characters are where they were: the hyphens, the spaces and the dots.
            $after = @(Invoke-DbaQuery @splatQuery)
            $after.Count | Should -Be $before.Count
            for ($i = 0; $i -lt $before.Count; $i++) {
                foreach ($columnName in $maskedColumnNames) {
                    if ($before[$i].$columnName -is [System.DBNull]) {
                        $after[$i].$columnName | Should -BeOfType [System.DBNull]
                        continue
                    }
                    $after[$i].$columnName | Should -Not -BeExactly $before[$i].$columnName
                    $afterFormat = $after[$i].$columnName -creplace "[0-9]", "9" -creplace "[A-Z]", "A"
                    $beforeFormat = $before[$i].$columnName -creplace "[0-9]", "9" -creplace "[A-Z]", "A"
                    $afterFormat | Should -BeExactly $beforeFormat
                }
                # The spaces and dots stay where they were, so none of them ends up at the end, where LEN does not count it
                ($after[$i].Insured -replace "[0-9]", "#") | Should -Be ($before[$i].Insured -replace "[0-9]", "#")
                ($after[$i].Pension -replace "[0-9]", "#") | Should -Be ($before[$i].Pension -replace "[0-9]", "#")
            }
        }

        It "Keeps NULL in a column with a unique index that keeps its format when the configuration does not keep NULL" {
            # Without KeepNull a NULL row takes what was prepared for the unique index. A row without a value has no
            # format to keep, so it stays NULL: an empty string would break the constraint on the length.
            $splatMaskingConfig = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $maskingDbName
                Table       = "Dependant"
                Path        = $backupPath
            }
            $configResults = New-DbaDbMaskingConfig @splatMaskingConfig
            $maskingConfig = Get-Content -Path $configResults.FullName -Raw | ConvertFrom-Json
            $guardianColumn = $maskingConfig.Tables.Columns | Where-Object Name -eq "Guardian"
            $guardianColumn.SubType | Should -Be "KeepFormat"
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
            $maskingResults[0].Status | Should -Be "Successful"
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