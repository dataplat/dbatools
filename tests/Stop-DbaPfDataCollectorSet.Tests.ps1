#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Stop-DbaPfDataCollectorSet",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "ComputerName",
                "Credential",
                "CollectorSet",
                "InputObject",
                "NoWait",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context -Skip:(-not (Get-DbaPfDataCollectorSet -CollectorSet RTEvents)) "Verifying command works" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            try {
                $collector = Get-DbaPfDataCollectorSet -CollectorSet RTEvents
                if ($collector.State -notin @("Running", "Ready")) {
                    throw "Unexpected RTEvents state during setup: $($collector.State)"
                }
                $wasRunning = $collector.State -eq "Running"
                # We only run this on Azure as there is this collector set running:
                if (-not $wasRunning) {
                    $null = Start-DbaPfDataCollectorSet -CollectorSet RTEvents
                }
            } finally {
                # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            try {
                if ($null -ne $wasRunning) {
                    $current = Get-DbaPfDataCollectorSet -CollectorSet RTEvents
                    if ($wasRunning -and $current.State -ne "Running") {
                        $null = Start-DbaPfDataCollectorSet -CollectorSet RTEvents
                    } elseif (-not $wasRunning -and $current.State -eq "Running") {
                        $null = Stop-DbaPfDataCollectorSet -CollectorSet RTEvents
                    }
                }
            } finally {
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }
        }

        It "returns a result with the right computername and name is not null" {
            $results = Stop-DbaPfDataCollectorSet -CollectorSet RTEvents

            $WarnVar | Should -BeNullOrEmpty
            $results.ComputerName | Should -Be $env:COMPUTERNAME
            $results.Name | Should -Not -BeNullOrEmpty
        }
    }
}
