#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Set-DbaAgListener",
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
                "AvailabilityGroup",
                "Listener",
                "Port",
                "InputObject",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "When the value of -AvailabilityGroup is empty" {
        It "Stops instead of taking every availability group" {
            # With -WhatIf, so that nothing is changed if the command does not stop
            $splatEmptyName = @{
                SqlInstance       = $TestConfig.InstanceHadr
                AvailabilityGroup = $null
                Port              = 14330
                WhatIf            = $true
            }
            $results = Set-DbaAgListener @splatEmptyName
            $results | Should -BeNullOrEmpty
            $WarnVar | Should -BeLike "*You must specify one or more Availability Groups*"
        }
    }
}
