function Start-DbaAgentJob {
    <#
    .SYNOPSIS
        Starts SQL Server Agent jobs and optionally waits for completion

    .DESCRIPTION
        Starts one or more SQL Server Agent jobs that are currently idle. This function validates jobs are in an idle state before starting them and can optionally wait for job completion before returning results. You can start all jobs, specific jobs by name, or exclude certain jobs from execution. It also supports starting jobs at specific steps rather than from the beginning, which is useful for resuming failed jobs or testing individual job steps.

    .PARAMETER SqlInstance
        The target SQL Server instance or instances.

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Job
        Specifies the names of specific SQL Agent jobs to start. Accepts job names as strings and supports multiple job names in an array.
        Use this when you need to start only certain jobs instead of all jobs on the server. With piped jobs, only those with these names are started.
        The names are compared as SQL Server Agent compares them, so upper and lower case only make a difference on a case-sensitive server.

    .PARAMETER StepName
        Specifies the job step name where job execution should begin instead of starting from the first step.
        Use this to resume a failed job at a specific step or to test individual job steps without running the entire job sequence.

    .PARAMETER ExcludeJob
        Specifies the names of jobs that are not started. Use it together with -AllJobs, -Job or piped jobs, because on its own it does not select any job.
        Use this to start all jobs except certain ones, such as excluding maintenance jobs during business hours or problematic jobs that need special handling.

    .PARAMETER AllJobs
        Starts all SQL Agent jobs that are currently in an idle state on the target instance.
        Use this switch when you need to start all available jobs, typically after server maintenance or during bulk job execution scenarios.

    .PARAMETER Wait
        Waits for each job to complete execution before returning results or proceeding to the next job.
        Use this when you need to ensure job completion before continuing your script, or when jobs have dependencies that require sequential execution.

    .PARAMETER WaitPeriod
        Sets the polling interval in seconds for checking job status when using the -Wait parameter. Defaults to 3 seconds.
        Adjust this value based on your job duration - use shorter intervals for quick jobs or longer intervals for jobs that run for hours to reduce server load.

    .PARAMETER Parallel
        Starts all specified jobs simultaneously and waits for all to complete, rather than starting and waiting for each job sequentially.
        Use this when jobs can run concurrently without conflicts to reduce total execution time. Requires the -Wait parameter to function.

    .PARAMETER SleepPeriod
        Sets the initial wait time in milliseconds after starting a job before checking its status. Defaults to 300 milliseconds.
        Increase this value if you experience issues with jobs not showing as started immediately, which can occur on heavily loaded servers.

    .PARAMETER InputObject
        Accepts SQL Agent job objects from the pipeline, typically from Get-DbaAgentJob or other dbatools functions.
        Use this when chaining dbatools commands together to start jobs that meet specific criteria, such as failed jobs or jobs with certain schedules.

    .PARAMETER WhatIf
        If this switch is enabled, no actions are performed but informational messages will be displayed that explain what would happen if the command were to run.

    .PARAMETER Confirm
        If this switch is enabled, you will be prompted for confirmation before executing any operations that change state.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Job, Agent
        Author: Chrissy LeMaire (@cl), netnerds.net

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Start-DbaAgentJob

    .OUTPUTS
        Microsoft.SqlServer.Management.Smo.Agent.Job

        Returns one SQL Server Agent Job object per job started. Job objects are returned from Get-DbaAgentJob after the job execution completes (when -Wait is specified) or immediately after starting (without -Wait).

        Default display properties (via Select-DefaultView):
        - ComputerName: The name of the computer hosting the SQL Server instance
        - InstanceName: The SQL Server instance name
        - SqlInstance: The full SQL Server instance name (computer\instance)
        - Name: The name of the SQL Agent job
        - CurrentRunStatus: The current execution status of the job (Idle, Executing, etc.)
        - LastRunDate: DateTime of the most recent job execution
        - LastRunOutcome: Outcome of the last run (Succeeded, Failed, Cancelled, etc.)
        - IsEnabled: Boolean indicating if the job is enabled
        - HasSchedule: Boolean indicating if the job has schedules
        - OwnerLoginName: Login that owns the job

        Additional properties available (from SMO Agent.Job object):
        - JobSteps: Collection of job steps defined in this job
        - Schedules: Collection of schedules assigned to this job
        - Notifications: Notification settings for the job
        - Category: The job category name
        - CategoryID: The job category ID
        - CreatedDate: DateTime when the job was created
        - Description: Job description text

        Note: When using sequential processing without -Wait, jobs start but the command returns after they begin. When using -Wait (sequential or parallel), the command waits for job completion before returning results.

    .EXAMPLE
        PS C:\> Start-DbaAgentJob -SqlInstance localhost -AllJobs -ExcludeJob syspolicy_purge_history

        Starts all SQL Agent Jobs on the local SQL Server instance that are currently idle, except the job syspolicy_purge_history

    .EXAMPLE
        PS C:\> Get-DbaAgentJob -SqlInstance sql2016 -Job cdc.DBWithCDC_capture | Start-DbaAgentJob

        Starts the cdc.DBWithCDC_capture SQL Agent Job on sql2016

    .EXAMPLE
        PS C:\> Start-DbaAgentJob -SqlInstance sql2016 -Job cdc.DBWithCDC_capture

        Starts the cdc.DBWithCDC_capture SQL Agent Job on sql2016

    .EXAMPLE
        PS C:\> $servers | Find-DbaAgentJob -IsFailed | Start-DbaAgentJob

        Restarts all failed jobs on all servers in the $servers collection

    .EXAMPLE
        PS C:\> Start-DbaAgentJob -SqlInstance sql2016 -AllJobs

        Start all the jobs

    .EXAMPLE
        PS C:\> Start-DbaAgentJob -SqlInstance sql2016 -Job @('Job1', 'Job2', 'Job3') -Wait

        This is a serialized approach to submitting jobs and waiting for each job to continue the next.
        Starts Job1, waits for completion of Job1
        Starts Job2, waits for completion of Job2
        Starts Job3, Waits for completion of Job3

    .EXAMPLE
        PS C:\> Start-DbaAgentJob -SqlInstance sql2016 -Job @('Job1', 'Job2', 'Job3') -Wait -Parallel

        This is a parallel approach to submitting all jobs and waiting for them all to complete.
        Starts Job1, starts Job2, starts Job3 and waits for completion of Job1, Job2, and Job3.

    .EXAMPLE
        PS C:\> Start-DbaAgentJob -SqlInstance sql2016 -Job JobWith5Steps -StepName Step4

        Starts the JobWith5Steps SQL Agent Job at step Step4.

    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = "Default")]
    param (
        [parameter(Mandatory, ParameterSetName = "Instance")]
        [DbaInstanceParameter[]]$SqlInstance,
        [PSCredential]$SqlCredential,
        [string[]]$Job,
        [string]$StepName,
        [string[]]$ExcludeJob,
        [parameter(Mandatory, ValueFromPipeline, ParameterSetName = "Object")]
        [Microsoft.SqlServer.Management.Smo.Agent.Job[]]$InputObject,
        [switch]$AllJobs,
        [switch]$Wait,
        [switch]$Parallel,
        [int]$WaitPeriod = 3,
        [int]$SleepPeriod = 300,
        [switch]$EnableException
    )
    begin {
        # With -Parallel, the jobs that this call started. The end block waits for them.
        $startedJobs = @()

        # Asks SQL Server Agent whether a job that this call started is still running. The job is found by its id, because its
        # SMO object no longer works when the job deletes itself at the end, is renamed or gets another category. A job that
        # waits for the retry of a step is neither executing nor idle. When the server does not answer, the job counts as
        # running until 100 calls in a row have failed, which are about five minutes with the default of -WaitPeriod. A
        # failover fits into that, although the connection pool waits longer after every failed login before it tries again.
        [ScriptBlock]$isRunning = {
            param($startedJob)
            # A job that is done stays done. When its schedule starts it again, this call does not wait for that.
            if (-not $startedJob.IsRunning) { return $false }
            $jobQuery = @"
IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs_view WHERE job_id = '$($startedJob.JobID)')
    EXEC msdb.dbo.sp_help_job @job_id = '$($startedJob.JobID)', @job_aspect = N'JOB';
"@
            try {
                $jobInfo = $startedJob.Server.Query($jobQuery)
                if ($jobInfo) {
                    $runStatus = [Microsoft.SqlServer.Management.Smo.Agent.JobExecutionStatus]$jobInfo.current_execution_status
                    Write-Message -Level Verbose -Message "Server: $($startedJob.Server) - [$($jobInfo.name)] is $runStatus, currently on job step $($jobInfo.current_execution_step), and has tried $($jobInfo.current_retry_attempt) retry attempts"
                    if ($runStatus -eq "Idle") {
                        # The SMO object still shows the status of the start, so it is read again. SMO finds a job by its name
                        # and category. When one of them has changed, it has to read the list of the jobs again. The comparison is
                        # ordinal, because -cne takes a composed and a decomposed accent for the same name.
                        $hasNewName = [string]::CompareOrdinal($jobInfo.name, $startedJob.Name) -ne 0
                        $hasNewCategory = [string]::CompareOrdinal($jobInfo.category, $startedJob.Category) -ne 0
                        if ($hasNewName -or $hasNewCategory) {
                            $startedJob.Server.JobServer.Jobs.Refresh()
                            $startedJob.Job = $startedJob.Server.JobServer.Jobs[$jobInfo.name]
                        }
                        $startedJob.Job.Refresh()
                        # Get-DbaAgentJob looks for the name that SMO has. SMO keeps the old one when the collation takes both
                        # for the same name, for example without an accent.
                        $startedJob.Name = $startedJob.Job.Name
                        $startedJob.IsRunning = $false
                    }
                } elseif ($startedJob.DeletesItself) {
                    # A login that is only in SQLAgentUserRole sees no jobs of other owners, so it cannot tell this from a new
                    # owner. Stopping here would end every wait of such a login for a job that deletes itself.
                    $startedJob.IsGone = $true
                    $startedJob.IsRunning = $false
                } else {
                    # Somebody has deleted the job, or a new owner hides it from this login. It can still be running.
                    $startedJob.Failure = "SQL Server Agent does not show the job any more"
                    $startedJob.IsRunning = $false
                }
                $startedJob.FailedCalls = 0
            } catch {
                $startedJob.FailedCalls++
                if ($startedJob.FailedCalls -eq 1) {
                    $splatStatusWarning = @{
                        Level        = "Warning"
                        Message      = "Could not read the status of job $($startedJob.Name) on $($startedJob.Server), trying again"
                        ErrorRecord  = $_
                        FunctionName = "Start-DbaAgentJob"
                    }
                    Write-Message @splatStatusWarning
                }
                if ($startedJob.FailedCalls -ge 100) {
                    $startedJob.Failure = "The server does not answer any more: $($_.Exception.GetBaseException().Message)"
                    $startedJob.IsRunning = $false
                }
            }
            return $startedJob.IsRunning
        }
    }
    process {
        # A wait that failed ends the command, also for the jobs that are still to be piped in.
        if (Test-FunctionInterrupt) { return }

        if ((Test-Bound -not -ParameterName AllJobs) -and (Test-Bound -not -ParameterName Job) -and (Test-Bound -not -ParameterName InputObject)) {
            Stop-Function -Message "Please use one of the job parameters, either -Job or -AllJobs. Or pipe in a list of jobs."
            return
        }

        if ((-not $Wait) -and ($Parallel)) {
            Stop-Function -Message "Please use the -Wait(:`$true) switch when using -Parallel(:`$true)."
            return
        }

        # Loop through each of the instances and store agent jobs
        foreach ($instance in $SqlInstance) {
            try {
                $server = Connect-DbaInstance -SqlInstance $instance -SqlCredential $SqlCredential
            } catch {
                Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $instance -Continue
            }

            # Check if all the jobs need to included
            if ($AllJobs) {
                $InputObject += $server.JobServer.Jobs
            }

            # If a specific job needs to be added
            if (-not $AllJobs -and $Job) {
                $InputObject += $server.JobServer.Jobs
            }
        }

        # Loop through each of the jobs and start them.  Optionally wait for each job to finish before continuing to the next.
        foreach ($currentjob in $InputObject) {
            $server = $currentjob.Parent.Parent

            # -Job and -ExcludeJob are checked here, so that they apply to the piped jobs as well. The names of the jobs and
            # steps are compared as SQL Server Agent compares them: on a case sensitive server dbatoolsci_CaseOps and
            # dbatoolsci_caseops are two jobs. The comparer of the job server is the one of msdb, where the jobs are stored.
            try {
                $nameComparer = $currentjob.Parent.GetStringComparer()
            } catch {
                Stop-Function -Message "Could not get the string comparer of $server to match the names of the jobs" -ErrorRecord $_ -Target $currentjob -Continue
            }

            # An empty -Job, for example from a variable without a value, selects no job, instead of all the piped ones.
            if (-not $AllJobs -and (Test-Bound -ParameterName Job)) {
                $splatJobFilter = @{
                    Property = "Name"
                    In       = $true
                    Value    = $Job
                    Comparer = $nameComparer
                }
                if (-not ($currentjob | Compare-DbaCollationSensitiveObject @splatJobFilter)) {
                    continue
                }
            }

            # If a job needs to be excluded
            if ($ExcludeJob) {
                $splatExcludeFilter = @{
                    Property = "Name"
                    In       = $true
                    Value    = $ExcludeJob
                    Comparer = $nameComparer
                }
                if ($currentjob | Compare-DbaCollationSensitiveObject @splatExcludeFilter) {
                    Write-Message -Level Verbose -Message "Job [$currentjob] on $server is excluded"
                    continue
                }
            }

            $status = $currentjob.CurrentRunStatus

            if ($status -ne 'Idle') {
                Stop-Function -Message "$currentjob on $server is not idle ($status)" -Target $currentjob -Continue
            }

            If ($Pscmdlet.ShouldProcess($server, "Starting job $currentjob")) {
                # Start the job
                $startedJob = [PSCustomObject]@{
                    Job           = $currentjob
                    JobID         = $currentjob.JobID
                    Name          = $currentjob.Name
                    Category      = $currentjob.Category
                    Server        = $server
                    DeletesItself = $currentjob.DeleteLevel -ne "Never"
                    IsRunning     = $true
                    IsGone        = $false
                    FailedCalls   = 0
                    Failure       = $null
                }
                # Start() returns nothing. When it fails, its error ends only the statement, so $hasStarted stays $false. The
                # error is not caught here, because Invoke-DbaDbLogShipRecovery relies on it.
                $hasStarted = $false
                $lastrun = $currentjob.LastRunDate
                Write-Message -Level Verbose -Message "Last run date was $lastrun"
                if ($StepName) {
                    $splatStepFilter = @{
                        Property = "Name"
                        Eq       = $true
                        Value    = $StepName
                        Comparer = $nameComparer
                    }
                    if ($currentjob.JobSteps | Compare-DbaCollationSensitiveObject @splatStepFilter) {
                        Write-Message -Level Verbose -Message "Starting job [$currentjob] at step [$StepName]"
                        $hasStarted = $null -eq $currentjob.Start($StepName)
                    } else {
                        Write-Message -Level Verbose -Message "Job [$currentjob] does not contain step [$StepName]"
                        continue
                    }
                } else {
                    $hasStarted = $null -eq $currentjob.Start()
                }
                if (-not $hasStarted) {
                    continue
                }
                if ($Parallel) {
                    $startedJobs += $startedJob
                }


                # Wait and refresh so that it has a chance to change status
                Start-Sleep -Milliseconds $SleepPeriod
                $currentjob.Refresh()

                $i = 0
                # Check if the status is Idle
                while (($currentjob.CurrentRunStatus -eq 'Idle' -and $i++ -lt 60)) {
                    Write-Message -Level Verbose -Message "Job $($currentjob.Name) status is $($currentjob.CurrentRunStatus)"
                    Write-Message -Level Verbose -Message "Job $($currentjob.Name) last run date is $($currentjob.LastRunDate)"

                    Write-Message -Level Verbose -Message "Sleeping for $SleepPeriod ms and refreshing"
                    Start-Sleep -Milliseconds $SleepPeriod
                    $currentjob.Refresh()

                    # If it failed fast, speed up output
                    if ($lastrun -ne $currentjob.LastRunDate) {
                        $i = 600
                    }
                }

                # Only the job that was started is returned. Get-DbaAgentJob does not look at the case of the name, so it can
                # find another job as well.
                if (($Wait) -and (-not $Parallel)) {
                    # Wait for each job in a serialized fashion.
                    while (& $isRunning $startedJob) {
                        Start-Sleep -Seconds $WaitPeriod
                    }
                    if ($startedJob.Failure) {
                        # The next job may only start when this one is done, so no other job is started.
                        Stop-Function -Message "The wait for job $($startedJob.Name) on $server ended early, the job can still be running. No other job is started. $($startedJob.Failure)" -Target $currentjob
                        return
                    }
                    if (-not $startedJob.IsGone) {
                        Get-DbaAgentJob -SqlInstance $server -Job $startedJob.Name | Where-Object JobID -eq $startedJob.JobID
                    }
                } elseif (-not $Parallel) {
                    Get-DbaAgentJob -SqlInstance $server -Job $($currentjob.Name) | Where-Object JobID -eq $startedJob.JobID
                } elseif ($currentjob.CurrentRunStatus -eq "Idle" -and $lastrun -ne $currentjob.LastRunDate -and $currentjob.JobID -eq $startedJob.JobID) {
                    # The job is done already. The end block does not ask for it any more, because its schedule can start it
                    # again while the other jobs are still being piped in.
                    $startedJob.IsRunning = $false
                    Get-DbaAgentJob -SqlInstance $server -Job $($currentjob.Name) | Where-Object JobID -eq $startedJob.JobID
                }
            }
        }
    }
    end {
        if (Test-FunctionInterrupt) { return }

        # Wait for each job to be done in parallel
        # This is done in the end block, because piped jobs come one at a time: the process block would wait for each of them
        # before it starts the next one. Every job is returned as soon as it is done, before somebody can rename it.
        $runningJobs = $startedJobs | Where-Object IsRunning -eq $true
        while ($runningJobs) {
            foreach ($startedJob in $runningJobs) {
                if (& $isRunning $startedJob) {
                    continue
                }
                if ($startedJob.Failure) {
                    Stop-Function -Message "The wait for job $($startedJob.Name) on $($startedJob.Server) ended early, the job can still be running. $($startedJob.Failure)" -Target $startedJob.Job -Continue
                }
                if (-not $startedJob.IsGone) {
                    Get-DbaAgentJob -SqlInstance $startedJob.Server -Job $startedJob.Name | Where-Object JobID -eq $startedJob.JobID
                }
            }
            $runningJobs = $startedJobs | Where-Object IsRunning -eq $true
            if ($runningJobs) {
                Start-Sleep -Seconds $WaitPeriod
            }
        }
    }
}