#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "FleetCore",
    $CommandName = "Get-ReleasedRunnerCount",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

BeforeAll {
    . "$PSScriptRoot/../runner-policy.ps1"
    Import-Module "$PSScriptRoot/../controller/Modules/FleetCore/FleetCore.psm1" -Force
}

AfterAll {
    Remove-Module -Name FleetCore -Force
}

Describe $CommandName -Tag UnitTests {
    BeforeEach {
        $script:Labels = @("self-hosted", "dbatools-modern", "dbatools-pool-potatoqualitee")
        $script:Matrix = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    id        = $PSItem
                    labels    = $script:Labels
                    status    = "queued"
                    runner_id = $null
                }
            })
        $script:splatRunnerCount = @{
            Pool  = "potatoqualitee"
            Limit = 10
            Jobs  = $script:Matrix
        }
    }

    It "requests a full released matrix in one batch and stops replacing completed jobs" {
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 10
        foreach ($job in $script:Matrix[0..3]) {
            $job.status = "completed"
        }
        foreach ($job in $script:Matrix[4..9]) {
            $job.status = "in_progress"
        }
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 6
        $script:Matrix[4].status = "completed"
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 5
    }

    It "requests just the retried job even with copied successes and a duplicate observation" {
        foreach ($job in $script:Matrix[0..8]) {
            $job.status = "completed"
        }
        $script:splatRunnerCount.Jobs += $script:Matrix[9]
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 1
        $script:Matrix[9].status = "completed"
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 0
    }

    It "keeps the community limit until fewer than five jobs remain" {
        $script:splatRunnerCount.Pool = "community"
        $script:splatRunnerCount.Limit = 5
        foreach ($job in $script:Matrix) {
            $job.labels = @("self-hosted", "dbatools-modern", "dbatools-pool-community")
        }
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 5
        foreach ($job in $script:Matrix[0..6]) {
            $job.status = "completed"
        }
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 3
    }

    It "does not provision for an empty queue, hosted authorization, approval or a green skip" {
        $script:splatRunnerCount.Jobs = @()
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 0
        $script:Matrix[0].labels = @("ubuntu-latest")
        $script:Matrix[0].status = "in_progress"
        $script:Matrix[1].status = "waiting"
        $script:Matrix[2].status = "pending"
        $script:Matrix[3].status = "requested"
        $script:Matrix[4].status = "completed"
        $script:splatRunnerCount.Jobs = $script:Matrix[0..4]
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 0
    }

    It "routes by the resolved label and keeps mixed pools separate" {
        $script:Matrix[0].labels = @("self-hosted", "dbatools-modern", "dbatools-pool-community")
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 9
        $script:splatRunnerCount.Pool = "community"
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 1
    }

    It "distinguishes an uncertain assignment from a known empty lane" {
        $script:Matrix[0].labels += "dbatools-pool-community"
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -BeNullOrEmpty
        $script:Matrix[0].labels = $script:Labels
        $script:Matrix[0].status = "unknown"
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -BeNullOrEmpty
    }

    It "counts a busy runner once and holds on a claim or completion race" {
        $script:splatRunnerCount.Jobs = $script:Matrix[0..1]
        $script:splatRunnerCount.BusyRunnerId = @()
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 2
        $script:splatRunnerCount.BusyRunnerId = @("23")
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -BeNullOrEmpty
        $script:Matrix[0].status = "in_progress"
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -BeNullOrEmpty
        $script:Matrix[0].runner_id = 23
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 2
        $script:splatRunnerCount.BusyRunnerId = @("25")
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -BeNullOrEmpty
        $script:splatRunnerCount.BusyRunnerId = @("23")
        $script:Matrix[0].status = "completed"
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -BeNullOrEmpty
        $script:splatRunnerCount.BusyRunnerId = @()
        Get-ReleasedRunnerCount @script:splatRunnerCount | Should -Be 1
    }

    It "buys only missing slots, waits for Azure and never scales a live fleet down by capacity" {
        $script:splatRunnerCount.Jobs = $script:Matrix[0..1]
        $splatStep = @{
            ProvisioningState = "Succeeded"
            NominalCapacity   = 1
            ActualCapacity    = 1
            TargetCapacity    = Get-ReleasedRunnerCount @script:splatRunnerCount
        }
        Get-FleetCapacityStep @splatStep | Should -Be 2
        $splatStep.ProvisioningState = "Updating"
        $splatStep.NominalCapacity = 2
        Get-FleetCapacityStep @splatStep | Should -BeNullOrEmpty
        $splatStep.ProvisioningState = "Succeeded"
        $splatStep.ActualCapacity = 2
        Get-FleetCapacityStep @splatStep | Should -BeNullOrEmpty
        $script:Matrix[0].status = "completed"
        $splatStep.TargetCapacity = Get-ReleasedRunnerCount @script:splatRunnerCount
        Get-FleetCapacityStep @splatStep | Should -BeNullOrEmpty
    }
}

Describe "Pool selection and reconciliation" -Tag UnitTests {
    BeforeEach {
        InModuleScope FleetCore {
            $script:Fleet = @{
                RunnerLabel     = "dbatools-modern"
                PoolLabelPrefix = "dbatools-pool-"
                Maintainers     = @("potatoqualitee", "andreasjordan", "niphlod")
                MaintainerCount = 10
                CommunityCount  = 5
                MaxRunners      = 35
                DemandPools     = @("potatoqualitee", "community")
                DryRun          = $true
            }
            $script:splatPlan = @{
                Desired = [ordered]@{
                    potatoqualitee = 0
                    andreasjordan  = 10
                    niphlod        = 0
                    community      = 0
                }
                State   = @{
                    Vms     = @()
                    Runners = @()
                }
                Jobs    = @(1..10 | ForEach-Object {
                        [pscustomobject]@{
                            id        = $PSItem
                            status    = "queued"
                            runner_id = $null
                            labels    = @("self-hosted", "dbatools-modern", "dbatools-pool-potatoqualitee")
                        }
                    })
            }
        }
    }

    It "leaves every legacy target intact by default" {
        $defaults = Import-PowerShellDataFile -Path "$PSScriptRoot/../controller/fleet-config.psd1"
        $defaults["DEMAND_POOLS"] | Should -BeNullOrEmpty
        InModuleScope FleetCore {
            $script:Fleet.DemandPools = @()
            $script:splatPlan.Desired.community = 3
            $plan = Read-FleetPoolPlan -Desired $script:splatPlan.Desired -State $script:splatPlan.State
            $plan.Desired.andreasjordan | Should -Be 10
            $plan.Desired.community | Should -Be 3
            $plan.UncertainPools | Should -BeNullOrEmpty
        }
    }

    It "saves the early job scan for VMs that still need assignment or registration" {
        InModuleScope FleetCore {
            $state = $script:splatPlan.State
            Test-FleetAllocationNeeded -State $state | Should -BeFalse
            $state.Vms = @(@{ name = "fresh" })
            Test-FleetAllocationNeeded -State $state | Should -BeTrue
            $state.Runners = @(
                [pscustomobject]@{
                    name   = "fresh"
                    status = "online"
                }
            )
            Test-FleetAllocationNeeded -State $state | Should -BeFalse
            $state.Runners[0].status = "offline"
            Test-FleetAllocationNeeded -State $state | Should -BeTrue
        }
    }

    It "sizes a full matrix, a single retry, and a completed run while preserving unselected targets" {
        InModuleScope FleetCore {
            $plan = Get-FleetPoolPlan @script:splatPlan
            $plan.Desired.potatoqualitee | Should -Be 10
            $plan.Desired.andreasjordan | Should -Be 10
            foreach ($job in $script:splatPlan.Jobs[0..8]) {
                $job.status = "completed"
            }
            $plan = Get-FleetPoolPlan @script:splatPlan
            $plan.Desired.potatoqualitee | Should -Be 1
            $script:splatPlan.Jobs[9].status = "completed"
            $plan = Get-FleetPoolPlan @script:splatPlan
            $plan.Desired.potatoqualitee | Should -Be 0
            $plan.Desired.andreasjordan | Should -Be 10
            $plan.UncertainPools | Should -BeNullOrEmpty
        }
    }

    Context "Community jobs and unallocated machines" {
        BeforeEach {
            InModuleScope FleetCore {
                $script:splatPlan.Desired.andreasjordan = 0
                $script:poolLabels = @("self-hosted", "dbatools-modern", "dbatools-pool-community")
                foreach ($job in $script:splatPlan.Jobs) {
                    $job.labels = $script:poolLabels
                }
                $script:state = $script:splatPlan.State
                $script:state.Vms = @(1..5 | ForEach-Object {
                        [pscustomobject]@{
                            name         = "vm-$PSItem"
                            created      = $PSItem
                            provisioning = "Succeeded"
                            tags         = if ($PSItem -le 4) { @{ runnerPool = "community" } }
                        }
                    })
            }
        }

        It "caps ten queued community jobs at five" {
            InModuleScope FleetCore {
                $plan = Get-FleetPoolPlan @script:splatPlan
                $plan.Desired.community | Should -Be 5
                $plan.Desired.potatoqualitee | Should -Be 0
            }
        }

        It "holds three tagged members on a conflicting job assignment" {
            InModuleScope FleetCore {
                $script:state.Vms = $script:state.Vms[0..2]
                $script:splatPlan.Jobs[0].status = "in_progress"
                $script:splatPlan.Jobs[0].runner_id = 1
                $plan = Get-FleetPoolPlan @script:splatPlan
                $plan.Desired.community | Should -Be 3
                $plan.UncertainPools | Should -Contain "community"
            }
        }

        It "preserves a fresh fifth VM through a claim race and assigns it without buying a replacement" {
            InModuleScope FleetCore {
                $script:splatPlan.Jobs = $script:splatPlan.Jobs[0..4]
                $script:state.Runners = @(1..4 | ForEach-Object {
                        $job = $script:splatPlan.Jobs[$PSItem - 1]
                        $job.status = "in_progress"
                        $job.runner_id = $PSItem
                        [pscustomobject]@{
                            id     = $PSItem
                            name   = "vm-$PSItem"
                            busy   = $PSItem -le 3
                            status = "online"
                            labels = @($script:poolLabels | ForEach-Object { @{ name = $PSItem } })
                        }
                    })
                $held = Get-FleetPoolPlan @script:splatPlan
                $held.UncertainPools | Should -Contain "community"
                $held.Desired.community | Should -Be 4
                $allocation = Get-UnallocatedVmPlan -State $script:state -Plan $held
                $allocation.Surplus | Should -BeNullOrEmpty
                $allocation.Assignments | Should -BeNullOrEmpty
                Get-PoolRegistration -State $script:state -Desired $held.Desired | Should -BeNullOrEmpty

                $script:state.Runners[3].busy = $true
                $stable = Get-FleetPoolPlan @script:splatPlan
                $stable.UncertainPools | Should -BeNullOrEmpty
                $stable.Desired.community | Should -Be 5
                $allocation = Get-UnallocatedVmPlan -State $script:state -Plan $stable
                $allocation.Surplus | Should -BeNullOrEmpty
                $allocation.Assignments.Count | Should -Be 1
                $allocation.Assignments[0].Vm.name | Should -Be "vm-5"
                $allocation.Assignments[0].Pool | Should -Be "community"
                $assignment = $allocation.Assignments[0]
                $assignment.Vm.tags = @{ runnerPool = $assignment.Pool }
                $registrations = @(Get-PoolRegistration -State $script:state -Desired $stable.Desired)
                $registrations.Count | Should -Be 1
                $registrations[0].Vm.name | Should -Be "vm-5"
                $registrations[0].Labels | Should -Be "dbatools-modern,dbatools-pool-community"
                $splatStep = @{
                    ProvisioningState = "Succeeded"
                    NominalCapacity   = 5
                    ActualCapacity    = $script:state.Vms.Count
                    TargetCapacity    = ($stable.Desired.Values | Measure-Object -Sum).Sum
                }
                Get-FleetCapacityStep @splatStep | Should -BeNullOrEmpty
            }
        }

        It "identifies only the surplus VM from a reliable allocation snapshot" {
            InModuleScope FleetCore {
                $script:splatPlan.Jobs = @()
                $plan = Get-FleetPoolPlan @script:splatPlan
                $surplus = @(Set-UnallocatedVmPool -State $script:state -Plan $plan)
                $surplus.Count | Should -Be 1
                $surplus[0] | Should -Be "vm-5"
            }
        }
    }

    Context "Reduced fleet ceiling" {
        BeforeEach {
            InModuleScope FleetCore {
                $script:Fleet.MaxRunners = 10
                $script:Fleet.DemandPools = @("potatoqualitee", "andreasjordan")
                $script:splatPlan.Jobs = $script:splatPlan.Jobs[0..1]
                $script:splatPlan.Jobs[1].labels = @("self-hosted", "dbatools-modern", "dbatools-pool-andreasjordan")
                $script:splatPolicy = @{
                    WorkflowRuns            = @($script:Fleet.DemandPools | ForEach-Object {
                            @{
                                actor  = @{ login = $PSItem }
                                event  = "pull_request"
                                status = "queued"
                            }
                        })
                    Maintainers             = $script:Fleet.Maintainers
                    OptInPushUsers          = @("potatoqualitee")
                    MaintainerCount         = 10
                    MaintainerWindowMinutes = 60
                    CommunityCount          = 5
                    CommunityGraceMinutes   = 20
                    MaxRunners              = 10
                    Marker                  = "[do ci]"
                    Now                     = [DateTimeOffset]::UtcNow
                    DemandPools             = $script:Fleet.DemandPools
                }
            }
        }

        It "allows two retries even though their legacy targets would total twenty" {
            InModuleScope FleetCore {
                $script:splatPlan.Desired = Get-DesiredRunnerPools @script:splatPolicy
                $plan = Get-FleetPoolPlan @script:splatPlan
                $plan.Desired.potatoqualitee | Should -Be 1
                $plan.Desired.andreasjordan | Should -Be 1
                ($plan.Desired.Values | Measure-Object -Sum).Sum | Should -Be 2
                $script:splatPolicy.DemandPools = @()
                { Get-DesiredRunnerPools @script:splatPolicy } | Should -Throw "*20 runners*MAX_RUNNERS is 10*"
            }
        }

        It "enforces the limit after including a hot legacy community lane" {
            InModuleScope FleetCore {
                $script:splatPolicy.DirectTriggerActor = "contributor"
                $script:splatPolicy.PoolJobDemand = @{ community = 5 }
                $script:splatPlan.Desired = Get-DesiredRunnerPools @script:splatPolicy
                $plan = Get-FleetPoolPlan @script:splatPlan
                $plan.Desired.community | Should -Be 5
                ($plan.Desired.Values | Measure-Object -Sum).Sum | Should -Be 7
                $script:Fleet.MaxRunners = 6
                { Get-FleetPoolPlan @script:splatPlan } | Should -Throw "*7 runners*MAX_RUNNERS is 6*"
            }
        }
    }
}

Describe "GitHub inventory page validation" -Tag UnitTests {
    BeforeEach {
        InModuleScope FleetCore {
            $script:listing = @{
                Collection = "runners"
                PageSize   = 1
                Total      = $null
                Items      = [ordered]@{}
            }
            $first = @{
                total_count = 2
                runners     = @(@{ id = 1 })
            }
            Add-FleetGitHubPage -Listing $script:listing -Response $first
        }
    }

    It "refuses an empty last page when another runner was counted" {
        InModuleScope FleetCore {
            $last = @{
                total_count = 2
                runners     = @()
            }
            { Add-FleetGitHubPage -Listing $script:listing -Response $last } | Should -Throw "*Incomplete runners*"
        }
    }

    It "refuses a duplicate runner or a moving inventory" {
        InModuleScope FleetCore {
            $last = @{
                total_count = 2
                runners     = @(@{ id = 1 })
            }
            { Add-FleetGitHubPage -Listing $script:listing -Response $last } | Should -Throw "*duplicate ID*"
            $last.total_count = 1
            { Add-FleetGitHubPage -Listing $script:listing -Response $last } | Should -Throw "*Incomplete runners*"
        }
    }
}

Describe "Released job allocation against GitHub Actions" -Tag IntegrationTests {
    BeforeAll {
        InModuleScope FleetCore {
            $script:Fleet = @{
                Repo            = "dataplat/dbatools"
                CiWorkflow      = "ci-azure.yml"
                RunnerLabel     = "dbatools-modern"
                PoolLabelPrefix = "dbatools-pool-"
                Maintainers     = @("potatoqualitee", "andreasjordan", "niphlod")
                MaintainerCount = 10
                CommunityCount  = 5
                MaxRunners      = 35
                GitHubToken     = $env:GITHUB_TOKEN
                DemandPools     = @("potatoqualitee", "andreasjordan", "niphlod", "community")
            }
            $script:emptyState = @{
                Vms     = @()
                Runners = @()
            }
        }
    }

    It "replays the release and completion of the same real PR matrix" {
        InModuleScope FleetCore {
            $listing = Invoke-GhJson -Path "repos/dataplat/dbatools/actions/workflows/ci-azure.yml/runs?event=pull_request&status=success&per_page=5" -Operation "read successful CI runs"
            $matrix = @()
            foreach ($run in $listing.workflow_runs) {
                $path = "repos/dataplat/dbatools/actions/runs/$($run.id)/attempts/1/jobs"
                $splatPages = @{
                    Path       = $path
                    Collection = "jobs"
                    PageSize   = 5
                }
                $jobs = @(Get-FleetGitHubItem @splatPages)
                $matrix = @($jobs | Where-Object { $PSItem.labels -contains "dbatools-modern" -and $PSItem.runner_id })
                if ($matrix -and $jobs.Count -gt $splatPages.PageSize) {
                    break
                }
            }
            $jobs.Count | Should -BeGreaterThan $splatPages.PageSize
            $matrix.Count | Should -BeGreaterThan 0
            $pool = Get-CiRunLane -Run $run -Maintainers $script:Fleet.Maintainers
            $cap = if ($pool -eq "community") { 5 } else { 10 }
            $splatReplay = @{
                Desired = [ordered]@{}
                State   = $script:emptyState
                Jobs    = $jobs
            }
            $finished = Get-FleetPoolPlan @splatReplay
            $finished.UncertainPools | Should -BeNullOrEmpty
            $finished.Desired[$pool] | Should -Be 0

            # Reconstruct the release from the actual job IDs and resolved labels.
            $splatReplay.Jobs = @($matrix | ForEach-Object {
                    @{
                        id     = $PSItem.id
                        labels = $PSItem.labels
                        status = "queued"
                    }
                })
            $released = Get-FleetPoolPlan @splatReplay
            $released.UncertainPools | Should -BeNullOrEmpty
            $released.Desired[$pool] | Should -Be ([math]::Min($cap, $matrix.Count))
        }
    }

    It "counts the live unassigned queue exactly and preserves unselected targets" {
        InModuleScope FleetCore {
            $script:Fleet.DemandPools = @("potatoqualitee", "community")
            $jobs = @(Get-ReleasedCiJob | Where-Object { $PSItem.status -eq "queued" -and -not $PSItem.runner_id })
            $splatQueue = @{
                Desired = [ordered]@{ andreasjordan = 10 }
                State   = $script:emptyState
                Jobs    = $jobs
            }
            $plan = Get-FleetPoolPlan @splatQueue
            $plan.UncertainPools | Should -BeNullOrEmpty
            $maintainer = @($jobs | Where-Object { $PSItem.labels -contains "dbatools-pool-potatoqualitee" })
            $community = @($jobs | Where-Object { $PSItem.labels -contains "dbatools-pool-community" })
            $plan.Desired.potatoqualitee | Should -Be ([math]::Min(10, $maintainer.Count))
            $plan.Desired.community | Should -Be ([math]::Min(5, $community.Count))
            $plan.Desired.andreasjordan | Should -Be 10
        }
    }
}
