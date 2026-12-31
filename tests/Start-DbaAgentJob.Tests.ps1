#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Start-DbaAgentJob",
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
                "StepName",
                "ExcludeJob",
                "InputObject",
                "AllJobs",
                "Wait",
                "Parallel",
                "WaitPeriod",
                "SleepPeriod",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # Jobs whose names differ only in case exist on a case sensitive instance only. No CI environment has such an
        # instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Get-DbaDatabase, and these
        # tests skip themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)

        $deleteCases = @(
            @{ Mode = "Wait"; Parallel = $false }
            @{ Mode = "Wait and Parallel"; Parallel = $true }
        )
    }

    BeforeAll {
        # The runspace imports the manifest: an import of the psm1 without a command line skips the type data.
        $commandRunspace = [runspacefactory]::CreateRunspace()
        $commandRunspace.Open()
        $importShell = [powershell]::Create()
        $importShell.Runspace = $commandRunspace
        $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Where-Object ModuleType -eq "Script").ModuleBase -ChildPath "$ModuleName.psd1"
        $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
        $importShell.Dispose()

        # Runs the command in a runspace of its own for up to one minute. So a wait without an end fails the test instead of
        # blocking the whole run, and an error does not end the command, as it does inside the try that Pester puts around a
        # test.
        function Invoke-CommandInRunspace {
            param([hashtable]$Parameters, [object[]]$PipedJob)
            $commandShell = [powershell]::Create()
            $commandShell.Runspace = $commandRunspace
            try {
                if ($PipedJob) {
                    $pipeline = {
                        param($PipedJob, $CommandName, $Parameters)
                        $PipedJob | & $CommandName @Parameters
                    }
                    $null = $commandShell.AddScript($pipeline).AddArgument($PipedJob).AddArgument($CommandName).AddArgument($Parameters)
                } else {
                    $null = $commandShell.AddCommand($CommandName).AddParameters($Parameters)
                }
                $commandAsync = $commandShell.BeginInvoke()
                $hasEnded = $commandAsync.AsyncWaitHandle.WaitOne(60000)
                $output = @()
                if ($hasEnded) {
                    $output = @($commandShell.EndInvoke($commandAsync))
                } else {
                    $commandShell.Stop()
                }
                [PSCustomObject]@{
                    HasEnded = $hasEnded
                    Output   = $output
                    Errors   = @($commandShell.Streams.Error)
                    Warnings = @($commandShell.Streams.Warning)
                }
            } finally {
                $commandShell.Dispose()
            }
        }
    }

    AfterAll {
        $commandRunspace.Dispose()
    }

    Context "Start a job" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $jobNames = "dbatoolsci_job_$(Get-Random)", "dbatoolsci_job_$(Get-Random)", "dbatoolsci_job_$(Get-Random)"
            $jobName1, $jobName2, $jobName3 = $jobNames
            foreach ($jobName in $jobNames) {
                $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 -Job $jobName
                $null = New-DbaAgentJobStep -SqlInstance $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 -Job $jobName -StepName "step1_$(Get-Random)" -Subsystem TransactSql -Command "WAITFOR DELAY '00:05:00'"
                $null = New-DbaAgentJobStep -SqlInstance $TestConfig.InstanceMulti1 -Job $jobName -StepName "step2" -StepId 2 -Subsystem TransactSql -Command "WAITFOR DELAY '00:00:01'"
                $null = New-DbaAgentJobStep -SqlInstance $TestConfig.InstanceMulti1 -Job $jobName -StepName "step3" -StepId 3 -Subsystem TransactSql -Command "SELECT 1"
            }

            $startJobResults = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $jobName1 | Start-DbaAgentJob

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }
        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 -Job $jobNames

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "returns a CurrentRunStatus of not Idle and supports pipe" {
            $startJobResults.CurrentRunStatus -ne "Idle" | Should -Be $true
        }

        It "returns a CurrentRunStatus of not null and supports pipe" {
            $startJobResults.CurrentRunStatus -ne $null | Should -Be $true
        }

        It "does not run all jobs" {
            $null = Start-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -WarningAction SilentlyContinue -WarningVariable warn
            $warn -match "use one of the job" | Should -Be $true
        }

        It "returns on multiple server inputs" {
            $multiServerResults = Start-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 -Job $jobName2
            ($multiServerResults.SqlInstance).Count | Should -Be 2
        }

        It "starts job at specified step" {
            $null = Start-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $jobName3 -StepName "step3"
            $stepResults = Get-DbaAgentJobHistory -SqlInstance $TestConfig.InstanceMulti1 -Job $jobName3
            ($stepResults.SqlInstance).Count | Should -Be 2
        }

        It "do not start job if the step does not exist" {
            $nonExistentStepResults = Start-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $jobName3 -StepName "stepdoesnoteexist"
            ($nonExistentStepResults.SqlInstance).Count | Should -Be 0
        }
    }

    Context "When the jobs to start are selected by name" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Every job writes its name to a table when it runs, so the tests see which jobs ran and how often.
            $selectRandom = Get-Random
            $selectTable = "tempdb.dbo.dbatoolsci_startjob_$selectRandom"
            $selectServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1
            $null = $selectServer.Query("CREATE TABLE $selectTable (Id INT IDENTITY, JobName SYSNAME)")
            $selectTableCreated = $true

            $firstJob = "dbatoolsci_StartFirst_$selectRandom"
            $secondJob = "dbatoolsci_StartSecond_$selectRandom"
            $excludedJob = "dbatoolsci_StartExcluded_$selectRandom"
            $selectJobs = $firstJob, $secondJob, $excludedJob
            # No other job of the instance has a step with this name.
            $selectStep = "RunStep_$selectRandom"
            $selectSteps = @{
                $firstJob    = $selectStep
                $secondJob   = "OtherStep"
                $excludedJob = $selectStep
            }
            # A job without a step cannot start.
            $brokenJob = "dbatoolsci_StartBroken_$selectRandom"
            # The cleanup removes the jobs by these ids, so it finds exactly the jobs that were created.
            $selectIds = @()
            $selectIds += (New-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $brokenJob).JobID
            foreach ($selectJob in $selectJobs) {
                $selectIds += (New-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $selectJob).JobID
                $splatSelectStep = @{
                    SqlInstance = $TestConfig.InstanceMulti1
                    Job         = $selectJob
                    StepName    = $selectSteps[$selectJob]
                    Subsystem   = "TransactSql"
                    Command     = "INSERT INTO $selectTable (JobName) VALUES (N'$selectJob')"
                }
                $null = New-DbaAgentJobStep @splatSelectStep
            }
            # The second instance has two of the jobs as well.
            foreach ($selectJob in $firstJob, $secondJob) {
                $selectIds += (New-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $selectJob).JobID
                $splatOtherStep = @{
                    SqlInstance = $TestConfig.InstanceMulti2
                    Job         = $selectJob
                    StepName    = "RunStep"
                    Subsystem   = "TransactSql"
                    Command     = "SELECT 1"
                }
                $null = New-DbaAgentJobStep @splatOtherStep
            }

            $splatWait = @{
                Wait       = $true
                WaitPeriod = 1
            }
            $splatStartWait = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Wait        = $true
                WaitPeriod  = 1
            }

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        BeforeEach {
            $null = $selectServer.Query("TRUNCATE TABLE $selectTable")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 | Where-Object JobID -in $selectIds | Remove-DbaAgentJob
            if ($selectTableCreated) {
                $null = $selectServer.Query("DROP TABLE $selectTable")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "does not start an excluded job and starts every other job once" {
            $results = Start-DbaAgentJob -Job $selectJobs -ExcludeJob $excludedJob @splatStartWait
            $ranJobs = $selectServer.Query("SELECT JobName FROM $selectTable ORDER BY JobName").JobName

            $ranJobs | Should -Be @($firstJob, $secondJob)
            @($results).Count | Should -Be 2
            $results.Name | Sort-Object | Should -Be @($firstJob, $secondJob)
            $WarnVar | Should -BeNullOrEmpty
        }

        It "does not start an excluded job with AllJobs" {
            # Only the jobs of this test have a step with this name, so no other job of the instance can start.
            $splatAllJobs = @{
                AllJobs    = $true
                ExcludeJob = $excludedJob
                StepName   = $selectStep
            }
            $results = Start-DbaAgentJob @splatAllJobs @splatStartWait
            $ranJobs = $selectServer.Query("SELECT JobName FROM $selectTable ORDER BY JobName").JobName

            $ranJobs | Should -Be $firstJob
            @($results).Count | Should -Be 1
            $results.Name | Should -Be $firstJob
        }

        It "does not start an excluded job that is piped in" {
            $results = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $selectJobs | Start-DbaAgentJob -ExcludeJob $excludedJob @splatWait
            $ranJobs = $selectServer.Query("SELECT JobName FROM $selectTable ORDER BY JobName").JobName

            $ranJobs | Should -Be @($firstJob, $secondJob)
            @($results).Count | Should -Be 2
        }

        It "starts only the named jobs of those that are piped in" {
            $results = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $selectJobs | Start-DbaAgentJob -Job $firstJob @splatWait
            $ranJobs = $selectServer.Query("SELECT JobName FROM $selectTable ORDER BY JobName").JobName

            $ranJobs | Should -Be $firstJob
            @($results).Count | Should -Be 1
            $results.Name | Should -Be $firstJob
        }

        It "starts none of the piped jobs when Job is empty" {
            $emptyJob = $null
            $results = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $selectJobs | Start-DbaAgentJob -Job $emptyJob @splatWait

            @($results).Count | Should -Be 0
            $selectServer.Query("SELECT COUNT(*) AS Runs FROM $selectTable").Runs | Should -Be 0
        }

        It "does not return a job that could not start" {
            $splatBroken = @{
                Job = $brokenJob, $firstJob
            }
            if ($TestConfig.SqlCred) {
                $splatBroken.SqlCredential = $TestConfig.SqlCred
            }
            $brokenRun = Invoke-CommandInRunspace -Parameters ($splatBroken + $splatStartWait)

            $brokenRun.HasEnded | Should -BeTrue
            "$($brokenRun.Errors)" | Should -BeLike "*Start failed for Job*$brokenJob*"
            $brokenRun.Output.Count | Should -Be 1
            $brokenRun.Output.Name | Should -Be $firstJob
        }

        It "finds the names of jobs and steps in another case on an instance that is not case sensitive" {
            $splatOtherCase = @{
                Job        = $firstJob.ToUpperInvariant(), $excludedJob
                ExcludeJob = $excludedJob.ToUpperInvariant()
                StepName   = $selectStep.ToUpperInvariant()
            }
            $results = Start-DbaAgentJob @splatOtherCase @splatStartWait
            $ranJobs = $selectServer.Query("SELECT JobName FROM $selectTable ORDER BY JobName").JobName

            $ranJobs | Should -Be $firstJob
            @($results).Count | Should -Be 1
            $results.Name | Should -BeExactly $firstJob
        }

        It "returns only the started jobs with Parallel" {
            # The second job is selected, but it does not have the step, so it is not started either.
            $splatParallel = @{
                Job        = $selectJobs
                ExcludeJob = $excludedJob
                StepName   = $selectStep
                Parallel   = $true
            }
            $results = Start-DbaAgentJob @splatParallel @splatStartWait
            $ranJobs = $selectServer.Query("SELECT JobName FROM $selectTable ORDER BY JobName").JobName

            $ranJobs | Should -Be $firstJob
            @($results).Count | Should -Be 1
            $results.Name | Should -Be $firstJob
        }

        It "returns only the started jobs of several instances with Parallel" {
            $pipedJobs = @(
                Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $firstJob
                Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $secondJob
            )
            $results = $pipedJobs | Start-DbaAgentJob -Parallel @splatWait

            $pipedJobs.Count | Should -Be 2
            $expectedJobs = $pipedJobs | ForEach-Object { "$($PSItem.SqlInstance) $($PSItem.JobID)" } | Sort-Object
            $returnedJobs = $results | ForEach-Object { "$($PSItem.SqlInstance) $($PSItem.JobID)" } | Sort-Object
            $returnedJobs | Should -Be $expectedJobs
        }

        It "returns nothing and no error with Parallel when every job is excluded" {
            $splatNothing = @{
                Job           = $excludedJob
                ExcludeJob    = $excludedJob
                Parallel      = $true
                ErrorAction   = "SilentlyContinue"
                ErrorVariable = "startErrors"
            }
            $results = Start-DbaAgentJob @splatNothing @splatStartWait

            @($results).Count | Should -Be 0
            $startErrors | Should -BeNullOrEmpty
            $selectServer.Query("SELECT COUNT(*) AS Runs FROM $selectTable").Runs | Should -Be 0
        }
    }

    Context "When the command waits for the jobs" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $waitRandom = Get-Random
            $waitTable = "tempdb.dbo.dbatoolsci_waitjob_$waitRandom"
            $waitServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1
            $null = $waitServer.Query("CREATE TABLE $waitTable (Id INT IDENTITY, Moment SYSNAME)")
            $waitTableCreated = $true

            # Two jobs that end once both of them have started. When the second one does not come, the first one ends after 30 seconds.
            $longJobs = "dbatoolsci_WaitLong1_$waitRandom", "dbatoolsci_WaitLong2_$waitRandom"
            # A job whose step fails and is tried again after one minute, and a job that sees this in the history and stops the
            # job five seconds later, before the minute is over. Without the retry it stops nothing.
            $retryJob = "dbatoolsci_WaitRetry_$waitRandom"
            $stopJob = "dbatoolsci_WaitStop_$waitRandom"
            # A job that refuses the login of the command for six seconds while the command waits for it.
            $refuseJob = "dbatoolsci_WaitRefuse_$waitRandom"
            $refuseLogin = "dbatoolsci_WaitLogin_$waitRandom"
            # A job that renames itself while the command waits for it, and one that changes its category.
            $renameJob = "dbatoolsci_WaitRename_$waitRandom"
            $renamedJob = "dbatoolsci_WaitRenamed_$waitRandom"
            $categoryJob = "dbatoolsci_WaitCategory_$waitRandom"
            # A job that is deleted while it runs, although it is not set to delete itself when it is done.
            $dropJob = "dbatoolsci_WaitDrop_$waitRandom"
            # A job that refuses the login of the command for good, and one that must not be started after that.
            $lostJob = "dbatoolsci_WaitLost1_$waitRandom"
            $nextJob = "dbatoolsci_WaitLost2_$waitRandom"
            # A job that is done at once and takes one minute when it runs again, and a job that starts it again.
            $againJob = "dbatoolsci_WaitAgain1_$waitRandom"
            $restartJob = "dbatoolsci_WaitAgain2_$waitRandom"
            # A job that is done at once, and a job that renames it after that.
            $doneJob = "dbatoolsci_WaitDone1_$waitRandom"
            $renamerJob = "dbatoolsci_WaitDone2_$waitRandom"
            # A job that is done at once and takes one minute when the test starts it again.
            $fastJob = "dbatoolsci_WaitFast_$waitRandom"
            # A job that takes another name while it runs, and creates and starts a new job with its old name.
            $replaceJob = "dbatoolsci_WaitReplace_$waitRandom"
            $waitJobs = $longJobs + $retryJob + $stopJob + $refuseJob + $renameJob + $categoryJob + $dropJob + $againJob + $restartJob + $doneJob + $renamerJob + $fastJob + $replaceJob + $lostJob + $nextJob
            # The cleanup removes the jobs by these ids, so it finds exactly the jobs that were created, also the renamed one.
            $waitIds = @()
            foreach ($waitJob in $waitJobs) {
                $waitIds += (New-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $waitJob).JobID
            }
            $longCommand = @"
INSERT INTO $waitTable (Moment) VALUES (N'start');
DECLARE @tries INT = 0;
WHILE @tries < 60 AND (SELECT COUNT(*) FROM $waitTable WHERE Moment = N'start') < 2
BEGIN
    WAITFOR DELAY '00:00:00.500';
    SET @tries += 1;
END;
INSERT INTO $waitTable (Moment) VALUES (N'end');
"@
            foreach ($longJob in $longJobs) {
                $splatLongStep = @{
                    SqlInstance = $TestConfig.InstanceMulti1
                    Job         = $longJob
                    StepName    = "RunStep"
                    Subsystem   = "TransactSql"
                    Command     = $longCommand
                }
                $null = New-DbaAgentJobStep @splatLongStep
            }
            $splatRetryStep = @{
                SqlInstance   = $TestConfig.InstanceMulti1
                Job           = $retryJob
                StepName      = "RunStep"
                Subsystem     = "TransactSql"
                Command       = "RAISERROR(N'dbatoolsci', 16, 1)"
                RetryAttempts = 1
                RetryInterval = 1
            }
            $null = New-DbaAgentJobStep @splatRetryStep
            $stopCommand = @"
DECLARE @tries INT = 0;
WHILE @tries < 60 AND NOT EXISTS (SELECT 1 FROM msdb.dbo.sysjobhistory AS h INNER JOIN msdb.dbo.sysjobs AS j ON j.job_id = h.job_id WHERE j.name = N'$retryJob' AND h.run_status = 2)
BEGIN
    WAITFOR DELAY '00:00:00.500';
    SET @tries += 1;
END;
IF @tries < 60
BEGIN
    WAITFOR DELAY '00:00:05';
    EXEC msdb.dbo.sp_stop_job @job_name = N'$retryJob';
END;
"@
            $splatStopStep = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $stopJob
                StepName    = "RunStep"
                Subsystem   = "TransactSql"
                Command     = $stopCommand
            }
            $null = New-DbaAgentJobStep @splatStopStep

            $splatRefusePassword = @{
                String      = "dbatools.IO!$([guid]::NewGuid())"
                AsPlainText = $true
                Force       = $true
            }
            $refusePassword = ConvertTo-SecureString @splatRefusePassword
            $splatRefuseLogin = @{
                SqlInstance    = $TestConfig.InstanceMulti1
                Login          = $refuseLogin
                SecurePassword = $refusePassword
            }
            $createdLogin = New-DbaLogin @splatRefuseLogin
            $waitServer.Roles["sysadmin"].AddMember($refuseLogin)
            $refuseCredential = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList $refuseLogin, $refusePassword
            $lostCommand = @"
WAITFOR DELAY '00:00:04';
ALTER LOGIN [$refuseLogin] DISABLE;
DECLARE @kill NVARCHAR(MAX) = N'';
SELECT @kill += N'KILL ' + CAST(session_id AS NVARCHAR(10)) + N';' FROM sys.dm_exec_sessions WHERE login_name = N'$refuseLogin';
EXEC (@kill);
WAITFOR DELAY '00:01:00';
"@
            $splatLostStep = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $lostJob
                StepName    = "RunStep"
                Subsystem   = "TransactSql"
                Command     = $lostCommand
            }
            $null = New-DbaAgentJobStep @splatLostStep
            $splatNextStep = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $nextJob
                StepName    = "RunStep"
                Subsystem   = "TransactSql"
                Command     = "INSERT INTO $waitTable (Moment) VALUES (N'next')"
            }
            $null = New-DbaAgentJobStep @splatNextStep
            $refuseCommand = @"
WAITFOR DELAY '00:00:04';
ALTER LOGIN [$refuseLogin] DISABLE;
DECLARE @kill NVARCHAR(MAX) = N'';
SELECT @kill += N'KILL ' + CAST(session_id AS NVARCHAR(10)) + N';' FROM sys.dm_exec_sessions WHERE login_name = N'$refuseLogin';
EXEC (@kill);
WAITFOR DELAY '00:00:06';
ALTER LOGIN [$refuseLogin] ENABLE;
WAITFOR DELAY '00:00:03';
"@
            $splatRefuseStep = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $refuseJob
                StepName    = "RunStep"
                Subsystem   = "TransactSql"
                Command     = $refuseCommand
            }
            $null = New-DbaAgentJobStep @splatRefuseStep

            $splatRenameStep = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $renameJob
                StepName    = "RunStep"
                Subsystem   = "TransactSql"
                Command     = "WAITFOR DELAY '00:00:03'; EXEC msdb.dbo.sp_update_job @job_name = N'$renameJob', @new_name = N'$renamedJob'; WAITFOR DELAY '00:00:03'"
            }
            $null = New-DbaAgentJobStep @splatRenameStep
            # Every run changes the category, so two tests can use the job.
            $categoryCommand = @"
WAITFOR DELAY '00:00:03';
DECLARE @category SYSNAME = N'Database Maintenance';
IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs AS j INNER JOIN msdb.dbo.syscategories AS c ON c.category_id = j.category_id WHERE j.name = N'$categoryJob' AND c.name = @category)
    SET @category = N'[Uncategorized (Local)]';
EXEC msdb.dbo.sp_update_job @job_name = N'$categoryJob', @category_name = @category;
WAITFOR DELAY '00:00:02';
"@
            $splatCategoryStep = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $categoryJob
                StepName    = "RunStep"
                Subsystem   = "TransactSql"
                Command     = $categoryCommand
            }
            $null = New-DbaAgentJobStep @splatCategoryStep
            $splatDropStep = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $dropJob
                StepName    = "RunStep"
                Subsystem   = "TransactSql"
                Command     = "WAITFOR DELAY '00:00:03'; EXEC msdb.dbo.sp_delete_job @job_name = N'$dropJob'"
            }
            $null = New-DbaAgentJobStep @splatDropStep
            $splatAgainStep = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $againJob
                StepName    = "RunStep"
                Subsystem   = "TransactSql"
                Command     = "IF EXISTS (SELECT 1 FROM $waitTable WHERE Moment = N'again') WAITFOR DELAY '00:01:00'; INSERT INTO $waitTable (Moment) VALUES (N'again')"
            }
            $null = New-DbaAgentJobStep @splatAgainStep
            $splatRestartStep = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $restartJob
                StepName    = "RunStep"
                Subsystem   = "TransactSql"
                Command     = "WAITFOR DELAY '00:00:05'; EXEC msdb.dbo.sp_start_job @job_name = N'$againJob'; WAITFOR DELAY '00:00:03'"
            }
            $null = New-DbaAgentJobStep @splatRestartStep
            $splatDoneStep = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $doneJob
                StepName    = "RunStep"
                Subsystem   = "TransactSql"
                Command     = "SELECT 1"
            }
            $null = New-DbaAgentJobStep @splatDoneStep
            $splatRenamerStep = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $renamerJob
                StepName    = "RunStep"
                Subsystem   = "TransactSql"
                Command     = "WAITFOR DELAY '00:00:05'; EXEC msdb.dbo.sp_update_job @job_name = N'$doneJob', @new_name = N'$($doneJob)_new'; WAITFOR DELAY '00:00:02'"
            }
            $null = New-DbaAgentJobStep @splatRenamerStep
            $splatFastStep = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $fastJob
                StepName    = "RunStep"
                Subsystem   = "TransactSql"
                Command     = "IF EXISTS (SELECT 1 FROM $waitTable WHERE Moment = N'fast') WAITFOR DELAY '00:01:00'; INSERT INTO $waitTable (Moment) VALUES (N'fast')"
            }
            $null = New-DbaAgentJobStep @splatFastStep
            $replaceCommand = @"
DECLARE @id UNIQUEIDENTIFIER;
EXEC msdb.dbo.sp_update_job @job_name = N'$replaceJob', @new_name = N'$($replaceJob)_old';
EXEC msdb.dbo.sp_add_job @job_name = N'$replaceJob', @job_id = @id OUTPUT;
INSERT INTO $waitTable (Moment) VALUES (N'id ' + CAST(@id AS NVARCHAR(36)));
EXEC msdb.dbo.sp_add_jobstep @job_id = @id, @step_name = N'RunStep', @subsystem = N'TSQL', @command = N'WAITFOR DELAY ''00:01:00''';
EXEC msdb.dbo.sp_add_jobserver @job_id = @id;
EXEC msdb.dbo.sp_start_job @job_id = @id;
"@
            $splatReplaceStep = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $replaceJob
                StepName    = "RunStep"
                Subsystem   = "TransactSql"
                Command     = $replaceCommand
            }
            $null = New-DbaAgentJobStep @splatReplaceStep

            $splatParallelWait = @{
                Wait       = $true
                Parallel   = $true
                WaitPeriod = 1
            }

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The login is a sysadmin, so it goes first. Only a login that the setup created is removed.
            try {
                if ($createdLogin) {
                    $null = $createdLogin | Remove-DbaLogin -Force
                }
            } finally {
                if ($waitTableCreated) {
                    # The job that a job of these tests created has left its id in the table.
                    $createdIds = $waitServer.Query("SELECT CAST(SUBSTRING(Moment, 4, 36) AS UNIQUEIDENTIFIER) AS JobId FROM $waitTable WHERE Moment LIKE N'id %'")
                    foreach ($createdId in $createdIds) {
                        $waitIds += $createdId.JobId
                    }
                }
                $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 | Where-Object JobID -in $waitIds | Remove-DbaAgentJob
                if ($waitTableCreated) {
                    $null = $waitServer.Query("DROP TABLE $waitTable")
                }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "starts all the piped jobs before it waits for them with Parallel" {
            $results = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $longJobs | Start-DbaAgentJob @splatParallelWait
            $moments = $waitServer.Query("SELECT Moment FROM $waitTable ORDER BY Id").Moment

            $moments | Should -Be @("start", "start", "end", "end")
            @($results).Count | Should -Be 2
            $results.CurrentRunStatus | Should -Be @("Idle", "Idle")
        }

        It "waits with Parallel for a job that is between two retries" {
            $null = Start-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $stopJob
            $results = Start-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $retryJob @splatParallelWait

            @($results).Count | Should -Be 1
            $results.CurrentRunStatus | Should -Be "Idle"
            # The other job stops this one only while it waits for the retry, so the command waited until then.
            # Without the retry the outcome would be Failed.
            $results.LastRunOutcome | Should -Be "Cancelled"
        }

        It "waits for a job whose category changes and returns it" {
            $splatCategoryStart = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $categoryJob
                Wait        = $true
                WaitPeriod  = 1
            }
            $results = Start-DbaAgentJob @splatCategoryStart

            @($results).Count | Should -Be 1
            $results.Name | Should -Be $categoryJob
            $results.Category | Should -Be "Database Maintenance"
            $results.CurrentRunStatus | Should -Be "Idle"
        }

        It "waits with Parallel for jobs whose name or category changes and returns them" {
            $changeIds = (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $renameJob, $categoryJob).JobID
            $splatRenameStart = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $renameJob, $categoryJob
            }
            if ($TestConfig.SqlCred) {
                $splatRenameStart.SqlCredential = $TestConfig.SqlCred
            }
            $renameRun = Invoke-CommandInRunspace -Parameters ($splatRenameStart + $splatParallelWait)

            $renameRun.HasEnded | Should -BeTrue
            $renameRun.Errors | Should -BeNullOrEmpty
            $renameRun.Output.Count | Should -Be 2
            $renameRun.Output.JobID | Sort-Object | Should -Be ($changeIds | Sort-Object)
            $renameRun.Output.Name | Sort-Object | Should -Be @($categoryJob, $renamedJob)
            $renameRun.Output.CurrentRunStatus | Should -Be @("Idle", "Idle")
        }

        It "does not wait with Parallel for a job that is started again after it was done" {
            $splatAgainStart = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $againJob, $restartJob
            }
            if ($TestConfig.SqlCred) {
                $splatAgainStart.SqlCredential = $TestConfig.SqlCred
            }
            $againRun = Invoke-CommandInRunspace -Parameters ($splatAgainStart + $splatParallelWait)
            $againStatus = (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $againJob).CurrentRunStatus

            $againRun.HasEnded | Should -BeTrue
            $againRun.Output.Count | Should -Be 2
            # The second run is still going on, so the command did not wait for it.
            $againStatus | Should -Be "Executing"
        }

        It "returns a job that is renamed after it was done with Parallel" {
            $splatDoneJobs = @{
                SqlInstance     = $TestConfig.InstanceMulti1
                Job             = $doneJob, $renamerJob
                EnableException = $true
            }
            $doneIds = (Get-DbaAgentJob @splatDoneJobs).JobID
            $results = Start-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $doneJob, $renamerJob @splatParallelWait
            $renamed = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job "$($doneJob)_new"

            @($renamed).Count | Should -Be 1
            @($results).Count | Should -Be 2
            $results.JobID | Sort-Object | Should -Be ($doneIds | Sort-Object)
        }

        It "does not wait with Parallel for a new run that begins before the last job is piped in" {
            $splatPipedJobs = @{
                SqlInstance     = $TestConfig.InstanceMulti1
                Job             = $fastJob, $longJobs[0]
                EnableException = $true
            }
            $pipedJobs = @(Get-DbaAgentJob @splatPipedJobs | Sort-Object -Property Name)
            # The command reads the status two seconds after the start, when the first job is done.
            $results = & {
                $pipedJobs[0]
                $null = $waitServer.Query("EXEC msdb.dbo.sp_start_job @job_name = N'$fastJob'")
                Start-Sleep -Seconds 2
                $pipedJobs[1]
            } | Start-DbaAgentJob -SleepPeriod 2000 @splatParallelWait
            $fastStatus = (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $fastJob).CurrentRunStatus

            $pipedJobs.Name | Should -Be @($fastJob, $longJobs[0])
            @($results).Count | Should -Be 2
            # The second run is still going on, so the command did not wait for it.
            $fastStatus | Should -Be "Executing"
        }

        It "does not return a new job that has taken the name of the started one" {
            $replaceId = (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $replaceJob).JobID
            # The new job runs already when the command reads the status for the first time.
            $splatReplaceStart = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $replaceJob
                SleepPeriod = 4000
            }
            $results = Start-DbaAgentJob @splatReplaceStart
            $newJob = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $replaceJob

            @($newJob).Count | Should -Be 1
            $newJob.JobID | Should -Not -Be $replaceId
            $newJob.CurrentRunStatus | Should -Be "Executing"
            @($results | Where-Object JobID -eq $newJob.JobID).Count | Should -Be 0
        }

        It "starts no other job when a job is deleted while the command waits for it" {
            $splatDropStart = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $dropJob, $nextJob
                Wait        = $true
                WaitPeriod  = 1
            }
            if ($TestConfig.SqlCred) {
                $splatDropStart.SqlCredential = $TestConfig.SqlCred
            }
            $dropRun = Invoke-CommandInRunspace -Parameters $splatDropStart

            $dropRun.HasEnded | Should -BeTrue
            "$($dropRun.Warnings)" | Should -BeLike "*The wait for job $dropJob*ended early*does not show the job any more*"
            $dropRun.Output.Count | Should -Be 0
            $waitServer.Query("SELECT COUNT(*) AS Runs FROM $waitTable WHERE Moment = N'next'").Runs | Should -Be 0
        }

        It "waits with Parallel until the end when the server refuses the command for a while" {
            # This takes longer than the job, because the connection pool does not try again at once after a failed login.
            $splatRefuseStart = @{
                SqlInstance   = $TestConfig.InstanceMulti1
                SqlCredential = $refuseCredential
                Job           = $refuseJob
            }
            $refuseRun = Invoke-CommandInRunspace -Parameters ($splatRefuseStart + $splatParallelWait)

            $refuseRun.HasEnded | Should -BeTrue
            "$($refuseRun.Warnings)" | Should -BeLike "*Could not read the status of job $refuseJob*"
            $refuseRun.Errors | Should -BeNullOrEmpty
            $refuseRun.Output.Count | Should -Be 1
            $refuseRun.Output.CurrentRunStatus | Should -Be "Idle"
            $refuseRun.Output.LastRunOutcome | Should -Be "Succeeded"
        }

        # This is the last test with this login, because the login stays disabled.
        It "gives up and starts no other job when the server refuses the command for good" {
            # The next job comes over a connection that still works, so only the command itself can keep it from starting.
            $splatLostJob = @{
                SqlInstance     = $TestConfig.InstanceMulti1
                SqlCredential   = $refuseCredential
                Job             = $lostJob
                EnableException = $true
            }
            $lostJobs = @(
                Get-DbaAgentJob @splatLostJob
                Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $nextJob
            )
            # Without a pause between the calls, the limit of failed calls is reached at once.
            $splatLostStart = @{
                Wait       = $true
                WaitPeriod = 0
            }
            $lostRun = Invoke-CommandInRunspace -Parameters $splatLostStart -PipedJob $lostJobs

            $lostJobs.Count | Should -Be 2
            $lostRun.HasEnded | Should -BeTrue
            "$($lostRun.Warnings)" | Should -BeLike "*The wait for job $lostJob*ended early*does not answer any more*"
            $lostRun.Output.Count | Should -Be 0
            $waitServer.Query("SELECT COUNT(*) AS Runs FROM $waitTable WHERE Moment = N'next'").Runs | Should -Be 0
        }
    }

    Context "When jobs delete themselves with <Mode>" -ForEach $deleteCases {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The second job runs longer, so with Parallel the first one is gone while the command still waits.
            $deleteRandom = Get-Random
            $deleteJobs = "dbatoolsci_WaitDelete1_$deleteRandom", "dbatoolsci_WaitDelete2_$deleteRandom"
            $deleteCommands = @{
                $deleteJobs[0] = "WAITFOR DELAY '00:00:01'"
                $deleteJobs[1] = "WAITFOR DELAY '00:00:06'"
            }
            $deleteIds = @()
            foreach ($deleteJob in $deleteJobs) {
                $splatDeleteJob = @{
                    SqlInstance = $TestConfig.InstanceMulti1
                    Job         = $deleteJob
                    DeleteLevel = "OnSuccess"
                }
                $deleteIds += (New-DbaAgentJob @splatDeleteJob).JobID
                $splatDeleteStep = @{
                    SqlInstance = $TestConfig.InstanceMulti1
                    Job         = $deleteJob
                    StepName    = "RunStep"
                    Subsystem   = "TransactSql"
                    Command     = $deleteCommands[$deleteJob]
                }
                $null = New-DbaAgentJobStep @splatDeleteStep
            }

            $splatDeleteStart = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Job         = $deleteJobs
                Wait        = $true
                Parallel    = $Parallel
                WaitPeriod  = 1
            }
            if ($TestConfig.SqlCred) {
                $splatDeleteStart.SqlCredential = $TestConfig.SqlCred
            }
            $deleteRun = Invoke-CommandInRunspace -Parameters $splatDeleteStart
            $jobsLeft = @(Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 -Job $deleteJobs)

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The jobs are still there when they did not run.
            $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti1 | Where-Object JobID -in $deleteIds | Remove-DbaAgentJob

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "waits until both jobs are gone and no longer" {
            $deleteRun.HasEnded | Should -BeTrue
            $jobsLeft.Count | Should -Be 0
        }

        It "returns nothing and no error" {
            $deleteRun.Errors | Should -BeNullOrEmpty
            $deleteRun.Output.Count | Should -Be 0
        }
    }

    Context "When jobs differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csTable = "tempdb.dbo.dbatoolsci_startjob_$csRandom"
            $csUpperJob = "dbatoolsci_CaseOps_$csRandom"
            $csLowerJob = $csUpperJob.ToLowerInvariant()
            $csJobs = $csUpperJob, $csLowerJob
            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            # The names of the jobs are stored in msdb and compared with its collation.
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive", "msdb")
            $null = $csServer.Query("CREATE TABLE $csTable (Id INT IDENTITY, JobName SYSNAME)")
            $csTableCreated = $true

            # New-DbaAgentJob refuses the second name, because it does not look at the case, so the jobs are created in T-SQL.
            $csIds = @()
            foreach ($csJob in $csJobs) {
                $csJobQuery = @"
DECLARE @id UNIQUEIDENTIFIER;
EXEC msdb.dbo.sp_add_job @job_name = N'$csJob', @job_id = @id OUTPUT;
SELECT @id AS JobId;
"@
                $csId = $csServer.Query($csJobQuery).JobId
                $csIds += $csId
                $csStepQuery = @"
EXEC msdb.dbo.sp_add_jobstep @job_id = '$csId', @step_name = N'RunStep', @subsystem = N'TSQL', @command = N'INSERT INTO $csTable (JobName) VALUES (N''$csJob'')';
EXEC msdb.dbo.sp_add_jobserver @job_id = '$csId';
"@
                $null = $csServer.Query($csStepQuery)
            }

            # A job that gives itself a name with an accent. The lab instance does not look at accents, so SMO keeps the old name.
            $plainJob = "dbatoolsci_Cafe_$csRandom"
            $accentJob = "dbatoolsci_Caf$([char]0x00E9)_$csRandom"
            $accentQuery = @"
DECLARE @id UNIQUEIDENTIFIER;
EXEC msdb.dbo.sp_add_job @job_name = N'$plainJob', @job_id = @id OUTPUT;
SELECT @id AS JobId;
"@
            $accentId = $csServer.Query($accentQuery).JobId
            $csIds += $accentId
            $accentStepQuery = @"
EXEC msdb.dbo.sp_add_jobstep @job_id = '$accentId', @step_name = N'RunStep', @subsystem = N'TSQL', @command = N'WAITFOR DELAY ''00:00:03''; EXEC msdb.dbo.sp_update_job @job_id = ''$accentId'', @new_name = N''$accentJob''; WAITFOR DELAY ''00:00:02''';
EXEC msdb.dbo.sp_add_jobserver @job_id = '$accentId';
"@
            $null = $csServer.Query($accentStepQuery)

            $splatCsWait = @{
                SqlInstance = $csInstance
                Wait        = $true
                WaitPeriod  = 1
            }

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        BeforeEach {
            $null = $csServer.Query("TRUNCATE TABLE $csTable")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            foreach ($csId in $csIds) {
                $null = $csServer.Query("EXEC msdb.dbo.sp_delete_job @job_id = '$csId'")
            }
            if ($csTableCreated) {
                $null = $csServer.Query("DROP TABLE $csTable")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs against an instance that is case sensitive" {
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "starts and returns only the job with the exact name" {
            $results = Start-DbaAgentJob -Job $csUpperJob @splatCsWait
            $ranJobs = $csServer.Query("SELECT JobName FROM $csTable ORDER BY Id").JobName

            $ranJobs | Should -BeExactly $csUpperJob
            @($results).Count | Should -Be 1
            $results.Name | Should -BeExactly $csUpperJob
        }

        It "starts and returns only the job with the exact name with Parallel" {
            $results = Start-DbaAgentJob -Job $csLowerJob -Parallel @splatCsWait
            $ranJobs = $csServer.Query("SELECT JobName FROM $csTable ORDER BY Id").JobName

            $ranJobs | Should -BeExactly $csLowerJob
            @($results).Count | Should -Be 1
            $results.Name | Should -BeExactly $csLowerJob
        }

        It "returns only the job with the exact name without Wait" {
            $results = Start-DbaAgentJob -SqlInstance $csInstance -Job $csUpperJob
            # The next tests need the job to be idle again.
            $splatBusyJob = @{
                SqlInstance     = $csInstance
                Job             = $csUpperJob
                EnableException = $true
            }
            $idleWatch = [System.Diagnostics.Stopwatch]::StartNew()
            do {
                Start-Sleep -Milliseconds 500
                $busyJobs = Get-DbaAgentJob @splatBusyJob | Where-Object CurrentRunStatus -ne "Idle"
            } while ($busyJobs -and $idleWatch.Elapsed.TotalSeconds -lt 60)

            @($results).Count | Should -Be 1
            $results.Name | Should -BeExactly $csUpperJob
            $busyJobs | Should -BeNullOrEmpty
        }

        It "excludes only the job with the exact name" {
            $results = Start-DbaAgentJob -Job $csJobs -ExcludeJob $csLowerJob @splatCsWait
            $ranJobs = $csServer.Query("SELECT JobName FROM $csTable ORDER BY Id").JobName

            $ranJobs | Should -BeExactly $csUpperJob
            @($results).Count | Should -Be 1
        }

        It "returns a job whose new name differs only in an accent" {
            $results = Start-DbaAgentJob -Job $plainJob @splatCsWait
            $newName = $csServer.Query("SELECT name FROM msdb.dbo.sysjobs WHERE job_id = '$accentId'").name

            $newName | Should -BeExactly $accentJob
            @($results).Count | Should -Be 1
            $results.JobID | Should -Be $accentId
            $results.CurrentRunStatus | Should -Be "Idle"
        }

        It "does not start a job at a step whose name differs in case" {
            $splatCsStep = @{
                Job           = $csUpperJob
                StepName      = "RUNSTEP"
                ErrorAction   = "SilentlyContinue"
                ErrorVariable = "stepErrors"
            }
            $results = Start-DbaAgentJob @splatCsStep @splatCsWait

            @($results).Count | Should -Be 0
            $stepErrors | Should -BeNullOrEmpty
            $csServer.Query("SELECT COUNT(*) AS Runs FROM $csTable").Runs | Should -Be 0
        }
    }
}