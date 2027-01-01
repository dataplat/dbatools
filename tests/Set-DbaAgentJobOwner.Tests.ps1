#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Set-DbaAgentJobOwner",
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
                "ExcludeJob",
                "InputObject",
                "Login",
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

    BeforeAll {
        $splatJobOwnerPassword = @{
            String      = "dbatools.IO!$(Get-Random)"
            AsPlainText = $true
            Force       = $true
        }
        $jobOwnerPassword = ConvertTo-SecureString @splatJobOwnerPassword
    }

    Context "When the login is given in another case on an instance that is not case sensitive" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $ciRandom = Get-Random
            $ciLogin = "dbatoolsci_JobOwner_$ciRandom"
            $ciJob = "dbatoolsci_jobowner_$ciRandom"
            $splatCiLogin = @{
                SqlInstance    = $TestConfig.InstanceSingle
                Login          = $ciLogin
                SecurePassword = $jobOwnerPassword
            }
            $null = New-DbaLogin @splatCiLogin
            $splatCiJob = @{
                SqlInstance = $TestConfig.InstanceSingle
                Job         = $ciJob
                OwnerLogin  = $ciLogin
            }
            $null = New-DbaAgentJob @splatCiJob

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $ciJob | Remove-DbaAgentJob
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $ciLogin

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "skips a job that the login owns already" {
            $splatOtherCaseLogin = @{
                SqlInstance = $TestConfig.InstanceSingle
                Job         = $ciJob
                Login       = $ciLogin.ToUpperInvariant()
            }
            $results = Set-DbaAgentJobOwner @splatOtherCaseLogin
            $WarnVar | Should -BeNullOrEmpty
            $results.Status | Should -Be "Skipped"
            $results.OwnerLoginName | Should -BeExactly $ciLogin
        }
    }

    Context "When the owner of one of the jobs cannot be set" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $failRandom = Get-Random
            $failLogin = "dbatoolsci_jobownerfail_$failRandom"
            $keptJob = "dbatoolsci_jobkept_$failRandom"
            $goneJob = "dbatoolsci_jobgone_$failRandom"
            $splatFailLogin = @{
                SqlInstance    = $TestConfig.InstanceSingle
                Login          = $failLogin
                SecurePassword = $jobOwnerPassword
            }
            $null = New-DbaLogin @splatFailLogin
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $keptJob
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $goneJob

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $keptJob, $goneJob | Remove-DbaAgentJob
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $failLogin

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "reports the job that failed as failed, after a job that worked" {
            $keptJobObject = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $keptJob
            $goneJobObject = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $goneJob
            # The second job is deleted after it was read, so that Alter fails for it.
            $splatDeleteJob = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "msdb"
                Query       = "EXECUTE dbo.sp_delete_job @job_name = N'$goneJob'"
            }
            $null = Invoke-DbaQuery @splatDeleteJob

            $splatTwoJobs = @{
                InputObject   = $keptJobObject, $goneJobObject
                Login         = $failLogin
                WarningAction = "SilentlyContinue"
            }
            $results = Set-DbaAgentJobOwner @splatTwoJobs
            @($results).Count | Should -Be 2
            ($results | Where-Object Name -eq $keptJob).Status | Should -Be "Successful"
            $goneResult = $results | Where-Object Name -eq $goneJob
            $goneResult.Status | Should -Be "Failed"
            $goneResult.Notes | Should -Not -BeNullOrEmpty
            $goneResult.OwnerLoginName | Should -Not -Be $failLogin
            ($WarnVar -join " ") | Should -BeLike "*Issue setting job owner on $goneJob*"
        }
    }

    Context "When logins differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperLogin = "dbatoolsci_JobOwnerCase_$csRandom"
            $csLowerLogin = $csUpperLogin.ToLowerInvariant()
            $csJob = "dbatoolsci_jobownercase_$csRandom"

            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            # In master, whose collation is the collation of the server, whatever the default database of the login is.
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive", "master")
            foreach ($csLogin in $csUpperLogin, $csLowerLogin) {
                $splatCsLogin = @{
                    SqlInstance    = $csServer
                    Login          = $csLogin
                    SecurePassword = $jobOwnerPassword
                }
                $null = New-DbaLogin @splatCsLogin
            }
            # The job belongs to the login in lower case.
            $splatCsJob = @{
                SqlInstance = $csServer
                Job         = $csJob
                OwnerLogin  = $csLowerLogin
            }
            $null = New-DbaAgentJob @splatCsJob

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The job first, because a login that owns a job cannot be dropped.
            $null = Get-DbaAgentJob -SqlInstance $csInstance -Job $csJob | Remove-DbaAgentJob
            foreach ($csLogin in $csUpperLogin, $csLowerLogin) {
                $null = $csServer.Query("IF SUSER_ID(N'$csLogin') IS NOT NULL DROP LOGIN [$csLogin]", "master")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs on an instance that compares names with case" {
            # On any other instance the test below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "sets the login of the name given on a job of the other login" {
            $splatExactLogin = @{
                SqlInstance = $csInstance
                Job         = $csJob
                Login       = $csUpperLogin
            }
            $results = Set-DbaAgentJobOwner @splatExactLogin
            $WarnVar | Should -BeNullOrEmpty
            $results.Status | Should -Be "Successful"
            (Get-DbaAgentJob -SqlInstance $csInstance -Job $csJob).OwnerLoginName | Should -BeExactly $csUpperLogin
        }
    }
}