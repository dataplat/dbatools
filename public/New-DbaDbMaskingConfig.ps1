function New-DbaDbMaskingConfig {
    <#
    .SYNOPSIS
        Scans database tables to detect sensitive data and creates a JSON configuration file for data masking

    .DESCRIPTION
        Analyzes SQL Server database tables and columns to automatically detect potentially sensitive information (PII) and generates a JSON configuration file that defines how to mask each identified column. The function uses pattern matching against column names and data sampling to identify sensitive data like Social Security Numbers, email addresses, phone numbers, and other PII based on predefined patterns and known column naming conventions.

        The generated configuration file is consumed by Invoke-DbaDbDataMasking to perform the actual data masking operations. This two-step process allows you to review and customize the masking strategy before applying changes to your data, making it safer for creating development and testing environments from production databases.

        The function intelligently determines appropriate masking methods based on data type and detected PII category - for example, dates get randomized to past dates, monetary values use commerce pricing patterns, and strings get realistic fake data rather than simple scrambling. You can customize the detection process using your own pattern files and known name definitions to handle organization-specific sensitive data patterns.

        Note that the following column and data types are not currently supported:
        Identity
        ForeignKey
        Computed
        Hierarchyid
        Geography
        Geometry
        Xml

        Read more here:
        https://sachabarbs.wordpress.com/2018/06/11/bogus-simple-fake-data-tool/
        https://github.com/bchavez/Bogus

    .PARAMETER SqlInstance
        The target SQL Server instance or instances.

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Database
        Databases to process through

    .PARAMETER Table
        Tables to process. By default all the tables will be processed

    .PARAMETER Column
        Columns to process. By default all the columns will be processed

    .PARAMETER Path
        Path where to save the generated JSON files.
        Th naming convention will be "servername.databasename.tables.json"

    .PARAMETER Locale
        Set the local to enable certain settings in the masking

    .PARAMETER CharacterString
        The characters to use in string data. 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789' by default

    .PARAMETER SampleCount
        Amount of rows to sample to make an assessment. The default is 100

    .PARAMETER KnownNameFilePath
        Points to a file containing the custom known names

    .PARAMETER PatternFilePath
        Points to a file containing the custom patterns

    .PARAMETER ExcludeDefaultKnownName
        Excludes the default known names

    .PARAMETER ExcludeDefaultPattern
        Excludes the default patterns

    .PARAMETER Force
        Forcefully execute commands when needed

    .PARAMETER InputObject
        Used for piping the values from Invoke-DbaDbPiiScan

    .PARAMETER WhatIf
        Shows what would happen if the command were to run. No actions are actually performed.

    .PARAMETER Confirm
        Prompts you for confirmation before executing any changing operations within the command.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Masking, DataMasking
        Author: Sander Stad (@sqlstad, sqlstad.nl) | Chrissy LeMaire (@cl, netnerds.net)

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/New-DbaDbMaskingConfig

    .OUTPUTS
        System.IO.FileInfo

        Returns one file information object per generated JSON configuration file. The JSON file contains the masking configuration for all detected sensitive columns in the specified database and tables. If no sensitive data is detected, nothing is returned.

        File naming convention:
        - Default: "servername.databasename.DataMaskingConfig.json"
        - With table filter (1-4 tables): "servername.databasename.table1-table2.DataMaskingConfig.json"
        - With table filter (5+ tables): "servername.databasename.Tables_yyyyMMddHHmmss.DataMaskingConfig.json"

        The returned FileInfo object includes standard properties:
        - Name: The generated filename
        - FullName: The complete file path
        - Length: File size in bytes
        - CreationTime: When the configuration file was created
        - LastWriteTime: When the configuration file was last modified

        The JSON file structure contains:
        - Name: Database name
        - Type: "DataMaskingConfiguration"
        - Tables: Array of table objects, each containing:
          - Name: Table name
          - Schema: Table schema
          - Columns: Array of column masking specifications
          - HasUniqueIndex: Boolean indicating if table has unique indexes
          - FilterQuery: Optional query to filter which rows get masked

        This configuration file is consumed by Invoke-DbaDbDataMasking to perform the actual data masking operations.

    .EXAMPLE
        New-DbaDbMaskingConfig -SqlInstance SQLDB1 -Database DB1 -Path C:\Temp\clone

        Process all tables and columns for database DB1 on instance SQLDB1

    .EXAMPLE
        New-DbaDbMaskingConfig -SqlInstance SQLDB1 -Database DB1 -Table Customer -Path C:\Temp\clone

        Process only table Customer with all the columns

    .EXAMPLE
        New-DbaDbMaskingConfig -SqlInstance SQLDB1 -Database DB1 -Table Customer -Column City -Path C:\Temp\clone

        Process only table Customer and only the column named "City"
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "Low")]
    param (
        [DbaInstanceParameter[]]$SqlInstance,
        [PSCredential]$SqlCredential,
        [string[]]$Database,
        [string[]]$Table,
        [string[]]$Column,
        [parameter(Mandatory)]
        [string]$Path,
        [string]$Locale = 'en',
        [string]$CharacterString = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789',
        [int]$SampleCount = 100,
        [string]$KnownNameFilePath,
        [string]$PatternFilePath ,
        [switch]$ExcludeDefaultKnownName,
        [switch]$ExcludeDefaultPattern,
        [switch]$Force,
        [parameter(ValueFromPipeline = $true)]
        [object[]]$InputObject,
        [switch]$EnableException
    )
    begin {

        # Initialize the arrays
        $knownNames = @()
        $patterns = @()

        # Records on every rule whether it is built in: the recommendation of a built-in rule can be adjusted to the
        # column, a custom rule is used as configured. Custom rules are marked as well, so that a file cannot claim it.
        $splatBuiltInRule = @{
            MemberType = "NoteProperty"
            Name       = "IsDefaultRule"
            Value      = $true
            Force      = $true
        }
        $splatCustomRule = @{
            MemberType = "NoteProperty"
            Name       = "IsDefaultRule"
            Value      = $false
            Force      = $true
        }

        # Get the known names
        if (-not $ExcludeDefaultKnownName) {
            try {
                # Not $knownNameFilePath: variable names are case insensitive, so that name overwrote -KnownNameFilePath
                $defaultKnownNameFilePath = Resolve-Path -Path "$script:PSModuleRoot\bin\datamasking\pii-knownnames.json"
                # The default files are UTF-8 without a BOM, which Windows PowerShell would otherwise read as ANSI
                $defaultKnownNames = Get-Content -Path $defaultKnownNameFilePath -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
                foreach ($defaultKnownName in $defaultKnownNames) {
                    $defaultKnownName | Add-Member @splatBuiltInRule
                }
                $knownNames += $defaultKnownNames
            } catch {
                Stop-Function -Message "Couldn't parse known names file" -ErrorRecord $_
                return
            }
        }

        # Get the patterns
        if (-not $ExcludeDefaultPattern) {
            try {
                $defaultPatternFilePath = Resolve-Path -Path "$script:PSModuleRoot\bin\datamasking\pii-patterns.json"
                $patterns = Get-Content -Path $defaultPatternFilePath -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
                foreach ($defaultPattern in $patterns) {
                    $defaultPattern | Add-Member @splatBuiltInRule
                }
            } catch {
                Stop-Function -Message "Couldn't parse pattern file" -ErrorRecord $_
                return
            }
        }

        # Get custom known names and patterns
        if ($KnownNameFilePath) {
            if (Test-Path -Path $KnownNameFilePath) {
                try {
                    $customKnownNames = Get-Content -Path $KnownNameFilePath -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
                    foreach ($customKnownName in $customKnownNames) {
                        $customKnownName | Add-Member @splatCustomRule
                    }
                    $knownNames += $customKnownNames
                } catch {
                    Stop-Function -Message "Couldn't parse known types file" -ErrorRecord $_ -Target $KnownNameFilePath
                    return
                }
            } else {
                Stop-Function -Message "Couldn't not find known names file" -Target $KnownNameFilePath
            }
        }

        if ($PatternFilePath ) {
            if (Test-Path -Path $PatternFilePath ) {
                try {
                    $customPatterns = Get-Content -Path $PatternFilePath  -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
                    foreach ($customPattern in $customPatterns) {
                        $customPattern | Add-Member @splatCustomRule
                    }
                    $patterns += $customPatterns
                } catch {
                    Stop-Function -Message "Couldn't parse patterns file" -ErrorRecord $_ -Target $PatternFilePath
                    return
                }
            } else {
                Stop-Function -Message "Couldn't not find patterns file" -Target $PatternFilePath
            }
        }

        # Check if the Path is accessible
        if (-not (Test-Path -Path $Path)) {
            try {
                $null = New-Item -Path $Path -ItemType Directory -Force:$Force
            } catch {
                Stop-Function -Message "Could not create Path directory" -ErrorRecord $_ -Target $Path
            }
        } else {
            if ((Get-Item $path) -isnot [System.IO.DirectoryInfo]) {
                Stop-Function -Message "$Path is not a directory"
            }
        }

        $supportedDataTypes = @(
            'bit', 'bigint', 'bool',
            'char', 'date',
            'datetime', 'datetime2',
            'decimal', 'numeric',
            'float',
            'int',
            'money',
            'nchar', 'ntext', 'nvarchar',
            'smalldatetime', 'smallint',
            'text', 'time', 'tinyint',
            'uniqueidentifier', 'userdefineddatatype',
            'varchar'
        )

        # Invoke-DbaDbDataMasking can only write a number to these data types. A known name or pattern that
        # generates anything else, such as Person/Gender (Male/Female) for a tinyint gender code, fails the
        # conversion and leaves the column unmasked.
        $numericDataTypes = @(
            'bigint', 'decimal', 'float', 'int', 'money',
            'numeric', 'smallint', 'tinyint'
        )
        $booleanDataTypes = @('bit', 'bool')
        # The Random subtypes that generate a number. Get-DbaRandomizedValue brings a bound that is outside of the
        # type of such a subtype into its range, so each of them takes the MinValue and MaxValue of any numeric
        # column: Random/Int generates a number up to 2147483647 for a bigint column.
        $numericRandomSubTypes = @(
            "Byte",
            "Decimal",
            "Double",
            "Even",
            "Float",
            "Int",
            "Long",
            "Number",
            "Odd",
            "SByte",
            "Short",
            "UInt",
            "ULong",
            "UShort"
        )
        # The ones of them that generate a number with decimals
        $fractionalRandomSubTypes = @(
            "Decimal",
            "Double",
            "Float"
        )
        # For a numeric column Invoke-DbaDbDataMasking turns these subtypes into a shuffle of the digits of the
        # existing value, whatever the masking type, so the value keeps its length and can still meet a constraint
        $numericShuffleSubTypes = @(
            "Shuffle",
            "String",
            "String2"
        )
        # These take decimal bounds and generate a number within them
        $numericBoundedGenerators = @(
            "Finance/Amount",
            "Commerce/Price"
        )
        # For these data types MinValue and MaxValue are lengths, so a Random number subtype writes a number between
        # them, such as 6 to 11 for a varchar(11) National ID, which breaks any constraint on the length or the format
        # of the value. Invoke-DbaDbDataMasking applies Random/KeepFormat to the existing value instead: every digit
        # becomes another digit and every letter another letter, and all other characters stay where they are.
        $keepFormatTextDataTypes = @(
            "char",
            "nchar",
            "ntext",
            "nvarchar",
            "text",
            "varchar"
        )
        # The longest text that these generators write, in characters. The built-in rules recommend them for names
        # such as Gender, Kon, Telefon and Postnummer, and such a column is often shorter: a char(1) for M or F, a
        # char(5) for a zip code. SQL Server does not take a longer value and rejects the UPDATE of the whole batch
        # with it. These are the lengths for en, the default locale of Invoke-DbaDbDataMasking. The locale that the
        # masking will run with is not known when the configuration is written, and another one can write more:
        # fr_CA has phone numbers of 23 characters. A date of birth is written as the session writes a date and a
        # time, which is 12/31/1999 12:59:59 PM in en-US.
        $maximumGeneratedLength = @{
            "Person/Gender"            = 6
            "Person/DateOfBirth"       = 22
            "Phone/PhoneNumber"        = 21
            "Address/Zipcode"          = 10
            # The three longest are Alexandrine, 12345 Runolfsdottir Throughway and https://christopher.info
            "Name/FirstName"           = 11
            "Address/StreetAddress"    = 30
            "Internet/Url"             = 24
            # The longest first name and the longest last name, Runolfsdottir with 13 characters, with what comes between
            # and after them: North Christopherborough, three last names as in "A, B and C", first.last99@hotmail.com
            "Name/LastName"            = 13
            "Name/FullName"            = 25
            "Address/City"             = 24
            "Company/CompanyName"      = 46
            "Internet/Email"           = 39
            "Internet/Username"        = 27
            # British Indian Ocean Territory (Chagos Archipelago), South Carolina and Buckinghamshire
            "Address/Country"          = 51
            "Address/State"            = 14
            "Address/County"           = 15
            # A number between the length bounds of the column with four decimals, such as 4310.2203
            "Address/Latitude"         = 9
            "Finance/CreditcardNumber" = 24
            "Finance/CreditcardCvv"    = 3
            "Finance/Iban"             = 31
            "Finance/BitcoinAddress"   = 35
            "Internet/Ip"              = 15
            "Internet/Ipv6"            = 39
            "Person/Phone"             = 21
        }
        # These write as many characters as MaxValue allows, which is 2147483647 for a text column. An account number of
        # that length takes more memory than there is, and a password or a resume ends the PowerShell process with a
        # stack overflow.
        $lengthDrivenGenerators = @(
            "Finance/Account",
            "Internet/Password",
            "Lorem/Letter"
        )
        # Only the Date generators and a date of birth can be written to these data types
        $dateDataTypes = @(
            "date",
            "datetime",
            "datetime2",
            "smalldatetime",
            "time"
        )
        $limitedTextDataTypes = @(
            "char",
            "nchar",
            "nvarchar",
            "varchar"
        )

        $maskingconfig = @()
    }
    process {
        if (Test-FunctionInterrupt) { return }

        if ($InputObject) {
            $searchArray = @()
            $searchArray += $InputObject | Select-Object ComputerName, InstanceName, SqlInstance, Database, Schema, Table, Column
        }

        if ($SqlInstance) {
            $databases += Get-DbaDatabase -SqlInstance $SqlInstance -SqlCredential $SqlCredential -Database $Database
        }

        foreach ($db in $databases) {
            $server = $db.Parent
            $tables = @()

            # Get the tables
            if ($Table) {
                $tablecollection = $db.Tables | Where-Object Name -in $Table
            } else {
                $tablecollection = $db.Tables
            }

            if ($tablecollection.Count -lt 1) {
                Stop-Function -Message "The database does not contain any tables" -Target $db -Continue
            }

            # Loop through the tables
            foreach ($tableobject in $tablecollection) {
                Write-Message -Message "Processing table [$($tableobject.Schema)].[$($tableobject.Name)]" -Level Verbose

                $hasUniqueIndex = $false

                if ($tableobject.Indexes.IsUnique) {
                    $hasUniqueIndex = $true
                }

                $columns = @()

                # Get the columns
                if ($Column) {
                    [array]$columncollection = $tableobject.Columns | Where-Object Name -in $Column
                } else {
                    [array]$columncollection = $tableobject.Columns
                }

                foreach ($columnobject in $columncollection) {
                    $result = $minValue = $maxValue = $null

                    # Skip incompatible columns
                    if ($columnobject.Identity) {
                        Write-Message -Level Verbose -Message "Skipping $columnobject because it is an identity column"
                        continue
                    }

                    if ($columnobject.IsForeignKey) {
                        Write-Message -Level Verbose -Message "Skipping $columnobject because it is a foreign key"
                        continue
                    }

                    if ($columnobject.Computed) {
                        Write-Message -Level Verbose -Message "Skipping $columnobject because it is a computed column"
                        continue
                    }

                    if ($server.VersionMajor -ge 13 -and $columnobject.GeneratedAlwaysType -ne 'None') {
                        Write-Message -Level Verbose -Message "Skipping $columnobject because it is a computed column for temporal tables"
                        continue
                    }

                    if ($columnobject.DataType.Name -notin $supportedDataTypes) {
                        Write-Message -Level Verbose -Message "Skipping $columnobject because it is not a supported data type"
                        continue
                    }

                    if ($columnobject.DataType.SqlDataType.ToString().ToLowerInvariant() -eq 'xml') {
                        Write-Message -Level Verbose -Message "Skipping $columnobject because it is a xml column"
                        continue
                    }

                    $searchObject = [PSCustomObject]@{
                        ComputerName = $db.Parent.ComputerName
                        InstanceName = $db.Parent.ServiceName
                        SqlInstance  = $db.Parent.DomainInstanceName
                        Database     = $db.Name
                        Schema       = $tableobject.Schema
                        Table        = $tableobject.Name
                        Column       = $columnobject.Name
                    }

                    if ($columnobject.Datatype.Name -in 'date', 'datetime', 'datetime2', 'smalldatetime', 'time') {
                        $columnLength = $columnobject.Datatype.NumericScale
                    } else {
                        $columnLength = $columnobject.Datatype.MaximumLength
                    }

                    $columnType = $columnobject.DataType.Name

                    switch ($columnType) {
                        "bigint" {
                            $minValue = 1
                            $maxValue = 9223372036854775807
                        }
                        { $_ -in "char", "nchar", "nvarchar", "varchar" } {
                            if ($columnLength -eq -1) {
                                if ($_ -in "char", "varchar") {
                                    $minValue = 1
                                    $maxValue = 8000
                                } elseif ($_ -in "nchar", "nvarchar") {
                                    $minValue = 1
                                    $maxValue = 4000
                                }
                            } else {
                                $minValue = [int]($columnLength / 2)
                                $maxValue = $columnLength
                            }
                        }
                        "date" { $maxValue = $null }
                        "datetime" { $maxValue = $null }
                        "datetime2" { $maxValue = $null }
                        { $_ -in "decimal", "numeric" } {
                            $minValue = 1.1
                            $maxValue = $null
                            # Without a MaxValue the masking generates numbers up to 10, which a column with less than two
                            # digits before the decimal point does not take: a decimal(3,2) ends at 9.99, a decimal(3,3) at 0.999
                            $decimalScale = $columnobject.DataType.NumericScale
                            $integerDigits = $columnobject.DataType.NumericPrecision - $decimalScale
                            if ($integerDigits -lt 2) {
                                # 15 decimals are what a number in the JSON file keeps in every version of PowerShell
                                $decimals = "9" * [math]::Min($decimalScale, 15)
                                if ($integerDigits -eq 1) {
                                    $maxValue = [decimal]"9.$decimals"
                                } else {
                                    $minValue = 0
                                    $maxValue = [decimal]"0.$decimals"
                                }
                            }
                        }
                        "float" {
                            $minValue = 1.1
                            $maxValue = $null
                        }
                        "int" {
                            $minValue = 1
                            $maxValue = 2147483647
                        }
                        "money" {
                            $minValue = 1.0
                            $maxValue = 922337203685477.5807
                        }
                        "smallint" {
                            $minValue = 1
                            $maxValue = 32767
                        }
                        "smalldatetime" {
                            $maxValue = $null
                        }
                        "text" {
                            $minValue = 10
                            $maxValue = 2147483647
                        }
                        "time" {
                            $maxValue = $null
                        }
                        "tinyint" {
                            $minValue = 1
                            $maxValue = 255
                        }
                        "varbinary" {
                            $maxValue = $columnLength
                        }
                        "userdefineddatatype" {
                            if ($columnLength -eq 1) {
                                $maxValue = $columnLength
                            } else {
                                $minValue = [int]($columnLength / 2)
                                $maxValue = $columnLength
                            }
                        }
                        default {
                            $minValue = [int]($columnLength / 2)
                            $maxValue = $columnLength
                        }
                    }

                    if ($searchArray -contains $searchObject) {
                        $result = $InputObject | Where-Object { $_.Database -eq $searchObject.Name -and $_.Schema -eq $searchObject.Schema -and $_.Table -eq $searchObject.Name -and $_.Column -eq $searchObject.Name }
                    } else {

                        if ($columnobject.InPrimaryKey -and $columnobject.DataType.SqlDataType.ToString().ToLowerInvariant() -notmatch 'date') {
                            # A column such as decimal(3,3) or char(1) takes no value between 2 and its MaxValue
                            if ($null -eq $maxValue -or $maxValue -ge 2) {
                                $minValue = 2
                            }
                        }

                        if ($columnobject.DataType.Name -eq "geography") {
                            # Add the results
                            $result = [PSCustomObject]@{
                                ComputerName   = $db.Parent.ComputerName
                                InstanceName   = $db.Parent.ServiceName
                                SqlInstance    = $db.Parent.DomainInstanceName
                                Database       = $db.Name
                                Schema         = $tableobject.Schema
                                Table          = $tableobject.Name
                                Column         = $columnobject.Name
                                "PII-Category" = "Location"
                                "PII-Name"     = "Geography"
                                FoundWith      = "DataType"
                                MaskingType    = "Random"
                                MaskingSubType = "Decimal"
                            }
                        } else {
                            if ($knownNames.Count -ge 1) {
                                # Go through the first check to see if any column is found with a known name
                                foreach ($knownName in $knownNames) {
                                    foreach ($pattern in $knownName.Pattern) {
                                        if ($null -eq $result -and $columnobject.Name -match $pattern ) {
                                            # Add the results
                                            $result = [PSCustomObject]@{
                                                ComputerName   = $db.Parent.ComputerName
                                                InstanceName   = $db.Parent.ServiceName
                                                SqlInstance    = $db.Parent.DomainInstanceName
                                                Database       = $db.Name
                                                Schema         = $tableobject.Schema
                                                Table          = $tableobject.Name
                                                Column         = $columnobject.Name
                                                "PII-Category" = $knownName.Category
                                                "PII-Name"     = $knownName.Name
                                                FoundWith      = "KnownName"
                                                MaskingType    = $knownName.MaskingType
                                                MaskingSubType = $knownName.MaskingSubType
                                                IsDefaultRule  = $knownName.IsDefaultRule -eq $true
                                            }
                                        }
                                    }
                                }
                                $knownName = $null
                            } else {
                                Write-Message -Level Verbose -Message "No known names found to perform check on"
                            }

                            # Go through the second check to see if any column is found with a known type
                            if ($patterns.Count -ge 1) {
                                if ($null -eq $result) {
                                    # Setup the query
                                    $query = "SELECT TOP($SampleCount) [$($columnobject.Name)] FROM [$($tableobject.Schema)].[$($tableobject.Name)]"

                                    # Get the data
                                    $dataset = @()

                                    try {
                                        $dataset += Invoke-DbaQuery -SqlInstance $SqlInstance -SqlCredential $SqlCredential -Database $db.Name -Query $query -EnableException
                                    } catch {
                                        $errormessage = $_.Exception.Message.ToString()
                                        Stop-Function -Message "Error executing query [$($tableobject.Schema)].[$($tableobject.Name)]: $errormessage" -Target $updatequery -Continue -ErrorRecord $_
                                    }

                                    # Check if there is any data
                                    if ($dataset.Count -ge 1) {

                                        # Loop through the patterns
                                        foreach ($patternobject in $patterns) {

                                            # If there is a result from the match
                                            if ($null -eq $result -and $dataset.$($columnobject.Name) -match $patternobject.Pattern) {
                                                # Add the results
                                                $result = [PSCustomObject]@{
                                                    ComputerName   = $db.Parent.ComputerName
                                                    InstanceName   = $db.Parent.ServiceName
                                                    SqlInstance    = $db.Parent.DomainInstanceName
                                                    Database       = $db.Name
                                                    Schema         = $tableobject.Schema
                                                    Table          = $tableobject.Name
                                                    Column         = $columnobject.Name
                                                    "PII-Category" = $patternobject.Category
                                                    "PII-Name"     = $patternobject.Name
                                                    FoundWith      = "Pattern"
                                                    MaskingType    = $patternobject.MaskingType
                                                    MaskingSubType = $patternobject.MaskingSubType
                                                    IsDefaultRule  = $patternobject.IsDefaultRule -eq $true
                                                }
                                            }
                                            $patternobject = $null
                                        }
                                    } else {
                                        Write-Message -Message "Table $($tableobject.Name) does not contain any rows" -Level Verbose
                                    }
                                }
                            } else {
                                Write-Message -Level Verbose -Message "No patterns found to perform check on"
                            }
                        }
                    }

                    # The column still is PII, but its masking follows the data type when the recommendation of a
                    # built-in rule cannot produce a value of that type. Only a built-in rule is adjusted to the column.
                    # A custom rule is used as configured, as it always was: whether its values fit also depends on
                    # what Invoke-DbaDbDataMasking runs with, such as -MaxValue, which is not known here.
                    if ($result -and $result.IsDefaultRule) {
                        $isCompatible = $true
                        $generatedLength = $maximumGeneratedLength["$($result.MaskingType)/$($result.MaskingSubType)"]
                        if ($columnType -in $numericDataTypes) {
                            if ($result.MaskingSubType -in $numericShuffleSubTypes) {
                                $isCompatible = $true
                            } elseif ("$($result.MaskingType)/$($result.MaskingSubType)" -in $numericBoundedGenerators) {
                                $isCompatible = $true
                            } else {
                                $isCompatible = $result.MaskingType -eq "Random" -and $result.MaskingSubType -in $numericRandomSubTypes
                                # A whole number has no place in a numeric(3,3): the MaxValue 0.999 becomes 1 as an integer,
                                # which the column does not take. Random/Decimal keeps to the bounds of such a column.
                                if ($columnType -in "decimal", "numeric" -and $columnobject.DataType.NumericScale -gt 0 -and $result.MaskingSubType -notin $fractionalRandomSubTypes) {
                                    $isCompatible = $false
                                }
                            }
                        } elseif ($columnType -in $booleanDataTypes) {
                            $isCompatible = $result.MaskingType -eq "Random" -and $result.MaskingSubType -eq "Bool"
                        } elseif ($columnType -eq "uniqueidentifier") {
                            $isCompatible = $result.MaskingType -eq "Random" -and $result.MaskingSubType -in "Guid", "Uuid"
                        } elseif ($columnType -in $dateDataTypes) {
                            $isCompatible = $result.MaskingType -eq "Date" -or "$($result.MaskingType)/$($result.MaskingSubType)" -eq "Person/DateOfBirth"
                        } elseif ($columnType -in $keepFormatTextDataTypes -and "$($result.MaskingType)/$($result.MaskingSubType)" -eq "Commerce/Categories") {
                            # This generator takes MaxValue as the number of categories and returns a list, which no column takes
                            Write-Message -Level Verbose -Message "Column [$($columnobject.Name)] matches $($result."PII-Name") ($($result.MaskingType)/$($result.MaskingSubType)), which generates a list instead of a text. Using Random/KeepFormat instead, which keeps the length and the format of every value."
                            $result.MaskingType = "Random"
                            $result.MaskingSubType = "KeepFormat"
                        } elseif ($columnType -eq "text" -and "$($result.MaskingType)/$($result.MaskingSubType)" -in $lengthDrivenGenerators) {
                            Write-Message -Level Verbose -Message "Column [$($columnobject.Name)] matches $($result."PII-Name") ($($result.MaskingType)/$($result.MaskingSubType)), which writes as many characters as the column takes. Using Random/KeepFormat instead, which keeps the length and the format of every value."
                            $result.MaskingType = "Random"
                            $result.MaskingSubType = "KeepFormat"
                        } elseif ($columnType -in $limitedTextDataTypes -and $columnLength -gt 0 -and $generatedLength -gt $columnLength) {
                            # A column of the maximum length, which has -1 here, takes every value. In a shorter one,
                            # Random/KeepFormat replaces every letter and every digit of the value that the row has, so
                            # the new value fits and is another one, also when it is a single character. The masking for
                            # the data type shuffles the characters of the value instead, which leaves an M as it is.
                            Write-Message -Level Verbose -Message "Column [$($columnobject.Name)] matches $($result."PII-Name") ($($result.MaskingType)/$($result.MaskingSubType)), which writes up to $generatedLength characters, more than the $columnLength of the column. Using Random/KeepFormat instead, which keeps the length and the format of every value."
                            $result.MaskingType = "Random"
                            $result.MaskingSubType = "KeepFormat"
                        } elseif ($columnType -in $keepFormatTextDataTypes -and $result.MaskingType -eq "Random" -and $result.MaskingSubType -in $numericRandomSubTypes) {
                            # The built-in rules for National IDs, health service numbers and nationalities recommend
                            # Random/Int for a number, which would land between the length bounds of the text column.
                            # Random/KeepFormat keeps the length and the format of every value instead, so 19650921-3384
                            # stays eight digits, a hyphen and four digits, and no digit or letter keeps its own value.
                            Write-Message -Level Verbose -Message "Column [$($columnobject.Name)] matches $($result."PII-Name") ($($result.MaskingType)/$($result.MaskingSubType)), which would write a number between the length bounds of a $columnType column. Using Random/KeepFormat instead, which keeps the length and the format of every value."
                            $result.MaskingSubType = "KeepFormat"
                        }

                        if (-not $isCompatible) {
                            Write-Message -Level Verbose -Message "Column [$($columnobject.Name)] matches $($result.'PII-Name') ($($result.MaskingType)/$($result.MaskingSubType)), which does not produce $columnType values. Using the masking for its data type instead."
                            $result = $null
                        }
                    }

                    if ($result) {
                        $columns += [PSCustomObject]@{
                            Name            = $columnobject.Name
                            ColumnType      = $columnType
                            CharacterString = $( if ($result.MaskingType -in "String", "String2") { $CharacterString } else { $null } )
                            MinValue        = $minValue
                            MaxValue        = $maxValue
                            MaskingType     = $result.MaskingType
                            SubType         = $result.MaskingSubType
                            Format          = $null
                            Separator       = $null
                            Deterministic   = $false
                            Nullable        = $columnobject.Nullable
                            KeepNull        = $true
                            Composite       = $null
                            Action          = $null
                            StaticValue     = $null
                        }
                    } else {
                        $type = "Random"

                        switch ($columnType) {
                            { $_ -in "bit", "bool" } { $subType = "Bool" }
                            # Random/Number takes Int32 bounds, so it would never generate a larger number
                            "bigint" { $subType = "Long" }
                            { $_ -in "char", "nchar", "nvarchar", "varchar" } { $subType = "String2" }
                            "date" {
                                $type = "Date"
                                $subType = "Past"
                            }
                            "datetime" {
                                $type = "Date"
                                $subType = "Past"
                            }
                            "datetime2" {
                                $type = "Date"
                                $subType = "Past"
                            }
                            "decimal" { $subType = "Decimal" }
                            "numeric" { $subType = "Decimal" }
                            "float" { $subType = "Float" }
                            "int" { $subType = "Number" }
                            "money" {
                                $type = "Commerce"
                                $subType = "Price"
                            }
                            "smallint" { $subType = "Number" }
                            "smalldatetime" {
                                $type = "Date"
                                $subType = "Past"
                            }
                            "text" { $subType = "String" }
                            "time" {
                                $type = "Date"
                                $subType = "Past"
                            }
                            "tinyint" { $subType = "Number" }
                            "varbinary" { $subType = "Byte" }
                            "userdefineddatatype" {
                                if ($columnLength -eq 1) {
                                    $subType = "Bool"
                                } else {
                                    $subType = "String2"
                                }
                            }
                            "uniqueidentifier" {
                                $subType = "Guid"
                            }
                            default {
                                $subType = "String2"
                            }
                        }

                        $columns += [PSCustomObject]@{
                            Name            = $columnobject.Name
                            ColumnType      = $columnType
                            CharacterString = $( if ($subType -in "String", "String2") { $CharacterString } else { $null } )
                            MinValue        = $minValue
                            MaxValue        = $maxValue
                            MaskingType     = $type
                            SubType         = $subType
                            Format          = $null
                            Separator       = $null
                            Deterministic   = $false
                            Nullable        = $columnobject.Nullable
                            KeepNull        = $true
                            Composite       = $null
                            Action          = $null
                            StaticValue     = $null
                        }
                    }
                }

                # Check if something needs to be generated
                if ($columns) {
                    $tables += [PSCustomObject]@{
                        Name           = $tableobject.Name
                        Schema         = $tableobject.Schema
                        Columns        = $columns
                        HasUniqueIndex = $hasUniqueIndex
                        FilterQuery    = $null
                    }
                } else {
                    Write-Message -Message "No columns match for masking in table $($tableobject.Name)" -Level Verbose
                }
            }

            # Check if something needs to be generated
            if ($tables) {
                $maskingconfig += [PSCustomObject]@{
                    Name   = $db.Name
                    Type   = "DataMaskingConfiguration"
                    Tables = $tables
                }
            } else {
                Write-Message -Message "No columns match for masking in table $($tableobject.Name)" -Level Verbose
            }

            # Write the data to the Path
            if ($maskingconfig) {
                Write-Message -Message "Writing masking config" -Level Verbose
                try {
                    $filenamepart = $server.Name.Replace('\', '$').Replace('TCP:', '').Replace(',', '.')

                    if ($Table) {
                        if ($Table.Count -ge 5) {
                            $temppath = Join-Path -Path $Path -ChildPath "$($filenamepart).$($db.Name).Tables_$(Get-Date -f 'yyyyMMddHHmmss').DataMaskingConfig.json"
                        } else {
                            $temppath = Join-Path -Path $Path -ChildPath "$($filenamepart).$($db.Name).$($Table -join '-').DataMaskingConfig.json"
                        }
                    } else {
                        $temppath = Join-Path -Path $Path -ChildPath "$($filenamepart).$($db.Name).DataMaskingConfig.json"
                    }

                    if (-not $script:isWindows) {
                        $temppath = $temppath.Replace("\", "/")
                    }

                    Set-Content -Path $temppath -Value ($maskingconfig | ConvertTo-Json -Depth 5)
                    Get-ChildItem -Path $temppath
                } catch {
                    Stop-Function -Message "Something went wrong writing the results to the '$Path'" -Target $Path -Continue -ErrorRecord $_
                }
            } else {
                Write-Message -Message "No tables to save for database $($db.Name) on $($server.Name)" -Level Verbose
            }
        }
    }
}