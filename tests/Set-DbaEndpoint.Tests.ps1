#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Set-DbaEndpoint",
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
                "Endpoint",
                "Owner",
                "Type",
                "AllEndpoints",
                "InputObject",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "When the value of -Endpoint is empty" {
        It "Stops instead of taking every endpoint" {
            # With -WhatIf, so that nothing is changed if the command does not stop
            $splatEmptyName = @{
                SqlInstance = $TestConfig.InstanceSingle
                Endpoint    = $null
                Owner       = "sa"
                WhatIf      = $true
            }
            $results = Set-DbaEndpoint @splatEmptyName
            $results | Should -BeNullOrEmpty
            $WarnVar | Should -BeLike "*You must specify AllEndpoints or Endpoint*"
        }
    }
}
