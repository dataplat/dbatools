#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Copy-DbaAgentJob",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "Source",
                "SourceSqlCredential",
                "Destination",
                "DestinationSqlCredential",
                "Job",
                "ExcludeJob",
                "DisableOnSource",
                "DisableOnDestination",
                "Force",
                "NewName",
                "UseLastModified",
                "InputObject",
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

        # For all the backups that we want to clean up after the test, we create a directory that we can delete at the end.
        # Other files can be written there as well, maybe we change the name of that variable later. But for now we focus on backups.
        $backupPath = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
        $null = New-Item -Path $backupPath -ItemType Directory

        # Explain what needs to be set up for the test:
        # To test copying agent jobs, we need to create test jobs on the source instance that can be copied to the destination

        # Set variables. They are available in all the It blocks.
        $sourceJobName = "dbatoolsci_copyjob"
        $sourceJobDisabledName = "dbatoolsci_copyjob_disabled"

        # Create the objects.
        $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $sourceJobName
        $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $sourceJobDisabledName

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created objects.
        $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job dbatoolsci_copyjob, dbatoolsci_copyjob_disabled
        $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job dbatoolsci_copyjob, dbatoolsci_copyjob_disabled

        # Remove the backup directory.
        Remove-Item -Path $backupPath -Recurse

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Command copies jobs properly" {
        BeforeAll {
            $results = Copy-DbaAgentJob -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -Job dbatoolsci_copyjob
        }

        It "returns one success" {
            # Counts the output itself, $results.Status.Count would skip a $null written by the command
            @($results).Count | Should -Be 1
            $results.Name | Should -Be "dbatoolsci_copyjob"
            $results.Status | Should -Be "Successful"
        }

        It "did not copy dbatoolsci_copyjob_disabled" {
            Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job dbatoolsci_copyjob_disabled | Should -BeNullOrEmpty
        }

        It "disables jobs when requested" {
            $splatCopyJob = @{
                Source               = $TestConfig.InstanceCopy1
                Destination          = $TestConfig.InstanceCopy2
                Job                  = "dbatoolsci_copyjob_disabled"
                DisableOnSource      = $true
                DisableOnDestination = $true
                Force                = $true
            }
            $results = Copy-DbaAgentJob @splatCopyJob

            $results.Name | Should -Be "dbatoolsci_copyjob_disabled"
            $results.Status | Should -Be "Successful"
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job dbatoolsci_copyjob_disabled).Enabled | Should -BeFalse
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job dbatoolsci_copyjob_disabled).Enabled | Should -BeFalse
        }
    }

    Context "Regression test for issue #9982" {
        It "copies all jobs when -Job parameter is not specified" {
            # Copy all jobs without specifying -Job parameter, using -Force to ensure they copy even if they exist
            $results = Copy-DbaAgentJob -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -Force

            # Both jobs should be copied
            $results.Name | Should -Contain "dbatoolsci_copyjob"
            $results.Name | Should -Contain "dbatoolsci_copyjob_disabled"
            $results.Status | Should -Not -Contain "Skipped"
            $results.Status | Should -Not -Contain "Failed"

            # Verify jobs exist on destination
            $destJobsCopied = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job dbatoolsci_copyjob, dbatoolsci_copyjob_disabled
            $destJobsCopied.Count | Should -BeGreaterOrEqual 2
        }
    }

    Context "UseLastModified parameter" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $testJobModified = "dbatoolsci_copyjob_modified"
            $testScheduleName = "dbatoolsci_copyjob_schedule"

            # Source job with a schedule, so schedule-only changes can be exercised
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $testJobModified
            $splatSchedule = @{
                SqlInstance       = $TestConfig.InstanceCopy1
                Job               = $testJobModified
                Schedule          = $testScheduleName
                FrequencyType     = "Daily"
                FrequencyInterval = "EveryDay"
                StartDate         = (Get-Date).ToString("yyyyMMdd")
                StartTime         = "080000"
                Force             = $true
            }
            $null = New-DbaAgentSchedule @splatSchedule
            Start-Sleep -Seconds 2

            # Initial copy: destination now carries a later date_modified than the source
            $splatInitialCopy = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy2
                Job         = $testJobModified
            }
            $null = Copy-DbaAgentJob @splatInitialCopy

            # Read msdb directly so assertions don't depend on cached SMO objects
            $queryJobRow = "SELECT job_id, enabled, date_modified FROM dbo.sysjobs WHERE name = @jobName"
            $queryScheduleTime = "
SELECT s.active_start_time
FROM dbo.sysjobs AS j
INNER JOIN dbo.sysjobschedules AS js ON js.job_id = j.job_id
INNER JOIN dbo.sysschedules AS s ON s.schedule_id = js.schedule_id
WHERE j.name = @jobName AND s.name = @scheduleName"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            # Pipe from Get so a job that never got created (failed setup) doesn't turn cleanup into a second failure
            $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Job dbatoolsci_copyjob_modified | Remove-DbaAgentJob
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "skips job when definitions are identical even though date_modified differs" {
            $sourceRow = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Database msdb -Query $queryJobRow -SqlParameter @{ jobName = $testJobModified }
            $destRow = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Database msdb -Query $queryJobRow -SqlParameter @{ jobName = $testJobModified }
            $sourceRow.date_modified | Should -Not -Be $destRow.date_modified

            $splatUseModified = @{
                Source          = $TestConfig.InstanceCopy1
                Destination     = $TestConfig.InstanceCopy2
                Job             = $testJobModified
                UseLastModified = $true
            }
            $result = Copy-DbaAgentJob @splatUseModified

            $result.Name | Should -Be $testJobModified
            $result.Status | Should -Be "Skipped"
            $result.Notes | Should -BeLike "*identical*"
        }

        It "updates job when source is newer" {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = Set-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $testJobModified -Description "Modified description"
            Start-Sleep -Seconds 2
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatUseModified = @{
                Source          = $TestConfig.InstanceCopy1
                Destination     = $TestConfig.InstanceCopy2
                Job             = $testJobModified
                UseLastModified = $true
            }
            $result = Copy-DbaAgentJob @splatUseModified

            $result.Name | Should -Be $testJobModified
            $result.Status | Should -Be "Successful"
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job $testJobModified).Description | Should -Be "Modified description"
        }

        It "aligns enabled state in place without recreating the job" {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $destJobIdBefore = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Database msdb -Query $queryJobRow -SqlParameter @{ jobName = $testJobModified }).job_id
            $null = Set-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $testJobModified -Disabled
            Start-Sleep -Seconds 2
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatUseModified = @{
                Source          = $TestConfig.InstanceCopy1
                Destination     = $TestConfig.InstanceCopy2
                Job             = $testJobModified
                UseLastModified = $true
            }
            $result = Copy-DbaAgentJob @splatUseModified

            $result.Status | Should -Be "Successful"
            $result.Notes | Should -BeLike "*in place*"
            $destRow = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Database msdb -Query $queryJobRow -SqlParameter @{ jobName = $testJobModified }
            $destRow.enabled | Should -Be 0
            $destRow.job_id | Should -Be $destJobIdBefore
        }

        It "recreates job when only the schedule changed on the source" {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            # sp_update_schedule touches sysschedules.date_modified only, never sysjobs.date_modified
            $splatUpdateSchedule = @{
                SqlInstance  = $TestConfig.InstanceCopy1
                Database     = "msdb"
                Query        = "EXEC dbo.sp_update_schedule @name = @scheduleName, @active_start_time = 100000"
                SqlParameter = @{ scheduleName = $testScheduleName }
            }
            $null = Invoke-DbaQuery @splatUpdateSchedule
            Start-Sleep -Seconds 2
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatUseModified = @{
                Source          = $TestConfig.InstanceCopy1
                Destination     = $TestConfig.InstanceCopy2
                Job             = $testJobModified
                UseLastModified = $true
            }
            $result = Copy-DbaAgentJob @splatUseModified

            $result.Status | Should -Be "Successful"
            $splatCheck = @{
                SqlInstance  = $TestConfig.InstanceCopy2
                Database     = "msdb"
                Query        = $queryScheduleTime
                SqlParameter = @{ jobName = $testJobModified; scheduleName = $testScheduleName }
            }
            (Invoke-DbaQuery @splatCheck).active_start_time | Should -Be 100000
        }

        It "does not churn a job kept disabled with -DisableOnDestination" {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = Set-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $testJobModified -Enabled
            $splatForceDisabled = @{
                Source               = $TestConfig.InstanceCopy1
                Destination          = $TestConfig.InstanceCopy2
                Job                  = $testJobModified
                Force                = $true
                DisableOnDestination = $true
            }
            $null = Copy-DbaAgentJob @splatForceDisabled
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatUseModified = @{
                Source               = $TestConfig.InstanceCopy1
                Destination          = $TestConfig.InstanceCopy2
                Job                  = $testJobModified
                UseLastModified      = $true
                DisableOnDestination = $true
            }
            $result = Copy-DbaAgentJob @splatUseModified

            $result.Status | Should -Be "Skipped"
            $result.Notes | Should -BeLike "*identical*"
        }

        It "applies -DisableOnSource when the job is identical on the destination" {
            $splatUseModified = @{
                Source               = $TestConfig.InstanceCopy1
                Destination          = $TestConfig.InstanceCopy2
                Job                  = $testJobModified
                UseLastModified      = $true
                DisableOnDestination = $true
                DisableOnSource      = $true
            }
            $result = Copy-DbaAgentJob @splatUseModified

            $result.Status | Should -Be "Skipped"
            $result.Notes | Should -BeLike "*identical*"
            $sourceRow = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Database msdb -Query $queryJobRow -SqlParameter @{ jobName = $testJobModified }
            $sourceRow.enabled | Should -Be 0
        }

        It "skips job when definition differs but destination is newer" {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            # Guarantee the destination edit lands after the source's last change
            Start-Sleep -Seconds 2
            $null = Set-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job $testJobModified -Description "Changed on destination"
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatUseModified = @{
                Source          = $TestConfig.InstanceCopy1
                Destination     = $TestConfig.InstanceCopy2
                Job             = $testJobModified
                UseLastModified = $true
                WarningVariable = "warn"
                WarningAction   = "SilentlyContinue"
            }
            $result = Copy-DbaAgentJob @splatUseModified

            $result.Status | Should -Be "Skipped"
            $result.Notes | Should -BeLike "*destination job is newer than source*"
            ($warn -join " ") | Should -Match "newer on destination"
        }
    }

    Context "Regression test for issue #9316 - alert-to-job links preserved with -Force" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $testJobWithAlert = "dbatoolsci_copyjob_alert"
            $testAlertName = "dbatoolsci_alert_for_job"

            # Create job on both instances
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $testJobWithAlert
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job $testJobWithAlert

            # Create alert on destination that references the job
            $splatCreateAlert = @{
                SqlInstance = $TestConfig.InstanceCopy2
                Database    = "msdb"
                Query       = @"
EXEC msdb.dbo.sp_add_alert
    @name = N'$testAlertName',
    @message_id = 0,
    @severity = 16,
    @enabled = 1,
    @delay_between_responses = 0,
    @include_event_description_in = 1,
    @job_name = N'$testJobWithAlert'
"@
            }
            $null = Invoke-DbaQuery @splatCreateAlert

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $splatDropAlert = @{
                SqlInstance = $TestConfig.InstanceCopy2
                Database    = "msdb"
                Query       = "EXEC msdb.dbo.sp_delete_alert @name = N'$testAlertName'"
            }
            $null = Invoke-DbaQuery @splatDropAlert -ErrorAction SilentlyContinue
            $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $testJobWithAlert -ErrorAction SilentlyContinue
            $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job $testJobWithAlert -ErrorAction SilentlyContinue
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "preserves alert-to-job link when copying with -Force" {
            # Copy the job with -Force, which should drop and recreate it
            $splatCopyForce = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy2
                Job         = $testJobWithAlert
                Force       = $true
            }
            $result = Copy-DbaAgentJob @splatCopyForce

            $result.Status | Should -Be "Successful"

            # Verify the alert still has the job association
            $splatCheckAlert = @{
                SqlInstance = $TestConfig.InstanceCopy2
                Database    = "msdb"
                Query       = @"
SELECT a.name as AlertName, j.name as JobName
FROM msdb.dbo.sysalerts a
LEFT JOIN msdb.dbo.sysjobs j ON a.job_id = j.job_id
WHERE a.name = '$testAlertName'
"@
            }
            $alertCheck = Invoke-DbaQuery @splatCheckAlert

            $alertCheck.AlertName | Should -Be $testAlertName
            $alertCheck.JobName | Should -Be $testJobWithAlert
        }

        Context "With -NewName" {
            BeforeAll {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

                $testJobRenamed = "dbatoolsci_copyjob_alert_renamed"
                $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job $testJobRenamed
                $splatLinkAlert = @{
                    SqlInstance  = $TestConfig.InstanceCopy2
                    Database     = "msdb"
                    Query        = "EXEC dbo.sp_update_alert @name = @alertName, @job_name = @jobName"
                    SqlParameter = @{ alertName = $testAlertName; jobName = $testJobRenamed }
                }
                $null = Invoke-DbaQuery @splatLinkAlert

                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            AfterAll {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
                $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job $testJobRenamed | Remove-DbaAgentJob
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            It "links the alert to the job with the new name" {
                $splatCopyRenamed = @{
                    Source      = $TestConfig.InstanceCopy1
                    Destination = $TestConfig.InstanceCopy2
                    Job         = $testJobWithAlert
                    NewName     = $testJobRenamed
                    Force       = $true
                }
                $result = Copy-DbaAgentJob @splatCopyRenamed

                $WarnVar | Should -BeNullOrEmpty
                $result.Status | Should -Be "Successful"

                $splatLinkedJob = @{
                    SqlInstance  = $TestConfig.InstanceCopy2
                    Database     = "msdb"
                    Query        = "SELECT j.name FROM dbo.sysalerts AS a INNER JOIN dbo.sysjobs AS j ON j.job_id = a.job_id WHERE a.name = @alertName"
                    SqlParameter = @{ alertName = $testAlertName }
                }
                (Invoke-DbaQuery @splatLinkedJob).name | Should -Be $testJobRenamed
            }
        }
    }

    Context "-NewName parameter" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $sourceNewNameJob = "dbatoolsci_newname_source"
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $sourceNewNameJob
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job "dbatoolsci_newname_source", "dbatoolsci_newname_copy" -ErrorAction SilentlyContinue
            $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job "dbatoolsci_newname_renamed" -ErrorAction SilentlyContinue
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "copies job to same server with new name" {
            $splatSameServer = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy1
                Job         = $sourceNewNameJob
                NewName     = "dbatoolsci_newname_copy"
            }
            $result = Copy-DbaAgentJob @splatSameServer

            $result.Name | Should -Be "dbatoolsci_newname_copy"
            $result.Status | Should -Be "Successful"
            $copiedJob = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job "dbatoolsci_newname_copy"
            $copiedJob | Should -Not -BeNullOrEmpty
        }

        It "fails when copying to same server without -NewName" {
            $splatNoNewName = @{
                Source          = $TestConfig.InstanceCopy1
                Destination     = $TestConfig.InstanceCopy1
                Job             = $sourceNewNameJob
                EnableException = $true
            }
            { Copy-DbaAgentJob @splatNoNewName } | Should -Throw
        }

        It "keeps the source job when -NewName is its own name on the same server" {
            $sourceJobId = (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $sourceNewNameJob).JobID
            $splatOwnName = @{
                Source        = $TestConfig.InstanceCopy1
                Destination   = $TestConfig.InstanceCopy1
                Job           = $sourceNewNameJob
                NewName       = $sourceNewNameJob
                Force         = $true
                WarningAction = "SilentlyContinue"
            }
            $result = Copy-DbaAgentJob @splatOwnName

            $result | Should -BeNullOrEmpty
            $WarnVar | Should -BeLike "*Source and destination are the same server*"
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $sourceNewNameJob).JobID | Should -Be $sourceJobId
        }

        It "keeps the source job when -NewName is its own name in another case on the same server" {
            # The instance ignores case, so the new name is the name of the source job, and -Force would drop it.
            $sourceJobId = (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $sourceNewNameJob).JobID
            $splatOtherCase = @{
                Source        = $TestConfig.InstanceCopy1
                Destination   = $TestConfig.InstanceCopy1
                Job           = $sourceNewNameJob
                NewName       = $sourceNewNameJob.ToUpper()
                Force         = $true
                WarningAction = "SilentlyContinue"
            }
            $result = Copy-DbaAgentJob @splatOtherCase

            $result | Should -BeNullOrEmpty
            $WarnVar | Should -BeLike "*Source and destination are the same server*"
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $sourceNewNameJob).JobID | Should -Be $sourceJobId
        }

        It "keeps the source job when the destination is another name of the same instance, <Description>" -ForEach @(
            @{ Description = "without -NewName"; UseNewName = $false }
            @{ Description = "with its own name as -NewName"; UseNewName = $true }
        ) {
            # The two connections have different names, so the names alone do not show that it is the same instance.
            $sourceServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCopy1
            $otherNameServer = Connect-DbaInstance -SqlInstance "tcp:$($TestConfig.InstanceCopy1)"
            $otherNameServer.Name | Should -Not -Be $sourceServer.Name
            $sourceJobId = (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $sourceNewNameJob).JobID
            $splatOtherName = @{
                Source        = $sourceServer
                Destination   = $otherNameServer
                Job           = $sourceNewNameJob
                Force         = $true
                WarningAction = "SilentlyContinue"
            }
            if ($UseNewName) {
                $splatOtherName["NewName"] = $sourceNewNameJob
            }
            $result = Copy-DbaAgentJob @splatOtherName

            $result | Should -BeNullOrEmpty
            $WarnVar | Should -BeLike "*Source and destination are the same server*"
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $sourceNewNameJob).JobID | Should -Be $sourceJobId
        }

        It "copies job to different server with new name" {
            $splatDiffServer = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy2
                Job         = $sourceNewNameJob
                NewName     = "dbatoolsci_newname_renamed"
            }
            $result = Copy-DbaAgentJob @splatDiffServer

            $result.Name | Should -Be "dbatoolsci_newname_renamed"
            $result.Status | Should -Be "Successful"
            $renamedJob = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job "dbatoolsci_newname_renamed"
            $renamedJob | Should -Not -BeNullOrEmpty
        }
    }

    BeforeDiscovery {
        # Two jobs whose names differ only in case exist on a case sensitive instance only. No CI environment has one, so
        # InstanceCaseSensitive comes from a lab configuration, as for the tests of Copy-DbaLogin, and these tests skip
        # themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    Context "When -NewName is another job in another case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $caseSourceName = "dbatoolsci_CaseJob_$(Get-Random)"
            $caseTargetName = $caseSourceName.ToLower()
            # The jobs are created with T-SQL, because New-DbaAgentJob and New-DbaAgentJobStep compare job names without case.
            $newCaseJobQuery = @"
DECLARE @job_id uniqueidentifier;
EXEC dbo.sp_add_job @job_name = @jobName, @job_id = @job_id OUTPUT;
EXEC dbo.sp_add_jobstep @job_id = @job_id, @step_name = N'step1', @subsystem = N'TSQL', @command = @stepCommand;
EXEC dbo.sp_add_jobserver @job_id = @job_id;
"@
            $caseJobs = @(
                @{
                    jobName     = $caseSourceName
                    stepCommand = "SELECT 1 AS source_step"
                },
                @{
                    jobName     = $caseTargetName
                    stepCommand = "SELECT 1 AS target_step"
                }
            )
            foreach ($caseJob in $caseJobs) {
                $splatNewCaseJob = @{
                    SqlInstance  = $TestConfig.InstanceCaseSensitive
                    Database     = "msdb"
                    Query        = $newCaseJobQuery
                    SqlParameter = $caseJob
                }
                Invoke-DbaQuery @splatNewCaseJob
            }
            $caseJobStepQuery = "SELECT j.name AS JobName, j.job_id AS JobId, s.command AS StepCommand FROM dbo.sysjobs AS j INNER JOIN dbo.sysjobsteps AS s ON s.job_id = j.job_id WHERE j.name IN (@sourceName, @targetName)"
            $caseJobNames = @{
                sourceName = $caseSourceName
                targetName = $caseTargetName
            }

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $splatRemoveCaseJobs = @{
                SqlInstance  = $TestConfig.InstanceCaseSensitive
                Database     = "msdb"
                Query        = "DECLARE @job_id uniqueidentifier; WHILE 1 = 1 BEGIN SELECT TOP (1) @job_id = job_id FROM dbo.sysjobs WHERE name IN (@sourceName, @targetName); IF @@ROWCOUNT = 0 BREAK; EXEC dbo.sp_delete_job @job_id = @job_id; END"
                SqlParameter = $caseJobNames
            }
            Invoke-DbaQuery @splatRemoveCaseJobs

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "copies the source over the job of the new name and leaves the source as it is" {
            $caseServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCaseSensitive
            $sourceJob = $caseServer.JobServer.Jobs[$caseSourceName]
            $sourceJobId = $sourceJob.JobID
            $splatCaseCopy = @{
                InputObject = $sourceJob
                Destination = $TestConfig.InstanceCaseSensitive
                NewName     = $caseTargetName
                Force       = $true
            }
            $result = Copy-DbaAgentJob @splatCaseCopy

            $WarnVar | Should -BeNullOrEmpty
            $result.Name | Should -BeExactly $caseTargetName
            $result.Status | Should -Be "Successful"
            $caseJobSteps = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCaseSensitive -Database msdb -Query $caseJobStepQuery -SqlParameter $caseJobNames
            @($caseJobSteps).Count | Should -Be 2
            $sourceStep = $caseJobSteps | Where-Object { $PSItem.JobName -ceq $caseSourceName }
            $sourceStep.JobId | Should -Be $sourceJobId
            $sourceStep.StepCommand | Should -Be "SELECT 1 AS source_step"
            ($caseJobSteps | Where-Object { $PSItem.JobName -ceq $caseTargetName }).StepCommand | Should -Be "SELECT 1 AS source_step"
        }
    }

    Context "Names with special characters" {
        BeforeDiscovery {
            $newNameCases = @(
                @{ Description = "an apostrophe in the source name"; SourceName = "dbatoolsci_special_sou'rce"; TargetName = "dbatoolsci_special_target1" }
                @{ Description = "an apostrophe in the new name"; SourceName = "dbatoolsci_special_source"; TargetName = "dbatoolsci_special_tar'get2" }
                @{ Description = "a regular expression substitution in the new name"; SourceName = "dbatoolsci_special_source"; TargetName = "dbatoolsci_special_`$&_target3" }
            )
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $specialLogin = "dbatoolsci_special_ow'ner"
            $specialOwnerJob = "dbatoolsci_special_ownerjob"
            $specialPassword = ConvertTo-SecureString -String "GoodPass1234!" -AsPlainText -Force

            $specialJobs = @(
                $specialOwnerJob,
                "dbatoolsci_special_source",
                "dbatoolsci_special_sou'rce",
                "dbatoolsci_special_target1",
                "dbatoolsci_special_tar'get2",
                "dbatoolsci_special_`$&_target3"
            )

            $splatSpecialLogin = @{
                SqlInstance    = $TestConfig.InstanceCopy1
                Login          = $specialLogin
                SecurePassword = $specialPassword
            }
            $null = New-DbaLogin @splatSpecialLogin
            $splatOwnerJob = @{
                SqlInstance = $TestConfig.InstanceCopy1
                Job         = $specialOwnerJob
                OwnerLogin  = $specialLogin
            }
            $null = New-DbaAgentJob @splatOwnerJob
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job "dbatoolsci_special_source"
            $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job "dbatoolsci_special_sou'rce"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Job $specialJobs | Remove-DbaAgentJob
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceCopy1 -Login $specialLogin

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "sets the owner to sa with -Force when the name of the missing login has an apostrophe" {
            $splatCopyOwner = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy2
                Job         = $specialOwnerJob
                Force       = $true
            }
            $result = Copy-DbaAgentJob @splatCopyOwner

            $result.Status | Should -Be "Successful"
            $saLoginName = (Get-DbaLogin -SqlInstance $TestConfig.InstanceCopy2 | Where-Object Id -eq 1).Name
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job $specialOwnerJob).OwnerLoginName | Should -Be $saLoginName
        }

        It "copies the job to the new name with <Description>" -ForEach $newNameCases {
            $splatCopySpecial = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy2
                Job         = $SourceName
                NewName     = $TargetName
            }
            $result = Copy-DbaAgentJob @splatCopySpecial

            $result.Status | Should -Be "Successful"
            $result.Name | Should -Be $TargetName
            (Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job $TargetName).Name | Should -Be $TargetName
            Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy2 -Job $SourceName | Should -BeNullOrEmpty
        }
    }
}
