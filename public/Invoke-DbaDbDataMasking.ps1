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
        A mapping also applies to a deterministic column in the key of a unique index. When the mapped value is one that the index does not accept, the command stops without updating the table.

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
        - Status: String indicating if masking was "Successful" or "Failed" for this table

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
        if ($Force) { $ConfirmPreference = 'none' }

        $supportedDataTypes = @(
            'bit', 'bigint', 'bool',
            'char', 'date',
            'datetime', 'datetime2', 'decimal',
            'float',
            'int',
            'money',
            'nchar', 'ntext', 'nvarchar',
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
                # Unicode, so that a key and a new value come back as they went in. VARCHAR turned the characters that
                # the code page of tempdb does not have into question marks without an error: two Cyrillic names of the
                # same length were one key, and a row got the question marks back as its new value. A key fills at most
                # the key of the unique index below: 1700 bytes from SQL Server 2016 on, 900 bytes before.
                if ($server.VersionMajor -ge 13) {
                    $dictionaryKeyLength = 850
                } else {
                    $dictionaryKeyLength = 450
                }
                $query = "
                    CREATE TABLE dbo.DeterministicValues
                    (
                        [ValueKey] NVARCHAR($dictionaryKeyLength),
                        [NewValue] NVARCHAR(4000)
                    )

                    CREATE UNIQUE NONCLUSTERED INDEX UNX__DeterministicValues_ValueKey
                    ON dbo.DeterministicValues ( ValueKey )
                "

                $null = $server.Databases['tempdb'].Query($query)

                # Import the dictionary files
                if ($DictionaryFilePath.Count -ge 1) {
                    foreach ($file in $DictionaryFilePath) {
                        Write-Message -Level Verbose -Message "Importing dictionary file '$file'"
                        if (Test-Path -Path $file) {
                            try {
                                # Import the keys and values
                                # Not to the output: the result of the import came out of this command as one more object
                                $splatImportDictionary = @{
                                    Path        = $file
                                    SqlInstance = $server
                                    Database    = "tempdb"
                                    Schema      = "dbo"
                                    Table       = "DeterministicValues"
                                }
                                $null = Import-DbaCsv @splatImportDictionary
                            } catch {
                                Stop-Function -Message "Could not import csv data from file '$file'" -ErrorRecord $_ -Target $file
                            }
                        } else {
                            Stop-Function -Message "Could not import dictionary file '$file'" -Target $file
                        }
                    }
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
                    foreach ($tableobject in $tables.Tables) {
                        $elapsed = [System.Diagnostics.Stopwatch]::StartNew()

                        $uniqueDataTableName = $null
                        $uniqueValueColumns = @()
                        $uniqueRowValues = $null
                        # Stands for the value that a row has: nothing is written for the column in that row
                        $uniqueKeptValue = New-Object System.Object
                        # The connection that holds the copy of the unique indexes of this table, and what runs a statement on it
                        $uniqueStagingServer = $null
                        $uniqueStagingIsNew = $false
                        $uniqueStagingContext = $null
                        # The new values of deterministic columns that wait for the dictionary, see the unique indexes below
                        # They no longer wait in PowerShell: the preparation adds them to the dictionary, and these are the
                        # statements that took them in. The masking of the table confirms them. Without that, the finally
                        # takes them out again, so a table that is declined or that stops adds nothing to the dictionary.
                        # A hashtable that tells upper and lower case apart, so that no key of the dictionary is left out.
                        $uniqueStoredKeys = New-Object System.Collections.Hashtable
                        $uniqueKeysConfirmed = $false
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
                                    $query = ($tableobject.FilterQuery).ToLower()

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
                                $uniqueMaskColumns = @($tableobject.Columns | Where-Object {
                                        ($null -eq $_.Action) -and ($null -eq $_.Composite) -and
                                        (-not $Column -or $_.Name -in $Column) -and
                                        (-not $ExcludeColumn -or $_.Name -notin $ExcludeColumn)
                                    })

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
                                        # The keys in PowerShell did not compare like the dictionary in everything else: SQL Server
                                        # takes AB and AB with a trailing space for the same key, and the collation and code page of
                                        # tempdb decide about accents and characters outside of the code page. Two rows got two new
                                        # values for one key, and the dictionary refused the second. A new value now goes into the
                                        # dictionary as soon as the copy accepts its row, and a row further down finds it there with
                                        # the comparison of SQL Server.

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
                                                # Only a generated value is another one in the next try
                                                $insertCanChange = $false
                                                # What this try adds to the values that wait for the dictionary
                                                # The keys that this try added to the dictionary, which it forgets again when the copy
                                                # does not accept the row
                                                $uniqueTryKeys = New-Object System.Collections.Hashtable

                                                foreach ($columnMaskInfo in $uniqueMaskColumns) {
                                                    $indexColumn = $columnMaskInfo.Name
                                                    $uniqueSourceValue = $data[$i].$indexColumn

                                                    # make sure min is good
                                                    if ($columnMaskInfo.MinValue) {
                                                        $min = $columnMaskInfo.MinValue
                                                    } else {
                                                        if ($columnMaskInfo.CharacterString) {
                                                            $min = 1
                                                        } else {
                                                            $min = 0
                                                        }
                                                    }

                                                    # make sure max is good
                                                    if ($MaxValue) {
                                                        if ($columnMaskInfo.MaxValue -le $MaxValue) {
                                                            $max = $columnMaskInfo.MaxValue
                                                        } else {
                                                            $max = $MaxValue
                                                        }
                                                    } else {
                                                        $max = $columnMaskInfo.MaxValue
                                                    }

                                                    if (-not $columnMaskInfo.MaxValue -and -not (Test-Bound -ParameterName MaxValue)) {
                                                        $max = 10
                                                    }

                                                    if ((-not $columnMaskInfo.MinValue -or -not $columnMaskInfo.MaxValue) -and ($columnMaskInfo.ColumnType -match 'date')) {
                                                        if (-not $columnMaskInfo.MinValue) {
                                                            $min = (Get-Date).AddDays(-365)
                                                        }
                                                        if (-not $columnMaskInfo.MaxValue) {
                                                            $max = (Get-Date).AddDays(365)
                                                        }
                                                    }

                                                    if ($columnMaskInfo.CharacterString) {
                                                        $charstring = $columnMaskInfo.CharacterString
                                                    } else {
                                                        $charstring = $CharacterString
                                                    }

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
                                                    $uniqueMappedValue = $null
                                                    # A key that the dictionary has counts, also when its new value is NULL. A NULL used to
                                                    # count as no key: the row tried to add the key again, which the dictionary refused.
                                                    $uniqueHasMapping = $false
                                                    $uniqueHasLookupValue = $uniqueSourceValue -isnot [System.DBNull] -and $null -ne $uniqueSourceValue -and $uniqueSourceValue -ne ""
                                                    if ($columnMaskInfo.Deterministic -and $null -eq $columnMaskInfo.StaticValue -and $uniqueHasLookupValue) {
                                                        try {
                                                            # The key is written for the data type of the column, the same way as when it is
                                                            # added and taken out again. It was written as varchar here and for the data type
                                                            # when it was added: a true bit was looked up as True and added as 1, so the next
                                                            # row with the same bit did not find it.
                                                            $splatLookupValue = @{
                                                                Value           = $uniqueSourceValue
                                                                DataType        = $columnMaskInfo.ColumnType
                                                                Nullable        = [bool]$columnMaskInfo.Nullable
                                                                EnableException = $true
                                                            }
                                                            $uniqueLookupValue = ConvertTo-DbaMaskingDictionaryValue @splatLookupValue
                                                            if ($uniqueLookupValue.ErrorMessage) {
                                                                throw "Could not convert the value. $($uniqueLookupValue.ErrorMessage)"
                                                            }
                                                            $uniqueLookupKey = $uniqueLookupValue.NewValue
                                                            $query = "SELECT [NewValue] FROM dbo.DeterministicValues WHERE [ValueKey] = $uniqueLookupKey"
                                                            $uniqueLookupResult = $server.Databases["tempdb"].Query($query)
                                                            # The values of rows above and of other columns of this row are in the
                                                            # dictionary already
                                                            if ($null -ne $uniqueLookupResult) {
                                                                $uniqueHasMapping = $true
                                                                $uniqueMappedValue = $uniqueLookupResult.NewValue
                                                                # A NULL comes back as DBNull, which Convert-DbaMaskingValue does not
                                                                # take for NULL: for a bit it is no valid value
                                                                if ($uniqueMappedValue -is [System.DBNull]) {
                                                                    $uniqueMappedValue = $null
                                                                }
                                                            }
                                                        } catch {
                                                            $splatStopLookup = @{
                                                                Message     = "Something went wrong retrieving the deterministic values"
                                                                ErrorRecord = $_
                                                                Target      = $columnMaskInfo
                                                                Continue    = $true
                                                            }
                                                            Stop-Function @splatStopLookup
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
                                                    } elseif ($uniqueHasMapping) {
                                                        $newValue = $uniqueMappedValue
                                                    } elseif ("$($columnMaskInfo.SubType)" -in "Shuffle", "KeepFormat") {
                                                        # These rearrange or replace the characters of the value of this row, as in the masking
                                                        # of the rows below. A row without a value has nothing to work on and keeps what it
                                                        # has, NULL or an empty text: nothing is written for it, here and to the table. An
                                                        # empty text used to become NULL, which a unique index takes only once.
                                                        if ("$uniqueSourceValue".Length -eq 0) {
                                                            $uniqueRowValue[$indexColumn] = $uniqueKeptValue
                                                            continue
                                                        }
                                                        $newValueParams = @{
                                                            RandomizerType    = "Random"
                                                            RandomizerSubtype = $columnMaskInfo.SubType
                                                            Value             = $uniqueSourceValue
                                                            Locale            = $Locale
                                                        }
                                                    } elseif ($null -eq $columnMaskInfo.SubType) {
                                                        $newValueParams = @{
                                                            DataType        = $columnMaskInfo.ColumnType
                                                            Min             = $min
                                                            Max             = $max
                                                            CharacterString = $charstring
                                                            Format          = $columnMaskInfo.Format
                                                            Locale          = $Locale
                                                        }
                                                    } else {
                                                        $newValueParams = @{
                                                            RandomizerType    = $columnMaskInfo.MaskingType
                                                            RandomizerSubtype = $columnMaskInfo.SubType
                                                            Min               = $min
                                                            Max               = $max
                                                            CharacterString   = $charstring
                                                            Format            = $columnMaskInfo.Format
                                                            Separator         = $columnMaskInfo.Separator
                                                            Locale            = $Locale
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
                                                        $splatInsertValue = @{
                                                            Value           = $newValue
                                                            DataType        = $columnMaskInfo.ColumnType
                                                            Nullable        = [bool]$columnMaskInfo.Nullable
                                                            EnableException = $true
                                                        }
                                                        $insertValue = Convert-DbaMaskingValue @splatInsertValue

                                                        if ($insertValue.ErrorMessage) {
                                                            $splatStopInsertValue = @{
                                                                Message  = "Could not convert the value. $($insertValue.ErrorMessage)"
                                                                Target   = $insertValue
                                                                Continue = $true
                                                            }
                                                            Stop-Function @splatStopInsertValue
                                                        }
                                                    } catch {
                                                        $splatStopInsertError = @{
                                                            Message     = "Could not convert value"
                                                            ErrorRecord = $_
                                                            Target      = $newValue
                                                            Continue    = $true
                                                        }
                                                        Stop-Function @splatStopInsertError
                                                    }

                                                    $insertValues += "[$($indexColumn.Replace("]", "]]"))] = $($insertValue.NewValue)"
                                                    $uniqueRowValue[$indexColumn] = $newValue

                                                    # A new value of a deterministic column waits for the dictionary once the copy has
                                                    # accepted the row, with the same key and value as in the masking of the rows below
                                                    # It goes into the dictionary right away, so that another column of this row and the
                                                    # rows further down find it with the comparison of SQL Server. A try that the copy does
                                                    # not accept takes it out again, see below.
                                                    # The key is the one that the look up used. The new value goes in as Unicode text as
                                                    # well, so that the next row with this key gets the characters that this row got.
                                                    if ($null -ne $uniqueLookupKey -and -not $uniqueHasMapping) {
                                                        try {
                                                            $splatStoredValue = @{
                                                                Value           = $newValue
                                                                DataType        = $columnMaskInfo.ColumnType
                                                                Nullable        = [bool]$columnMaskInfo.Nullable
                                                                EnableException = $true
                                                            }
                                                            $uniqueStoredValue = ConvertTo-DbaMaskingDictionaryValue @splatStoredValue
                                                            if ($uniqueStoredValue.ErrorMessage) {
                                                                throw "Could not convert the value. $($uniqueStoredValue.ErrorMessage)"
                                                            }
                                                        } catch {
                                                            $splatStopPrevious = @{
                                                                Message     = "Could not convert value"
                                                                ErrorRecord = $_
                                                                Target      = $columnMaskInfo
                                                                Continue    = $true
                                                            }
                                                            Stop-Function @splatStopPrevious
                                                        }

                                                        # A value that the dictionary does not take stops the command before it updates the
                                                        # table. It used to be added when the masking was confirmed, with a warning for one
                                                        # that the dictionary refused, and the table was updated all the same: the rows got a
                                                        # value that the dictionary did not have, and a later run gave them another one. Only
                                                        # the number of the error is passed on: its message can name the value of a row.
                                                        try {
                                                            $query = "INSERT INTO dbo.DeterministicValues (ValueKey, NewValue) VALUES ($uniqueLookupKey, $($uniqueStoredValue.NewValue));"
                                                            $null = $server.Databases["tempdb"].Query($query)
                                                            $uniqueTryKeys[$uniqueLookupKey] = $true
                                                        } catch {
                                                            Stop-Function -Message "Could not save a deterministic value of [$($tableobject.Schema)].[$($tableobject.Name)]. SQL Server error $($_.Exception.GetBaseException().Number). Stopping..." -Target $tableobject
                                                            return
                                                        }
                                                    }
                                                }

                                                if ($insertValues.Count -ge 1) {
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
                                                        $retryCount++
                                                    }
                                                }

                                                # The copy did not accept the row, so the dictionary forgets the values of this try.
                                                # The key is the literal that the look up and the insert used.
                                                if ($insertFailed -and $uniqueTryKeys.Count -ge 1) {
                                                    try {
                                                        $query = ($uniqueTryKeys.Keys | ForEach-Object { "DELETE FROM dbo.DeterministicValues WHERE [ValueKey] = $PSItem;" }) -join [System.Environment]::NewLine
                                                        $null = $server.Databases["tempdb"].Query($query)
                                                    } catch {
                                                        Stop-Function -Message "Could not take a deterministic value of [$($tableobject.Schema)].[$($tableobject.Name)] out of the dictionary. SQL Server error $($_.Exception.GetBaseException().Number). Stopping..." -Target $tableobject
                                                        return
                                                    }
                                                }
                                                # A row that only has static values and values from the dictionary is the same in every
                                                # try, so it is not tried again
                                            } while ($insertFailed -and $insertCanChange -and $retryCount -lt $Retry)

                                            if ($insertFailed) {
                                                # The message of SQL Server is not passed on: for a duplicate it names the value, which can
                                                # be one that another row still has. Its number says what went wrong, 2601 is a duplicate.
                                                $stopMessage = "Could not create a unique row after $retryCount tries. Stopping..."
                                                $insertErrorNumber = $insertError.Exception.GetBaseException().Number
                                                if ($insertErrorNumber) {
                                                    $stopMessage = "$stopMessage The last try failed with SQL Server error $insertErrorNumber."
                                                }
                                                if (-not $insertCanChange) {
                                                    $stopMessage = "$stopMessage The row only has static values and values from the dictionary, which another try does not change."
                                                }
                                                Stop-Function -Message $stopMessage -Target $tableobject
                                                return
                                            }

                                            # The copy has accepted the row, so the new values of its deterministic columns wait for the
                                            # dictionary from here on
                                            # They are in the dictionary already and stay there when the masking is confirmed
                                            foreach ($uniqueTryKey in $uniqueTryKeys.Keys) {
                                                $uniqueStoredKeys[$uniqueTryKey] = $true
                                            }

                                            # A column that is missing here got no value, which was warned about above. Its row keeps
                                            # the value that it has.
                                            $uniqueRowValues[$i] = $uniqueRowValue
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
                            $standardColumns = $tablecolumns | Where-Object {
                                ($_.Name -notin $columnsWithActions.Name) -and
                                ($_.Name -notin $columnsWithComposites.Name)
                            }

                            if ($Pscmdlet.ShouldProcess($instance, "Masking $($data.Count) row(s) for column [$($tablecolumns.Name -join ', ')] in $($dbName).$($tableobject.Schema).$($tableobject.Name)")) {
                                $totalBatches = [System.Math]::Ceiling($data.Count / $BatchSize)
                                [bool]$maskingErrorFlag = $false

                                # The masking of the table is confirmed, so the dictionary takes the new values that were prepared
                                # for the deterministic columns of its unique indexes. The loop over the rows does this for every
                                # other column. Only the number of an error is passed on: its message can name the value of a row.
                                # The preparation added them already, so they only have to stay.
                                $uniqueKeysConfirmed = $true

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

                                        # Process all standard columns for this row
                                        foreach ($columnobject in $standardColumns) {
                                            $newValue = $null
                                            $valueIsPrepared = $false
                                            # Whether the dictionary has a key for the value of this column in this row. The result
                                            # of the look up used to be kept from one column to the next, and the decision to add a
                                            # key could read the result of another column.
                                            $lookupFound = $false

                                            # Handle static values
                                            if ($null -ne $columnobject.StaticValue) {
                                                $newValue = $columnobject.StaticValue

                                                if ($null -eq $newValue -and -not $columnobject.Nullable) {
                                                    Write-Message -Message "Column '$($columnobject.Name)' static value cannot be null when column is set not to be nullable." -Level Warning
                                                    continue
                                                }
                                            }
                                            # The value of a column of a unique index was prepared above and is used as it is, also
                                            # when it is no value. This comes before the checks below: a row that they took was given
                                            # a newly generated value, which nothing had checked against the unique index.
                                            elseif ($tableobject.HasUniqueIndex -and $columnobject.Name -in $uniqueValueColumns) {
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
                                                $valueIsPrepared = $true
                                            }
                                            # Check for various conditions to determine the new value
                                            elseif ($columnobject.KeepNull -and $columnobject.Nullable -and
                                                (($row.($columnobject.Name)).GetType().Name -eq 'DBNull') -or
                                                ($row.($columnobject.Name) -eq '')) {
                                                $newValue = $null
                                            } elseif (-not $columnobject.KeepNull -and $columnobject.Nullable -and
                                                (($nullmod++) % $ModulusFactor -eq 0)) {
                                                $newValue = $null
                                            } elseif ($columnobject.Deterministic) {
                                                # Check for deterministic value
                                                if (($null -ne $row.($columnobject.Name)) -and ($row.($columnobject.Name) -ne '')) {
                                                    try {
                                                        # The key is written for the data type of the column, as when it is added below
                                                        # and in the preparation of the unique indexes. It was written as varchar here,
                                                        # so a true bit was looked up as True and a date in the format of the culture,
                                                        # while the dictionary had 1 and an invariant date.
                                                        $lookupValue = ConvertTo-DbaMaskingDictionaryValue -Value $row.($columnobject.Name) -DataType $columnobject.ColumnType -Nullable:$columnobject.Nullable -EnableException

                                                        # The value of this look up, not $convertedValue: that one belongs to the column before
                                                        if ($lookupValue.ErrorMessage) {
                                                            $maskingErrorFlag = $true
                                                            Stop-Function "Could not convert the value. $($lookupValue.ErrorMessage)" -Target $lookupValue -continue
                                                        }
                                                    } catch {
                                                        Stop-Function -Message "Could not convert value" -ErrorRecord $_ -Target $row.($columnobject.Name) -continue
                                                    }

                                                    $query = "SELECT [NewValue] FROM dbo.DeterministicValues WHERE [ValueKey] = $($lookupValue.NewValue)"

                                                    try {
                                                        $lookupResult = $null
                                                        $lookupResult = $server.Databases["tempdb"].Query($query)

                                                        # A key whose new value is NULL counts as well. It used to count as no key,
                                                        # and the row tried to add the key again.
                                                        if ($null -ne $lookupResult) {
                                                            $lookupFound = $true
                                                            $newValue = $lookupResult.NewValue
                                                            # A NULL comes back as DBNull, which Convert-DbaMaskingValue does not take
                                                            # for NULL
                                                            if ($newValue -is [System.DBNull]) {
                                                                $newValue = $null
                                                            }
                                                        }
                                                    } catch {
                                                        Stop-Function -Message "Something went wrong retrieving the deterministic values" -Target $query -ErrorRecord $_ -continue
                                                    }
                                                }
                                            }

                                            # If we haven't determined a value yet, generate one
                                            # Not for a key that the dictionary has with NULL: that NULL is the new value
                                            if ($null -eq $newValue -and $null -eq $columnobject.StaticValue -and -not $valueIsPrepared -and -not $lookupFound) {
                                                # make sure min is good
                                                if ($columnobject.MinValue) {
                                                    $min = $columnobject.MinValue
                                                } else {
                                                    if ($columnobject.CharacterString) {
                                                        $min = 1
                                                    } else {
                                                        $min = 0
                                                    }
                                                }

                                                # make sure max is good
                                                if ($MaxValue) {
                                                    if ($columnobject.MaxValue -le $MaxValue) {
                                                        $max = $columnobject.MaxValue
                                                    } else {
                                                        $max = $MaxValue
                                                    }
                                                } else {
                                                    $max = $columnobject.MaxValue
                                                }

                                                if (-not $columnobject.MaxValue -and -not (Test-Bound -ParameterName MaxValue)) {
                                                    $max = 10
                                                }

                                                if ((-not $columnobject.MinValue -or -not $columnobject.MaxValue) -and ($columnobject.ColumnType -match 'date')) {
                                                    if (-not $columnobject.MinValue) {
                                                        $min = (Get-Date).AddDays(-365)
                                                    }
                                                    if (-not $columnobject.MaxValue) {
                                                        $max = (Get-Date).AddDays(365)
                                                    }
                                                }

                                                if ($columnobject.CharacterString) {
                                                    $charstring = $columnobject.CharacterString
                                                } else {
                                                    $charstring = $CharacterString
                                                }

                                                # Setup the new value parameters
                                                $newValueParams = $null

                                                # A row without a value has nothing to shuffle and keeps what it has, NULL or an
                                                # empty text: nothing is written for this column. It used to be given no value,
                                                # which is written as NULL, with two warnings for a column that takes no NULL.
                                                $shuffleWithoutValue = ("$($columnobject.SubType)" -in "KeepFormat", "Shuffle", "String", "String2") -and ("$($row.$($columnobject.Name))".Length -eq 0)

                                                if ($null -eq $columnobject.SubType) {
                                                    $newValueParams = @{
                                                        DataType        = $columnobject.ColumnType
                                                        Min             = $min
                                                        Max             = $max
                                                        CharacterString = $charstring
                                                        Format          = $columnobject.Format
                                                        Locale          = $Locale
                                                    }
                                                } elseif ($columnobject.SubType.ToLowerInvariant() -eq "keepformat") {
                                                    # Replaces the digits and the letters of the value of this row
                                                    $newValueParams = @{
                                                        RandomizerType    = "Random"
                                                        RandomizerSubtype = "KeepFormat"
                                                        Value             = ($row.$($columnobject.Name))
                                                        Locale            = $Locale
                                                    }
                                                } elseif ($columnobject.SubType.ToLowerInvariant() -in 'shuffle', 'string2', 'string') {
                                                    if ($columnobject.ColumnType -in 'bigint', 'char', 'int', 'nchar', 'nvarchar', 'smallint', 'tinyint', 'varchar') {
                                                        $newValueParams = @{
                                                            RandomizerType    = "Random"
                                                            RandomizerSubtype = "Shuffle"
                                                            Value             = ($row.$($columnobject.Name))
                                                            Locale            = $Locale
                                                        }
                                                    } elseif ($columnobject.ColumnType -in 'decimal', 'numeric', 'float', 'money', 'smallmoney', 'real') {
                                                        $newValueParams = @{
                                                            RandomizerType    = "Random"
                                                            RandomizerSubtype = "Shuffle"
                                                            Value             = ($row.$($columnobject.Name))
                                                            Locale            = $Locale
                                                        }
                                                    }
                                                } else {
                                                    $newValueParams = @{
                                                        RandomizerType    = $columnobject.MaskingType
                                                        RandomizerSubtype = $columnobject.SubType
                                                        Min               = $min
                                                        Max               = $max
                                                        CharacterString   = $charstring
                                                        Format            = $columnobject.Format
                                                        Separator         = $columnobject.Separator
                                                        Locale            = $Locale
                                                    }
                                                }

                                                if ($shuffleWithoutValue) {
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
                                                if ($row.($columnobject.Name) -eq "" -and $columnobject.ColumnType -in "decimal" -and -not $valueIsPrepared -and $null -eq $columnobject.StaticValue) {
                                                    $newvalue = "0.00"
                                                }
                                                $convertedValue = Convert-DbaMaskingValue -Value $newValue -DataType $columnobject.ColumnType -Nullable:$columnobject.Nullable -EnableException

                                                if ($convertedValue.ErrorMessage) {
                                                    $maskingErrorFlag = $true
                                                    Stop-Function "Could not convert the value. $($convertedValue.ErrorMessage)" -Target $convertedValue -continue
                                                }
                                            } catch {
                                                Stop-Function -Message "Could not convert value" -ErrorRecord $_ -Target $newValue -continue
                                            }

                                            # Add to the updates
                                            $updates += "[$($columnobject.Name)] = $($convertedValue.NewValue)"

                                            # Handle deterministic values storage
                                            # Not for a value that was checked against a unique index: the dictionary was read and
                                            # written for it when it was prepared
                                            if ($columnobject.Deterministic -and -not $valueIsPrepared -and ($null -ne $row.($columnobject.Name)) -and
                                                ($row.($columnobject.Name) -ne "") -and -not $lookupFound) {
                                                try {
                                                    # The key is written as in the look up above and the new value as Unicode text, so that
                                                    # the next row with this key finds it and gets the characters that this row got. Both
                                                    # went in as text that is not Unicode, which tempdb read with its own code page.
                                                    $previous = ConvertTo-DbaMaskingDictionaryValue -Value $row.($columnobject.Name) -DataType $columnobject.ColumnType -Nullable:$columnobject.Nullable -EnableException
                                                    $storedValue = ConvertTo-DbaMaskingDictionaryValue -Value $newValue -DataType $columnobject.ColumnType -Nullable:$columnobject.Nullable -EnableException

                                                    if ($convertedValue.ErrorMessage) {
                                                        $maskingErrorFlag = $true
                                                        Stop-Function "Could not convert the value. $($convertedValue.ErrorMessage)" -Target $convertedValue
                                                        continue
                                                    }
                                                    foreach ($dictionaryValue in $previous, $storedValue) {
                                                        if ($dictionaryValue.ErrorMessage) {
                                                            throw "Could not convert the value. $($dictionaryValue.ErrorMessage)"
                                                        }
                                                    }

                                                    $query = "INSERT INTO dbo.DeterministicValues (ValueKey, NewValue) VALUES ($($previous.NewValue), $($storedValue.NewValue));"
                                                    $null = $server.Databases["tempdb"].Query($query)
                                                } catch {
                                                    Stop-Function -Message "Could not save deterministic value.`n$_" -Target $query -ErrorRecord $_
                                                    continue
                                                }
                                            }
                                        }

                                        # Only create an update if we have columns to update
                                        if ($updates.Count -gt 0) {
                                            # Create one UPDATE statement for all columns in this row
                                            $updateQuery = "UPDATE [$($tableobject.Schema)].[$($tableobject.Name)] SET $($updates -join ', ') WHERE [$($identityColumn)] = $($row.$($identityColumn)); "
                                            $null = $stringBuilder.AppendLine($updateQuery)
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

                                    try {
                                        if ($stringBuilder.Length -ge 1) {
                                            Invoke-DbaQuery -SqlInstance $instance -SqlCredential $SqlCredential -Database $db.Name -Query $stringBuilder.ToString() -EnableException
                                        }
                                    } catch {
                                        Stop-Function -Message "Error updating $($tableobject.Schema).$($tableobject.Name): $_" -Target $stringBuilder -Continue -ErrorRecord $_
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
                                                    $newValue = $null

                                                    if ($columnobject.SubType -in $supportedDataTypes) {
                                                        $newValueParams = @{
                                                            DataType        = $columnobject.SubType
                                                            CharacterString = $charstring
                                                            Min             = $columnComposite.Min
                                                            Max             = $columnComposite.Max
                                                            Locale          = $Locale
                                                        }

                                                        $newValue = Get-DbaRandomizedValue @newValueParams
                                                    } else {
                                                        $newValueParams = @{
                                                            RandomizerType    = $columnobject.MaskingType
                                                            RandomizerSubtype = $columnobject.SubType
                                                            Min               = $min
                                                            Max               = $max
                                                            CharacterString   = $charstring
                                                            Format            = $columnobject.Format
                                                            Separator         = $columnobject.Separator
                                                            Locale            = $Locale
                                                        }

                                                        $newValue = Get-DbaRandomizedValue @newValueParams
                                                    }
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

                                    try {
                                        Invoke-DbaQuery -SqlInstance $instance -SqlCredential $SqlCredential -Database $db.Name -Query $stringBuilder.ToString() -EnableException
                                    } catch {
                                        Stop-Function -Message "Error updating $($tableobject.Schema).$($tableobject.Name): $_" -Target $stringBuilder -Continue -ErrorRecord $_
                                    }

                                    $null = $stringBuilder.Clear()
                                }

                                # Return the masking results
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

                            # A table that was declined or that stopped before its masking takes the new values of its unique
                            # indexes out of the dictionary again, in batches of $BatchSize statements
                            if (-not $uniqueKeysConfirmed -and $uniqueStoredKeys.Count -ge 1) {
                                try {
                                    $uniqueForgetQueries = @($uniqueStoredKeys.Keys | ForEach-Object { "DELETE FROM dbo.DeterministicValues WHERE [ValueKey] = $PSItem;" })
                                    for ($forgetStart = 0; $forgetStart -lt $uniqueForgetQueries.Count; $forgetStart += $BatchSize) {
                                        $forgetEnd = [System.Math]::Min($forgetStart + $BatchSize - 1, $uniqueForgetQueries.Count - 1)
                                        $null = $server.Databases["tempdb"].Query(($uniqueForgetQueries[$forgetStart .. $forgetEnd] -join [System.Environment]::NewLine))
                                    }
                                } catch {
                                    Write-Message -Level Warning -Message "Could not take the deterministic values of [$($tableobject.Schema)].[$($tableobject.Name)] out of the dictionary" -Target $tableobject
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
                    if ($DictionaryExportPath) {
                        try {
                            # Handle dictionary
                            $query = "SELECT [ValueKey], [NewValue] FROM dbo.DeterministicValues"
                            [array]$dictResult = $server.Databases['tempdb'].Query($query)

                            if ($dictResult.Count -ge 1) {
                                Write-Message -Message "Writing dictionary for $($db.Name)" -Level Verbose

                                # Check if the output directory already exists
                                if (-not (Test-Path -Path $DictionaryExportPath)) {
                                    $null = New-Item -Path $DictionaryExportPath -ItemType Directory
                                }

                                # Of course with Linux we need to change the slashes
                                if (-not $script:isWindows) {
                                    $dictionaryFileName = $dictionaryFileName.Replace("\", "/")
                                }

                                # Setup the file paths
                                $filenamepart = $server.Name.Replace('\', '$').Replace('TCP:', '').Replace(',', '.')
                                $dictionaryFileName = "$DictionaryExportPath\$($filenamepart).$($db.Name).Dictionary.csv"

                                # Export dictionary
                                $null = $dictResult | Export-Csv -Path $dictionaryFileName -NoTypeInformation

                                Get-ChildItem -Path $dictionaryFileName
                            } else {
                                Write-Message -Level Verbose -Message "No values to export as a dictionary"
                            }
                        } catch {
                            Stop-Function -Message "Something went wrong writing the dictionary to the $DictionaryExportPath" -Target $DictionaryExportPath -Continue -ErrorRecord $_
                        }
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