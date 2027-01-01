#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Set-DbaTcpPort",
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
                "Port",
                "IpAddress",
                "Force",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "When changing TCP port configuration" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Get the current port before making any changes
            $originalPortInfo = Get-DbaTcpPort -SqlInstance $TestConfig.InstanceRestart
            $originalPort = $originalPortInfo.Port
            $testPort = $originalPort + 1000
            $instance = [DbaInstance]$TestConfig.InstanceRestart

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Restore the original port configuration
            $null = Set-DbaTcpPort -SqlInstance $TestConfig.InstanceRestart -Port $originalPort -WarningAction SilentlyContinue
            $null = Restart-DbaService -ComputerName $instance.ComputerName -InstanceName $instance.InstanceName -Type Engine -Force -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should change the port" {
            $result = Set-DbaTcpPort -SqlInstance $TestConfig.InstanceRestart -Port $testPort -WarningAction SilentlyContinue
            $result.Changes | Should -Match "Changed TcpPort"
            $result.RestartNeeded | Should -Be $true
            $result.Restarted | Should -Be $false

            $null = Restart-DbaService -ComputerName $instance.ComputerName -InstanceName $instance.InstanceName -Type Engine -Force

            $setPort = (Get-DbaTcpPort -SqlInstance $TestConfig.InstanceRestart).Port
            $setPort | Should -Be $testPort
        }

        It "Should change the port back to the old value" {
            $result = Set-DbaTcpPort -SqlInstance $TestConfig.InstanceRestart -Port $originalPort -WarningAction SilentlyContinue
            $result.Changes | Should -Match "Changed TcpPort"
            $result.RestartNeeded | Should -Be $true
            $result.Restarted | Should -Be $false

            $null = Restart-DbaService -ComputerName $instance.ComputerName -InstanceName $instance.InstanceName -Type Engine -Force

            $setPort = (Get-DbaTcpPort -SqlInstance $TestConfig.InstanceRestart).Port
            $setPort | Should -Be $originalPort
        }

        It "Does not restart the engine with -Force:`$false for an IP address" {
            $originalNetConf = Get-DbaNetworkConfiguration -SqlInstance $TestConfig.InstanceRestart -OutputType Full -EnableException
            $ipAddress = ($originalNetConf.TcpIpAddresses | Where-Object { $PSItem.IpAddress -match "^\d+\." -and $PSItem.IpAddress -ne "127.0.0.1" } | Select-Object -First 1).IpAddress
            $ipAddress | Should -Not -BeNullOrEmpty
            $processIdBefore = (Get-DbaService -SqlInstance $TestConfig.InstanceRestart -Type Engine).ProcessId
            $processIdBefore | Should -Not -BeNullOrEmpty

            try {
                $splatIpPort = @{
                    SqlInstance   = $TestConfig.InstanceRestart
                    IpAddress     = $ipAddress
                    Port          = $originalPort
                    Force         = $false
                    WarningAction = "SilentlyContinue"
                }
                $result = Set-DbaTcpPort @splatIpPort
                $result.RestartNeeded | Should -Be $true
                (Get-DbaService -SqlInstance $TestConfig.InstanceRestart -Type Engine).ProcessId | Should -Be $processIdBefore
            } finally {
                $null = $originalNetConf | Set-DbaNetworkConfiguration -EnableException -WarningAction SilentlyContinue
            }
        }
    }
}