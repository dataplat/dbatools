function ConvertTo-DbaMaskingDictionaryValue {

    <#
    .SYNOPSIS
        Converts a value of a masked column to the literal that the dictionary of deterministic values compares and stores

    .DESCRIPTION
        Invoke-DbaDbDataMasking keeps the new values of deterministic columns in a dictionary in tempdb, a table with a
        key and a new value. Every look up, insert and delete of a key has to write the key the same way, or the
        dictionary does not find what it was given before.

        The text is the one that Convert-DbaMaskingValue writes for the data type of the column: 1 for a true bit,
        an invariant date, the text of a string. It is returned as a Unicode literal, N'...', because the dictionary
        keeps Unicode text. A value that is not Unicode would be read with the code page of tempdb, which turns the
        characters that the code page does not have into question marks: two Cyrillic names of the same length would
        become the same key, and a new value would come back from the dictionary as question marks.

        It returns an object with the same properties as Convert-DbaMaskingValue
        - OriginalValue
        - NewValue, the literal for the dictionary, or NULL
        - DataType
        - ErrorMessage

    .PARAMETER Value
        The value to be converted

    .PARAMETER DataType
        Data type of the column that the value belongs to

    .PARAMETER Nullable
        It's possible to send a null value. It will then be converted to 'NULL' for SQL Server

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Masking, DataMasking
        Author: the dbatools team + Claude

        Website: https://dbatools.io
        Copyright: (c) 2026 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Invoke-DbaDbDataMasking

    .OUTPUTS
        PSCustomObject

        One object for every value, with these properties:
        - OriginalValue: the value as it was given, or '$null'
        - NewValue: the Unicode literal for the dictionary, such as N'1' or N'O''Brien', or NULL
        - DataType: the data type that was given
        - ErrorMessage: why the value could not be converted, or empty

    .EXAMPLE
        ConvertTo-DbaMaskingDictionaryValue -Value $true -DataType bit

        Returns N'1', the key that the dictionary has for a true bit

    .EXAMPLE
        ConvertTo-DbaMaskingDictionaryValue -Value "O'Brien" -DataType varchar

        Returns N'O''Brien'
    #>

    param(
        [Parameter(ValueFromPipeline)]
        [AllowEmptyString()]
        [object[]]$Value,
        [string]$DataType,
        [switch]$Nullable,
        [switch]$EnableException
    )

    begin {
        $singleQuote = [string][char]39
    }

    process {
        if (Test-FunctionInterrupt) { return }

        # A $null for -Value is one value that is NULL, not no value: foreach does not go through $null at all.
        # Convert-DbaMaskingValue answers it with NULL, or with its error for a column that takes no NULL.
        $items = $Value
        if ($null -eq $items) {
            $items = @($null)
        }

        foreach ($item in $items) {
            $splatTypedValue = @{
                Value           = $item
                DataType        = $DataType
                Nullable        = $Nullable
                EnableException = $EnableException
            }
            $typedValue = Convert-DbaMaskingValue @splatTypedValue

            # Convert-DbaMaskingValue writes text, dates and identifiers in quotes and numbers and bits without them.
            # The dictionary takes all of them as text. A number is checked with a pattern that is not anchored, so
            # its text can hold a quote, which is doubled here.
            $dictionaryValue = $null
            if (-not $typedValue.ErrorMessage) {
                if ($typedValue.NewValue -eq "NULL") {
                    $dictionaryValue = "NULL"
                } elseif ($typedValue.NewValue.StartsWith($singleQuote)) {
                    $dictionaryValue = "N" + $typedValue.NewValue
                } else {
                    $dictionaryValue = "N" + $singleQuote + $typedValue.NewValue.Replace($singleQuote, $singleQuote + $singleQuote) + $singleQuote
                }
            }

            [PSCustomObject]@{
                OriginalValue = $typedValue.OriginalValue
                NewValue      = $dictionaryValue
                DataType      = $DataType
                ErrorMessage  = $typedValue.ErrorMessage
            }
        }
    }
}
