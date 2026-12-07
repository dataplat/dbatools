#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Convert-DbaMaskingValue",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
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
}

Describe $CommandName -Tag IntegrationTests {
    Context "Null values" {
        It "Should return a single 'NULL' value" {
            $value = $null
            $convertedValue = Convert-DbaMaskingValue -Value $value -Nullable:$true
            $convertedValue.NewValue | Should -Be "NULL"
        }

        It "Should return multiple 'NULL' values" {
            $value = @($null, $null)
            $convertedValues = Convert-DbaMaskingValue -Value $value -Nullable:$true
            $convertedValues[0].NewValue | Should -Be "NULL"
            $convertedValues[1].NewValue | Should -Be "NULL"
        }
    }

    Context "Values that count as false" {
        # A 0 and a false used to be taken for no value: they were written as NULL, and refused with "Please enter a
        # value" for a column that takes no NULL.
        BeforeDiscovery {
            $falsyCases = @(
                @{ Value = 0; DataType = "int"; Expected = "0" }
                @{ Value = 0; DataType = "tinyint"; Expected = "0" }
                @{ Value = [decimal]0; DataType = "decimal"; Expected = "0" }
                @{ Value = 0; DataType = "bit"; Expected = "0" }
                @{ Value = $false; DataType = "bit"; Expected = "0" }
                @{ Value = $true; DataType = "bit"; Expected = "1" }
                @{ Value = 0; DataType = "varchar"; Expected = "'0'" }
            )
        }

        It "Should return <Expected> for <Value> as <DataType> in a column that takes no NULL" -ForEach $falsyCases {
            $splatConvert = @{
                Value           = $Value
                DataType        = $DataType
                EnableException = $true
            }
            $convertedValue = Convert-DbaMaskingValue @splatConvert
            $convertedValue.NewValue | Should -Be $Expected
            $convertedValue.ErrorMessage | Should -BeNullOrEmpty
        }

        It "Should return <Expected> for <Value> as <DataType> in a column that takes NULL" -ForEach $falsyCases {
            $splatConvert = @{
                Value           = $Value
                DataType        = $DataType
                Nullable        = $true
                EnableException = $true
            }
            $convertedValue = Convert-DbaMaskingValue @splatConvert
            $convertedValue.NewValue | Should -Be $Expected
        }

        It "Should still return NULL for an empty text" {
            $splatConvert = @{
                Value    = ""
                DataType = "varchar"
                Nullable = $true
            }
            $convertedValue = Convert-DbaMaskingValue @splatConvert
            $convertedValue.NewValue | Should -Be "NULL"
        }

        It "Should still refuse an empty text for a column that takes no NULL" {
            $splatConvert = @{
                Value           = ""
                DataType        = "varchar"
                EnableException = $true
            }
            { Convert-DbaMaskingValue @splatConvert } | Should -Throw "Please enter a value"
        }
    }

    Context "Text data types" {
        It "Should return a text value for char data type" {
            $value = "this is just text"
            $convertedValue = Convert-DbaMaskingValue -Value $value -DataType char
            $convertedValue.NewValue | Should -Be "'this is just text'"
        }

        It "Should return a text value for nchar data type" {
            $value = "this is just text"
            $convertedValue = Convert-DbaMaskingValue -Value $value -DataType nchar
            $convertedValue.NewValue | Should -Be "'this is just text'"
        }

        It "Should return a text value for nvarchar data type" {
            $value = "this is just text"
            $convertedValue = Convert-DbaMaskingValue -Value $value -DataType nvarchar
            $convertedValue.NewValue | Should -Be "'this is just text'"
        }

        It "Should return a text value for varchar data type" {
            $value = "this is just text"
            $convertedValue = Convert-DbaMaskingValue -Value $value -DataType varchar
            $convertedValue.NewValue | Should -Be "'this is just text'"
        }

        It "Should return a text value for numeric string" {
            $value = "2.13"
            $convertedValue = Convert-DbaMaskingValue -Value $value -DataType varchar
            $convertedValue.NewValue | Should -Be "'2.13'"
        }

        It "Should return a text value with multiple single quotes" {
            $value = "'this is just text'"
            $convertedValue = Convert-DbaMaskingValue -Value $value -DataType nchar
            $convertedValue.NewValue | Should -Be "'''this is just text'''"
        }
    }

    Context "Date and time data types" {
        It "Should return a date value" {
            $value = "2020-10-05 10:10:10.1234567"
            $convertedValue = Convert-DbaMaskingValue -Value $value -DataType date
            $convertedValue.NewValue | Should -Be "'2020-10-05'"
        }

        It "Should return a time value" {
            $value = "2020-10-05 10:10:10.1234567"
            $convertedValue = Convert-DbaMaskingValue -Value $value -DataType time
            $convertedValue.NewValue | Should -Be "'10:10:10.1234567'"
        }

        It "Should return a datetime value" {
            $value = "2020-10-05 10:10:10.1234567"
            $convertedValue = Convert-DbaMaskingValue -Value $value -DataType datetime
            $convertedValue.NewValue | Should -Be "'2020-10-05 10:10:10.123'"
        }
    }

    Context "Handling multiple values" {
        It "Should return a NULL value and text value" {
            $value = @($null, "this is just text")
            $convertedValues = Convert-DbaMaskingValue -Value $value -Nullable:$true
            $convertedValues[0].NewValue | Should -Be "NULL"
            $convertedValues[1].NewValue | Should -Be "'this is just text'"
        }
    }

    Context "Error handling" {
        It "Should throw an error when value is missing" {
            { Convert-DbaMaskingValue -Value $null -DataType datetime -EnableException } | Should -Throw "Please enter a value"
        }

        It "Should throw an error when data type is missing" {
            { Convert-DbaMaskingValue -Value "whatever" -EnableException } | Should -Throw "Please enter a data type"
        }

        It "Warns without eating an iteration of the caller's loop" {
            # The validation guards used to run Stop-Function -Continue without an enclosing loop -
            # without EnableException the continue escaped the function and consumed an iteration of
            # this very loop, so the counter fell short (#10638).
            $loopCount = 0
            foreach ($i in 1..3) {
                $null = Convert-DbaMaskingValue -Value $null -DataType datetime -WarningAction SilentlyContinue
                $loopCount++
            }
            $loopCount | Should -Be 3
            $WarnVar | Should -BeLike "*Please enter a value*"
        }
    }
}