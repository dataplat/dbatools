#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "ConvertTo-DbaMaskingDictionaryValue",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    BeforeDiscovery {
        # Cyrillic letters by their code, so that this file stays ASCII for Windows PowerShell
        $cyrillicName = -join [char[]](1048, 1074, 1072, 1085)
        $conversionCases = @(
            @{ Name = "a true bit"; Value = $true; DataType = "bit"; Expected = "N'1'" }
            @{ Name = "a bit given as 1"; Value = "1"; DataType = "bit"; Expected = "N'1'" }
            @{ Name = "a whole number"; Value = 42; DataType = "int"; Expected = "N'42'" }
            @{ Name = "a text with a quote"; Value = "O'Brien"; DataType = "varchar"; Expected = "N'O''Brien'" }
            @{ Name = "a Cyrillic text"; Value = $cyrillicName; DataType = "varchar"; Expected = "N'$cyrillicName'" }
            @{ Name = "a date and time"; Value = "2026-12-10 13:45:12"; DataType = "datetime"; Expected = "N'2026-12-10 13:45:12.000'" }
            @{ Name = "a number with a quote in its text"; Value = "1'2"; DataType = "int"; Expected = "N'1''2'" }
        )
    }

    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "Value",
                "DataType",
                "Nullable",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    Context "Conversion" {
        It "Writes <Name> as the Unicode literal <Expected>" -ForEach $conversionCases {
            $converted = ConvertTo-DbaMaskingDictionaryValue -Value $Value -DataType $DataType -EnableException
            $converted.ErrorMessage | Should -BeNullOrEmpty
            $converted.NewValue | Should -BeExactly $Expected
        }

        It "Writes the same key for a true bit as Convert-DbaMaskingValue writes for the column" {
            # The look up used to write a true bit as varchar, True, and the insert for the column, 1
            $typed = Convert-DbaMaskingValue -Value $true -DataType bit -EnableException
            $converted = ConvertTo-DbaMaskingDictionaryValue -Value $true -DataType bit -EnableException
            $converted.NewValue | Should -BeExactly "N'$($typed.NewValue)'"
        }

        It "Writes NULL for a value that is NULL" {
            $converted = ConvertTo-DbaMaskingDictionaryValue -Value $null -DataType varchar -Nullable -EnableException
            $converted.NewValue | Should -BeExactly "NULL"
        }

        It "Passes on the error of a value that the data type does not take" {
            $converted = ConvertTo-DbaMaskingDictionaryValue -Value "maybe" -DataType bit -EnableException
            $converted.ErrorMessage | Should -Not -BeNullOrEmpty
            $converted.NewValue | Should -BeNullOrEmpty
        }

        It "Returns one object for every value" {
            $converted = @(ConvertTo-DbaMaskingDictionaryValue -Value "a", "b" -DataType varchar -EnableException)
            $converted.Count | Should -Be 2
            $converted.NewValue | Should -Be @("N'a'", "N'b'")
        }
    }
}
