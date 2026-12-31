#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Invoke-DbaDbMirrorFailover",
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
                "InputObject",
                "Force",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}
<#
    Integration test should appear below and are custom to the command you are writing.
    Read https://github.com/dataplat/dbatools/blob/development/contributing.md#tests
    for more guidence.
#>

Describe $CommandName -Tag IntegrationTests {
    Context "When the value of -Database is empty" {
        It "Stops instead of taking every database" {
            # With -WhatIf, so that nothing is changed if the command does not stop
            $splatEmptyName = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $null
                WhatIf      = $true
            }
            $results = Invoke-DbaDbMirrorFailover @splatEmptyName
            $results | Should -BeNullOrEmpty
            $WarnVar | Should -BeLike "*Database is required when SqlInstance is specified*"
        }
    }
}
