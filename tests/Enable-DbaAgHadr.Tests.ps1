#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Enable-DbaAgHadr",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "SqlInstance",
                "Credential",
                "Force",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Disable HADR to ensure clean state for testing
        Disable-DbaAgHadr -SqlInstance $TestConfig.InstanceHadr -Force

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # BeforeAll disables Hadr and only a forced restart brings it back. If just the test without the restart ran,
        # the setting is changed but the running engine still has Hadr disabled, so the engine itself is asked.
        $hadrServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceHadr -NonPooledConnection
        $hadrIsRunning = $hadrServer.IsHadrEnabled
        $null = $hadrServer | Disconnect-DbaInstance
        if (-not $hadrIsRunning) {
            $null = Enable-DbaAgHadr -SqlInstance $TestConfig.InstanceHadr -Force
        }

        # The Agent test stops the Agent, so make sure it is running again whatever happened in between. Collected first,
        # because Start-DbaService with nothing piped in falls back to the local machine.
        $stoppedAgent = Get-DbaService -SqlInstance $TestConfig.InstanceHadr -Type Agent | Where-Object State -ne "Running"
        if ($stoppedAgent) {
            $null = $stoppedAgent | Start-DbaService
        }

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "When enabling HADR" {
        It "Successfully enables HADR and keeps a running Agent running" {
            # The forced restart starts the Agent again only if it was running before, so a running Agent must
            # come back running. Collected first, because Start-DbaService with nothing piped in falls back to
            # the local machine.
            $stoppedAgent = Get-DbaService -SqlInstance $TestConfig.InstanceHadr -Type Agent | Where-Object State -ne "Running"
            if ($stoppedAgent) {
                $null = $stoppedAgent | Start-DbaService
            }
            (Get-DbaService -SqlInstance $TestConfig.InstanceHadr -Type Agent).State | Should -Be "Running"
            $results = Enable-DbaAgHadr -SqlInstance $TestConfig.InstanceHadr -Force
            $results.IsHadrEnabled | Should -BeTrue
            (Get-DbaService -SqlInstance $TestConfig.InstanceHadr -Type Agent).State | Should -Be "Running"
        }

        It "Leaves a stopped Agent stopped when -Force restarts the engine" {
            # The forced restart used to start the Agent with the engine whether it had been running before or not.
            $null = Get-DbaService -SqlInstance $TestConfig.InstanceHadr -Type Agent | Stop-DbaService
            $results = Enable-DbaAgHadr -SqlInstance $TestConfig.InstanceHadr -Force
            $results.IsHadrEnabled | Should -BeTrue
            (Get-DbaService -SqlInstance $TestConfig.InstanceHadr -Type Agent).State | Should -Be "Stopped"
            $null = Get-DbaService -SqlInstance $TestConfig.InstanceHadr -Type Agent | Start-DbaService
        }

        It "Does not restart the engine with -Force:`$false" {
            # If this test runs alone, Hadr waits for a restart afterwards, which AfterAll does.
            $processIdBefore = (Get-DbaService -SqlInstance $TestConfig.InstanceHadr -Type Engine).ProcessId
            $results = Enable-DbaAgHadr -SqlInstance $TestConfig.InstanceHadr -Force:$false -WarningAction SilentlyContinue
            $WarnVar | Should -BeLike "*You must restart the SQL Server for it to take effect*"
            $results.IsHadrEnabled | Should -BeTrue
            $processIdBefore | Should -Not -BeNullOrEmpty
            (Get-DbaService -SqlInstance $TestConfig.InstanceHadr -Type Engine).ProcessId | Should -Be $processIdBefore
        }
    }
}