function Convert-DbaIndexToTable {
    <#
    .SYNOPSIS
        Describes the temporary table that Invoke-DbaDbDataMasking checks new values against

    .DESCRIPTION
        Returns the statements for a temporary table that holds a copy of the key columns of the unique indexes of
        a table, with the same unique indexes on it.

        The copy holds values of the table as they are before the masking, so it is a temporary table of one
        session: no other session can read it, and SQL Server drops it when that session ends, also when the
        process that runs the masking is stopped before it can clean up.

        Invoke-DbaDbDataMasking writes every new value of such a column to that copy first. SQL Server then rejects
        there what it would reject in the table itself, under the same collation and the same filter: a value that
        another row already got, and a value that a row which is not masked yet still has.

        It returns an object with the following properties
        - Schema
        - Table
        - Columns: the columns of the table that the copy holds
        - TempTableName: a temporary table of the session, named after the ids of the database and the table
        - RowNumberColumn: the column of the copy that holds the identity value of a row. It is RowNr, with an
          underscore in front for as long as the table has a column of that name.
        - CreateStatement: copies those columns, and the identity column as RowNumberColumn, into the temporary
          table. It has to run in the database of the table.
        - UniqueIndexName
        - UniqueIndexStatement: creates the indexes on the temporary table. It has to run on the connection that
          ran CreateStatement, which is the only one that sees the table.

        A table without a unique index that could reject a new value returns nothing.

        Three kinds of unique indexes are not copied, because the copy would not see what the index sees. SQL
        Server finds a duplicate there when the table itself is updated, which Invoke-DbaDbDataMasking reports as a
        failed table.
        - An index with a computed column in its key: the copy would not compute it again.
        - An index with a filter that has a character outside of ASCII: tempdb reads text that is not Unicode with
          its own code page, also in the filter of an index on a temporary table.
        - An index with a filter that reads a column of -Column which is not in its key: such a column gets its new
          value when the rows are updated, so the rows that the index looks at afterwards are not known before.

    .PARAMETER SqlInstance
        The target SQL Server instance.

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials.

    .PARAMETER Database
        The database of the table.

    .PARAMETER Schema
        The schema of the table.

    .PARAMETER Table
        The table.

    .PARAMETER Column
        The columns that get a new value. Only a unique index that has one of them in its key can reject a new
        value, so only those indexes are returned. Without it every unique index is returned.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.
    #>
    [CmdLetBinding()]

    param(
        [DbaInstanceParameter]$SqlInstance,
        [PSCredential]$SqlCredential,
        [string[]]$Database,
        [string[]]$Schema,
        [string[]]$Table,
        [string[]]$Column,
        [switch]$EnableException
    )

    begin {
        # Some parameter checking
        if (-not $SqlInstance) {
            # No -Continue here: this block has no enclosing loop, so the continue would escape the command
            # and eat an iteration of whatever loop the caller runs in (#10638).
            Stop-Function -Message "Please enter an instance"
            return
        }

        # Get the database
        $db = Get-DbaDatabase -SqlInstance $SqlInstance -SqlCredential $SqlCredential -Database $Database

        # Stringbuilder to get store all the queries
        $tableStatements = @()
    }

    process {
        if (Test-FunctionInterrupt) { return }

        # Filter all the schemas
        if ($Schema) {
            [array]$tables = $db.Tables | Where-Object { $_.Schema -in $Schema }
        } else {
            [array]$tables = $db.Tables
        }

        # Filter the tables
        if ($Table) {
            [array]$tables = $tables | Where-Object { $_.Name -in $Table }
        }

        # Loop through each of the tables
        foreach ($tableObject in $tables) {
            Write-Message -Message "Processing table [$($tableObject.Schema)].[$($tableObject.Name)]" -Level Verbose

            # The identity column tells the rows apart. Invoke-DbaDbDataMasking adds one to a table that has none.
            [array]$identityColumnNames = $tableObject.Columns | Where-Object { $_.Identity } | Select-Object -ExpandProperty Name

            if ($identityColumnNames.Count -ne 1) {
                Write-Message -Message "Table [$($tableObject.Schema)].[$($tableObject.Name)] has no identity column to tell its rows apart" -Level Verbose
                continue
            }

            # Get the indexes
            # Only a unique index that is enabled rejects a value
            [array]$indexes = $tableObject.Indexes | Where-Object { $_.IsUnique -and -not $_.IsDisabled }

            # A temporary table of the session that creates it: the copy holds values of the table as they are before
            # the masking, and only that session can read it. SQL Server drops it when the session ends, also when
            # the process is stopped before it can clean up. Named after the ids of the database and the table, so
            # that no other table of the session gets the name, whatever characters the names of the schema and the
            # table have. Every other name is escaped below.
            $copyName = "dbatools_masking_$($tableObject.Parent.ID)_$($tableObject.ID)"
            $tempTableName = "#$copyName"

            # The copy gets the identity value of a row in a column of its own. A table can have a column RowNr, and
            # a unique index on it, so the name gets an underscore in front until no column of the table has it.
            $rowNumberColumnName = "RowNr"
            while ($tableObject.Columns.Name -contains $rowNumberColumnName) {
                $rowNumberColumnName = "_$rowNumberColumnName"
            }
            $indexNames = @()
            $indexStatements = @()
            $indexedColumns = @()

            foreach ($indexObject in $indexes) {
                # Get the indexed columns
                # An included column is not part of the key
                [array]$keyColumnNames = $indexObject.IndexedColumns | Where-Object { -not $_.IsIncluded } | Select-Object -ExpandProperty Name

                # The identity column is never masked and makes every key that it is part of unique: the masking
                # tells the rows apart by it, in the table and in the copy
                if (-not $keyColumnNames -or ($keyColumnNames | Where-Object { $_ -in $identityColumnNames })) {
                    continue
                }

                # A computed column would be copied with the value that it has now
                if ($tableObject.Columns | Where-Object { $_.Computed -and $_.Name -in $keyColumnNames }) {
                    Write-Message -Message "Index [$($indexObject.Name)] has a computed column in its key. SQL Server checks its values when the table is updated." -Level Verbose
                    continue
                }

                # A filtered index only looks at the rows of its filter, so the copy needs the same filter and the
                # columns that the filter reads. SQL Server stores the filter with every column name in brackets.
                $filterDefinition = $null
                $filterColumnNames = @()
                if ($indexObject.HasFilter) {
                    $filterDefinition = $indexObject.FilterDefinition
                    if (-not $filterDefinition) {
                        # Without its filter the copy of the index would reject values that the index accepts
                        Write-Message -Message "The filter of index [$($indexObject.Name)] could not be read. SQL Server checks its values when the table is updated." -Level Verbose
                        continue
                    }
                    if ($filterDefinition -match "[^\x00-\x7F]") {
                        # The filter would be read with the code page of tempdb, which can be another one than that
                        # of the database. The copy of the index would then look at other rows than the index.
                        Write-Message -Message "The filter of index [$($indexObject.Name)] has a character outside of ASCII. SQL Server checks its values when the table is updated." -Level Verbose
                        continue
                    }
                    # The names in the filter are spelled as in the CREATE INDEX, not as the columns are named: WHERE
                    # kon IS NOT NULL is stored as ([kon] IS NOT NULL) for a column Kon. SMO looks a name up as the
                    # database compares names, with its collation: [kon] is the column Kon unless the database tells
                    # upper and lower case apart, and [i] is the column I, but another one in a Turkish database.
                    # A text between quotes is no name, and neither is a data type, which follows CONVERT( or the dot
                    # after the name of its schema.
                    #
                    # The copy is a table of tempdb, whose collation decides how its column names are compared. A case
                    # sensitive tempdb does not find [kon] in a copy that has the column Kon, so the filter of the copy
                    # gets every column name as the table spells it.
                    $filterParts = @()
                    $filterPosition = 0
                    foreach ($filterToken in [regex]::Matches($filterDefinition, "'(?:[^']|'')*'|\[(?:[^\]]|\]\])+\]")) {
                        $textBefore = $filterDefinition.Substring($filterPosition, $filterToken.Index - $filterPosition)
                        $tokenText = $filterToken.Value
                        if ($tokenText.StartsWith("[") -and $textBefore -notmatch "(CONVERT\(|\.)$") {
                            $filterColumn = $tableObject.Columns[$tokenText.Substring(1, $tokenText.Length - 2).Replace("]]", "]")]
                            if ($filterColumn) {
                                $tokenText = "[$($filterColumn.Name.Replace("]", "]]"))]"
                                if ($filterColumnNames -cnotcontains $filterColumn.Name) {
                                    $filterColumnNames += $filterColumn.Name
                                }
                            }
                        }
                        $filterParts += $textBefore
                        $filterParts += $tokenText
                        $filterPosition = $filterToken.Index + $filterToken.Length
                    }
                    $filterParts += $filterDefinition.Substring($filterPosition)
                    $filterDefinition = $filterParts -join ""
                }

                if ($Column) {
                    if (-not ($keyColumnNames | Where-Object { $_ -in $Column })) {
                        continue
                    }
                    # A new value for a column in the key is written to the copy first, so its filter sees it. A column
                    # that only the filter reads gets its new value with the rows, from its own generator or from the
                    # dictionary of deterministic values.
                    if ($filterColumnNames | Where-Object { $_ -in $Column -and $_ -notin $keyColumnNames }) {
                        Write-Message -Message "The filter of index [$($indexObject.Name)] reads a column that gets a new value and is not in its key. SQL Server checks its values when the table is updated." -Level Verbose
                        continue
                    }
                }

                $indexName = "UIX_$($copyName)_$($indexNames.Count + 1)"
                $keyColumnList = ($keyColumnNames | ForEach-Object { $_.Replace("]", "]]") }) -join "],["
                $indexStatement = "CREATE UNIQUE NONCLUSTERED INDEX [$indexName] ON [$tempTableName]([$keyColumnList])"
                if ($filterDefinition) {
                    $indexStatement += " WHERE $filterDefinition"
                }

                $indexNames += $indexName
                $indexStatements += "$indexStatement;"
                $indexedColumns += $keyColumnNames
                $indexedColumns += $filterColumnNames
            }

            # Based on the indexed columns, get the actual column from the table object
            [array]$columns = $tableObject.Columns | Where-Object { $_.Name -in $indexedColumns }

            $columnStatements = @()

            foreach ($columnObject in $columns) {
                # Check for user defined data types
                # Based on the data type create a different column statement
                # Both are left to SQL Server: SELECT INTO gives a column the data type, the length and the collation
                # that it has in the table, and the system data type behind a user defined one. Only the identity
                # column, which a filter can read, is converted, so that the copy does not get the identity property.
                $quotedColumnName = "[$($columnObject.Name.Replace("]", "]]"))]"
                if ($columnObject.Identity) {
                    $columnStatements += "CAST($quotedColumnName AS DECIMAL(38, 0)) AS $quotedColumnName"
                } else {
                    $columnStatements += $quotedColumnName
                }
            }

            # Add the id in there
            $columnStatements += "CAST([$($identityColumnNames[0].Replace("]", "]]"))] AS DECIMAL(38, 0)) AS [$rowNumberColumnName]"

            # The query
            if ($columns.Count -ge 1) {
                [array]$columnNames = $columns.Name
                $columnList = $columnStatements -join ", "
                $quotedTableName = "[$($tableObject.Schema.Replace("]", "]]"))].[$($tableObject.Name.Replace("]", "]]"))]"

                $tableStatements += [PSCustomObject]@{
                    Schema               = "$($tableObject.Schema)"
                    Table                = "$($tableObject.Name)"
                    Columns              = $columnNames
                    TempTableName        = $tempTableName
                    RowNumberColumn      = $rowNumberColumnName
                    CreateStatement      = "SELECT $columnList INTO [$tempTableName] FROM $quotedTableName;"
                    UniqueIndexName      = $indexNames
                    UniqueIndexStatement = $indexStatements -join "`n"
                }
            }
        }
    }

    end {
        if (Test-FunctionInterrupt) { return }

        $tableStatements
    }
}