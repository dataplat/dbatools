#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Set-DbaAgentJob",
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
                "Job",
                "Schedule",
                "ScheduleId",
                "NewName",
                "Enabled",
                "Disabled",
                "Description",
                "StartStepId",
                "Category",
                "OwnerLogin",
                "EventLogLevel",
                "EmailLevel",
                "NetsendLevel",
                "PageLevel",
                "EmailOperator",
                "NetsendOperator",
                "PageOperator",
                "DeleteLevel",
                "Force",
                "InputObject",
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
    BeforeDiscovery {
        # Logins whose names differ only in case exist on a case sensitive instance only. No CI environment has such an
        # instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Get-DbaLogin, and these
        # tests skip themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    Context "When the owner is given in another case on an instance that is not case sensitive" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $ciRandom = Get-Random
            $ciLogin = "dbatoolsci_SetJobOwner_$ciRandom"
            $ciJob = "dbatoolsci_setjobowner_$ciRandom"
            $splatCiLogin = @{
                SqlInstance = $TestConfig.InstanceSingle
                Login       = $ciLogin
                Password    = ("Password1234!" | ConvertTo-SecureString -AsPlainText -Force)
            }
            $null = New-DbaLogin @splatCiLogin
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $ciJob

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The job first, because a login that owns a job cannot be dropped.
            $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $ciJob | Remove-DbaAgentJob
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $ciLogin

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "sets the login under the name of the server" {
            $splatOwnerOtherCase = @{
                SqlInstance = $TestConfig.InstanceSingle
                Job         = $ciJob
                OwnerLogin  = $ciLogin.ToUpperInvariant()
            }
            $null = Set-DbaAgentJob @splatOwnerOtherCase
            $WarnVar | Should -BeNullOrEmpty
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $ciJob).OwnerLoginName | Should -BeExactly $ciLogin
        }
    }

    Context "When a login name differs only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csLogin = "dbatoolsci_SetJobCase_$csRandom"
            $csOtherCase = $csLogin.ToLowerInvariant()
            $csJob = "dbatoolsci_setjobcase_$csRandom"

            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            # In master, whose collation is the collation of the server, whatever the default database of the login is.
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive", "master")
            $splatCsLogin = @{
                SqlInstance = $csServer
                Login       = $csLogin
                Password    = ("Password1234!" | ConvertTo-SecureString -AsPlainText -Force)
            }
            $null = New-DbaLogin @splatCsLogin
            $null = New-DbaAgentJob -SqlInstance $csServer -Job $csJob
            $csOwnerBefore = (Get-DbaAgentJob -SqlInstance $csInstance -Job $csJob).OwnerLoginName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Get-DbaAgentJob -SqlInstance $csInstance -Job $csJob | Remove-DbaAgentJob
            $null = $csServer.Query("IF SUSER_ID(N'$csLogin') IS NOT NULL DROP LOGIN [$csLogin]", "master")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs on an instance that compares names with case" {
            # On any other instance the test below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "refuses a name in another case as no login of the instance" {
            $splatOwnerOtherCase = @{
                SqlInstance   = $csInstance
                Job           = $csJob
                OwnerLogin    = $csOtherCase
                WarningAction = "SilentlyContinue"
            }
            $null = Set-DbaAgentJob @splatOwnerOtherCase
            ($WarnVar -join " ") | Should -BeLike "*The given owner log in name $csOtherCase does not exist*"
            (Get-DbaAgentJob -SqlInstance $csInstance -Job $csJob).OwnerLoginName | Should -BeExactly $csOwnerBefore
        }
    }
}