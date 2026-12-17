BeforeAll {
    . "$PSScriptRoot/../runner-policy.ps1"

    $script:Now = [DateTimeOffset]::Parse("2026-07-17T12:00:00Z")
    $script:Maintainers = @("potatoqualitee", "andreasjordan", "niphlod")
    $script:OptInPushUsers = @("potatoqualitee")

    function New-PushEvent {
        param(
            [Parameter(Mandatory)]
            [string]$Actor,
            [Parameter(Mandatory)]
            [DateTimeOffset]$CreatedAt,
            [string]$Message = "ordinary work",
            [string]$Sha = "abc123",
            [string]$Branch = "feature"
        )

        [pscustomobject]@{
            type       = "PushEvent"
            created_at = $CreatedAt.ToString("o")
            actor      = [pscustomobject]@{ login = $Actor }
            payload    = [pscustomobject]@{
                head    = $Sha
                ref     = "refs/heads/$Branch"
                commits = @(
                    [pscustomobject]@{
                        sha     = $Sha
                        message = $Message
                    }
                )
            }
        }
    }

    function New-PullRequestEvent {
        param(
            [Parameter(Mandatory)]
            [string]$Actor,
            [Parameter(Mandatory)]
            [DateTimeOffset]$CreatedAt,
            [string]$Action = "synchronize"
        )

        [pscustomobject]@{
            type       = "PullRequestEvent"
            created_at = $CreatedAt.ToString("o")
            actor      = [pscustomobject]@{ login = $Actor }
            payload    = [pscustomobject]@{ action = $Action }
        }
    }

    function New-CiRun {
        param(
            [int]$Id = 1,
            [Parameter(Mandatory)]
            [string]$Actor,
            [Parameter(Mandatory)]
            [string]$Status,
            [Parameter(Mandatory)]
            [DateTimeOffset]$UpdatedAt,
            [string]$TriggerEvent = "pull_request",
            [string]$Message = "ordinary work",
            [string]$Sha = "run123",
            [string]$DisplayTitle = "",
            [string]$HeadBranch = "feature"
        )

        [pscustomobject]@{
            id            = $Id
            actor         = [pscustomobject]@{ login = $Actor }
            event         = $TriggerEvent
            status        = $Status
            updated_at    = $UpdatedAt.ToString("o")
            head_sha      = $Sha
            head_branch   = $HeadBranch
            head_commit   = [pscustomobject]@{ message = $Message }
            display_title = $DisplayTitle
        }
    }

    function Invoke-TestPolicy {
        param(
            [object[]]$Events = @(),
            [object[]]$WorkflowRuns = @(),
            [string]$DirectTriggerActor = "",
            [string]$DirectTriggerMessage = "",
            [int]$MaxRunners = 35,
            [hashtable]$PoolJobDemand = @{ },
            [int]$WarmFloor = 10
        )

        $splatPolicy = @{
            Events                  = $Events
            WorkflowRuns            = $WorkflowRuns
            Maintainers             = $script:Maintainers
            OptInPushUsers          = $script:OptInPushUsers
            MaintainerCount         = 10
            MaintainerWindowMinutes = 20
            CommunityCount          = 5
            CommunityGraceMinutes   = 20
            MaxRunners              = $MaxRunners
            Marker                  = "[do ci]"
            Now                     = $script:Now
            DirectTriggerActor      = $DirectTriggerActor
            DirectTriggerMessage    = $DirectTriggerMessage
            PoolJobDemand           = $PoolJobDemand
            WarmFloor               = $WarmFloor
        }
        Get-DesiredRunnerPools @splatPolicy
    }

    function Get-ControllerCapacityPlanner {
        $tokens = $null
        $parseErrors = $null
        $controllerPath = (Resolve-Path "$PSScriptRoot/../reconcile-runner-fleet.ps1").Path
        $controllerAst = [System.Management.Automation.Language.Parser]::ParseFile($controllerPath, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors) {
            throw "Could not parse $controllerPath"
        }
        $capacityPlanner = $controllerAst.Find({
                param($ast)
                $ast -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $ast.Name -eq "Invoke-VmssCapacityPlan"
            }, $true)
        if (-not $capacityPlanner) {
            throw "Invoke-VmssCapacityPlan is not defined in $controllerPath"
        }
        [scriptblock]::Create($capacityPlanner.Extent.Text)
    }
}

Describe "Test-CiMarker" {
    It "matches the runner marker case-insensitively" {
        Test-CiMarker -Message "work complete [DO CI]" -Marker "[do ci]" | Should -BeTrue
    }

    It "rejects a message without the exact marker" {
        Test-CiMarker -Message "do ci later" -Marker "[do ci]" | Should -BeFalse
    }
}

Describe "Test-CiRunEligible" {
    It "rejects an unmarked potato push run outside development" {
        $run = New-CiRun -Actor "potatoqualitee" -Status "in_progress" -UpdatedAt $script:Now -TriggerEvent "push"
        Test-CiRunEligible -Run $run -OptInPushUsers $script:OptInPushUsers -Marker "[do ci]" | Should -BeFalse
    }

    It "accepts an unmarked potato merge run on development" {
        $run = New-CiRun -Actor "potatoqualitee" -Status "queued" -UpdatedAt $script:Now -TriggerEvent "push" -HeadBranch "development"
        Test-CiRunEligible -Run $run -OptInPushUsers $script:OptInPushUsers -Marker "[do ci]" | Should -BeTrue
    }

    It "rejects an unmarked push run whose branch differs only by case" {
        $run = New-CiRun -Actor "potatoqualitee" -Status "queued" -UpdatedAt $script:Now -TriggerEvent "push" -HeadBranch "Development"
        Test-CiRunEligible -Run $run -OptInPushUsers $script:OptInPushUsers -Marker "[do ci]" | Should -BeFalse
    }

    It "accepts a marked potato workflow dispatch" {
        $run = New-CiRun -Actor "potatoqualitee" -Status "in_progress" -UpdatedAt $script:Now -TriggerEvent "workflow_dispatch" -Message "[do ci]"
        Test-CiRunEligible -Run $run -OptInPushUsers $script:OptInPushUsers -Marker "[do ci]" | Should -BeTrue
    }

    It "accepts potato PR CI without a marker" {
        $run = New-CiRun -Actor "potatoqualitee" -Status "in_progress" -UpdatedAt $script:Now
        Test-CiRunEligible -Run $run -OptInPushUsers $script:OptInPushUsers -Marker "[do ci]" | Should -BeTrue
    }

    It "accepts other actors without a marker" {
        $run = New-CiRun -Actor "andreasjordan" -Status "in_progress" -UpdatedAt $script:Now -TriggerEvent "push"
        Test-CiRunEligible -Run $run -OptInPushUsers $script:OptInPushUsers -Marker "[do ci]" | Should -BeTrue
    }
}

Describe "Get-DesiredRunnerPools" {
    It "rejects an unmarked old-branch run even when a bot dispatched it" {
        $run = New-CiRun -Actor "github-actions[bot]" -Status "queued" -UpdatedAt $script:Now -TriggerEvent "push" -Message "ordinary migration work" -DisplayTitle "ci-azure [pool:potatoqualitee] ordinary migration work"
        $result = Invoke-TestPolicy -WorkflowRuns @($run)
        $result.potatoqualitee | Should -Be 0
        $result.community | Should -Be 0
        @($result.Values | Measure-Object -Sum).Sum | Should -Be 0
    }

    It "attributes a dispatched run to its explicit pool user" {
        $run = New-CiRun -Actor "github-actions[bot]" -Status "in_progress" -UpdatedAt $script:Now -TriggerEvent "workflow_dispatch" -Message "[do ci]" -DisplayTitle "ci-azure [pool:potatoqualitee]"
        $result = Invoke-TestPolicy -WorkflowRuns @($run)
        $result.potatoqualitee | Should -Be 10
        $result.community | Should -Be 0
    }
    It "does not activate potato from an ordinary old-branch push dispatch" {
        $event = New-PushEvent -Actor "potatoqualitee" -CreatedAt $script:Now
        $result = Invoke-TestPolicy -Events @($event) -DirectTriggerActor "potatoqualitee"
        $result.potatoqualitee | Should -Be 0
    }

    It "activates potato from a marked direct push while event delivery catches up" {
        $result = Invoke-TestPolicy -DirectTriggerActor "potatoqualitee" -DirectTriggerMessage "work [DO CI]"
        $result.potatoqualitee | Should -Be 10
    }

    It "does not heat potato from an unmarked development push event with no run" {
        $event = New-PushEvent -Actor "potatoqualitee" -CreatedAt $script:Now.AddMinutes(-5) -Branch "development"
        $result = Invoke-TestPolicy -Events @($event)
        $result.potatoqualitee | Should -Be 0
    }

    It "retains potato while an unmarked merge run is live" {
        $run = New-CiRun -Actor "potatoqualitee" -Status "in_progress" -UpdatedAt $script:Now -TriggerEvent "push" -HeadBranch "development"
        $result = Invoke-TestPolicy -WorkflowRuns @($run)
        $result.potatoqualitee | Should -Be 10
    }

    It "activates potato from a marked push event" {
        $event = New-PushEvent -Actor "potatoqualitee" -CreatedAt $script:Now.AddMinutes(-5) -Message "work [do ci]"
        $result = Invoke-TestPolicy -Events @($event)
        $result.potatoqualitee | Should -Be 10
    }

    It "activates potato from PR synchronize activity without a marker" {
        $event = New-PullRequestEvent -Actor "potatoqualitee" -CreatedAt $script:Now.AddMinutes(-5)
        $result = Invoke-TestPolicy -Events @($event)
        $result.potatoqualitee | Should -Be 10
    }

    It "retains potato while eligible PR CI is live" {
        $run = New-CiRun -Actor "potatoqualitee" -Status "in_progress" -UpdatedAt $script:Now
        $result = Invoke-TestPolicy -WorkflowRuns @($run)
        $result.potatoqualitee | Should -Be 10
    }

    It "retains Andreas before the twenty-minute boundary" {
        $event = New-PushEvent -Actor "andreasjordan" -CreatedAt $script:Now.AddMinutes(-19)
        $result = Invoke-TestPolicy -Events @($event)
        $result.andreasjordan | Should -Be 10
    }

    It "expires Andreas at the twenty-minute boundary" {
        $event = New-PushEvent -Actor "andreasjordan" -CreatedAt $script:Now.AddMinutes(-20)
        $result = Invoke-TestPolicy -Events @($event)
        $result.andreasjordan | Should -Be 0
    }

    It "activates Niph independently" {
        $event = New-PushEvent -Actor "niphlod" -CreatedAt $script:Now.AddMinutes(-10)
        $result = Invoke-TestPolicy -Events @($event)
        $result.niphlod | Should -Be 10
        $result.andreasjordan | Should -Be 0
    }

    It "shares five community runners while CI is live" {
        $run = New-CiRun -Actor "contributor" -Status "in_progress" -UpdatedAt $script:Now
        $result = Invoke-TestPolicy -WorkflowRuns @($run)
        $result.community | Should -Be 5
    }

    It "retains community nineteen minutes after CI completion" {
        $run = New-CiRun -Actor "contributor" -Status "completed" -UpdatedAt $script:Now.AddMinutes(-19)
        $result = Invoke-TestPolicy -WorkflowRuns @($run)
        $result.community | Should -Be 5
    }

    It "expires community at twenty minutes after CI completion" {
        $run = New-CiRun -Actor "contributor" -Status "completed" -UpdatedAt $script:Now.AddMinutes(-20)
        $result = Invoke-TestPolicy -WorkflowRuns @($run)
        $result.community | Should -Be 0
    }

    It "does not heat community from a push without CI" {
        $event = New-PushEvent -Actor "contributor" -CreatedAt $script:Now.AddMinutes(-5)
        $result = Invoke-TestPolicy -Events @($event)
        $result.community | Should -Be 0
    }

    It "returns zero for every pool without activity" {
        $result = Invoke-TestPolicy
        @($result.Values | Measure-Object -Sum).Sum | Should -Be 0
    }

    It "permits the complete thirty-five runner allocation" {
        $events = @(
            New-PushEvent -Actor "potatoqualitee" -CreatedAt $script:Now.AddMinutes(-5) -Message "[do ci]" -Sha "potato"
            New-PushEvent -Actor "andreasjordan" -CreatedAt $script:Now.AddMinutes(-5) -Sha "andreas"
            New-PushEvent -Actor "niphlod" -CreatedAt $script:Now.AddMinutes(-5) -Sha "niph"
        )
        $run = New-CiRun -Actor "contributor" -Status "in_progress" -UpdatedAt $script:Now
        $result = Invoke-TestPolicy -Events $events -WorkflowRuns @($run)
        @($result.Values | Measure-Object -Sum).Sum | Should -Be 35
    }

    It "rejects policy totals above the hard maximum" {
        $events = @(
            New-PushEvent -Actor "potatoqualitee" -CreatedAt $script:Now.AddMinutes(-5) -Message "[do ci]" -Sha "potato"
            New-PushEvent -Actor "andreasjordan" -CreatedAt $script:Now.AddMinutes(-5) -Sha "andreas"
            New-PushEvent -Actor "niphlod" -CreatedAt $script:Now.AddMinutes(-5) -Sha "niph"
        )
        $run = New-CiRun -Actor "contributor" -Status "in_progress" -UpdatedAt $script:Now
        { Invoke-TestPolicy -Events $events -WorkflowRuns @($run) -MaxRunners 34 } | Should -Throw "*MAX_RUNNERS*"
    }
}

Describe "Get-DesiredRunnerPools demand-driven sizing" {
    It "keeps all ten runners for a live maintainer lane regardless of pending demand" {
        $run = New-CiRun -Actor "andreasjordan" -Status "in_progress" -UpdatedAt $script:Now
        $splatDemand = @{
            WorkflowRuns  = @($run)
            PoolJobDemand = @{ andreasjordan = 3 }
            WarmFloor     = 0
        }
        $result = Invoke-TestPolicy @splatDemand
        $result.andreasjordan | Should -Be 10
    }

    It "retains all ten maintainer runners nineteen minutes after CI completion" {
        $run = New-CiRun -Actor "andreasjordan" -Status "completed" -UpdatedAt $script:Now.AddMinutes(-19)
        $result = Invoke-TestPolicy -WorkflowRuns @($run) -WarmFloor 0
        $result.andreasjordan | Should -Be 10
    }

    It "drops a maintainer lane to zero twenty minutes after CI completion" {
        $run = New-CiRun -Actor "andreasjordan" -Status "completed" -UpdatedAt $script:Now.AddMinutes(-20)
        $result = Invoke-TestPolicy -WorkflowRuns @($run) -WarmFloor 10
        $result.andreasjordan | Should -Be 0
    }

    It "sizes the community lane to pending jobs and caps at five" {
        $run = New-CiRun -Actor "outsider" -Status "in_progress" -UpdatedAt $script:Now
        $splatDemand = @{
            WorkflowRuns  = @($run)
            PoolJobDemand = @{ community = 9 }
            WarmFloor     = 0
        }
        $result = Invoke-TestPolicy @splatDemand
        $result.community | Should -Be 5
    }

    It "leaves a cold lane at zero even when demand is reported" {
        $splatDemand = @{
            PoolJobDemand = @{ niphlod = 4 }
            WarmFloor     = 3
        }
        $result = Invoke-TestPolicy @splatDemand
        $result.niphlod | Should -Be 0
    }
}

Describe "Get-PoolJobDemandFromJobs" {
    BeforeAll {
        # Defined in BeforeAll, not the Describe body: Pester runs the Describe body
        # during discovery, so a function declared there does not exist when the It
        # blocks execute. This matches the helper idiom in the top-level BeforeAll.
        function New-TestJob {
            param(
                [string]$Status = "queued",
                [string[]]$Labels = @("self-hosted", "dbatools-modern", "dbatools-pool-andreasjordan")
            )
            [pscustomobject]@{
                status = $Status
                labels = $Labels
            }
        }
    }

    It "counts pending jobs per pool label" {
        $jobs = @((New-TestJob), (New-TestJob), (New-TestJob -Status "in_progress"))
        $result = Get-PoolJobDemandFromJobs -Jobs $jobs
        $result.andreasjordan | Should -Be 3
    }

    It "ignores completed jobs" {
        $jobs = @((New-TestJob -Status "completed"), (New-TestJob))
        $result = Get-PoolJobDemandFromJobs -Jobs $jobs
        $result.andreasjordan | Should -Be 1
    }

    It "ignores jobs with no pool label" {
        $jobs = @((New-TestJob -Labels @("ubuntu-latest")), (New-TestJob))
        $result = Get-PoolJobDemandFromJobs -Jobs $jobs
        $result.andreasjordan | Should -Be 1
        $result.Keys.Count | Should -Be 1
    }

    It "counts job statuses it has never seen as pending" {
        $jobs = @((New-TestJob -Status "waiting"), (New-TestJob -Status "some_future_status"))
        $result = Get-PoolJobDemandFromJobs -Jobs $jobs
        $result.andreasjordan | Should -Be 2
    }

    It "separates pools within one job list" {
        $jobs = @(
            (New-TestJob),
            (New-TestJob -Labels @("self-hosted", "dbatools-pool-community"))
        )
        $result = Get-PoolJobDemandFromJobs -Jobs $jobs
        $result.andreasjordan | Should -Be 1
        $result.community | Should -Be 1
    }

    It "returns an empty hashtable for no jobs" {
        $result = Get-PoolJobDemandFromJobs -Jobs @()
        $result.Keys.Count | Should -Be 0
    }
}

Describe "Get-PoolJobDemandFromRuns" {
    BeforeAll {
        function New-RunJob {
            param(
                [string]$Status = "queued",
                [string[]]$Labels = @("self-hosted", "dbatools-modern", "dbatools-pool-potatoqualitee")
            )
            [pscustomobject]@{
                status = $Status
                labels = $Labels
            }
        }
    }

    It "ignores an ineligible live run before its matrix is created" {
        $splatRun = @{
            Id           = 41
            Actor        = "potatoqualitee"
            Status       = "in_progress"
            UpdatedAt    = $script:Now
            TriggerEvent = "push"
        }
        $run = New-CiRun @splatRun
        $jobsByRun = @{ "41" = @((New-RunJob -Labels @("ubuntu-latest"))) }
        $splatDemand = @{
            WorkflowRuns    = @($run)
            JobsByRun       = $jobsByRun
            Maintainers     = $script:Maintainers
            OptInPushUsers  = $script:OptInPushUsers
            Marker          = "[do ci]"
            MaintainerCount = 10
            CommunityCount  = 5
        }

        $result = Get-PoolJobDemandFromRuns @splatDemand

        $result.Keys.Count | Should -Be 0
    }

    It "returns no demand after an eligible run's fleet matrix has completed" {
        $splatRun = @{
            Id        = 42
            Actor     = "potatoqualitee"
            Status    = "in_progress"
            UpdatedAt = $script:Now
        }
        $run = New-CiRun @splatRun
        $jobsByRun = @{ "42" = @((New-RunJob -Status "completed")) }
        $splatDemand = @{
            WorkflowRuns    = @($run)
            JobsByRun       = $jobsByRun
            Maintainers     = $script:Maintainers
            OptInPushUsers  = $script:OptInPushUsers
            Marker          = "[do ci]"
            MaintainerCount = 10
            CommunityCount  = 5
        }

        $result = Get-PoolJobDemandFromRuns @splatDemand

        $result.Keys.Count | Should -Be 0
    }

    It "estimates a full pool only before an eligible run's fleet matrix exists" {
        $splatRun = @{
            Id        = 43
            Actor     = "potatoqualitee"
            Status    = "in_progress"
            UpdatedAt = $script:Now
        }
        $run = New-CiRun @splatRun
        $jobsByRun = @{ "43" = @((New-RunJob -Labels @("ubuntu-latest"))) }
        $splatDemand = @{
            WorkflowRuns    = @($run)
            JobsByRun       = $jobsByRun
            Maintainers     = $script:Maintainers
            OptInPushUsers  = $script:OptInPushUsers
            Marker          = "[do ci]"
            MaintainerCount = 10
            CommunityCount  = 5
        }

        $result = Get-PoolJobDemandFromRuns @splatDemand

        $result.potatoqualitee | Should -Be 10
    }
}

Describe "Get-GhostCiRunId" {
    BeforeAll {
        function New-GhostCandidate {
            param(
                [Parameter(Mandatory)]
                [int]$Id,
                [string]$Actor = "andreasjordan",
                [string]$Status = "queued",
                [int]$CreatedMinutesAgo = 120,
                [int]$StartedMinutesAgo = -1,
                [int]$UpdatedMinutesAgo = -1,
                [string]$TriggerEvent = "pull_request",
                [string]$HeadBranch = "feature"
            )

            $created = $script:Now.AddMinutes(-$CreatedMinutesAgo)
            $started = $created
            if ($StartedMinutesAgo -ge 0) {
                $started = $script:Now.AddMinutes(-$StartedMinutesAgo)
            }
            $updated = $created
            if ($UpdatedMinutesAgo -ge 0) {
                $updated = $script:Now.AddMinutes(-$UpdatedMinutesAgo)
            }
            $splatRun = @{
                Id           = $Id
                Actor        = $Actor
                Status       = $Status
                UpdatedAt    = $updated
                TriggerEvent = $TriggerEvent
                HeadBranch   = $HeadBranch
            }
            $run = New-CiRun @splatRun
            $stamps = [ordered]@{
                created_at     = $created.ToString("o")
                run_started_at = $started.ToString("o")
            }
            $run | Add-Member -NotePropertyMembers $stamps
            $run
        }

        function Invoke-TestGhost {
            param(
                [object[]]$WorkflowRuns = @(),
                [hashtable]$JobsByRun = @{ },
                [object[]]$InProgressRuns = @(),
                [object[]]$QueuedRuns = @(),
                [int]$GhostMinutes = 30
            )

            $splatGhost = @{
                WorkflowRuns   = $WorkflowRuns
                JobsByRun      = $JobsByRun
                InProgressRuns = $InProgressRuns
                QueuedRuns     = $QueuedRuns
                Maintainers    = $script:Maintainers
                OptInPushUsers = $script:OptInPushUsers
                Marker         = "[do ci]"
                Now            = $script:Now
                GhostMinutes   = $GhostMinutes
            }
            @(Get-GhostCiRunId @splatGhost)
        }

        $script:AuthorizeJob = [pscustomobject]@{
            status = "completed"
            labels = @("ubuntu-latest")
        }
        $script:FleetJob = [pscustomobject]@{
            status = "queued"
            labels = @("self-hosted", "dbatools-modern", "dbatools-pool-andreasjordan")
        }
    }

    It "names a run that is live without jobs, idle past the window, with nothing ahead in its lane" {
        $ghost = New-GhostCandidate -Id 100

        $result = Invoke-TestGhost -WorkflowRuns @($ghost) -JobsByRun @{ "100" = @() }

        $result | Should -Be @("100")
    }

    It "leaves a fresh run alone while GitHub is still creating its authorize job" {
        $fresh = New-GhostCandidate -Id 101 -CreatedMinutesAgo 5

        $result = Invoke-TestGhost -WorkflowRuns @($fresh) -JobsByRun @{ "101" = @() }

        $result.Count | Should -Be 0
    }

    It "leaves an old run alone once it has any job, even only the authorize job" {
        $slow = New-GhostCandidate -Id 102

        $result = Invoke-TestGhost -WorkflowRuns @($slow) -JobsByRun @{ "102" = @($script:AuthorizeJob) }

        $result.Count | Should -Be 0
    }

    It "leaves a build alone that waits its turn behind a build of its own lane whose jobs wait for runners" {
        # ci-azure.yml queues a lane's builds (concurrency queue: max). The waiting build has
        # no jobs and may sit for longer than the window, but it is not a ghost. The build
        # ahead is still "queued" here, so only its jobs show that the lane is working.
        $waiting = New-GhostCandidate -Id 103
        $splatAhead = @{
            Id                = 104
            CreatedMinutesAgo = 50
            UpdatedMinutesAgo = 1
        }
        $ahead = New-GhostCandidate @splatAhead
        $jobsByRun = @{
            "103" = @()
            "104" = @($script:AuthorizeJob, $script:FleetJob)
        }

        $result = Invoke-TestGhost -WorkflowRuns @($waiting, $ahead) -JobsByRun $jobsByRun

        $result.Count | Should -Be 0
    }

    It "leaves a build alone that waits behind an unmarked manual run of its own lane" {
        # The unmarked dispatch heats nothing, so its jobs are never read, but it runs real
        # jobs and holds the potatoqualitee lane all the same.
        $splatWaiting = @{
            Id    = 114
            Actor = "potatoqualitee"
        }
        $waiting = New-GhostCandidate @splatWaiting
        $splatDispatch = @{
            Id                = 115
            Actor             = "potatoqualitee"
            Status            = "in_progress"
            TriggerEvent      = "workflow_dispatch"
            CreatedMinutesAgo = 60
            UpdatedMinutesAgo = 1
        }
        $dispatch = New-GhostCandidate @splatDispatch

        $result = Invoke-TestGhost -WorkflowRuns @($waiting, $dispatch) -JobsByRun @{ "114" = @() }

        $result.Count | Should -Be 0
    }

    It "leaves a build alone whose running build ahead is older than the whole page" {
        # The page holds the newest runs only. The build ahead shows up in the separate
        # in_progress listing.
        $waiting = New-GhostCandidate -Id 116
        $splatAhead = @{
            Id                = 117
            Status            = "in_progress"
            CreatedMinutesAgo = 300
            UpdatedMinutesAgo = 2
        }
        $ahead = New-GhostCandidate @splatAhead
        $splatGhost = @{
            WorkflowRuns   = @($waiting)
            JobsByRun      = @{ "116" = @() }
            InProgressRuns = @($ahead)
        }

        $result = Invoke-TestGhost @splatGhost

        $result.Count | Should -Be 0
    }

    It "leaves a build alone whose build ahead reads queued while its jobs wait for runners, older than the whole page" {
        # GitHub reports a run's status from its least advanced job, so a started build whose
        # fleet jobs wait for runners reads "queued" (cli/cli#13972). Off the page, only the
        # queued listing and the jobs read for it show that the lane is working.
        $waiting = New-GhostCandidate -Id 118
        $splatAhead = @{
            Id                = 119
            CreatedMinutesAgo = 300
            UpdatedMinutesAgo = 40
        }
        $ahead = New-GhostCandidate @splatAhead
        $jobsByRun = @{
            "118" = @()
            "119" = @($script:AuthorizeJob, $script:FleetJob)
        }
        $splatGhost = @{
            WorkflowRuns = @($waiting)
            JobsByRun    = $jobsByRun
            QueuedRuns   = @($waiting, $ahead)
        }

        $result = Invoke-TestGhost @splatGhost

        $result.Count | Should -Be 0
    }

    It "leaves a build alone that waits behind an unmarked manual run whose jobs wait for runners" {
        # The unmarked dispatch is on the page but ineligible, so only the queued listing
        # brings its jobs.
        $splatWaiting = @{
            Id    = 125
            Actor = "potatoqualitee"
        }
        $waiting = New-GhostCandidate @splatWaiting
        $splatDispatch = @{
            Id                = 126
            Actor             = "potatoqualitee"
            TriggerEvent      = "workflow_dispatch"
            CreatedMinutesAgo = 60
            UpdatedMinutesAgo = 40
        }
        $dispatch = New-GhostCandidate @splatDispatch
        $jobsByRun = @{
            "125" = @()
            "126" = @($script:AuthorizeJob, $script:FleetJob)
        }
        $splatGhost = @{
            WorkflowRuns = @($waiting, $dispatch)
            JobsByRun    = $jobsByRun
            QueuedRuns   = @($waiting, $dispatch)
        }

        $result = Invoke-TestGhost @splatGhost

        $result.Count | Should -Be 0
    }

    It "leaves a build alone while a queued build of its lane has jobs nobody could read" {
        $waiting = New-GhostCandidate -Id 122
        $unread = New-GhostCandidate -Id 123 -CreatedMinutesAgo 300
        $splatGhost = @{
            WorkflowRuns = @($waiting)
            JobsByRun    = @{ "122" = @() }
            QueuedRuns   = @($waiting, $unread)
        }

        $result = Invoke-TestGhost @splatGhost

        $result.Count | Should -Be 0
    }

    It "still names a ghost that the queued listing carries as well" {
        # Ghosts read "queued" too; a job-less queued run holds no lane, its own included.
        $ghost = New-GhostCandidate -Id 124
        $otherGhost = New-GhostCandidate -Id 127 -CreatedMinutesAgo 6000
        $jobsByRun = @{
            "124" = @()
            "127" = @()
        }
        $splatGhost = @{
            WorkflowRuns = @($ghost)
            JobsByRun    = $jobsByRun
            QueuedRuns   = @($ghost, $otherGhost)
        }

        $result = Invoke-TestGhost @splatGhost

        $result | Should -Be @("124")
    }

    It "still names a ghost when only another lane is working" {
        $ghost = New-GhostCandidate -Id 105 -Actor "andreasjordan"
        $splatOther = @{
            Id                = 106
            Actor             = "niphlod"
            Status            = "in_progress"
            CreatedMinutesAgo = 10
            UpdatedMinutesAgo = 1
        }
        $other = New-GhostCandidate @splatOther
        $jobsByRun = @{
            "105" = @()
            "106" = @($script:AuthorizeJob)
        }
        $splatGhost = @{
            WorkflowRuns   = @($ghost, $other)
            JobsByRun      = $jobsByRun
            InProgressRuns = @($other)
        }

        $result = Invoke-TestGhost @splatGhost

        $result | Should -Be @("105")
    }

    It "treats a re-run of an old run as fresh, because a re-run keeps its created_at" {
        $splatRerun = @{
            Id                = 107
            CreatedMinutesAgo = 4000
            StartedMinutesAgo = 2
        }
        $rerun = New-GhostCandidate @splatRerun

        $result = Invoke-TestGhost -WorkflowRuns @($rerun) -JobsByRun @{ "107" = @() }

        $result.Count | Should -Be 0
    }

    It "never names a run whose jobs were not read" {
        $unread = New-GhostCandidate -Id 108

        $result = Invoke-TestGhost -WorkflowRuns @($unread) -JobsByRun @{ }

        $result.Count | Should -Be 0
    }

    It "never names a run whose time stamps cannot be read" {
        $garbled = New-GhostCandidate -Id 109
        foreach ($field in @("created_at", "run_started_at", "updated_at")) {
            $garbled.$field = "not a time"
        }

        $result = Invoke-TestGhost -WorkflowRuns @($garbled) -JobsByRun @{ "109" = @() }

        $result.Count | Should -Be 0
    }

    It "never names a completed run" {
        $done = New-GhostCandidate -Id 110 -Status "completed"

        $result = Invoke-TestGhost -WorkflowRuns @($done) -JobsByRun @{ "110" = @() }

        $result.Count | Should -Be 0
    }

    It "is switched off by a zero window" {
        $ghost = New-GhostCandidate -Id 111
        $splatGhost = @{
            WorkflowRuns = @($ghost)
            JobsByRun    = @{ "111" = @() }
            GhostMinutes = 0
        }

        $result = Invoke-TestGhost @splatGhost

        $result.Count | Should -Be 0
    }

    It "reads the DateTime stamps that Invoke-RestMethod delivers" {
        $old = New-GhostCandidate -Id 112
        $new = New-GhostCandidate -Id 113
        foreach ($field in @("created_at", "run_started_at", "updated_at")) {
            $old.$field = $script:Now.AddMinutes(-120).UtcDateTime
            $new.$field = $script:Now.AddMinutes(-5).UtcDateTime
        }

        $result = Invoke-TestGhost -WorkflowRuns @($old, $new) -JobsByRun @{ "112" = @(); "113" = @() }

        $result | Should -Be @("112")
    }

    It "lets the policy cool lanes that only ghosts held hot" {
        # The 2026-11-11 shape: a maintainer PR run and merge runs on development, all
        # queued for days without a single job.
        $splatPrGhost = @{
            Id                = 120
            Actor             = "andreasjordan"
            CreatedMinutesAgo = 5000
        }
        $prGhost = New-GhostCandidate @splatPrGhost
        $splatMergeGhost = @{
            Id                = 121
            Actor             = "potatoqualitee"
            CreatedMinutesAgo = 5000
            TriggerEvent      = "push"
            HeadBranch        = "development"
        }
        $mergeGhost = New-GhostCandidate @splatMergeGhost
        $runs = @($prGhost, $mergeGhost)
        $ghostIds = Invoke-TestGhost -WorkflowRuns $runs -JobsByRun @{ "120" = @(); "121" = @() }
        $remaining = @($runs | Where-Object { [string]$PSItem.id -notin $ghostIds })

        $held = Invoke-TestPolicy -WorkflowRuns $runs
        $cooled = Invoke-TestPolicy -WorkflowRuns $remaining

        $held.andreasjordan | Should -Be 10
        $held.potatoqualitee | Should -Be 10
        $cooled.andreasjordan | Should -Be 0
        $cooled.potatoqualitee | Should -Be 0
    }
}

Describe "Get-MarkedPushDispatch" {
    It "returns a new marked branch and SHA" {
        $event = New-PushEvent -Actor "potatoqualitee" -CreatedAt $script:Now.AddMinutes(-5) -Message "work [do ci]" -Sha "marked123" -Branch "feature"
        $splatDispatch = @{
            Events         = @($event)
            WorkflowRuns   = @()
            OptInPushUsers = $script:OptInPushUsers
            Marker         = "[do ci]"
            Cutoff         = $script:Now.AddMinutes(-60)
        }
        $result = Get-MarkedPushDispatch @splatDispatch
        $result.Ref | Should -Be "feature"
        $result.Sha | Should -Be "marked123"
    }

    It "does not dispatch when CI already has the head SHA" {
        $event = New-PushEvent -Actor "potatoqualitee" -CreatedAt $script:Now.AddMinutes(-5) -Message "[do ci]" -Sha "marked123"
        $run = New-CiRun -Actor "potatoqualitee" -Status "completed" -UpdatedAt $script:Now -TriggerEvent "workflow_dispatch" -Message "[do ci]" -Sha "marked123"
        $splatDispatch = @{
            Events         = @($event)
            WorkflowRuns   = @($run)
            OptInPushUsers = $script:OptInPushUsers
            Marker         = "[do ci]"
            Cutoff         = $script:Now.AddMinutes(-60)
        }
        Get-MarkedPushDispatch @splatDispatch | Should -BeNullOrEmpty
    }

    It "does not dispatch an unmarked potato push" {
        $event = New-PushEvent -Actor "potatoqualitee" -CreatedAt $script:Now.AddMinutes(-5)
        $splatDispatch = @{
            Events         = @($event)
            WorkflowRuns   = @()
            OptInPushUsers = $script:OptInPushUsers
            Marker         = "[do ci]"
            Cutoff         = $script:Now.AddMinutes(-60)
        }
        Get-MarkedPushDispatch @splatDispatch | Should -BeNullOrEmpty
    }
}

Describe "Get-VmssCapacityPlan" {
    It "repairs phantom capacity before scaling to the requested target" {
        $splatCapacity = @{
            NominalCapacity = 4
            ActualCapacity  = 0
            TargetCapacity  = 1
        }
        @(Get-VmssCapacityPlan @splatCapacity) | Should -Be @(0, 1)
    }

    It "repairs a partial allocation before filling the requested target" {
        $splatCapacity = @{
            NominalCapacity = 10
            ActualCapacity  = 6
            TargetCapacity  = 10
        }
        @(Get-VmssCapacityPlan @splatCapacity) | Should -Be @(6, 10)
    }

    It "does nothing when actual capacity already satisfies the target" {
        $splatCapacity = @{
            NominalCapacity = 1
            ActualCapacity  = 1
            TargetCapacity  = 1
        }
        @(Get-VmssCapacityPlan @splatCapacity) | Should -BeNullOrEmpty
    }
}

Describe "Get-FleetCapacityStep" {
    It "scales out in one compensated step despite phantom capacity" {
        $splatPhantom = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 9
            ActualCapacity    = 6
            TargetCapacity    = 10
        }
        Get-FleetCapacityStep @splatPhantom | Should -Be 13
    }

    It "does not mistake an in-flight scale-out for phantom capacity" {
        $splatInFlight = @{
            ProvisioningState = "Updating"
            NominalCapacity   = 10
            ActualCapacity    = 6
            TargetCapacity    = 10
        }
        Get-FleetCapacityStep @splatInFlight | Should -BeNullOrEmpty
    }

    It "treats a missing provisioning state as an operation in flight" {
        $splatMissing = @{
            ProvisioningState = ""
            NominalCapacity   = 9
            ActualCapacity    = 6
            TargetCapacity    = 10
        }
        Get-FleetCapacityStep @splatMissing | Should -BeNullOrEmpty
    }

    It "treats an unknown provisioning state as an operation in flight" {
        $splatUnknown = @{
            ProvisioningState = "SomeFutureArmState"
            NominalCapacity   = 9
            ActualCapacity    = 6
            TargetCapacity    = 10
        }
        Get-FleetCapacityStep @splatUnknown | Should -BeNullOrEmpty
    }

    It "keeps scaling out while churn mints fresh phantom capacity" {
        $splatChurn = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 7
            ActualCapacity    = 5
            TargetCapacity    = 20
        }
        Get-FleetCapacityStep @splatChurn | Should -Be 22
    }

    It "leaves a ceiling-pinned shortfall alone rather than delete live runners" {
        # A down-PATCH removes nominal-minus-newValue live members, so "reclaiming
        # headroom" here would kill 15 running VMs. The drift unwinds only at the
        # zero-crossing; until then the pinned lane just waits.
        $splatPinned = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 35
            ActualCapacity    = 20
            TargetCapacity    = 25
        }
        Get-FleetCapacityStep @splatPinned | Should -BeNullOrEmpty
    }

    It "leaves phantom capacity alone once demand is satisfied" {
        $splatQuiet = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 12
            ActualCapacity    = 10
            TargetCapacity    = 10
        }
        Get-FleetCapacityStep @splatQuiet | Should -BeNullOrEmpty
    }

    It "still recovers a failed scale set" {
        $splatFailed = @{
            ProvisioningState = "Failed"
            NominalCapacity   = 9
            ActualCapacity    = 6
            TargetCapacity    = 10
        }
        Get-FleetCapacityStep @splatFailed | Should -Be 13
    }

    It "emits nothing when settled capacity already matches the target" {
        $splatSettled = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 10
            ActualCapacity    = 10
            TargetCapacity    = 10
        }
        Get-FleetCapacityStep @splatSettled | Should -BeNullOrEmpty
    }

    It "still recovers a canceled scale set" {
        $splatCanceled = @{
            ProvisioningState = "Canceled"
            NominalCapacity   = 9
            ActualCapacity    = 6
            TargetCapacity    = 10
        }
        Get-FleetCapacityStep @splatCanceled | Should -Be 13
    }

    It "compensates from nominal even when actual runs ahead of it" {
        # 7 looks wrong next to 8 real instances, but creation is nominal-delta: Azure
        # makes newValue-minus-nominal VMs, so 7 creates exactly the 2 the target needs.
        $splatInverted = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 5
            ActualCapacity    = 8
            TargetCapacity    = 10
        }
        Get-FleetCapacityStep @splatInverted | Should -Be 7
    }

    It "normalizes an emptied fleet down to zero" {
        $splatDrained = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 3
            ActualCapacity    = 0
            TargetCapacity    = 0
        }
        Get-FleetCapacityStep @splatDrained | Should -Be 0
    }

    It "emits nothing when actual exceeds nominal and demand is met" {
        $splatSurplus = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 5
            ActualCapacity    = 8
            TargetCapacity    = 8
        }
        Get-FleetCapacityStep @splatSurplus | Should -BeNullOrEmpty
    }

    It "tolerates a nominal above the ceiling without crashing or reclaiming" {
        $splatRunaway = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 40
            ActualCapacity    = 16
            TargetCapacity    = 20
        }
        Get-FleetCapacityStep @splatRunaway | Should -BeNullOrEmpty
    }

    It "waits out a single drifted slot when pinned one short of the target" {
        # Reclaiming the slot would PATCH 35 down to 34 and delete a live runner to
        # free it. One target slot lost to drift is cheaper than one killed VM.
        $splatPinnedSlot = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 35
            ActualCapacity    = 34
            TargetCapacity    = 35
        }
        Get-FleetCapacityStep @splatPinnedSlot | Should -BeNullOrEmpty
    }

    It "skips the pass when nominal telemetry arrives negative" {
        $splatNegativeNominal = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = -1
            ActualCapacity    = 2
            TargetCapacity    = 10
        }
        Get-FleetCapacityStep @splatNegativeNominal | Should -BeNullOrEmpty
    }

    It "skips the pass when actual telemetry arrives negative" {
        $splatNegativeActual = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 5
            ActualCapacity    = -3
            TargetCapacity    = 10
        }
        Get-FleetCapacityStep @splatNegativeActual | Should -BeNullOrEmpty
    }

    It "emits nothing for an over-ceiling fleet with drift above it" {
        # There is no safe move here: 42-to-40 would delete two live members, and
        # clamping to the 35 ceiling would delete seven. The two-slot drift rides
        # along until the fleet empties and crosses zero.
        $splatOverCeilingActual = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 42
            ActualCapacity    = 40
            TargetCapacity    = 20
        }
        Get-FleetCapacityStep @splatOverCeilingActual | Should -BeNullOrEmpty
    }

    It "unwinds a ceiling-pinned nominal through the zero-crossing" {
        # With zero members a down-PATCH deletes nothing, so this is the one place
        # drift can be repaid: nominal drops to 0 and the next pass creates the
        # whole target from a clean slate.
        $splatPinnedEmpty = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 35
            ActualCapacity    = 0
            TargetCapacity    = 35
        }
        Get-FleetCapacityStep @splatPinnedEmpty | Should -Be 0
    }

    It "reclaims an empty fleet to zero instead of taking a ceiling-clipped step" {
        # Compensating here would PATCH to 35, which creates only five instances
        # against a target of ten and then pins there. With zero members the
        # reclaim is free, so the drift is repaid first and the next pass creates
        # the full target from a clean nominal.
        $splatClippedEmpty = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 30
            ActualCapacity    = 0
            TargetCapacity    = 10
        }
        Get-FleetCapacityStep @splatClippedEmpty | Should -Be 0
    }
}

Describe "Flexible VMSS capacity reconciliation" {
    BeforeEach {
        $script:ScaleCalls = @()
        $script:ProvisioningPolls = 0
        $script:SleepSeconds = @()

        function script:Invoke-NativeText {
            param(
                [string]$Tool,
                [string[]]$Arguments,
                [string]$Operation
            )

            $script:ScaleCalls += [pscustomobject]@{
                Tool      = $Tool
                Arguments = $Arguments
                Operation = $Operation
            }
        }

        function script:Start-Sleep {
            param([int]$Seconds)

            $script:SleepSeconds += $Seconds
        }

        function script:Get-FleetState {
            $script:ProvisioningPolls += 1
            [pscustomobject]@{
                Vms = @([pscustomobject]@{ provisioning = "Succeeded" })
            }
        }
    }

    It "normalizes phantom capacity before async scale-out and polls provisioning" {
        . (Get-ControllerCapacityPlanner)

        $splatCapacity = @{
            NominalCapacity = 4
            ActualCapacity  = 0
            TargetCapacity  = 1
            TransitionBusy  = 0
            ResourceGroup   = "test-rg"
            Vmss            = "test-vmss"
        }
        Invoke-VmssCapacityPlan @splatCapacity

        $script:ScaleCalls.Count | Should -Be 2
        $script:ScaleCalls[0].Tool | Should -Be "az"
        $script:ScaleCalls[0].Operation | Should -Be "normalize VMSS capacity to 0"
        $script:ScaleCalls[0].Arguments | Should -Be @(
            "vmss", "scale", "--resource-group", "test-rg", "--name", "test-vmss",
            "--new-capacity", "0", "--only-show-errors", "--output", "none"
        )
        $script:ScaleCalls[1].Operation | Should -Be "scale VMSS to 1"
        $script:ScaleCalls[1].Arguments | Should -Be @(
            "vmss", "scale", "--resource-group", "test-rg", "--name", "test-vmss",
            "--new-capacity", "1", "--only-show-errors", "--output", "none", "--no-wait"
        )
        $script:SleepSeconds | Should -Be @(20)
        $script:ProvisioningPolls | Should -Be 1
    }
}

Describe "Runner workflow policy wiring" {
    BeforeAll {
        $script:RunnerRoot = (Resolve-Path "$PSScriptRoot/..").Path
        $script:WorkflowRoot = (Resolve-Path "$PSScriptRoot/../../workflows").Path
        $script:CiWorkflow = Get-Content -Raw "$script:WorkflowRoot/ci-azure.yml"
        $script:ReconcileWorkflow = Get-Content -Raw "$script:WorkflowRoot/runner-reconcile.yml"
        $script:BoostWorkflow = Get-Content -Raw "$script:WorkflowRoot/runner-boost.yml"
        $script:Janitor = Get-Content -Raw "$script:RunnerRoot/janitor-runbook.ps1"
        $script:Readme = Get-Content -Raw "$script:RunnerRoot/README.md"
    }

    It "gates the self-hosted CI job behind potato authorization" {
        $script:CiWorkflow | Should -Match "(?s)authorize:.*Unmarked potato push.*fleet:.*needs: authorize.*test:.*needs: \[authorize, fleet\]"
        $script:CiWorkflow | Should -Match "\[do ci\]"
    }

    It "scopes that gate to controller dispatches so every merge to development runs" {
        # push only fires on development here, so the earlier "not a pull_request" form
        # skipped the entire suite on every merge -- authorize green, test skipped, run
        # green in ten seconds. The marker is only meant to stop an ordinary feature-branch
        # push, and those arrive as a controller dispatch carrying pool_user.
        $script:CiWorkflow | Should -Match "\`$CI_EVENT`" = `"workflow_dispatch`""
        $script:CiWorkflow | Should -Match "-n `"\`$CI_POOL_USER`""
        $script:CiWorkflow | Should -Not -Match "\`$CI_EVENT`" != `"pull_request`""
        $script:CiWorkflow | Should -Match "CI_POOL_USER: \S+\{\{ inputs\.pool_user \}\}"
    }

    It "skips a development push run only when a newer active run covers it" {
        $script:CiWorkflow | Should -Match ([regex]::Escape('"$CI_EVENT" = "push" ] && [ "$GITHUB_RUN_ATTEMPT" = "1"'))
        $script:CiWorkflow | Should -Match ([regex]::Escape('select(.run_number > (env.GITHUB_RUN_NUMBER | tonumber))'))
        $script:CiWorkflow | Should -Match ([regex]::Escape('select(.status != "completed")'))
    }

    It "starts no test job for an empty plan or for a plan that already passed on the same files" {
        # \x27 is the single quote of the workflow expression.
        $script:CiWorkflow | Should -Match "(?m)^    if: needs\.authorize\.outputs\.run-ci == \x27true\x27 && needs\.authorize\.outputs\.jobs != \x270\x27 && needs\.authorize\.outputs\.passed != \x27true\x27\r?$"
        $script:CiWorkflow | Should -Match "(?m)^      jobs: \`$\{\{ steps\.plan\.outputs\.jobs \}\}\r?$"
        $script:CiWorkflow | Should -Match "(?m)^      key: \`$\{\{ steps\.plan\.outputs\.key \}\}\r?$"
        $script:CiWorkflow | Should -Match "(?m)^      passed: \`$\{\{ steps\.passed\.outputs\.cache-hit \}\}\r?$"
        $script:CiWorkflow | Should -Match "(?m)^          `"jobs=\`$jobs`" >> \`$env:GITHUB_OUTPUT\r?$"
        $script:CiWorkflow | Should -Match "(?m)^          \`$jobs = @\(\`$matrix\.include\)\.Count\r?$"
    }

    It "looks for a passed plan only on the first attempt of a pull request run and never downloads it" {
        # The lookup is one step. A re-run is deliberate, and a key exists for pull requests only.
        $lookup = [regex]::Match($script:CiWorkflow, "(?s)      - name: Look for a passed run of the same tests on the same files\r?\n.*?\r?\n\r?\n").Value
        $lookup | Should -Match "(?m)^        if: steps\.plan\.outputs\.key != \x27\x27 && github\.run_attempt == 1\r?$"
        $lookup | Should -Match "(?m)^        id: passed\r?$"
        $lookup | Should -Match "(?m)^        continue-on-error: true\r?$"
        $lookup | Should -Match "(?m)^        uses: actions/cache/restore@[0-9a-f]{40} # v\d"
        $lookup | Should -Match "(?m)^          path: ci-azure-passed\r?$"
        $lookup | Should -Match "(?m)^          key: ci-azure-passed-\`$\{\{ steps\.plan\.outputs\.key \}\}\r?$"
        $lookup | Should -Match "(?m)^          lookup-only: true\r?$"
        $lookup | Should -Not -Match "restore-keys"
        $script:CiWorkflow | Should -Match "(?m)^          if \(\`$env:GITHUB_EVENT_NAME -eq `"pull_request`" -and \`$jobs\) \{\r?$"
        [regex]::Matches($script:CiWorkflow, "`"key=").Count | Should -Be 1
        # The key has to come from the planned merge commit and the plan itself.
        $script:CiWorkflow | Should -Match "(?m)^              `"key=\`$\(Get-AzureTestInputKey @splatKey\)`" >> \`$env:GITHUB_OUTPUT\r?$"
        $splatKey = [regex]::Match($script:CiWorkflow, "(?s)\`$splatKey = @\{\r?\n(.*?)\r?\n\s+\}").Groups[1].Value
        $splatKey | Should -Match "(?m)^\s+ModuleBase = \`$PWD\.Path\r?$"
        $splatKey | Should -Match "(?m)^\s+HeadSha    = \`$env:DBATOOLS_BUILD_SHA\r?$"
        $splatKey | Should -Match "(?m)^\s+Plan       = \`$json\r?$"
        $script:CiWorkflow | Should -Match "(?m)^          \`$json = \`$matrix \| ConvertTo-Json -Depth 5 -Compress\r?$"
        [regex]::Matches($script:CiWorkflow, "actions/cache/restore@").Count | Should -Be 1
    }

    It "records a passed plan in one place, after every test job of a pull request run succeeded" {
        # A record without that condition would let a failed or cancelled run stand for a pass.
        $record = [regex]::Match($script:CiWorkflow, "(?s)\r?\n  record:\r?\n.*").Value
        $record | Should -Match "(?m)^    needs: \[authorize, test\]\r?$"
        $record | Should -Match "(?m)^    if: github\.event_name == \x27pull_request\x27 && needs\.test\.result == \x27success\x27 && needs\.authorize\.outputs\.key != \x27\x27\r?$"
        $record | Should -Match "(?m)^        uses: actions/cache/save@[0-9a-f]{40} # v\d"
        $record | Should -Match "(?m)^          path: ci-azure-passed\r?$"
        $record | Should -Match "(?m)^          key: ci-azure-passed-\`$\{\{ needs\.authorize\.outputs\.key \}\}\r?$"
        $record | Should -Not -Match "always\(\)|continue-on-error|failure\(\)|cancelled\(\)"
        # A test job that tolerates a failed step would still report success to the record job.
        $test = [regex]::Match($script:CiWorkflow, "(?s)\r?\n  test:\r?\n.*?\r?\n  record:\r?\n").Value
        $test | Should -Match "(?m)^    needs: \[authorize, fleet\]\r?$"
        $test | Should -Not -Match "continue-on-error"
        [regex]::Matches($script:CiWorkflow, "actions/cache/save@").Count | Should -Be 1
        [regex]::Matches($script:CiWorkflow, "actions/cache@").Count | Should -Be 0
        # Lookup and record must name the same action release, or the entry formats can differ.
        $pins = [regex]::Matches($script:CiWorkflow, "actions/cache/(?:restore|save)@([0-9a-f]{40})") | ForEach-Object { $PSItem.Groups[1].Value }
        @($pins | Select-Object -Unique).Count | Should -Be 1
    }

    It "defines all four pool labels" {
        foreach ($pool in @("potatoqualitee", "andreasjordan", "niphlod", "community")) {
            $script:CiWorkflow | Should -Match ([regex]::Escape("'$pool'"))
        }
    }

    It "reconciles completions frequently with explicit limits" {
        $script:ReconcileWorkflow | Should -Match 'cron: "\*/5 \* \* \* \*"'
        $script:ReconcileWorkflow | Should -Match 'types: \[requested, completed\]'
        $script:ReconcileWorkflow | Should -Match 'MAX_RUNNERS: 35'
        $script:ReconcileWorkflow | Should -Match 'COMMUNITY_GRACE_MINUTES: 20'
        $script:ReconcileWorkflow | Should -Match 'BOOST_MINUTES: 20'
    }

    It "skips ordinary potato push nudges at the source" {
        $script:BoostWorkflow | Should -Match 'potatoqualitee push has no \[do ci\] marker'
    }

    It "keeps the Azure backstop aligned with the four-pool ceiling" {
        $script:Janitor | Should -Match '@\("potatoqualitee", "andreasjordan", "niphlod"\)'
        $script:Janitor | Should -Match 'MAX_RUNNERS is 35'
    }

    It "keeps the janitor warm floor aligned with the reconcile workflow" {
        # Explicit -match, not Should -Match: Pester's assertion does not publish
        # $Matches into the test scope, so capturing the captured group needs the
        # operator itself. Each -match overwrites $Matches, hence the interleaving.
        ($script:ReconcileWorkflow -match "WARM_FLOOR: (\d+)") | Should -BeTrue
        $workflowFloor = [int]$Matches[1]
        ($script:Janitor -match "\`$warmFloor = (\d+)") | Should -BeTrue
        [int]$Matches[1] | Should -Be $workflowFloor
    }

    It "documents that targeting and activation markers are unrelated" {
        $script:Readme | Should -Match '\(do <cmd>\).*\[do ci\].*compatible and unrelated'
    }
}

Describe "Get-RunnerDeprecationNotice" {
    BeforeAll {
        $script:LatestRelease = [pscustomobject]@{
            tag_name = "v2.339.0"
            html_url = "https://github.com/actions/runner/releases/tag/v2.339.0"
            body     = "- actions-runner-win-x64-2.339.0.zip <!-- BEGIN SHA win-x64 -->ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef0123456789<!-- END SHA win-x64 -->"
        }
    }

    It "stays quiet while GitHub has scheduled nothing for the version" {
        $splatQuiet = @{
            Version       = "2.338.2"
            Deprecation   = [pscustomobject]@{
                runner_version             = "2.338.2"
                registration_deprecates_at = $null
                runtime_deprecates_at      = $null
            }
            LatestRelease = $script:LatestRelease
            Now           = $script:Now
        }
        Get-RunnerDeprecationNotice @splatQuiet | Should -BeNullOrEmpty
    }

    It "takes the earlier of the two dates as the deadline, as Invoke-RestMethod hands them over" {
        # registration and runtime retirement both stop the fleet, because every VM registers fresh
        $splatEarlier = @{
            Version       = "2.338.2"
            Deprecation   = [pscustomobject]@{
                registration_deprecates_at = [DateTime]::SpecifyKind([DateTime]"2026-08-30T00:00:00", [DateTimeKind]::Utc)
                runtime_deprecates_at      = "2026-08-06T12:00:00Z"
            }
            LatestRelease = $script:LatestRelease
            Now           = $script:Now
        }
        $notice = Get-RunnerDeprecationNotice @splatEarlier
        $notice.Deadline | Should -Be ([DateTimeOffset]::Parse("2026-08-06T12:00:00Z"))
        $notice.DaysLeft | Should -Be 20
        $notice.Body | Should -Match "\| Jobs refused from \| 2026-08-06 12:00 UTC \|"
        $notice.Body | Should -Match "\| New runners refused from \| 2026-08-30 00:00 UTC \|"
        $notice.Body | Should -Match "\*\*20 day\(s\)\*\* from now"
    }

    It "names the version and hash of the latest release, ready to paste" {
        $splatPin = @{
            Version       = "2.338.2"
            Deprecation   = [pscustomobject]@{ runtime_deprecates_at = "2026-08-06T12:00:00Z" }
            LatestRelease = $script:LatestRelease
            Now           = $script:Now
        }
        $notice = Get-RunnerDeprecationNotice @splatPin
        $notice.Title | Should -Be "CI runner deprecation - GitHub retires actions runner 2.338.2"
        $notice.Body | Should -Match ([regex]::Escape("`$runnerVersion = `"2.339.0`""))
        $notice.Body | Should -Match ([regex]::Escape("`$runnerSha256 = `"abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789`""))
        $notice.Body | Should -Match ([regex]::Escape("https://github.com/actions/runner/releases/tag/v2.339.0"))
        $notice.Body | Should -Not -Match "`r"
    }

    It "says so when GitHub has published nothing newer than the retiring version" {
        $splatNothingNewer = @{
            Version       = "2.339.0"
            Deprecation   = [pscustomobject]@{ runtime_deprecates_at = "2026-08-06T12:00:00Z" }
            LatestRelease = $script:LatestRelease
            Now           = $script:Now
        }
        $notice = Get-RunnerDeprecationNotice @splatNothingNewer
        $notice.Body | Should -Match "published nothing newer than 2\.339\.0"
        $notice.Body | Should -Not -Match "``````powershell"
    }

    It "points at the releases page when the latest release could not be read" {
        $splatNoRelease = @{
            Version       = "2.338.2"
            Deprecation   = [pscustomobject]@{ runtime_deprecates_at = "2026-08-06T12:00:00Z" }
            LatestRelease = $null
            Now           = $script:Now
        }
        $notice = Get-RunnerDeprecationNotice @splatNoRelease
        $notice.Body | Should -Match ([regex]::Escape("https://github.com/actions/runner/releases/latest"))
        $notice.Body | Should -Match ([regex]::Escape("``.github/runners/image-scripts/step1-tools.ps1``"))
    }

    It "says the date has passed once it has" {
        $splatPassed = @{
            Version       = "2.335.1"
            Deprecation   = [pscustomobject]@{ runtime_deprecates_at = "2026-07-01T00:00:00Z" }
            LatestRelease = $script:LatestRelease
            Now           = $script:Now
        }
        $notice = Get-RunnerDeprecationNotice @splatPassed
        $notice.DaysLeft | Should -BeLessThan 0
        $notice.Body | Should -Match "That date has passed"
    }

    It "treats a date it cannot read as due now rather than staying quiet" {
        $splatGarbled = @{
            Version       = "2.338.2"
            Deprecation   = [pscustomobject]@{ runtime_deprecates_at = "soon-ish" }
            LatestRelease = $script:LatestRelease
            Now           = $script:Now
        }
        $notice = Get-RunnerDeprecationNotice @splatGarbled
        $notice.Deadline | Should -Be $script:Now
        $notice.Body | Should -Match "``soon-ish`` \(unreadable, treated as now\)"
    }

    It "shows a date it cannot read as inert text" {
        # a backtick, pipe or line break would break out of the code span or the table,
        # and an @ would mention someone
        $splatHostile = @{
            Version       = "2.338.2"
            Deprecation   = [pscustomobject]@{ runtime_deprecates_at = "x`` | @someone`n# heading $("y" * 60)" }
            LatestRelease = $script:LatestRelease
            Now           = $script:Now
        }
        $notice = Get-RunnerDeprecationNotice @splatHostile
        $row = @($notice.Body -split "`n" | Where-Object { $PSItem -like "| Jobs refused from |*" })
        $row.Count | Should -Be 1
        $row[0] | Should -Not -Match "@"
        $row[0] | Should -BeExactly "| Jobs refused from | ``x? ? ?someone?? heading $("y" * 16)...`` (unreadable, treated as now) |"
        ($row[0] -split "``").Count | Should -Be 3
        ($row[0] -split "\|").Count | Should -Be 4
        $notice.Body | Should -Not -Match "(?m)^# heading"
    }

    It "links only a release page of actions/runner" {
        $splatOddRelease = @{
            Version       = "2.338.2"
            Deprecation   = [pscustomobject]@{ runtime_deprecates_at = "2026-08-06T12:00:00Z" }
            LatestRelease = [pscustomobject]@{
                tag_name = "v2.339.0"
                html_url = "https://example.com/actions/runner/releases/tag/v2.339.0"
                body     = ""
            }
            Now           = $script:Now
        }
        $notice = Get-RunnerDeprecationNotice @splatOddRelease
        $notice.Body | Should -Not -Match "example\.com"
        $notice.Body | Should -Match ([regex]::Escape("https://github.com/actions/runner/releases/latest"))
    }

    It "gives every version's issue a title the wildcard form matches" {
        $pattern = Get-RunnerDeprecationTitle -Version "*"
        Get-RunnerDeprecationTitle -Version "2.338.2" | Should -BeLike $pattern
        "CI cost tracker" | Should -Not -BeLike $pattern
    }
}
