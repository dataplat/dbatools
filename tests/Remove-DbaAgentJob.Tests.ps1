#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Remove-DbaAgentJob",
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
                "KeepHistory",
                "KeepUnusedSchedule",
                "InputObject",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "Command removes jobs" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = New-DbaAgentSchedule -SqlInstance $TestConfig.InstanceSingle -Schedule dbatoolsci_daily -FrequencyType Daily -FrequencyInterval Everyday -Force
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob -Schedule dbatoolsci_daily
            $null = New-DbaAgentJobStep -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob -StepId 1 -StepName dbatoolsci_step1 -Subsystem TransactSql -Command "select 1"
            $null = Start-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            if (Get-DbaAgentSchedule -SqlInstance $TestConfig.InstanceSingle -Schedule dbatoolsci_daily) {
                Remove-DbaAgentSchedule -SqlInstance $TestConfig.InstanceSingle -Schedule dbatoolsci_daily
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should have deleted job: dbatoolsci_testjob" {
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob) | Should -BeNullOrEmpty
        }

        It "Should have deleted schedule: dbatoolsci_daily" {
            (Get-DbaAgentSchedule -SqlInstance $TestConfig.InstanceSingle -Schedule dbatoolsci_daily) | Should -BeNullOrEmpty
        }

        It "Should have deleted history: dbatoolsci_daily" {
            (Get-DbaAgentJobHistory -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob) | Should -BeNullOrEmpty
        }
    }

    Context "Command removes job but not schedule" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = New-DbaAgentSchedule -SqlInstance $TestConfig.InstanceSingle -Schedule dbatoolsci_weekly -FrequencyType Weekly -FrequencyInterval Everyday -Force
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_schedule -Schedule dbatoolsci_weekly
            $null = New-DbaAgentJobStep -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_schedule -StepId 1 -StepName dbatoolsci_step1 -Subsystem TransactSql -Command "select 1"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_schedule -KeepUnusedSchedule
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            if (Get-DbaAgentSchedule -SqlInstance $TestConfig.InstanceSingle -Schedule dbatoolsci_weekly) {
                Remove-DbaAgentSchedule -SqlInstance $TestConfig.InstanceSingle -Schedule dbatoolsci_weekly
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should have deleted job: dbatoolsci_testjob_schedule" {
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_schedule) | Should -BeNullOrEmpty
        }

        It "Should not have deleted schedule: dbatoolsci_weekly" {
            (Get-DbaAgentSchedule -SqlInstance $TestConfig.InstanceSingle -Schedule dbatoolsci_weekly) | Should -Not -BeNullOrEmpty
        }
    }

    Context "Command removes job but not history and supports piping" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $jobId = New-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_history | Select-Object -ExpandProperty JobId
            $null = New-DbaAgentJobStep -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_history -StepId 1 -StepName dbatoolsci_step1 -Subsystem TransactSql -Command "select 1"
            $null = Start-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_history
            $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $server.Query("delete from sysjobhistory where job_id = '$jobId'", "msdb")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should have deleted job: dbatoolsci_testjob_history" {
            $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_history | Remove-DbaAgentJob -KeepHistory
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_history) | Should -BeNullOrEmpty
        }

        It -Skip:$true "Should not have deleted history: dbatoolsci_testjob_history" {
            ($server.Query("select 1 from sysjobhistory where job_id = '$jobId'", "msdb")) | Should -Not -BeNullOrEmpty
        }
    }

    Context "Command validates null/empty Job parameter" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_validation
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            if (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_validation) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_validation
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should not remove jobs when -Job is null" {
            $nullVariable = $null
            $result = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $nullVariable
            $result | Should -BeNullOrEmpty
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_validation) | Should -Not -BeNullOrEmpty
        }

        It "Should not remove jobs when -Job is empty string" {
            $result = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job "" -WarningAction SilentlyContinue
            $WarnVar | Should -BeLike "*Job  doesn't exist*"
            $result | Should -BeNullOrEmpty
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_validation) | Should -Not -BeNullOrEmpty
        }

        It "Should not remove jobs when -Job is whitespace" {
            $result = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job "   "
            $result | Should -BeNullOrEmpty
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job dbatoolsci_testjob_validation) | Should -Not -BeNullOrEmpty
        }
    }

    Context "Command returns only the result object (#10870)" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $outputJobName = "dbatoolsci_testjob_output_$(Get-Random)"
            $outputJob = New-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $outputJobName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $results = $outputJob | Remove-DbaAgentJob
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $outputJobName | Remove-DbaAgentJob -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "returns one object for the removed job" {
            @($results).Count | Should -Be 1
            $results.Name | Should -Be $outputJobName
            $results.Status | Should -Be "Dropped"
        }
    }

    Context "Command removes a job whose name has characters outside the code page (#10871)" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # U+02BC (modifier letter apostrophe) becomes a plain apostrophe in a varchar literal,
            # so a job that only differs by it is created as well, to show that it is left alone.
            $unicodeSuffix = Get-Random
            $unicodeJobName = "dbatoolsci_testjob_$unicodeSuffix$([char]0x02BC)s"
            $asciiJobName = "dbatoolsci_testjob_$unicodeSuffix's"
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $unicodeJobName
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $asciiJobName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $results = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $unicodeJobName | Remove-DbaAgentJob
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $unicodeJobName, $asciiJobName | Remove-DbaAgentJob -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "reports the job as dropped" {
            @($results).Count | Should -Be 1
            $results.Name | Should -Be $unicodeJobName
            $results.Status | Should -Be "Dropped"
        }

        It "removes the job" {
            Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $unicodeJobName | Should -BeNullOrEmpty
        }

        It "does not remove the job whose name only differs by the apostrophe" {
            Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $asciiJobName | Should -Not -BeNullOrEmpty
        }
    }

    Context "The connection of the caller keeps its database (#10555)" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $contextJobName = "dbatoolsci_testjob_context"
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $contextJobName

            # sp_delete_job used to be run through the msdb database, which leaves the connection of the
            # caller there. Only a non-pooled connection shows it, because SMO reopens a pooled one at its
            # default database.
            $callerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -NonPooledConnection
            $null = Remove-DbaAgentJob -SqlInstance $callerServer -Job $contextJobName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $callerServer | Disconnect-DbaInstance
            $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $contextJobName | Remove-DbaAgentJob -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "still removes the job" {
            Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $contextJobName | Should -BeNullOrEmpty
        }

        It "leaves the connection in the database it was on" {
            $callerServer.ConnectionContext.ExecuteScalar("SELECT DB_NAME()") | Should -Be "master"
        }
    }

    Context "Command keeps history and schedule only when the switches are on" {
        BeforeDiscovery {
            $keepCases = @(
                @{ Keep = $false; ExpectedCount = 0 }
                @{ Keep = $true; ExpectedCount = 1 }
            )
        }

        BeforeEach {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $keepSuffix = Get-Random
            $keepJobName = "dbatoolsci_testjob_keep_$keepSuffix"
            $keepScheduleName = "dbatoolsci_schedule_keep_$keepSuffix"
            $null = New-DbaAgentSchedule -SqlInstance $TestConfig.InstanceSingle -Schedule $keepScheduleName -FrequencyType Daily -FrequencyInterval Everyday -Force
            $keepJobId = (New-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $keepJobName -Schedule $keepScheduleName).JobId

            # A row of its own, because the Agent writes the history of a real run some time after the run.
            $historyQuery = @"
INSERT INTO msdb.dbo.sysjobhistory
    (job_id, step_id, step_name, sql_message_id, sql_severity, run_status, run_date, run_time, run_duration, operator_id_emailed, operator_id_netsent, operator_id_paged, retries_attempted, server)
VALUES
    ('$keepJobId', 0, N'(Job outcome)', 0, 0, 1, 20260101, 0, 0, 0, 0, 0, 0, @@SERVERNAME)
"@
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $historyQuery

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterEach {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceSingle -Job $keepJobName | Remove-DbaAgentJob
            $null = Get-DbaAgentSchedule -SqlInstance $TestConfig.InstanceSingle -Schedule $keepScheduleName | Remove-DbaAgentSchedule
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "DELETE FROM msdb.dbo.sysjobhistory WHERE job_id = '$keepJobId'"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "leaves <ExpectedCount> history rows and schedules with both switches set to <Keep>" -ForEach $keepCases {
            $splatKeep = @{
                SqlInstance        = $TestConfig.InstanceSingle
                Job                = $keepJobName
                KeepHistory        = $Keep
                KeepUnusedSchedule = $Keep
            }
            $result = Remove-DbaAgentJob @splatKeep

            $result.Status | Should -Be "Dropped"
            $historyRows = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "SELECT COUNT(*) AS RowsLeft FROM msdb.dbo.sysjobhistory WHERE job_id = '$keepJobId'"
            $historyRows.RowsLeft | Should -Be $ExpectedCount
            @(Get-DbaAgentSchedule -SqlInstance $TestConfig.InstanceSingle -Schedule $keepScheduleName).Count | Should -Be $ExpectedCount
        }
    }
}