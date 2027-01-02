function Invoke-DbaDbDataMasking {
    <#
    .SYNOPSIS
        Replaces sensitive production data with randomized values using configurable masking rules

    .DESCRIPTION
        Replaces sensitive data in SQL Server databases with randomized values based on a JSON configuration file. This enables DBAs to create safe, non-production datasets for development, testing, and training environments without exposing real customer data.

        The function processes tables row-by-row, applying masking rules like generating fake names, addresses, phone numbers, or random strings while preserving data relationships and referential integrity. It supports deterministic masking to maintain consistency across related records and can handle unique constraints.

        Use New-DbaDbMaskingConfig to generate the required configuration file, which defines which columns to mask and what type of replacement data to generate. The masking process creates temporary tables and indexes to optimize performance during large data transformations.

        Note that the following column and data types are not currently supported:
        Identity
        ForeignKey
        Computed
        Hierarchyid
        Geography
        Geometry
        Xml

    .PARAMETER SqlInstance
        The target SQL Server instance or instances.

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Database
        Specifies which databases to mask on the target instance. Accepts wildcards for pattern matching.
        If omitted, uses the database name from the configuration file. Essential for targeting specific databases when the same config applies to multiple environments.

    .PARAMETER Table
        Limits masking to specific tables within the configuration file. Accepts wildcards for pattern matching.
        Use this when you need to mask only certain tables during testing or phased rollouts, rather than processing all tables defined in the config.

    .PARAMETER Column
        Restricts masking to specific columns within the selected tables. Accepts wildcards for pattern matching.
        Useful for testing individual column masks or when you need to re-mask specific columns without affecting others.

    .PARAMETER FilePath
        Path to the JSON configuration file that defines masking rules for tables and columns. Accepts pipeline input from New-DbaDbMaskingConfig.
        This file specifies which columns to mask, what type of fake data to generate, and handles relationships between tables to maintain referential integrity.

    .PARAMETER Locale
        Sets the locale for generating culture-specific fake data like names, addresses, and phone numbers. Defaults to 'en' (English).
        Change this when masking data for specific regions to ensure realistic replacement values that match your target environment's cultural context.

    .PARAMETER CharacterString
        Defines the character set used when generating random strings for masked data. Defaults to alphanumeric characters.
        Customize this to match your application's validation rules, such as excluding certain characters that might cause issues with your systems.

    .PARAMETER ExcludeTable
        Skips masking for specified tables even if they're defined in the configuration file. Accepts wildcards.
        Use this to temporarily exclude problematic tables during troubleshooting or when certain tables need to remain unchanged in specific environments.

    .PARAMETER ExcludeColumn
        Skips masking for specified columns even if they're defined in the configuration file. Accepts wildcards.
        Helpful for excluding columns that are part of unique indexes or when specific columns need to remain unchanged during testing phases.

    .PARAMETER MaxValue
        Overrides the maximum length for generated string values, useful for testing with shorter data than production allows.
        The smaller value between this parameter and the column's actual maximum length will be used. Primarily useful for development and testing scenarios rather than production masking.

    .PARAMETER ModulusFactor
        Controls how frequently nullable columns are set to NULL during masking. Default value of 10 means approximately every 10th row will be NULL.
        Adjust this to match your production data's NULL distribution patterns, ensuring masked data maintains realistic null value frequency.
        Only a nullable column that has KeepNull set to false and no static value gets these NULLs. They are counted over those columns row by row: the first value becomes NULL and then every Nth one. A column in the key of a unique index gets none, because such an index takes a NULL only once.

    .PARAMETER ExactLength
        Forces masked string values to match the exact length of the original data. For example, 'Smith' becomes exactly 5 random characters.
        Enable this when your applications have strict validation rules that depend on consistent field lengths or when maintaining data formatting is critical.

    .PARAMETER CommandTimeout
        Sets the timeout in seconds for SQL commands during the masking process. Default is 300 seconds (5 minutes).
        Increase this value when masking large tables or when working with slower storage systems to prevent timeout errors during long-running operations.

    .PARAMETER BatchSize
        Number of rows processed in each batch during the masking operation. Default is 1000 rows per batch.
        Adjust based on your system's memory and transaction log capacity. Smaller batches reduce memory usage but may slow processing, while larger batches improve performance but require more resources.

    .PARAMETER Retry
        Maximum number of attempts to generate unique values for a row when tables have unique constraints. Default is 1000 retries.
        Increase this when masking tables with many unique indexes or when the range of possible values is limited, preventing failure due to constraint violations.
        A new value for a column in the key of a unique index is checked against that index before any row is updated. When no value fits a row after this number of attempts, the command stops without updating the table. A row that only has static values and values from the dictionary is tried once, because another attempt would not change them.
        SQL Server alone checks a unique index with a computed column in its key, with a filter that reads another column that is masked, or with a filter that has characters outside of ASCII. It does so when the rows are updated, and a table with a row that it rejects is reported as failed.

    .PARAMETER DictionaryFilePath
        Path to CSV files containing deterministic value mappings for consistent masking across multiple runs or environments.
        Use this when you need the same original values to always map to the same masked values, maintaining referential integrity across related systems.
        Keys can contain up to 900 UTF-16 code units and replacements up to 4000. If a dictionary file cannot be imported, masking stops before updating any table on that instance.
        A mapping also applies to a deterministic column in the key of a unique index. When the mapped value is one that the index does not accept, the command stops without updating the table.
        If a new mapping cannot be saved while preparing a unique index, the command stops before updating that table. With DictionaryExportPath, it still exports mappings for tables already masked.
        For other columns, a failure to save a new mapping warns and marks the table as failed, but masking continues unless you use EnableException.

    .PARAMETER DictionaryExportPath
        Directory path where deterministic value mapping files will be exported after masking. Files are named [computername]_[instancename]_[database]_Dictionary.csv.
        Use with extreme caution as these files can be used to reverse masked values back to originals. Store securely and delete after use if not needed for consistency across environments.

    .PARAMETER Force
        Bypasses confirmation prompts and executes the masking operation without user interaction.
        Use this for automated scripts and scheduled masking operations where manual confirmation isn't feasible, but ensure you've thoroughly tested the configuration first.

    .PARAMETER WhatIf
        If this switch is enabled, no actions are performed but informational messages will be displayed that explain what would happen if the command were to run.

    .PARAMETER Confirm
        If this switch is enabled, you will be prompted for confirmation before executing any operations that change state.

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
        https://dbatools.io/Invoke-DbaDbDataMasking

    .OUTPUTS
        PSCustomObject

        Returns one object per table that was processed by the masking operation. Each object contains the results of masking that specific table.

        Properties:
        - ComputerName: The name of the computer hosting the SQL Server instance
        - InstanceName: The SQL Server instance name
        - SqlInstance: The full SQL Server instance name (computer\instance)
        - Database: The database where masking was performed
        - Schema: The schema name of the masked table
        - Table: The name of the masked table
        - Columns: Array of column names that were masked
        - Rows: Integer count of rows that were masked in the table
        - Elapsed: TimeSpan object showing how long the masking operation took for this table
        - Status: String indicating if masking was "Successful" or "Failed" for this table. The data of a failed table can be partially masked

    .EXAMPLE
        Invoke-DbaDbDataMasking -SqlInstance SQLDB2 -Database DB1 -FilePath C:\Temp\sqldb1.db1.tables.json

        Apply the data masking configuration from the file "sqldb1.db1.tables.json" to the db1 database on sqldb2. Prompt for confirmation for each table.

    .EXAMPLE
        Get-ChildItem -Path C:\Temp\sqldb1.db1.tables.json | Invoke-DbaDbDataMasking -SqlInstance SQLDB2 -Database DB1 -Confirm:$false

        Apply the data masking configuration from the file "sqldb1.db1.tables.json" to the db1 database on sqldb2. Do not prompt for confirmation.

    .EXAMPLE
        New-DbaDbMaskingConfig -SqlInstance SQLDB1 -Database DB1 -Path C:\Temp\clone -OutVariable file
        $file | Invoke-DbaDbDataMasking -SqlInstance SQLDB2 -Database DB1 -Confirm:$false

        Create the data masking configuration file "sqldb1.db1.tables.json", then use it to mask the db1 database on sqldb2. Do not prompt for confirmation.

    .EXAMPLE
        Get-ChildItem -Path C:\Temp\sqldb1.db1.tables.json | Invoke-DbaDbDataMasking -SqlInstance SQLDB2, sqldb3 -Database DB1 -Confirm:$false

        See what would happen if you the data masking configuration from the file "sqldb1.db1.tables.json" to the db1 database on sqldb2 and sqldb3. Do not prompt for confirmation.
    #>
    [CmdLetBinding(SupportsShouldProcess, ConfirmImpact = "High")]
    param (
        [DbaInstanceParameter[]]$SqlInstance,
        [PSCredential]$SqlCredential,
        [string[]]$Database,
        [parameter(Mandatory, ValueFromPipeline)]
        [Alias('Path', 'FullName')]
        [object]$FilePath,
        [string]$Locale = 'en',
        [string]$CharacterString = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789',
        [string[]]$Table,
        [string[]]$Column,
        [string[]]$ExcludeTable,
        [string[]]$ExcludeColumn,
        [int]$MaxValue,
        [int]$ModulusFactor,
        [switch]$ExactLength,
        [int]$CommandTimeout,
        [int]$BatchSize,
        [int]$Retry,
        [string[]]$DictionaryFilePath,
        [string]$DictionaryExportPath,
        [switch]$EnableException
    )
    begin {
        function Get-MaskingGeneratorArgument {
            param ($MaskColumn, $SourceValue, [switch]$UniqueIndex, $CompositeItem)

            # String and String2 shuffle the value of a number, and of a text as well when no unique index
            # checks the column. A text in the key of a unique index gets a new text from its CharacterString
            # instead, as it always did: a shuffle of AAA is AAA, and of AB only BA, which another row can have.
            $shuffleTypes = $shuffleDataTypes
            if ($UniqueIndex) {
                $shuffleTypes = $shuffleNumericDataTypes
            }

            # A row without a value has nothing to shuffle and keeps what it has, NULL or an
            # empty text: nothing is written for this column. It used to be given no value,
            # which is written as NULL, with two warnings for a column that takes no NULL.
            $shuffleString = $MaskColumn.SubType -in "String", "String2" -and $MaskColumn.ColumnType -in $shuffleTypes
            # A generated part of a composite has no source row. String and String2 use the
            # composite column's own alphabet and bounds, even for an ordinary text column.
            if (-not $CompositeItem -and ($shuffleString -or $MaskColumn.SubType -in "KeepFormat", "Shuffle")) {
                if ("$SourceValue".Length -eq 0) {
                    return
                }
                $subtype = "Shuffle"
                if ($MaskColumn.SubType -eq "KeepFormat") {
                    # Replaces the digits and the letters of the value of this row
                    $subtype = "KeepFormat"
                }
                return @{
                    RandomizerType    = "Random"
                    RandomizerSubtype = $subtype
                    Value             = $SourceValue
                    Locale            = $Locale
                }
            }

            # make sure min is good
            if ($MaskColumn.MinValue) {
                $min = $MaskColumn.MinValue
            } elseif ($MaskColumn.CharacterString) {
                $min = 1
            } else {
                $min = 0
            }

            # make sure max is good
            $max = $MaskColumn.MaxValue
            if ($MaxValue -and $max -gt $MaxValue) {
                $max = $MaxValue
            }

            if (-not $MaskColumn.MaxValue -and -not $maxValueSpecified) {
                $max = 10
            }

            if ((-not $MaskColumn.MinValue -or -not $MaskColumn.MaxValue) -and ($MaskColumn.ColumnType -match "date|time")) {
                if (-not $MaskColumn.MinValue) {
                    $min = (Get-Date).AddDays(-365)
                }
                if (-not $MaskColumn.MaxValue) {
                    $max = (Get-Date).AddDays(365)
                }
            }

            if ($MaskColumn.CharacterString) {
                $charstring = $MaskColumn.CharacterString
            } else {
                $charstring = $CharacterString
            }

            # Setup the new value parameters
            $parameters = @{
                Min             = $min
                Max             = $max
                CharacterString = $charstring
                Format          = $MaskColumn.Format
                Locale          = $Locale
            }
            if ($CompositeItem -and $MaskColumn.SubType -in $supportedDataTypes) {
                $parameters.DataType = $MaskColumn.SubType
            } elseif ($null -eq $MaskColumn.SubType) {
                $parameters.DataType = $MaskColumn.ColumnType
            } else {
                $parameters.RandomizerType = $MaskColumn.MaskingType
                $parameters.RandomizerSubtype = $MaskColumn.SubType
                $parameters.Separator = $MaskColumn.Separator
            }
            if ($CompositeItem) {
                if ($null -ne $CompositeItem.Min) {
                    $parameters.Min = $CompositeItem.Min
                }
                if ($null -ne $CompositeItem.Max) {
                    $parameters.Max = $CompositeItem.Max
                }
            }
            $parameters
        }

        function ConvertTo-MaskingSqlLiteral {
            param ($MaskColumn, $Value)

            # Keep the round-trip text in both dictionary columns. An unquoted exponent is a SQL float,
            # which SQL Server rounds to six significant digits when converting it back to text.
            if ($MaskColumn.ColumnType -in "float", "real") {
                if ($Value -is [double]) {
                    return "N'$($Value.ToString("G17", [cultureinfo]::InvariantCulture))'"
                }
                if ($Value -is [single]) {
                    return "N'$($Value.ToString("G9", [cultureinfo]::InvariantCulture))'"
                }
            }

            # Convert-DbaMaskingValue takes nothing and an empty text for no value, which a column that takes no
            # NULL cannot be given. It warns about that itself, which it would do for every try of a row of a
            # unique index, so the caller is told here and decides what to warn about. A 0 and a false are
            # values and are written as they are.
            $hasNoValue = $null -eq $Value -or $Value -is [System.DBNull] -or ($Value -is [string] -and $Value.Length -eq 0)
            if (-not $MaskColumn.Nullable -and $hasNoValue) {
                throw "No value for [$($MaskColumn.Name)], which takes no NULL."
            }

            $splatValue = @{
                Value           = $Value
                DataType        = $MaskColumn.ColumnType
                Nullable        = [bool]$MaskColumn.Nullable
                EnableException = $true
            }
            $converted = Convert-DbaMaskingValue @splatValue
            if ($converted.ErrorMessage -or [string]::IsNullOrEmpty($converted.NewValue)) {
                throw "Could not convert the masking value for [$($MaskColumn.Name)]."
            }
            if ($converted.NewValue.StartsWith("'")) {
                return "N$($converted.NewValue)"
            }
            $converted.NewValue
        }

        function Get-MaskingDictionaryEntry {
            param ($MaskColumn, $SourceValue, [switch]$UniqueIndex)

            # Preserve the key format of exported dictionaries (for example ISO dates).
            # Compare as varchar so SQL Server never casts the rest of the dictionary
            # to the type of a numeric source column.
            # Use its Unicode counterpart throughout so tempdb's code page cannot change the key.
            if ($null -eq $SourceValue -or $SourceValue -is [DBNull] -or $SourceValue -eq "") {
                return
            }
            if ($SourceValue -is [string]) {
                # NVARCHAR(900) discarded only spaces beyond the limit. Keep the same exported
                # key for padded CHAR and NCHAR values, and let SQL reject any other overflow.
                if ($SourceValue.Length -gt 900 -and $SourceValue.TrimEnd([char]" ").Length -le 900) {
                    $SourceValue = $SourceValue.Substring(0, 900)
                }
                $literal = "N'$($SourceValue.Replace("'", "''"))'"
            } elseif ($SourceValue -is [timespan]) {
                # The value of a time column, which the conversion below takes for a date and refuses.
                # Its text is the key, such as 08:00:00, as it was before.
                $literal = "N'$SourceValue'"
            } else {
                $literal = ConvertTo-MaskingSqlLiteral -MaskColumn $MaskColumn -Value $SourceValue
            }
            $key = "CONVERT(nvarchar(max), $literal)"
            $predicate = "KeyChecksum = CHECKSUM($key) AND ValueKey = $key"
            $lookupSql = "SELECT NewValue, MappingId FROM dbo.DeterministicValues WHERE $predicate"
            if ($UniqueIndex) {
                $lookupSql = @"
$lookupSql
UNION ALL
SELECT NewValue, MappingId FROM [$pendingTableName] WHERE $predicate;
"@
                $mapping = $pendingDictionaryDb.Query($lookupSql)
            } else {
                $mapping = $server.Databases["tempdb"].Query($lookupSql)
            }
            $replacement = $mapping.NewValue
            if ($null -eq $mapping -and $MaskColumn.ColumnType -eq "float" -and $SourceValue -is [double]) {
                $mapping = $legacyFloatValues[$SourceValue]
                $replacement = $mapping.NewValue
            }
            # A row with a NULL replacement is still a mapping. A legacy float may match
            # by its numeric value even when the exact text lookup found no row.
            @{
                Key       = $key
                Found     = $null -ne $mapping -or $null -ne $replacement
                NewValue  = $replacement
                MappingId = $mapping.MappingId
            }
        }

        function Test-MaskingPeriodicNull {
            param ($ColumnName, [long]$RowIndex)

            # The position is counted row by row over the columns that get these NULLs. Starting
            # another update batch must not advance the schedule.
            $offset = $nullColumnOffsets[$ColumnName]
            $null -ne $offset -and ($tableNullStart + $RowIndex * $nullColumnOffsets.Count + $offset) % $ModulusFactor -eq 0
        }

        $maxValueSpecified = Test-Bound -ParameterName MaxValue
        $shuffleNumericDataTypes = @(
            "bigint",
            "int",
            "smallint",
            "tinyint",
            "decimal",
            "numeric",
            "float",
            "money",
            "smallmoney",
            "real"
        )
        # With text and ntext: the configuration for a text column asks for Random/String with a length of up to
        # 2147483647 characters. Such a column got no generator at all, which wrote NULL to every row of a column
        # that takes NULL and left the others as they were.
        $shuffleDataTypes = $shuffleNumericDataTypes + @(
            "char",
            "nchar",
            "ntext",
            "nvarchar",
            "text",
            "varchar"
        )
        if ($Force) { $ConfirmPreference = 'none' }

        $supportedDataTypes = @(
            'bit', 'bigint', 'bool',
            'char', 'date',
            'datetime', 'datetime2', 'decimal',
            'float',
            'int',
            'money',
            'nchar', 'ntext', 'numeric', 'nvarchar',
            'smalldatetime', 'smallint',
            'text', 'time', 'tinyint',
            'uniqueidentifier', 'userdefineddatatype',
            'varchar'
        )

        $supportedFakerMaskingTypes = Get-DbaRandomizedType | Select-Object Type -ExpandProperty Type -Unique

        $supportedFakerSubTypes = Get-DbaRandomizedType | Select-Object Subtype -ExpandProperty Subtype -Unique

        $supportedFakerSubTypes += "Date"

        # Set defaults
        if (-not $ModulusFactor) {
            $ModulusFactor = 10
            Write-Message -Level Verbose -Message "Modulus factor set to $ModulusFactor"
        }

        if (-not $CommandTimeout) {
            $CommandTimeout = 300
            Write-Message -Level Verbose -Message "Command time-out set to $CommandTimeout"
        }

        if (-not $BatchSize) {
            $BatchSize = 1000
            Write-Message -Level Verbose -Message "Batch size set to $BatchSize"
        }

        if (-not $Retry) {
            $Retry = 1000
            Write-Message -Level Verbose -Message "Retry count set to $Retry"
        }
    }

    process {
        if (Test-FunctionInterrupt) {
            return
        }

        if ($FilePath.ToString().StartsWith('http')) {
            $tables = Invoke-RestMethod -Uri $FilePath
        } else {
            # Test the configuration file
            try {
                $configErrors = @()

                $configErrors += Test-DbaDbDataMaskingConfig -FilePath $FilePath -EnableException

                if ($configErrors.Count -ge 1) {
                    Stop-Function -Message "Errors found testing the configuration file." -Target $FilePath
                    return $configErrors
                }
            } catch {
                Stop-Function -Message "Something went wrong testing the configuration file" -ErrorRecord $_ -Target $FilePath
                return
            }

            # Get all the items that should be processed
            try {
                $tables = Get-Content -Path $FilePath -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            } catch {
                Stop-Function -Message "Could not parse masking config file" -ErrorRecord $_ -Target $FilePath
                return
            }
        }

        # Test the columns for data types
        foreach ($tabletest in $tables.Tables) {
            if ($Table -and $tabletest.Name -notin $Table) {
                continue
            }

            foreach ($columntest in $tabletest.Columns) {
                if ($columntest.ColumnType -in 'hierarchyid', 'geography', 'xml', 'geometry' -and $columntest.Name -notin $Column) {
                    Stop-Function -Message "$($columntest.ColumnType) is not supported, please remove the column $($columntest.Name) from the $($tabletest.Name) table" -Target $tables -Continue
                }
            }
        }

        foreach ($instance in $SqlInstance) {
            try {
                $server = Connect-DbaInstance -SqlInstance $instance -SqlCredential $SqlCredential -MinimumVersion 9
            } catch {
                Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $instance -Continue
            }

            # The finally drops the deterministic values table also when the command throws under EnableException or
            # the pipeline stops early (Ctrl+C, Select-Object -First).
            try {
                # Check if the deterministic values table is already present
                if ($server.Databases["tempdb"].Tables.Name -contains "DeterministicValues") {
                    Write-Message -Level Verbose -Message "Deterministic values table already exists. Dropping it...."
                    $query = "DROP TABLE [dbo].[DeterministicValues];"
                    # Query() returns a $null for a statement without a result set.
                    $null = $server.Databases["tempdb"].Query($query)
                }

                # Create the deterministic value table
                # All 900 characters of an existing dictionary key must still fit. Index a checksum
                # because the Unicode key can exceed the index byte limit. Always compare the full
                # key too, using tempdb's collation, since distinct keys can have the same checksum.
                # Enforce both widths with checks. A truncation error from a fixed-width column
                # can put the rejected value in a PowerShell transcript even when it is caught.
                # SELECT INTO does not copy checks, so apply the same limits to the pending table.
                $dictionaryLimits = "CHECK (DATALENGTH(ValueKey) <= 1800 AND DATALENGTH(NewValue) <= 8000)"
                $query = @"
CREATE TABLE dbo.DeterministicValues
(
    ValueKey NVARCHAR(MAX),
    NewValue NVARCHAR(MAX),
    MappingId bigint NULL,
    AppliedDatabaseId int NULL,
    $dictionaryLimits,
    KeyChecksum AS CHECKSUM(ValueKey)
);
CREATE INDEX IX_ValueKey ON dbo.DeterministicValues (KeyChecksum);
"@

                $null = $server.Databases['tempdb'].Query($query)

                # Import the dictionary files
                $legacyFloatValues = @{}
                $nextMappingId = 0L
                if ($DictionaryFilePath.Count -ge 1) {
                    foreach ($file in $DictionaryFilePath) {
                        Write-Message -Level Verbose -Message "Importing dictionary file '$file'"
                        if (-not (Test-Path -Path $file -PathType Leaf)) {
                            Stop-Function -Message "Could not import dictionary file '$file'. File not found." -Target $file
                            return
                        }

                        try {
                            # Import the keys and values
                            # Not to the output: the result of the import came out of this command as one more object
                            $splatImportDictionary = @{
                                Path             = $file
                                SqlInstance      = $server
                                Database         = "tempdb"
                                Schema           = "dbo"
                                Table            = "DeterministicValues"
                                CheckConstraints = $true
                                EnableException  = $true
                            }
                            # Even a redirected warning from Import-DbaCsv reaches a caller's WarningVariable.
                            # Run the import in its own pipeline so a truncated source value stays out of that variable.
                            $null = { Import-DbaCsv @splatImportDictionary 3>$null }.Invoke()
                        } catch {
                            # A failed bulk copy can roll back the entire file. Its error can include the source value.
                            $importError = $PSItem.Exception.GetBaseException()
                            $importReason = $importError.GetType().Name
                            if ($importError.Number) {
                                $importReason = "SQL Server error $($importError.Number)"
                            }
                            Stop-Function -Message "Could not import dictionary file '$file' ($importReason)." -Target $file
                            return
                        }
                    }

                    # Generated keys are looked up before insertion. Check bulk imports for duplicates
                    # explicitly now that the full key cannot be covered by a unique index.
                    $query = "SELECT TOP (1) 1 AS DuplicateKey FROM dbo.DeterministicValues GROUP BY ValueKey HAVING COUNT(*) > 1;"
                    if ($server.Databases["tempdb"].Query($query)) {
                        Stop-Function -Message "The imported dictionary contains duplicate keys." -Continue
                    }

                    # Keep imported mappings in the export even if this run never uses them.
                    # Database ID 0 marks them until an UPDATE uses the mapping in a real database.
                    if ($DictionaryExportPath) {
                        $query = @"
WITH Imported AS (
    SELECT MappingId, AppliedDatabaseId, ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS RowNumber
    FROM dbo.DeterministicValues
)
UPDATE Imported SET MappingId = RowNumber, AppliedDatabaseId = 0;
SELECT ROWCOUNT_BIG() AS ImportedCount;
"@
                        $nextMappingId = $server.Databases["tempdb"].Query($query).ImportedCount
                    }

                    # Older exports used shorter decimal or exponent spellings. Parse them once at
                    # import so a rounded key can only match the float it actually represents. Two
                    # spellings of the same number leave only the exact text lookup available.
                    if ($tables.Tables.Columns | Where-Object { $PSItem.Deterministic -and $PSItem.ColumnType -eq "float" }) {
                        $query = "SELECT ValueKey, NewValue, MappingId FROM dbo.DeterministicValues WHERE ValueKey NOT LIKE N'%[^0-9Ee+.-]%'"
                        $parsedFloat = 0.0
                        foreach ($entry in $server.Databases["tempdb"].Query($query)) {
                            if ([double]::TryParse($entry.ValueKey, [System.Globalization.NumberStyles]::Float, [cultureinfo]::InvariantCulture, [ref]$parsedFloat)) {
                                # Reproduce the old unquoted PowerShell literal. SQL Server kept
                                # decimal text but formatted exponents with six significant digits.
                                # A text code such as 00123 parses as 123 but was never its float key.
                                $legacyKey = $parsedFloat.ToString("G15", [cultureinfo]::InvariantCulture)
                                if ($legacyKey.Contains("E")) {
                                    $legacyKey = $parsedFloat.ToString("0.#####e+000", [cultureinfo]::InvariantCulture)
                                }
                                if ($legacyFloatValues.ContainsKey($parsedFloat) -or $entry.ValueKey -cne $legacyKey) {
                                    $legacyFloatValues[$parsedFloat] = $null
                                } else {
                                    $legacyFloatValues[$parsedFloat] = $entry
                                }
                            }
                        }
                    }
                }

                # Refer to mappings by number so the UPDATE batches never include the original key.
                if ($DictionaryExportPath) {
                    $null = $server.Databases["tempdb"].Query("CREATE INDEX IX_MappingId ON dbo.DeterministicValues (MappingId);")
                }

                # Get the database name
                if (-not $Database) {
                    $Database = $tables.Name
                }

                # Loop through the databases
                foreach ($dbName in $Database) {
                    if ($server.VersionMajor -lt 9) {
                        Stop-Function -Message "SQL Server version must be 2005 or greater" -Continue
                    }

                    $db = $server.Databases[$($dbName)]

                    $nullmod = 0

                    #region for each table
                    $maskedTable = $false
                    $dictionaryFailure = $null
                    :maskTables foreach ($tableobject in $tables.Tables) {
                        $elapsed = [System.Diagnostics.Stopwatch]::StartNew()

                        $uniqueDataTableName = $null
                        $uniqueValueColumns = @()
                        $uniqueRowValues = $null
                        $uniqueMappingIds = @{}
                        # Stands for the value that a row has: nothing is written for the column in that row
                        $uniqueKeptValue = New-Object System.Object
                        # The connection that holds the copy of the unique indexes of this table, and what runs a statement on it
                        $uniqueStagingServer = $null
                        $uniqueStagingIsNew = $false
                        $uniqueStagingContext = $null
                        # The new values of deterministic columns that wait for the dictionary, see the unique indexes below
                        $pendingTableName = $null
                        $stringBuilder = [System.Text.StringBuilder]''

                        if ($tableobject.Name -in $ExcludeTable) {
                            Write-Message -Level Verbose -Message "Skipping $($tableobject.Name) because it is explicitly excluded"
                            continue
                        }

                        if ($tableobject.Name -notin $db.Tables.Name) {
                            Stop-Function -Message "Table $($tableobject.Name) is not present in $db" -Target $db -Continue
                        }

                        $dbTable = $db.Tables | Where-Object { $_.Schema -eq $tableobject.Schema -and $_.Name -eq $tableobject.Name }

                        [bool]$cleanupIdentityColumn = $false
                        [bool]$cleanupMaskingIndex = $false

                        # The masking index name used for cleanup checks
                        $maskingIndexName = "NIX__$($dbTable.Schema)_$($dbTable.Name)_Masking"

                        # The finally removes the masking index, the identity column and the unique values table also
                        # when a Stop-Function -Continue skips the rest of the table, when the command throws under
                        # EnableException and when the pipeline stops early (Ctrl+C, Select-Object -First).
                        try {
                            # Make sure there is an identity column present to speed things up
                            # Skip column and index creation when -WhatIf is active to avoid leaving behind schema changes
                            if (-not $WhatIfPreference) {
                                if (-not ($dbTable.Columns | Where-Object { $_.Identity -eq $true })) {
                                    Write-Message -Level Verbose -Message "Adding identity column to table [$($dbTable.Schema)].[$($dbTable.Name)]"
                                    $query = "ALTER TABLE [$($dbTable.Schema)].[$($dbTable.Name)] ADD MaskingID BIGINT IDENTITY(1, 1) NOT NULL;"

                                    try {
                                        Invoke-DbaQuery -SqlInstance $server -SqlCredential $SqlCredential -Database $db.Name -Query $query
                                    } catch {
                                        Stop-Function -Message "Could not alter the table to add the masking id" -Target $db -Continue
                                    }

                                    $cleanupIdentityColumn = $true

                                    $identityColumn = "MaskingID"

                                    $dbTable.Columns.Refresh()
                                } else {
                                    $identityColumn = $dbTable.Columns | Where-Object { $_.Identity } | Select-Object -ExpandProperty Name
                                }

                                # Check if the index for the identity column is already present
                                try {
                                    if ($dbTable.Indexes.Name -contains $maskingIndexName) {
                                        Write-Message -Level Verbose -Message "Masking index already exists in table [$($dbTable.Schema)].[$($dbTable.Name)]. Dropping it..."
                                        $dbTable.Indexes[$($maskingIndexName)].Drop()
                                    }
                                } catch {
                                    Stop-Function -Message "Could not remove identity index to table [$($dbTable.Schema)].[$($dbTable.Name)]" -Continue
                                }

                                # Create the index for the identity column
                                try {
                                    Write-Message -Level Verbose -Message "Adding index on identity column [$($identityColumn)] in table [$($dbTable.Schema)].[$($dbTable.Name)]"

                                    $query = "CREATE NONCLUSTERED INDEX [$($maskingIndexName)] ON [$($dbTable.Schema)].[$($dbTable.Name)]([$($identityColumn)])"

                                    $queryParams = @{
                                        SqlInstance   = $server
                                        SqlCredential = $SqlCredential
                                        Database      = $db.Name
                                        Query         = $query
                                        QueryTimeout  = $CommandTimeout
                                    }

                                    Invoke-DbaQuery @queryParams
                                    $cleanupMaskingIndex = $true
                                } catch {
                                    Stop-Function -Message "Could not add identity index to table [$($dbTable.Schema)].[$($dbTable.Name)]" -Continue
                                }
                            }

                            $actionIdentityValues = @()

                            try {
                                if ($WhatIfPreference) {
                                    # In WhatIf mode, only get the row count without modifying the table structure
                                    if ($tableobject.FilterQuery) {
                                        $trimmedFilterQuery = ($tableobject.FilterQuery).Trim()

                                        if ($trimmedFilterQuery.EndsWith(";")) {
                                            $trimmedFilterQuery = $trimmedFilterQuery.Substring(0, $trimmedFilterQuery.Length - 1)
                                        }

                                        $query = "SELECT COUNT(*) AS RowCount FROM ($trimmedFilterQuery) AS [dbatools_masking_source]"
                                    } else {
                                        $query = "SELECT COUNT(*) AS RowCount FROM [$($tableobject.Schema)].[$($tableobject.Name)]"
                                    }

                                    $rowCount = ($db.Query($query)).RowCount
                                    $data = New-Object object[] $rowCount
                                } elseif (-not $tableobject.FilterQuery) {
                                    # Get all the columns from the table
                                    $columnString = "[" + (($dbTable.Columns | Where-Object { $_.DataType -in $supportedDataTypes } | Select-Object Name -ExpandProperty Name) -join "],[") + "]"

                                    # Add the identifier column
                                    $columnString += ",[$($identityColumn)]"

                                    # Put it all together
                                    $query = "SELECT $($columnString) FROM [$($tableobject.Schema)].[$($tableobject.Name)]"

                                    # Get the data
                                    [array]$data = $db.Query($query)
                                } else {
                                    # Get the query from the table objects
                                    $query = $tableobject.FilterQuery

                                    # Check if the query already contains the identifier column
                                    if (-not ($query | Select-String -Pattern $identityColumn)) {
                                        # Split up the query from the first "FROM"
                                        $queryParts = $query -split "FROM", 2

                                        # Put it all together again with the identifier
                                        $query = "$($queryParts[0].Trim()), $($identityColumn) FROM $($queryParts[1].Trim())"
                                    }

                                    # Get the data
                                    [array]$data = $db.Query($query)

                                    $actionIdentityValues = @($data | ForEach-Object { $PSItem.$identityColumn } | Where-Object { $null -ne $PSItem } | Select-Object -Unique)
                                }
                            } catch {
                                Stop-Function -Message "Failure retrieving the data from table [$($tableobject.Schema)].[$($tableobject.Name)]" -Target $Database -ErrorRecord $_ -Continue
                            }

                            $tablecolumns = $tableobject.Columns

                            if ($Column) {
                                $tablecolumns = $tablecolumns | Where-Object { $_.Name -in $Column }
                            }

                            if ($ExcludeColumn) {
                                if ([string]$uniqueIndex.Columns -match ($ExcludeColumn -join "|")) {
                                    Stop-Function -Message "Column present in -ExcludeColumn cannot be excluded because it's part of an unique index" -Target $ExcludeColumn -Continue
                                }

                                $tablecolumns = $tablecolumns | Where-Object { $_.Name -notin $ExcludeColumn }
                            }

                            if (-not $tablecolumns) {
                                Write-Message -Level Verbose "No columns to process in [$($dbName)].[$($tableobject.Schema)].[$($tableobject.Name)], moving on"
                                continue
                            }

                            # Figure out if the columns has actions
                            $columnsWithActions = @()
                            $columnsWithActions += $tableobject.Columns | Where-Object { $null -ne $_.Action }

                            # Figure out if the columns has composites
                            $columnsWithComposites = @()
                            $columnsWithComposites += $tableobject.Columns | Where-Object { $null -ne $_.Composite }

                            # Check for both special actions
                            if (($columnsWithComposites.Count -ge 1) -and ($columnsWithActions.Count -ge 1)) {
                                Stop-Function -Message "You cannot use both composites and actions" -Target $tableobject -Continue
                            }

                            # Filter out columns with actions or composites for separate processing
                            $standardColumns = @($tablecolumns | Where-Object {
                                    ($_.Name -notin $columnsWithActions.Name) -and
                                    ($_.Name -notin $columnsWithComposites.Name)
                                })

                            # The NULLs of -ModulusFactor go to the nullable columns that have KeepNull set to false and no
                            # static value. A column in the key of a unique index gets none: such an index takes a NULL only
                            # once for every combination of its other key columns.
                            $uniqueKeyColumnNames = @($dbTable.Indexes | Where-Object { $_.IsUnique -and -not $_.IsDisabled } | ForEach-Object { $_.IndexedColumns | Where-Object { -not $_.IsIncluded } } | Select-Object -ExpandProperty Name)
                            $tableNullStart = $nullmod
                            $nullColumnOffsets = @{ }
                            foreach ($maskColumn in $standardColumns) {
                                if ($null -eq $maskColumn.StaticValue -and $maskColumn.Nullable -and -not $maskColumn.KeepNull -and $maskColumn.Name -notin $uniqueKeyColumnNames) {
                                    $nullColumnOffsets[$maskColumn.Name] = $nullColumnOffsets.Count
                                }
                            }

                            [bool]$maskingErrorFlag = $false
                            [bool]$separateUpdateFailed = $false
                            #region unique indexes
                            # Check if the table contains unique indexes
                            if ($WhatIfPreference -and $tableobject.HasUniqueIndex) {
                                Write-Message -Level Verbose -Message "Skipping unique value preparation for [$($tableobject.Schema)].[$($tableobject.Name)] because -WhatIf is active"
                            } elseif ($tableobject.HasUniqueIndex) {

                                # Loop through the rows and generate a unique value for each row
                                Write-Message -Level Verbose -Message "Generating unique values for [$($tableobject.Schema)].[$($tableobject.Name)]"

                                # Only a column that the loop over the rows below writes can run into a unique index there: one
                                # with a generated or a static value, and not one left out with -Column or -ExcludeColumn. An
                                # action or a composite is a statement of its own for the whole table, which SQL Server checks.
                                $uniqueMaskColumns = $standardColumns

                                $params = @{
                                    SqlInstance   = $server
                                    SqlCredential = $SqlCredential
                                    Database      = $db.name
                                    Schema        = $tableobject.Schema
                                    Table         = $tableobject.Name
                                    Column        = $uniqueMaskColumns.Name
                                }

                                $indexToTable = $null
                                if ($uniqueMaskColumns.Count -ge 1) {
                                    $indexToTable = Convert-DbaIndexToTable @params
                                }

                                if ($indexToTable) {
                                    # compare the index columns to the column in the json table object
                                    $compareParams = @{
                                        ReferenceObject  = $indexToTable.Columns
                                        DifferenceObject = $uniqueMaskColumns.Name
                                        IncludeEqual     = $true
                                    }
                                    # As an array: a single match is a PSCustomObject, which has no Count in Windows PowerShell.
                                    # A table with one masked column in its unique indexes got no unique values there.
                                    $maskingColumnIndexCount = @(Compare-Object @compareParams | Where-Object { $_.SideIndicator -eq "==" }).Count

                                    # Check if there is any need to generate unique values
                                    if ($maskingColumnIndexCount -ge 1) {

                                        # The copy holds values of the table as they are before the masking, also of the rows that a
                                        # FilterQuery leaves out. So it is a temporary table on a connection that stays open until
                                        # the rows of this table are updated: no other session can read it, and SQL Server drops it
                                        # when the connection ends, also when this process is stopped before it can clean up. A
                                        # table in tempdb.dbo, as it was before, would stay behind then.
                                        try {
                                            $splatStagingConnection = @{
                                                SqlInstance              = $server
                                                SqlCredential            = $SqlCredential
                                                Database                 = $db.Name
                                                NonPooledConnection      = $true
                                                StatementTimeout         = $CommandTimeout
                                                IsNewConnectionReference = [ref]$uniqueStagingIsNew
                                            }
                                            $uniqueStagingServer = Connect-DbaInstance @splatStagingConnection
                                        } catch {
                                            $splatStopStaging = @{
                                                Message     = "Could not open the connection for the unique values of [$($tableobject.Schema)].[$($tableobject.Name)]"
                                                ErrorRecord = $_
                                                Target      = $tableobject
                                                Continue    = $true
                                            }
                                            Stop-Function @splatStopStaging
                                        }

                                        # A connection that was opened here is in the database of the table, and nothing else uses
                                        # it. Connect-DbaInstance can also hand back the connection of the caller, when that one is
                                        # not pooled and has the same settings. The rest of this command works with it as well and
                                        # can leave it in another database, so its statements go through the database object, which
                                        # puts the connection into the database of the table first.
                                        if ($uniqueStagingIsNew) {
                                            $uniqueStagingContext = $uniqueStagingServer.ConnectionContext
                                        } else {
                                            $uniqueStagingContext = $uniqueStagingServer.Databases[$db.Name]
                                        }

                                        # Check if the temporary table already exists
                                        # It can only be there on a connection that the caller keeps open and that was used for this
                                        # table before. A connection that was opened here is new and has no temporary table.
                                        try {
                                            $query = "IF OBJECT_ID(N'tempdb..[$($indexToTable.TempTableName)]') IS NOT NULL DROP TABLE [$($indexToTable.TempTableName)];"
                                            $null = $uniqueStagingContext.ExecuteWithResults($query)
                                        } catch {
                                            $splatStopDropTable = @{
                                                Message     = "Could not drop temporary table"
                                                ErrorRecord = $_
                                                Target      = $tableobject
                                                Continue    = $true
                                            }
                                            Stop-Function @splatStopDropTable
                                        }

                                        # Create the temporary table
                                        # It takes a copy of the key columns of the unique indexes for every row of the table, also for
                                        # the rows that a FilterQuery leaves out, and gets the same unique indexes. Every new value is
                                        # written there first, in the order in which the rows are updated below. SQL Server then
                                        # rejects there what it would reject in the table: a value that another row already got and a
                                        # value that a row which is not updated yet still has. The index over all columns and the row
                                        # number that was used before rejected nothing, because the row number alone made every row
                                        # unique.
                                        try {
                                            Write-Message -Level Verbose -Message "Creating temporary table '$($indexToTable.TempTableName)'"
                                            # Set before the table is created: a copy that fails half way can leave the table
                                            # behind, and the cleanup below drops what has this name
                                            $uniqueDataTableName = $indexToTable.TempTableName
                                            $null = $uniqueStagingContext.ExecuteWithResults($indexToTable.CreateStatement)
                                        } catch {
                                            $splatStopCreateTable = @{
                                                Message     = "Could not create temporary table #[$($tableobject.Schema)].[$($tableobject.Name)]"
                                                ErrorRecord = $_
                                                Target      = $tableobject
                                                Continue    = $true
                                            }
                                            Stop-Function @splatStopCreateTable
                                        }

                                        # Create the unique index table
                                        try {
                                            Write-Message -Level Verbose -Message "Creating the unique index for temporary table '$($indexToTable.TempTableName)'"
                                            $null = $uniqueStagingContext.ExecuteWithResults($indexToTable.UniqueIndexStatement)
                                        } catch {
                                            $splatStopCreateIndex = @{
                                                Message     = "Could not create the unique index for temporary table #[$($tableobject.Schema)].[$($tableobject.Name)]"
                                                ErrorRecord = $_
                                                Target      = $tableobject
                                                Continue    = $true
                                            }
                                            Stop-Function @splatStopCreateIndex
                                        }

                                        try {
                                            Write-Message -Level Verbose -Message "Creating masking index for [$($indexToTable.TempTableName)]"
                                            $query = "CREATE NONCLUSTERED INDEX [NIX_dbatools_masking_MaskID] ON [$($indexToTable.TempTableName)]([$($indexToTable.RowNumberColumn)])"
                                            $null = $uniqueStagingContext.ExecuteWithResults($query)
                                        } catch {
                                            Stop-Function -Message "Could not add masking index for [$($indexToTable.TempTableName)]" -ErrorRecord $_
                                        }

                                        # The columns of the unique indexes that get a new value, and the value for every row. Each
                                        # of them is in the key of an index of the copy: an index whose filter reads another column
                                        # that gets a new value is not part of the copy.
                                        $uniqueMaskColumns = @($uniqueMaskColumns | Where-Object { $_.Name -in $indexToTable.Columns })
                                        $uniqueValueColumns = @($uniqueMaskColumns.Name)
                                        $uniqueRowValues = New-Object object[] $data.Count

                                        # The new values of the deterministic columns that the dictionary does not have yet, by the
                                        # value that they replace, each with the statement that adds it to the dictionary. A row
                                        # further down with the same value gets the same new value from here. The dictionary gets
                                        # them when the masking of the table is confirmed, see below. It compares its keys with the
                                        # collation of tempdb, so the keys here tell upper and lower case apart when tempdb does.
                                        # They wait in a temporary table with the columns of the dictionary, and so with its
                                        # collation. What is one key for the dictionary is one key here as well: AB and AB with a
                                        # space at its end used to wait as two keys with two new values, and the dictionary
                                        # then took only one of them while both were written to the table.
                                        if ($uniqueMaskColumns | Where-Object { $_.Deterministic -and $null -eq $_.StaticValue }) {
                                            $pendingDictionaryDb = $uniqueStagingServer.Databases["tempdb"]
                                            $pendingTableName = "#dbatools_dictionary_$([guid]::NewGuid().ToString("N"))"
                                            $query = @"
SELECT TOP (0) ValueKey, NewValue, MappingId, CAST(0 AS int) AS SourceRow
INTO [$pendingTableName] FROM tempdb.dbo.DeterministicValues;
ALTER TABLE [$pendingTableName] ADD KeyChecksum AS CHECKSUM(ValueKey), $dictionaryLimits;
CREATE INDEX [IX_ValueKey] ON [$pendingTableName] (KeyChecksum);
CREATE INDEX [IX_SourceRow] ON [$pendingTableName] (SourceRow);
"@
                                            try {
                                                $null = $uniqueStagingContext.ExecuteWithResults($query)
                                            } catch {
                                                Stop-Function -Message "Could not prepare the deterministic dictionary for [$($tableobject.Schema)].[$($tableobject.Name)]"
                                                return
                                            }
                                        }

                                        # Create a unique row
                                        for ($i = 0; $i -lt $data.Count; $i++) {
                                            # Every row has its own tries. They used to be counted for the whole table, which was
                                            # enough as long as no value was rejected for being a duplicate.
                                            $retryCount = 0

                                            # Try to insert the value as long it's failed
                                            do {
                                                $insertFailed = $false
                                                $insertValues = @()
                                                $uniqueRowValue = @{ }
                                                $rowMappingIds = @()
                                                # Only a generated value is another one in the next try
                                                $insertCanChange = $false
                                                # What this try adds to the values that wait for the dictionary
                                                $rowAddedMappings = $false
                                                # The column whose value could not be written as its data type
                                                $unwritableColumn = $null

                                                foreach ($columnMaskInfo in $uniqueMaskColumns) {
                                                    $indexColumn = $columnMaskInfo.Name
                                                    $uniqueSourceValue = $data[$i].$indexColumn

                                                    # Generate a new value
                                                    $newValue = $null

                                                    $newValueParams = $null

                                                    # A deterministic column takes the value that the dictionary has for the value of the
                                                    # row, as in the masking of the rows below. This used to be skipped for a column of a
                                                    # unique index: the row got a generated value, whatever the dictionary said. The value
                                                    # from the dictionary is checked against the unique indexes like any other one. Without
                                                    # one, a value that waits for the dictionary counts: from another column of this row or
                                                    # from a row above. As in the masking of the rows below, a row without a value and a 0
                                                    # are not looked up.
                                                    $uniqueLookupKey = $null
                                                    $lookupRow = $null
                                                    if ($columnMaskInfo.Deterministic -and $null -eq $columnMaskInfo.StaticValue) {
                                                        try {
                                                            $splatUniqueLookup = @{
                                                                MaskColumn  = $columnMaskInfo
                                                                SourceValue = $uniqueSourceValue
                                                                UniqueIndex = $true
                                                            }
                                                            $lookupRow = Get-MaskingDictionaryEntry @splatUniqueLookup
                                                            $uniqueLookupKey = $lookupRow.Key
                                                        } catch {
                                                            Stop-Function -Message "Could not look up a deterministic value for [$indexColumn]. SQL Server error $($_.Exception.GetBaseException().Number)."
                                                            return
                                                        }
                                                    }

                                                    if ($null -ne $columnMaskInfo.StaticValue) {
                                                        # A static value is written as it is. The unique indexes see it like any other value.
                                                        $newValue = $columnMaskInfo.StaticValue
                                                    } elseif ($columnMaskInfo.KeepNull -and $columnMaskInfo.Nullable -and $uniqueSourceValue -is [System.DBNull]) {
                                                        # The row keeps its NULL, as the configuration asks for. The masking of the rows below
                                                        # uses what is prepared here, so the NULL has to be kept here: nothing is written for
                                                        # this column, to the copy and to the table.
                                                        $uniqueRowValue[$indexColumn] = $uniqueKeptValue
                                                        continue
                                                    } elseif ($lookupRow.Found) {
                                                        $newValue = $lookupRow.NewValue
                                                    } else {
                                                        # These rearrange or replace the characters of the value of this row, as in the masking
                                                        # of the rows below. A row without a value has nothing to work on and keeps what it
                                                        # has, NULL or an empty text: nothing is written for it, here and to the table. An
                                                        # empty text used to become NULL, which a unique index takes only once.
                                                        $splatGeneratorArgument = @{
                                                            MaskColumn  = $columnMaskInfo
                                                            SourceValue = $uniqueSourceValue
                                                            UniqueIndex = $true
                                                        }
                                                        $newValueParams = Get-MaskingGeneratorArgument @splatGeneratorArgument
                                                        if (-not $newValueParams) {
                                                            $uniqueRowValue[$indexColumn] = $uniqueKeptValue
                                                            continue
                                                        }
                                                    }

                                                    if ($newValueParams) {
                                                        $insertCanChange = $true
                                                        try {
                                                            $newValue = Get-DbaRandomizedValue @newValueParams
                                                        } catch {
                                                            Stop-Function -Message "Failure" -Target $columnMaskInfo -Continue -ErrorRecord $_
                                                        }
                                                    }

                                                    try {
                                                        $insertValue = ConvertTo-MaskingSqlLiteral -MaskColumn $columnMaskInfo -Value $newValue
                                                    } catch {
                                                        # A value that cannot be written as the data type of the column, such as a text
                                                        # without a date for a date column, fails this try like a value that the copy rejects:
                                                        # a generated value is another one in the next try. The row is not written to the copy.
                                                        $insertFailed = $true
                                                        $insertError = $_
                                                        $unwritableColumn = $columnMaskInfo
                                                        if (-not $newValueParams -or $null -eq $newValue) {
                                                            # A static value and a value from the dictionary are the same in the next try,
                                                            # and a generator that returned nothing has warned about its reason
                                                            $insertCanChange = $false
                                                        }
                                                        break
                                                    }

                                                    $insertValues += "[$($indexColumn.Replace("]", "]]"))] = $insertValue"
                                                    $uniqueRowValue[$indexColumn] = $insertValue

                                                    # A new value of a deterministic column waits for the dictionary once the copy has
                                                    # accepted the row, with the same key and value as in the masking of the rows below
                                                    if ($null -ne $uniqueLookupKey -and -not $lookupRow.Found) {
                                                        try {
                                                            $nextMappingId++
                                                            $query = @"
INSERT INTO [$pendingTableName] (ValueKey, NewValue, MappingId, SourceRow)
VALUES ($uniqueLookupKey, $insertValue, $nextMappingId, $i);
"@
                                                            $null = $pendingDictionaryDb.Query($query)
                                                            $rowMappingIds += $nextMappingId
                                                            $rowAddedMappings = $true
                                                        } catch {
                                                            # Previous behavior (superseded by the stop below)
                                                            # A mapping can be too long for the dictionary even when the row fits
                                                            # its index. Report only the accepted attempt and keep its update.
                                                            # Leave this table untouched and export only the earlier tables' mappings.
                                                            # The SQL error text can include the source value.
                                                            $dictionaryFailure = "Could not save a deterministic value for [$indexColumn] in [$($tableobject.Schema)].[$($tableobject.Name)]."
                                                            $stageError = $PSItem.Exception.GetBaseException().Number
                                                            if ($stageError) {
                                                                $dictionaryFailure += " SQL Server error $stageError."
                                                            }
                                                            break maskTables
                                                        }
                                                    } elseif ($lookupRow.MappingId -is [long]) {
                                                        $rowMappingIds += $lookupRow.MappingId
                                                    }
                                                }

                                                if (-not $insertFailed -and $insertValues.Count -ge 1) {
                                                    # Join all the values to the insert query
                                                    $insertValueList = $insertValues -join ", "
                                                    $insertQuery = "UPDATE [$($indexToTable.TempTableName)] SET $insertValueList WHERE [$($indexToTable.RowNumberColumn)] = $($data[$i].$identityColumn);"

                                                    # Try inserting the value
                                                    # On the connection of the copy, which is in the database of the table, like the
                                                    # update of the table itself: SQL Server reads text that is not Unicode with the
                                                    # code page of the database that the statement runs in, and tempdb can have another
                                                    # one. A value would then be another one in the copy than in the table.
                                                    try {
                                                        $null = $uniqueStagingContext.ExecuteWithResults($insertQuery)
                                                    } catch {
                                                        Write-Message -Level Verbose -Message "Could not insert value"
                                                        $insertFailed = $true
                                                        $insertError = $_
                                                    }
                                                }

                                                if ($insertFailed) {
                                                    $retryCount++
                                                    if ($rowAddedMappings) {
                                                        try {
                                                            $null = $uniqueStagingContext.ExecuteWithResults("DELETE FROM [$pendingTableName] WHERE SourceRow = $i;")
                                                        } catch {
                                                            Stop-Function -Message "Could not discard deterministic values for the rejected row. SQL Server error $($_.Exception.GetBaseException().Number)."
                                                            return
                                                        }
                                                    }
                                                }
                                                # A row that only has static values and values from the dictionary is the same in every
                                                # try, so it is not tried again
                                            } while ($insertFailed -and $insertCanChange -and $retryCount -lt $Retry)

                                            if ($insertFailed) {
                                                # The message of SQL Server is not passed on: for a duplicate it names the value, which can
                                                # be one that another row still has. Its number says what went wrong, 2601 is a duplicate.
                                                $stopMessage = "Could not create a unique row after $retryCount tries. Stopping..."
                                                if ($unwritableColumn) {
                                                    $stopMessage = "$stopMessage The last value for [$($unwritableColumn.Name)] could not be written as $($unwritableColumn.ColumnType)."
                                                } else {
                                                    $insertErrorNumber = $insertError.Exception.GetBaseException().Number
                                                    if ($insertErrorNumber) {
                                                        $stopMessage = "$stopMessage The last try failed with SQL Server error $insertErrorNumber."
                                                    }
                                                }
                                                if (-not $insertCanChange) {
                                                    $stopMessage = "$stopMessage Another try cannot change the row's static values or values from the dictionary."
                                                }
                                                Stop-Function -Message $stopMessage -Target $tableobject
                                                return
                                            }

                                            # The copy has accepted the row, so the new values of its deterministic columns wait for the
                                            # dictionary from here on
                                            # A column that is missing here got no value, which was warned about above. Its row keeps
                                            # the value that it has.
                                            $uniqueRowValues[$i] = $uniqueRowValue
                                            if ($DictionaryExportPath -and $rowMappingIds.Count) {
                                                $uniqueMappingIds[$i] = $rowMappingIds
                                            }
                                        }
                                    } else {
                                        Write-Message -Level Verbose -Message "Table [$($tableobject.Schema)].[$($tableobject.Name)] does not contain any masking index columns to process"
                                    }
                                } else {
                                    # Not a failure: the only unique index of most tables is the one on the identity column, which
                                    # is not masked. This used to stop the command with "The table does not have any indexes".
                                    Write-Message -Level Verbose -Message "Table [$($tableobject.Schema)].[$($tableobject.Name)] has no unique index that a masked column is part of"
                                }
                            }

                            #endregion unique indexes

                            if ($Pscmdlet.ShouldProcess($instance, "Masking $($data.Count) row(s) for column [$($tablecolumns.Name -join ', ')] in $($dbName).$($tableobject.Schema).$($tableobject.Name)")) {
                                $nullmod += [long]$data.Count * $nullColumnOffsets.Count
                                $totalBatches = [System.Math]::Ceiling($data.Count / $BatchSize)

                                # The masking of the table is confirmed, so the dictionary takes the new values that were prepared
                                # for the deterministic columns of its unique indexes. The loop over the rows does this for every
                                # other column. Only the number of an error is passed on: its message can name the value of a row.
                                if ($pendingTableName) {
                                    try {
                                        $query = "INSERT INTO tempdb.dbo.DeterministicValues (ValueKey, NewValue, MappingId) SELECT ValueKey, NewValue, MappingId FROM [$pendingTableName];"
                                        $null = $uniqueStagingContext.ExecuteWithResults($query)
                                    } catch {
                                        $dictionaryFailure = "Could not save deterministic values of [$($tableobject.Schema)].[$($tableobject.Name)]. SQL Server error $($PSItem.Exception.GetBaseException().Number)."
                                        break maskTables
                                    }
                                }

                                # OPTIMIZED SECTION: Process rows in batches, updating all columns for each row at once
                                $batchNr = 0
                                $batchRowNr = 0
                                $rowNumber = 0

                                # Process rows in batches
                                try {
                                    for ($rowIndex = 0; $rowIndex -lt $data.Count; $rowIndex++) {
                                        $row = $data[$rowIndex]
                                        $rowNumber++
                                        $batchRowNr++

                                        if ((($batchRowNr - 1) % 100) -eq 0) {
                                            $progressParams = @{
                                                StepNumber = $batchNr
                                                TotalSteps = $totalBatches
                                                Activity   = "Masking $($data.Count) rows in $($tableobject.Schema).$($tableobject.Name) in $($dbName) on $instance"
                                                Message    = "Generating Updates"
                                            }

                                            Write-ProgressHelper @progressParams
                                        }

                                        # Create array to hold all column updates for this row
                                        $updates = @()
                                        $rowMappingIds = @()
                                        if ($uniqueMappingIds.ContainsKey($rowIndex)) {
                                            $rowMappingIds = $uniqueMappingIds[$rowIndex]
                                        }

                                        # Process all standard columns for this row
                                        foreach ($columnobject in $standardColumns) {
                                            $newValue = $null
                                            $lookupKey = $null
                                            $lookupResult = $null

                                            # The value of a column of a unique index was prepared above and is used as it is, also
                                            # when it is no value. This comes before the checks below: a row that they took was given
                                            # a newly generated value, which nothing had checked against the unique index.
                                            if ($columnobject.Name -in $uniqueValueColumns) {
                                                # Get value from unique data table
                                                if (-not $uniqueRowValues[$rowIndex].ContainsKey($columnobject.Name)) {
                                                    # No value could be prepared for this row, which was warned about above. The row
                                                    # keeps the value that it has.
                                                    $maskingErrorFlag = $true
                                                    continue
                                                }

                                                $newValue = $uniqueRowValues[$rowIndex][$columnobject.Name]
                                                if ([object]::ReferenceEquals($newValue, $uniqueKeptValue)) {
                                                    # The row keeps the value that it has
                                                    continue
                                                }
                                                $updates += "[$($columnobject.Name.Replace("]", "]]"))] = $newValue"
                                                continue
                                            }

                                            # Check for various conditions to determine the new value
                                            $writePeriodicNull = Test-MaskingPeriodicNull -ColumnName $columnobject.Name -RowIndex $rowIndex
                                            if ($null -eq $columnobject.StaticValue -and $columnobject.KeepNull -and $columnobject.Nullable -and $row.($columnobject.Name) -is [DBNull]) {
                                                continue
                                            }

                                            # Check for deterministic value
                                            if ($columnobject.Deterministic -and -not $writePeriodicNull) {
                                                try {
                                                    $lookupResult = Get-MaskingDictionaryEntry -MaskColumn $columnobject -SourceValue $row.($columnobject.Name)
                                                    $lookupKey = $lookupResult.Key
                                                    $newValue = $lookupResult.NewValue
                                                } catch {
                                                    $maskingErrorFlag = $true
                                                    $splatStopLookup = @{
                                                        Message  = "Could not look up a deterministic value for [$($columnobject.Name)]."
                                                        Target   = $columnobject
                                                        Continue = $true
                                                    }
                                                    Stop-Function @splatStopLookup
                                                }
                                            }

                                            # Handle static values
                                            if ($null -ne $columnobject.StaticValue) {
                                                $newValue = $columnobject.StaticValue
                                            }

                                            # If we haven't determined a value yet, generate one
                                            if (-not $lookupResult.Found -and -not $writePeriodicNull -and $null -eq $columnobject.StaticValue) {
                                                $newValueParams = Get-MaskingGeneratorArgument -MaskColumn $columnobject -SourceValue $row.($columnobject.Name)
                                                if (-not $newValueParams) {
                                                    continue
                                                }

                                                # Generate the new value
                                                try {
                                                    $newValue = Get-DbaRandomizedValue @newValueParams
                                                } catch {
                                                    $maskingErrorFlag = $true
                                                    Stop-Function -Message "Failure" -Target $columnobject -Continue -ErrorRecord $_
                                                }
                                            }

                                            # Convert the value for SQL
                                            try {
                                                # Not for a static value and not for a value that was checked against a unique index:
                                                # both are written as they are. An amount of 0 counts as empty here, and the static
                                                # value of such a row used to be replaced by 0.00.
                                                if ($row.($columnobject.Name) -eq "" -and $columnobject.ColumnType -in "decimal" -and -not $writePeriodicNull -and $null -eq $columnobject.StaticValue) {
                                                    $newvalue = "0.00"
                                                }
                                                $convertedValue = ConvertTo-MaskingSqlLiteral -MaskColumn $columnobject -Value $newValue
                                            } catch {
                                                $maskingErrorFlag = $true
                                                $splatStopConvert = @{
                                                    Message  = "Could not convert the masking value for [$($columnobject.Name)]."
                                                    Target   = $columnobject
                                                    Continue = $true
                                                }
                                                Stop-Function @splatStopConvert
                                            }

                                            # Add to the updates
                                            # Before the dictionary takes the value: a row is also masked when the dictionary
                                            # refuses its key, such as one of more than 900 bytes
                                            # The Unicode dictionary now holds 900 UTF-16 code units.
                                            $updates += "[$($columnobject.Name.Replace("]", "]]"))] = $convertedValue"

                                            # Handle deterministic values storage
                                            # Not for a value that was checked against a unique index: the dictionary was read and
                                            # written for it when it was prepared
                                            if ($lookupKey -and -not $lookupResult.Found) {
                                                try {
                                                    $nextMappingId++
                                                    $query = "INSERT INTO dbo.DeterministicValues (ValueKey, NewValue, MappingId) VALUES ($lookupKey, $convertedValue, $nextMappingId);"
                                                    $null = $server.Databases["tempdb"].Query($query)
                                                    $rowMappingIds += $nextMappingId
                                                } catch {
                                                    $maskingErrorFlag = $true
                                                    $splatStopSave = @{
                                                        Message  = "Could not save a deterministic value for [$($columnobject.Name)]. SQL Server error $($_.Exception.GetBaseException().Number)."
                                                        Target   = $columnobject
                                                        Continue = $true
                                                    }
                                                    Stop-Function @splatStopSave
                                                }
                                            } elseif ($lookupResult.MappingId -is [long] -and $null -eq $columnobject.StaticValue) {
                                                $rowMappingIds += $lookupResult.MappingId
                                            }
                                        }

                                        # Only create an update if we have columns to update
                                        if ($updates.Count -gt 0) {
                                            # Create one UPDATE statement for all columns in this row
                                            $updateQuery = "UPDATE [$($tableobject.Schema)].[$($tableobject.Name)] SET $($updates -join ', ') WHERE [$($identityColumn)] = $($row.$($identityColumn)); "
                                            $null = $stringBuilder.AppendLine($updateQuery)
                                            # Each UPDATE commits separately. Even a batch that throws can have
                                            # applied earlier mappings. Check the statement before running the next one.
                                            if ($DictionaryExportPath -and $rowMappingIds.Count) {
                                                $null = $stringBuilder.AppendLine("IF @@ERROR = 0 AND @@ROWCOUNT > 0 UPDATE tempdb.dbo.DeterministicValues SET AppliedDatabaseId = $($db.ID) WHERE MappingId IN ($($rowMappingIds -join ', '));")
                                            }
                                        }

                                        # If we've reached the batch size or this is the last row, execute the batch
                                        if ($batchRowNr -eq $BatchSize -or $rowIndex -eq ($data.Count - 1)) {
                                            # Increase the batch counter
                                            $batchNr++

                                            # Reset batch row counter
                                            # Before the batch runs, as the string builder is cleared before it: the Stop-Function
                                            # of a failed batch goes on with the next row, which starts the next batch
                                            $batchRowNr = 0

                                            # Execute the batch if we have updates
                                            if ($stringBuilder.Length -gt 0) {
                                                $batchQuery = $stringBuilder.ToString()

                                                # Clear the string builder for the next batch
                                                $null = $stringBuilder.Clear()

                                                try {
                                                    $progressParams = @{
                                                        StepNumber = $batchNr
                                                        TotalSteps = $totalBatches
                                                        Activity   = "Masking $($data.Count) rows in $($tableobject.Schema).$($tableobject.Name) in $($dbName) on $instance"
                                                        Message    = "Executing Batch $batchNr/$totalBatches"
                                                    }

                                                    Write-ProgressHelper @progressParams

                                                    Write-Message -Level Verbose -Message "Executing batch $batchNr/$totalBatches"

                                                    # With EnableException, so that a batch that SQL Server rejects reaches the catch. It
                                                    # used to follow -EnableException of this command, and without it the rejected batch
                                                    # only gave a warning: the table was reported as masked successfully while its rows
                                                    # kept their values.
                                                    $queryParams = @{
                                                        SqlInstance     = $instance
                                                        SqlCredential   = $SqlCredential
                                                        Database        = $db.Name
                                                        Query           = $batchQuery
                                                        EnableException = $true
                                                        QueryTimeout    = $CommandTimeout
                                                    }

                                                    Invoke-DbaQuery @queryParams
                                                } catch {
                                                    $maskingErrorFlag = $true
                                                    # The statements of the batch are no longer part of the message or its target: they
                                                    # hold the new value of up to BatchSize rows
                                                    $splatStopBatch = @{
                                                        Message     = "Error updating $($tableobject.Schema).$($tableobject.Name): $_"
                                                        Target      = $tableobject
                                                        Continue    = $true
                                                        ErrorRecord = $_
                                                    }
                                                    Stop-Function @splatStopBatch
                                                }
                                            }
                                        }
                                    }
                                } finally {
                                    Write-ProgressHelper -Completed
                                }

                                # Process Actions separately
                                if ($columnsWithActions.Count -ge 1) {
                                    foreach ($columnObject in $columnsWithActions) {
                                        Write-Message -Level Verbose -Message "Processing action for [$($columnObject.Name)]"

                                        [bool]$validAction = $true
                                        $columnAction = $columnobject.Action
                                        $query = "UPDATE [$($tableobject.Schema)].[$($tableobject.Name)] SET [$($columnObject.Name)] = "



                                        if ($columnAction.Category -eq 'DateTime') {
                                            switch ($columnAction.Type) {
                                                "Add" {
                                                    $query += "DATEADD($($columnAction.SubCategory), $($columnAction.Value), [$($columnObject.Name)]);"
                                                }
                                                "Subtract" {
                                                    $query += "DATEADD($($columnAction.SubCategory), - $($columnAction.Value), [$($columnObject.Name)]);"
                                                }
                                                default {
                                                    $validAction = $false
                                                }
                                            }
                                        } elseif ($columnAction.Category -eq 'Number') {
                                            switch ($columnAction.Type) {
                                                "Add" {
                                                    $query += "[$($columnObject.Name)] + $($columnAction.Value);"
                                                }
                                                "Divide" {
                                                    $query += "[$($columnObject.Name)] / $($columnAction.Value);"
                                                }
                                                "Multiply" {
                                                    $query += "[$($columnObject.Name)] * $($columnAction.Value);"
                                                }
                                                "Subtract" {
                                                    $query += "[$($columnObject.Name)] - $($columnAction.Value);"
                                                }
                                                default {
                                                    $validAction = $false
                                                }
                                            }
                                        } elseif ($columnAction.Category -eq 'Column') {
                                            switch ($columnAction.Type) {
                                                "Set" {
                                                    if ($columnobject.ColumnType -like '*int*' -or $columnobject.ColumnType -in 'bit', 'bool', 'decimal', 'numeric', 'float', 'money', 'smallmoney', 'real') {
                                                        $query += "$($columnAction.Value)"
                                                    } elseif ($columnobject.ColumnType -in '*date*', 'time', 'uniqueidentifier') {
                                                        $query += "'$($columnAction.Value)'"
                                                    } else {
                                                        $query += "'$($columnAction.Value)'"
                                                    }
                                                }
                                                "Nullify" {
                                                    if ($columnobject.Nullable) {
                                                        $query += "NULL"
                                                    } else {
                                                        $validAction = $false
                                                    }
                                                }
                                                default {
                                                    $validAction = $false
                                                }
                                            }
                                        }
                                        # Apply actions only to the rows returned by FilterQuery
                                        if ($validAction -and $tableobject.FilterQuery -and $actionIdentityValues.Count -ge 1) {
                                            for ($batchStart = 0; $batchStart -lt $actionIdentityValues.Count; $batchStart += $BatchSize) {
                                                $batchEnd = [System.Math]::Min($batchStart + $BatchSize - 1, $actionIdentityValues.Count - 1)
                                                $identityBatch = $actionIdentityValues[$batchStart .. $batchEnd] -join ", "
                                                $null = $stringBuilder.AppendLine($query.TrimEnd(";") + " WHERE [$identityColumn] IN ($identityBatch);")
                                            }
                                        }

                                        # Add the query to the rest
                                        if ($validAction -and -not $tableobject.FilterQuery) {
                                            $null = $stringBuilder.AppendLine($query)
                                        }
                                    }

                                    # The loop is the target of the -Continue: the table still returns its result, as Failed
                                    foreach ($actionQuery in $stringBuilder.ToString()) {
                                        try {
                                            if ($stringBuilder.Length -ge 1) {
                                                Invoke-DbaQuery -SqlInstance $instance -SqlCredential $SqlCredential -Database $db.Name -Query $actionQuery -EnableException
                                            }
                                        } catch {
                                            $maskingErrorFlag = $true
                                            $separateUpdateFailed = $true
                                            Stop-Function -Message "Error updating $($tableobject.Schema).$($tableobject.Name): $_" -Target $stringBuilder -Continue -ErrorRecord $_
                                        }
                                    }

                                    $null = $stringBuilder.Clear()
                                }

                                # Process Composites separately
                                if ($columnsWithComposites.Count -ge 1) {
                                    foreach ($columnObject in $columnsWithComposites) {
                                        Write-Message -Level Verbose -Message "Processing composite for [$($columnObject.Name)]"

                                        $compositeItems = @()

                                        foreach ($columnComposite in $columnObject.Composite) {
                                            if ($columnComposite.Type -eq 'Column') {
                                                $compositeItems += "[$($columnComposite.Value)]"
                                            } elseif ($columnComposite.Type -eq 'Static') {
                                                $compositeItems += "'$($columnComposite.Value)'"
                                            } elseif ($columnComposite.Type -in $supportedFakerMaskingTypes) {
                                                try {
                                                    $splatCompositeValue = Get-MaskingGeneratorArgument -MaskColumn $columnObject -CompositeItem $columnComposite
                                                    $newValue = Get-DbaRandomizedValue @splatCompositeValue
                                                } catch {
                                                    Stop-Function -Message "Failure" -Target $faker -Continue -ErrorRecord $_
                                                }

                                                if ($columnobject.ColumnType -match 'int') {
                                                    $compositeItems += " $newValue"
                                                } elseif ($columnobject.ColumnType -in 'bit', 'bool') {
                                                    if ($columnValue) {
                                                        $compositeItems += "1"
                                                    } else {
                                                        $compositeItems += "0"
                                                    }
                                                } else {
                                                    $newValue = ($newValue).Tostring().Replace("'", "''")
                                                    $compositeItems += "'$newValue'"
                                                }
                                            } else {
                                                $compositeItems += ""
                                            }
                                        }

                                        $compositeItemsUpdated = $compositeItems | ForEach-Object { $_ = "ISNULL($($_), '')"; $_ }

                                        $null = $stringBuilder.AppendLine("UPDATE [$($tableobject.Schema)].[$($tableobject.Name)] SET [$($columnObject.Name)] = $($compositeItemsUpdated -join ' + ')")
                                    }

                                    # The loop is the target of the -Continue: the table still returns its result, as Failed
                                    foreach ($compositeQuery in $stringBuilder.ToString()) {
                                        try {
                                            Invoke-DbaQuery -SqlInstance $instance -SqlCredential $SqlCredential -Database $db.Name -Query $compositeQuery -EnableException
                                        } catch {
                                            $maskingErrorFlag = $true
                                            $separateUpdateFailed = $true
                                            Stop-Function -Message "Error updating $($tableobject.Schema).$($tableobject.Name): $_" -Target $stringBuilder -Continue -ErrorRecord $_
                                        }
                                    }

                                    $null = $stringBuilder.Clear()
                                }

                                # Return the masking results
                                # Not after a failed action or composite: SQL Server can have rejected the updates before it as well,
                                # so the export of the dictionary has to check first if a mapping was applied
                                if (-not $separateUpdateFailed) {
                                    $maskedTable = $true
                                }
                                if ($maskingErrorFlag) {
                                    $maskingStatus = "Failed"
                                } else {
                                    $maskingStatus = "Successful"
                                }

                                [PSCustomObject]@{
                                    ComputerName = $db.Parent.ComputerName
                                    InstanceName = $db.Parent.ServiceName
                                    SqlInstance  = $db.Parent.DomainInstanceName
                                    Database     = $dbName
                                    Schema       = $tableobject.Schema
                                    Table        = $tableobject.Name
                                    Columns      = $tableobject.Columns.Name
                                    Rows         = $($data.Count)
                                    Elapsed      = [prettytimespan]$elapsed.Elapsed
                                    Status       = $maskingStatus
                                }


                                # Reset time
                                $null = $elapsed.Reset()
                            }
                        } finally {
                            # The cleanups warn instead of calling Stop-Function: a -Continue would skip the cleanups
                            # after it, and a throw from a finally would replace the error that is on its way out.
                            # Clean up the masking index created for this masking run
                            if ($cleanupMaskingIndex) {
                                try {
                                    # Refresh the indexes to make sure to have the latest list
                                    $dbTable.Indexes.Refresh()

                                    # Check if the index is there
                                    if ($dbTable.Indexes.Name -contains $maskingIndexName) {
                                        Write-Message -Level verbose -Message "Removing identity index from table [$($dbTable.Schema)].[$($dbTable.Name)]"
                                        $dbTable.Indexes[$($maskingIndexName)].Drop()
                                    }
                                } catch {
                                    Write-Message -Level Warning -Message "Could not remove identity index from table [$($dbTable.Schema)].[$($dbTable.Name)]" -Target $dbTable -ErrorRecord $_
                                }
                            }

                            # Clean up the identity column (always runs, regardless of -WhatIf or errors during masking)
                            if ($cleanupIdentityColumn) {
                                try {
                                    Write-Message -Level Verbose -Message "Removing identity column [$($identityColumn)] from table [$($dbTable.Schema)].[$($dbTable.Name)]"

                                    $query = "ALTER TABLE [$($dbTable.Schema)].[$($dbTable.Name)] DROP COLUMN [$($identityColumn)]"

                                    Invoke-DbaQuery -SqlInstance $instance -SqlCredential $SqlCredential -Database $db.Name -Query $query -EnableException
                                } catch {
                                    Write-Message -Level Warning -Message "Could not remove identity column from table [$($dbTable.Schema)].[$($dbTable.Name)]" -Target $dbTable -ErrorRecord $_
                                }
                            }

                            # Cleanup
                            if ($uniqueStagingServer) {
                                Write-Message -Message "Cleaning up unique temporary table '$uniqueDataTableName'" -Level verbose
                                try {
                                    if ($uniqueStagingIsNew) {
                                        # The connection was opened for this table. SQL Server drops the temporary table with it.
                                        $null = $uniqueStagingServer | Disconnect-DbaInstance -WhatIf:$false
                                    } elseif ($uniqueDataTableName) {
                                        # The connection is one of the caller and stays open
                                        $query = "IF OBJECT_ID(N'tempdb..[$uniqueDataTableName]') IS NOT NULL DROP TABLE [$uniqueDataTableName];"
                                        if ($pendingTableName) {
                                            $query += " IF OBJECT_ID(N'tempdb..[$pendingTableName]') IS NOT NULL DROP TABLE [$pendingTableName];"
                                        }
                                        $null = $uniqueStagingContext.ExecuteWithResults($query)
                                    }
                                } catch {
                                    Write-Message -Level Warning -Message "Could not clean up unique values table '$uniqueDataTableName'" -Target $uniqueDataTableName -ErrorRecord $_
                                }
                            }
                        }
                    }
                    #endregion for each table

                    # Export the dictionary when needed
                    # A failed table's pending mappings were discarded during cleanup. Earlier tables
                    # may already have changed, so export their mappings before Stop-Function can throw.
                    if ($DictionaryExportPath) {
                        try {
                            # Handle dictionary
                            $query = "SELECT [ValueKey], [NewValue] FROM dbo.DeterministicValues"
                            if ($dictionaryFailure) {
                                # Standard updates can already be committed when a failed action or
                                # composite skips the table result. Keep their mappings for export.
                                $query += " WHERE AppliedDatabaseId IS NOT NULL"
                                if (-not $maskedTable) {
                                    $query = "IF EXISTS (SELECT 1 FROM dbo.DeterministicValues WHERE AppliedDatabaseId = $($db.ID)) $query"
                                }
                            }
                            [array]$dictResult = $server.Databases['tempdb'].Query($query)

                            if ($dictResult.Count -ge 1) {
                                Write-Message -Message "Writing dictionary for $($db.Name)" -Level Verbose

                                # Check if the output directory already exists
                                if (-not (Test-Path -Path $DictionaryExportPath)) {
                                    $null = New-Item -Path $DictionaryExportPath -ItemType Directory
                                }

                                # Setup the file paths
                                $filenamepart = $server.Name.Replace('\', '$').Replace('TCP:', '').Replace(',', '.')
                                $dictionaryFileName = "$DictionaryExportPath\$($filenamepart).$($db.Name).Dictionary.csv"

                                # Of course with Linux we need to change the slashes
                                if (-not $script:isWindows) {
                                    $dictionaryFileName = $dictionaryFileName.Replace("\", "/")
                                }

                                # Export dictionary
                                # As UTF-8, which Import-DbaCsv reads by default: Windows PowerShell writes ASCII
                                # otherwise, and a new value with a letter outside of it came back as a question mark
                                $splatExport = @{
                                    Path     = $dictionaryFileName
                                    Encoding = "UTF8"
                                }
                                if ($PSVersionTable.PSVersion.Major -lt 6) {
                                    $splatExport.NoTypeInformation = $true
                                }
                                $null = $dictResult | Export-Csv @splatExport

                                Get-ChildItem -Path $dictionaryFileName
                            } else {
                                Write-Message -Level Verbose -Message "No values to export as a dictionary"
                            }
                        } catch {
                            if ($dictionaryFailure) {
                                $dictionaryFailure += " Could not export earlier mappings to '$DictionaryExportPath'."
                            } else {
                                Stop-Function -Message "Something went wrong writing the dictionary to the $DictionaryExportPath" -Target $DictionaryExportPath -Continue -ErrorRecord $_
                            }
                        }
                    }
                    if ($dictionaryFailure) {
                        Stop-Function -Message $dictionaryFailure -Target $tableobject
                        return
                    }
                } # End foreach database
            } finally {
                # Do some cleanup
                # A warning instead of Stop-Function, because a throw from a finally would replace the error that is on
                # its way out. The refresh is inside the try for the same reason.
                try {
                    $null = $server.Databases["tempdb"].Tables.Refresh()

                    if ($server.Databases["tempdb"].Tables.Name -contains "DeterministicValues") {
                        $query = "DROP TABLE dbo.DeterministicValues"

                        Write-Message -Level Verbose -Message "Cleaning up deterministic values table"
                        $null = $server.Databases["tempdb"].Query($query)
                    }
                } catch {
                    Write-Message -Level Warning -Message "Could not remove deterministic value table" -ErrorRecord $_
                }
            }

        } # End foreach instance
    } # End process block
} # End
