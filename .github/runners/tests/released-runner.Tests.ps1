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

    It "refuses further controller operations after losing the fleet lease" {
        InModuleScope FleetCore {
            $script:Fleet.Lease = @{ Deadline = [Environment]::TickCount64 - 1 }
            { Invoke-WithRetry -Operation "read inventory" -Action { "unexpected" } } | Should -Throw "*Fleet lease lost*"
            $script:Fleet.Lease.Deadline = [Environment]::TickCount64 + 50000
            Invoke-WithRetry -Operation "read inventory" -Action { "ok" } | Should -Be "ok"
        }
    }

    It "repairs only a missing tag from an unambiguous busy runner and waits for Azure confirmation" {
        InModuleScope FleetCore {
            $state = $script:splatPlan.State
            $state.Vms = @(
                @{ name = "busy"; tags = @{} }
                @{ name = "other"; tags = @{ runnerPool = "community" } }
                @{ name = "ambiguous"; tags = @{} }
                @{ name = "idle"; tags = @{} }
            )
            $poolLabel = @{ name = "dbatools-pool-potatoqualitee" }
            $state.Runners = @(
                @{ name = "busy"; busy = $true; labels = @($poolLabel) }
                @{ name = "other"; busy = $true; labels = @($poolLabel) }
                @{ name = "ambiguous"; busy = $true; labels = @($poolLabel, @{ name = "dbatools-pool-community" }) }
                @{ name = "idle"; busy = $false; labels = @($poolLabel) }
            )
            $script:Fleet.DryRun | Should -BeTrue
            $decisions = @(Repair-BusyRunnerPool -State $state 6>&1)
            $decisions.Count | Should -Be 1
            $decisions[0].ToString() | Should -Be "DECISION tag vm=busy pool=potatoqualitee"
            $state.Runners = @($state.Runners[0])
            $state.Runners[0].id = 123
            $script:splatPlan.Jobs[0].status = "in_progress"
            $script:splatPlan.Jobs[0].runner_id = 123
            $plan = Get-FleetPoolPlan @script:splatPlan
            $plan.UncertainPools | Should -Contain "potatoqualitee"
            $state.Vms[0].tags.runnerPool | Should -BeNullOrEmpty
            $state.Vms[0].tags.runnerPool = "potatoqualitee"
            $plan = Get-FleetPoolPlan @script:splatPlan
            $plan.UncertainPools | Should -Not -Contain "potatoqualitee"
        }
    }

    It "does not allocate, credit or register deleted VMs returned by a stale Azure listing" {
        InModuleScope FleetCore {
            $state = $script:splatPlan.State
            $state.Vms = @(
                @{ name = "removed-untagged"; tags = @{}; created = 1 }
                @{ name = "available"; tags = @{}; created = 2 }
                @{ name = "removed"; tags = @{ runnerPool = "community" }; provisioning = "Succeeded" }
                @{ name = "fresh"; tags = @{ runnerPool = "community" }; provisioning = "Succeeded" }
            )
            $script:Fleet.DeletedVms = New-Object -TypeName "System.Collections.Generic.HashSet[string]"
            $null = $script:Fleet.DeletedVms.Add("removed")
            $null = $script:Fleet.DeletedVms.Add("removed-untagged")
            $allocation = Get-UnallocatedVmPlan -State $state -Plan @{ Desired = @{ community = 3 } }
            $allocation.Assignments.Count | Should -Be 1
            $allocation.Assignments[0].Vm.name | Should -Be "available"
            $allocation.Missing | Should -Be 1
            $allocation.Surplus | Should -BeNullOrEmpty
            $tasks = @(Get-PoolRegistration -State $state -Desired @{ community = 2 })
            $tasks.Count | Should -Be 1
            $tasks[0].Vm.name | Should -Be "fresh"
            $plan = @{ Desired = @{ community = 1 } }
            Get-FleetTrimCandidate -State $state -Plan $plan | Should -BeNullOrEmpty
            $plan.Desired.community = 0
            $trim = @(Get-FleetTrimCandidate -State $state -Plan $plan)
            $trim.Count | Should -Be 1
            $trim[0].Vm.name | Should -Be "fresh"
        }
    }

    BeforeDiscovery {
        $directions = @(
            @{ Own = "dbatools-modern"; Other = "dbatools-modern-msdn" }
            @{ Own = "dbatools-modern-msdn"; Other = "dbatools-modern" }
        )
    }

    It "keeps <Own> responsive while <Other> is running" -ForEach $directions {
        InModuleScope FleetCore -Parameters $PSItem {
            param($Own, $Other)
            $script:Fleet.RunnerLabel = $Own
            $script:Fleet.RunnerLabels = @($Own, $Other)
            Mock Get-ReleasedCiRun { @{ id = 42; run_attempt = 1 } }
            Mock Get-FleetGitHubItem {
                @{
                    id          = 10
                    run_id      = 42
                    run_attempt = 1
                    status      = "in_progress"
                    runner_id   = 7
                    labels      = @("self-hosted", $script:Fleet.RunnerLabels[1], "dbatools-pool-community")
                }
                @{
                    id          = 11
                    run_id      = 42
                    run_attempt = 1
                    status      = "queued"
                    labels      = @("self-hosted", $script:Fleet.RunnerLabel, "dbatools-pool-community")
                }
            }
            $plan = Read-FleetPoolPlan -Desired $script:splatPlan.Desired -State $script:splatPlan.State
            $plan.UncertainPools | Should -BeNullOrEmpty
            $plan.Desired.community | Should -Be 1
            @(Get-ReleasedCiJob).id | Should -Be 11
        }
    }

    It "holds <Own> on ambiguous and unknown labels" -ForEach $directions {
        InModuleScope FleetCore -Parameters $PSItem {
            param($Own, $Other)
            $script:Fleet.RunnerLabel = $Own
            $script:Fleet.RunnerLabels = @($Own, $Other)
            $job = $script:splatPlan.Jobs[0]
            $script:splatPlan.Jobs = @($job)
            $job.labels = @("self-hosted", $Other, "dbatools-pool-community")
            (Get-FleetPoolPlan @script:splatPlan).UncertainPools | Should -Contain "community"
            $job.labels = @("self-hosted", $Own, $Other, "dbatools-pool-community")
            (Get-FleetPoolPlan @script:splatPlan).UncertainPools | Should -Contain "community"
            $job.labels = @("self-hosted", "dbatools-modern-typo", "dbatools-pool-community")
            (Get-FleetPoolPlan @script:splatPlan).UncertainPools | Should -Contain "community"
        }
    }

    It "classifies only explicitly known base labels" {
        InModuleScope FleetCore {
            $splatOwner = @{
                RunnerLabel  = "one"
                RunnerLabels = @("one", "two")
            }
            Get-FleetJobOwner @splatOwner -Labels "one" | Should -Be "own"
            Get-FleetJobOwner @splatOwner -Labels "two" | Should -Be "foreign"
            Get-FleetJobOwner @splatOwner -Labels "one", "two" | Should -Be "malformed"
            Get-FleetJobOwner @splatOwner -Labels "other" | Should -Be "none"
            Get-FleetJobOwner -RunnerLabel "one" -Labels "two" | Should -Be "none"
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

    It "detects VMs that still need assignment or registration" {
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

        It "lets the last idle VM drain before a clipped purchase and then requests all 15 slots" {
            InModuleScope FleetCore {
                $script:Fleet.DemandPools = @("community")
                $script:splatPlan.Desired.andreasjordan = 10
                $script:splatPlan.Jobs = $script:splatPlan.Jobs[0..4]
                $script:state.Vms = @(@{ name = "last"; tags = @{ runnerPool = "potatoqualitee" } })
                $script:state.Runners = @(@{ name = "last"; status = "online"; busy = $false })
                $inventory = @{
                    State             = $script:state
                    Nominal           = 34
                    ProvisioningState = "Succeeded"
                }
                $plan = Get-FleetPoolPlan @script:splatPlan
                $allocation = Get-UnallocatedVmPlan -State $script:state -Plan $plan
                $allocation.Missing | Should -Be 15
                $growth = Get-FleetGrowthStep -Snapshot $inventory -Allocation $allocation
                $growth | Should -BeNullOrEmpty
                $trim = @(Get-FleetTrimCandidate -State $script:state -Plan $plan)
                $trim.Count | Should -Be 1
                $trim[0].Vm.name | Should -Be "last"

                $splatFinal = @{
                    Snapshot    = $inventory
                    Target      = ($plan.Desired.Values | Measure-Object -Sum).Sum
                    EarlyGrowth = $growth
                }
                # A claim during cleanup means the VM must stay. Take the last
                # slot, but defer if ARM is just repeating a completed delete.
                $script:state.Runners[0].busy = $true
                $busy = Get-UnallocatedVmPlan -State $script:state -Plan $plan
                Get-FleetGrowthStep -Snapshot $inventory -Allocation $busy | Should -Be 35
                $script:Fleet.DeletedVms = New-Object -TypeName "System.Collections.Generic.HashSet[string]"
                $splatRemove = @{
                    State  = $script:state
                    Vm     = $trim[0].Vm
                    Reason = $trim[0].Reason
                }
                $script:Fleet.DryRun | Should -BeTrue
                Remove-FleetVm @splatRemove
                $script:Fleet.DeletedVms.Count | Should -Be 0
                Get-FleetFinalCapacityStep @splatFinal | Should -Be 35
                $script:state.Runners[0].busy = $false
                Remove-FleetVm @splatRemove
                $script:Fleet.DeletedVms.Count | Should -Be 1
                Get-FleetFinalCapacityStep @splatFinal | Should -BeNullOrEmpty

                $script:state.Vms = @()
                $script:state.Runners = @()
                $refreshed = Get-FleetPoolPlan @script:splatPlan
                $splatFinal.Target = ($refreshed.Desired.Values | Measure-Object -Sum).Sum
                Get-FleetFinalCapacityStep @splatFinal | Should -Be 0
                $inventory.Nominal = 0
                Get-FleetFinalCapacityStep @splatFinal | Should -Be 15
            }
        }

        It "keeps startup credit but waits for the last warm VM probe before filling the scale set" {
            InModuleScope FleetCore {
                $script:Fleet.DemandPools = @("community")
                $script:splatPlan.Desired.andreasjordan = 10
                $script:splatPlan.Jobs = $script:splatPlan.Jobs[0..4]
                $script:state.Vms = @(
                    @{ name = "last"; tags = @{ runnerPool = "andreasjordan" }; provisioning = "Succeeded" }
                )
                $inventory = @{
                    State             = $script:state
                    Nominal           = 34
                    ProvisioningState = "Succeeded"
                }
                $plan = Get-FleetPoolPlan @script:splatPlan
                $probes = @(Get-PoolRegistration -State $script:state -Desired $plan.Desired)
                $probes.Count | Should -Be 1
                $probes[0].Vm.name | Should -Be "last"
                $allocation = Get-UnallocatedVmPlan -State $script:state -Plan $plan
                $allocation.Missing | Should -Be 14
                $growth = Get-FleetGrowthStep -Snapshot $inventory -Allocation $allocation
                $growth | Should -BeNullOrEmpty

                # Even exactly 14 free slots cannot cover 15 if the probe
                # discovers a spent VM. With 15 free, buy only the 14 missing.
                $inventory.Nominal = 21
                Get-FleetGrowthStep -Snapshot $inventory -Allocation $allocation | Should -BeNullOrEmpty
                $inventory.Nominal = 20
                Get-FleetGrowthStep -Snapshot $inventory -Allocation $allocation | Should -Be 34
                $inventory.Nominal = 34
                $splatFinal = @{
                    Snapshot    = $inventory
                    Target      = ($plan.Desired.Values | Measure-Object -Sum).Sum
                    EarlyGrowth = $growth
                }
                # An inconclusive probe must not turn into the same clipped
                # purchase at the end of the pass.
                Get-FleetFinalCapacityStep @splatFinal | Should -BeNullOrEmpty
                $script:state.Runners = @(@{ name = "last"; status = "offline"; busy = $false })
                $offline = Get-UnallocatedVmPlan -State $script:state -Plan $plan
                Get-FleetGrowthStep -Snapshot $inventory -Allocation $offline | Should -BeNullOrEmpty
                Get-FleetFinalCapacityStep @splatFinal | Should -BeNullOrEmpty

                # A survivor prevents reclaim. A spent VM allows it only
                # after it really disappears from inventory.
                $script:state.Runners = @(@{ name = "last"; status = "online"; busy = $false })
                Get-FleetFinalCapacityStep @splatFinal | Should -Be 35
                $ready = Get-UnallocatedVmPlan -State $script:state -Plan $plan
                Get-FleetGrowthStep -Snapshot $inventory -Allocation $ready | Should -Be 35
                $script:state.Runners = @()
                $script:state.Vms = @()
                Get-FleetFinalCapacityStep @splatFinal | Should -Be 0
                $inventory.Nominal = 0
                Get-FleetFinalCapacityStep @splatFinal | Should -Be 15
            }
        }

        It "only treats a newly creating VM as a survivor without a live runner at the ceiling" {
            InModuleScope FleetCore {
                $script:state.Vms = @($script:state.Vms[0])
                $plan = Get-FleetPoolPlan @script:splatPlan
                $inventory = @{
                    State             = $script:state
                    Nominal           = 34
                    ProvisioningState = "Succeeded"
                }
                foreach ($phase in @("Creating", "Updating", "Deleting", "Failed")) {
                    $script:state.Vms[0].provisioning = $phase
                    $allocation = Get-UnallocatedVmPlan -State $script:state -Plan $plan
                    $allocation.Missing | Should -Be 4
                    $early = Get-FleetGrowthStep -Snapshot $inventory -Allocation $allocation
                    $late = Get-FleetFinalCapacityStep -Snapshot $inventory -Target 5
                    # A spent machine also reports Updating during RunCommand.
                    if ($phase -eq "Creating") {
                        $early | Should -Be 35
                        $late | Should -Be 35
                    } else {
                        $early | Should -BeNullOrEmpty
                        $late | Should -BeNullOrEmpty
                    }
                }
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
                $allocation = Get-UnallocatedVmPlan -State $script:state -Plan $plan
                $surplus = @(Set-UnallocatedVmPool -Allocation $allocation)
                $surplus.Count | Should -Be 1
                $surplus[0] | Should -Be "vm-5"
            }
        }
    }

    Context "Scale out before cleanup" {
        BeforeEach {
            InModuleScope FleetCore {
                $script:splatPlan.Desired.andreasjordan = 0
                $script:state = $script:splatPlan.State
                $script:state.Vms = @(1..10 | ForEach-Object {
                        $lane = if ($PSItem -le 7) { "potatoqualitee" } else { "community" }
                        [pscustomobject]@{
                            name         = "vm-$PSItem"
                            tags         = @{ runnerPool = $lane }
                            created      = "2026-12-12T22:00:00Z"
                            provisioning = "Succeeded"
                        }
                    })
                $script:splatPlan.Jobs = @(1..17 | ForEach-Object {
                        $lane = if ($PSItem -le 7) { "potatoqualitee" } else { "community" }
                        $status = if ($PSItem -in 7..9) { "completed" } elseif ($PSItem -le 10) { "in_progress" } else { "queued" }
                        [pscustomobject]@{
                            id          = $PSItem
                            status      = $status
                            labels      = @("self-hosted", "dbatools-modern", "dbatools-pool-$lane")
                            runner_id   = if ($PSItem -le 10) { $PSItem }
                            runner_name = if ($PSItem -le 10) { "vm-$PSItem" }
                            started_at  = if ($PSItem -le 10) { "2026-12-12T22:25:00Z" }
                        }
                    })
                $script:state.Runners = @($script:splatPlan.Jobs | Where-Object status -eq "in_progress" | ForEach-Object {
                        [pscustomobject]@{
                            id     = $PSItem.runner_id
                            name   = $PSItem.runner_name
                            busy   = $true
                            status = "online"
                            labels = @($PSItem.labels | ForEach-Object { @{ name = $PSItem } })
                        }
                    })
                $script:snapshot = @{
                    State             = $script:state
                    Nominal           = 10
                    ProvisioningState = "Succeeded"
                }
            }
        }

        It "starts four community machines with a maintainer surplus and two spent community runners" {
            InModuleScope FleetCore {
                # Even a ready idle runner cannot take another pool's work.
                $script:state.Runners += [pscustomobject]@{
                    id     = 18
                    name   = "vm-7"
                    status = "online"
                    busy   = $false
                    labels = $script:state.Runners[0].labels
                }
                $plan = Get-FleetPoolPlan @script:splatPlan
                $plan.Spent.Count | Should -Be 2
                $plan.Desired.potatoqualitee | Should -Be 6
                $plan.Desired.community | Should -Be 5
                $allocation = Get-UnallocatedVmPlan -State $script:state -Plan $plan
                $allocation.Missing | Should -Be 4
                Get-FleetGrowthStep -Snapshot $script:snapshot -Allocation $allocation | Should -Be 14
                $script:snapshot.Nominal = 16
                Get-FleetGrowthStep -Snapshot $script:snapshot -Allocation $allocation | Should -Be 20
            }
        }

        It "credits new unallocated and starting VMs exactly once even while spent VMs remain" {
            InModuleScope FleetCore {
                $script:state.Vms += @(11..14 | ForEach-Object {
                        [pscustomobject]@{
                            name         = "new-$PSItem"
                            created      = "2026-12-12T22:28:00Z"
                            tags         = if ($PSItem -le 12) { @{ runnerPool = "community" } }
                            provisioning = "Creating"
                        }
                    })
                $script:snapshot.Nominal = 14
                $plan = Get-FleetPoolPlan @script:splatPlan
                $allocation = Get-UnallocatedVmPlan -State $script:state -Plan $plan
                $allocation.Assignments.Count | Should -Be 2
                @($allocation.Assignments.Pool | Select-Object -Unique) | Should -Be "community"
                $allocation.Missing | Should -Be 0
                $allocation.Surplus | Should -BeNullOrEmpty
                Get-FleetGrowthStep -Snapshot $script:snapshot -Allocation $allocation | Should -BeNullOrEmpty
            }
        }

        It "trims spent machines before an older idle runner and protects busy runners" {
            InModuleScope FleetCore {
                $script:state.Vms += [pscustomobject]@{
                    name    = "idle"
                    created = "2026-12-12T21:59:00Z"
                    tags    = @{ runnerPool = "community" }
                }
                $script:state.Runners += [pscustomobject]@{
                    id     = 18
                    name   = "idle"
                    status = "online"
                    busy   = $false
                    labels = $script:state.Runners[-1].labels
                }
                $script:splatPlan.Jobs = $script:splatPlan.Jobs[0..10]
                $plan = Get-FleetPoolPlan @script:splatPlan
                $plan.Desired.community | Should -Be 2
                $trim = @(Get-FleetTrimCandidate -State $script:state -Plan $plan)
                $trim.Vm.name | Should -HaveCount 3
                $trim.Vm.name | Should -Contain "vm-7"
                $trim.Vm.name | Should -Contain "vm-8"
                $trim.Vm.name | Should -Contain "vm-9"
                $script:state.Vms = @($script:state.Vms | Where-Object { $PSItem.name -notin $trim.Vm.name })
                $next = Get-FleetPoolPlan @script:splatPlan
                Get-FleetTrimCandidate -State $script:state -Plan $next | Should -BeNullOrEmpty
                $allocation = Get-UnallocatedVmPlan -State $script:state -Plan $next
                Get-FleetGrowthStep -Snapshot $script:snapshot -Allocation $allocation | Should -BeNullOrEmpty
            }
        }

        It "allows a late step when early scale-out is unavailable and suppresses it after an attempt" {
            InModuleScope FleetCore {
                $plan = Get-FleetPoolPlan @script:splatPlan
                $allocation = Get-UnallocatedVmPlan -State $script:state -Plan $plan
                $script:snapshot.ProvisioningState = "Updating"
                Get-FleetGrowthStep -Snapshot $script:snapshot -Allocation $allocation | Should -BeNullOrEmpty
                $script:snapshot.ProvisioningState = "Succeeded"
                $splatFinal = @{
                    Snapshot    = $script:snapshot
                    Target      = 11
                    EarlyGrowth = $null
                }
                Get-FleetFinalCapacityStep @splatFinal | Should -Be 11

                $growth = Get-FleetGrowthStep -Snapshot $script:snapshot -Allocation $allocation
                $growth | Should -Be 14
                $script:Fleet.DryRun | Should -BeTrue
                Set-FleetCapacity -Snapshot $script:snapshot -NewCapacity $growth
                $splatFinal.EarlyGrowth = $growth
                Get-FleetFinalCapacityStep @splatFinal | Should -BeNullOrEmpty
            }
        }

        It "does not infer job completion from a missing registration or a prior VM lifetime" {
            InModuleScope FleetCore {
                $script:splatPlan.Jobs[7].runner_name = $null
                $script:splatPlan.Jobs[8].started_at = "2026-12-11T22:00:00Z"
                $plan = Get-FleetPoolPlan @script:splatPlan
                $allocation = Get-UnallocatedVmPlan -State $script:state -Plan $plan
                $allocation.Missing | Should -Be 2
            }
        }

        It "waits for settled Azure capacity and respects physical and nominal headroom" {
            InModuleScope FleetCore {
                $plan = Get-FleetPoolPlan @script:splatPlan
                $allocation = Get-UnallocatedVmPlan -State $script:state -Plan $plan
                $script:snapshot.ProvisioningState = "Updating"
                Get-FleetGrowthStep -Snapshot $script:snapshot -Allocation $allocation | Should -BeNullOrEmpty
                $script:snapshot.ProvisioningState = "Succeeded"
                $script:Fleet.MaxRunners = 12
                Get-FleetGrowthStep -Snapshot $script:snapshot -Allocation $allocation | Should -Be 12
                $script:snapshot.Nominal = 12
                Get-FleetGrowthStep -Snapshot $script:snapshot -Allocation $allocation | Should -Be 14
                $script:snapshot.Nominal = 34
                Get-FleetGrowthStep -Snapshot $script:snapshot -Allocation $allocation | Should -Be 35
                $script:snapshot.Nominal = 35
                Get-FleetGrowthStep -Snapshot $script:snapshot -Allocation $allocation | Should -BeNullOrEmpty
                # Even a stale low nominal must respect physical headroom.
                $script:snapshot.Nominal = 9
                Get-FleetGrowthStep -Snapshot $script:snapshot -Allocation $allocation | Should -Be 11
            }
        }

        It "keeps the community pool on hold when a runner assignment changes" {
            InModuleScope FleetCore {
                $script:state.Runners[-1].busy = $false
                $plan = Get-FleetPoolPlan @script:splatPlan
                $plan.UncertainPools | Should -Contain "community"
                $allocation = Get-UnallocatedVmPlan -State $script:state -Plan $plan
                Get-FleetGrowthStep -Snapshot $script:snapshot -Allocation $allocation | Should -BeNullOrEmpty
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

Describe "Azure operation completion" -Tag UnitTests {
    It "checks late submissions once, accepts completion, and refuses another poll after timeout" {
        InModuleScope FleetCore {
            $splatDelay = @{
                SubmittedAt    = [DateTimeOffset]::UtcNow.AddMinutes(-25)
                PollSeconds    = 30
                TimeoutMinutes = 20
                Operation      = "delete VM"
            }
            Get-ArmPollDelay @splatDelay | Should -Be 0
            Get-ArmPollDelay @splatDelay -LastStatus @{ status = "Succeeded" } | Should -BeNullOrEmpty
            { Get-ArmPollDelay @splatDelay -LastStatus $null } | Should -Throw "*did not finish*"
            { Get-ArmPollDelay @splatDelay -LastStatus @{ status = "Failed" } } | Should -Throw "*ended Failed*"
            $splatDelay.SubmittedAt = [DateTimeOffset]::UtcNow.AddMinutes(-1)
            Get-ArmPollDelay @splatDelay -LastStatus @{ status = "InProgress" } | Should -Be 30
        }
    }

    It "rejects an untrackable acceptance and drains the remaining queue before reporting failure" {
        InModuleScope FleetCore {
            $previous = $script:Fleet
            try {
                $script:Fleet = @{ PendingDeletes = New-Object -TypeName System.Collections.Queue }
                foreach ($number in 1..2) {
                    $script:Fleet.PendingDeletes.Enqueue(@{
                            SubmittedAt = [DateTimeOffset]::UtcNow
                            Operation   = "delete vm-$number"
                            Response    = @{ StatusCode = 202; Headers = @{} }
                        })
                }
                { Wait-FleetVmRemoval } | Should -Throw "*delete vm-1*without a polling URL*"
                $script:Fleet.PendingDeletes.Count | Should -Be 0
            } finally {
                $script:Fleet = $previous
            }
        }
    }
}

Describe "East US runner quota" -Tag UnitTests {
    BeforeEach {
        InModuleScope FleetCore {
            $script:Fleet = @{
                ResourceGroup  = "dbatools-ci"
                Vmss           = "dbatools-runners"
                SubscriptionId = "test-subscription"
                MaxRunners     = 35
                DemandPools    = @("andreasjordan", "potatoqualitee")
            }
            $script:QuotaReadDeniedUntil["https://management.azure.com/subscriptions/test-subscription/providers/Microsoft.Compute/locations/eastus/usages"] = [DateTimeOffset]::UtcNow.AddHours(1)
            $script:usage = @(
                @{ name = @{ value = "cores" }; unit = "Count"; currentValue = 64; limit = 65 }
                @{ name = @{ value = "standardDDSv5Family" }; unit = "Count"; currentValue = 64; limit = 65 }
            )
        }
    }

    It "requires whole slots in both quotas and includes other East US workloads" {
        InModuleScope FleetCore {
            Get-FleetQuotaSlots -Actual 12 -Usage $script:usage | Should -Be 0
            $script:usage[1].currentValue = 48
            Get-FleetQuotaSlots -Actual 12 -Usage $script:usage | Should -Be 0
            $script:usage[0].currentValue = 58
            Get-FleetQuotaSlots -Actual 12 -Usage $script:usage | Should -Be 1
            $script:usage[1].limit = 51
            Get-FleetQuotaSlots -Actual 12 -Usage $script:usage | Should -Be 0
            $script:usage[1].limit = 80
            $script:usage[0].limit = 80
            Get-FleetQuotaSlots -Actual 12 -Usage $script:usage | Should -Be 5
            Get-FleetQuotaSlots -Actual 19 -Usage $script:usage | Should -Be 1
        }
    }

    It "keeps a tighter known bound when another quota is incomplete" {
        InModuleScope FleetCore {
            Get-FleetQuotaSlots -Actual 8 -Usage @($script:usage[0]) | Should -Be 0
            $script:usage[0].currentValue = 32
            $script:usage[1].currentValue = "unavailable"
            Get-FleetQuotaSlots -Actual 8 -Usage $script:usage | Should -Be 8
            Get-FleetQuotaSlots -Actual 16 -Usage @() | Should -Be 0
        }
    }

    It "clips growth against actual membership without changing demand, cleanup or reclaim" {
        InModuleScope FleetCore {
            $state = @{
                Vms     = @(1..16 | ForEach-Object {
                        @{
                            name         = "vm-$PSItem"
                            provisioning = "Succeeded"
                            tags         = @{ runnerPool = if ($PSItem -le 9) { "andreasjordan" } else { "potatoqualitee" } }
                        }
                    })
                Runners = @(@{ name = "vm-16"; status = "online"; busy = $true })
            }
            $snapshot = @{
                Sku               = "Standard_D4ds_v5"
                Location          = "eastus"
                State             = $state
                Nominal           = 33
                ProvisioningState = "Failed"
            }
            $plan = @{
                Desired = @{ andreasjordan = 10; potatoqualitee = 10 }
                Spent   = @{ "vm-1" = $true }
            }
            $allocation = Get-UnallocatedVmPlan -State $state -Plan $plan
            $allocation.Total | Should -Be 20
            Get-FleetGrowthStep -Snapshot $snapshot -Allocation $allocation | Should -BeNullOrEmpty
            Get-FleetFinalCapacityStep -Snapshot $snapshot -Target 20 | Should -BeNullOrEmpty
            $probes = @(Get-PoolRegistration -State $state -Desired $plan.Desired)
            $probes.Vm.name | Should -Contain "vm-1"
            $probes.Vm.name | Should -Not -Contain "vm-16"

            # A confirmed removal releases one physical slot even with 33 nominal.
            $state.Vms = @($state.Vms | Where-Object name -ne "vm-1")
            $allocation = Get-UnallocatedVmPlan -State $state -Plan $plan
            $growth = Get-FleetGrowthStep -Snapshot $snapshot -Allocation $allocation
            $growth | Should -Be 34
            Get-FleetFinalCapacityStep -Snapshot $snapshot -Target 20 | Should -Be 34
            $splatFinal = @{
                Snapshot    = $snapshot
                Target      = 20
                EarlyGrowth = $growth
            }
            Get-FleetFinalCapacityStep @splatFinal | Should -BeNullOrEmpty
            $allocation.Total | Should -Be 20
            $snapshot.Nominal = 35
            Get-FleetFinalCapacityStep -Snapshot $snapshot -Target 20 | Should -BeNullOrEmpty
            $state.Vms = @()
            $state.Runners = @()
            Get-FleetFinalCapacityStep -Snapshot $snapshot -Target 20 | Should -Be 0
            $snapshot.Nominal = 0
            Get-FleetFinalCapacityStep -Snapshot $snapshot -Target 20 | Should -Be 16
            $snapshot.Sku = "another-size"
            Get-FleetFinalCapacityStep -Snapshot $snapshot -Target 20 | Should -Be 20
        }
    }

    It "requests one VM when the last deletion clears the old nominal capacity" {
        InModuleScope FleetCore {
            $state = @{ Vms = @(); Runners = @() }
            $confirmation = @{ Nominal = 0; ProvisioningState = "Succeeded"; State = $state }
            $splatConfirm = @{
                Snapshot     = @{ Nominal = 1; ProvisioningState = "Succeeded"; State = $state }
                Confirmation = $confirmation
                NewCapacity  = 2
            }
            Get-ConfirmedEmptyFleetCapacity @splatConfirm | Should -Be 1
            $confirmation.Nominal = 1
            Get-ConfirmedEmptyFleetCapacity @splatConfirm | Should -Be 2
            $confirmation.Nominal = 2
            Get-ConfirmedEmptyFleetCapacity @splatConfirm | Should -BeNullOrEmpty
            $confirmation.Nominal = 0
            $confirmation.ProvisioningState = "Updating"
            Get-ConfirmedEmptyFleetCapacity @splatConfirm | Should -BeNullOrEmpty
            $confirmation.ProvisioningState = "Succeeded"
            $state.Runners = @(@{ status = "online" })
            Get-ConfirmedEmptyFleetCapacity @splatConfirm | Should -BeNullOrEmpty
            $state.Runners = @()
            $state.Vms = @(@{ name = "new" })
            Get-ConfirmedEmptyFleetCapacity @splatConfirm | Should -BeNullOrEmpty
            $state.Vms = $null
            Get-ConfirmedEmptyFleetCapacity @splatConfirm | Should -BeNullOrEmpty
        }
    }

    It "does not retry the same quota rejection during the pass" {
        InModuleScope FleetCore {
            $failures = New-Object -TypeName System.Collections.Queue
            $failures.Enqueue("OperationNotAllowed exceeding approved Total Regional Cores quota")
            $splatScale = @{
                Operation = "scale VMSS to 22"
                ScaleOut  = $true
                Action    = { throw $failures.Dequeue() }
            }
            $warnings = Invoke-WithRetry @splatScale 3>&1
            "$warnings" | Should -Match "rejected by Azure quota"
        }
    }
}

Describe "Fleet removal telemetry" -Tag UnitTests {
    BeforeEach {
        InModuleScope FleetCore {
            $script:Fleet = @{
                DryRun    = $false
                ServedVms = @{}
            }
        }
    }

    It "distinguishes missing registration evidence from a registered runner" {
        InModuleScope FleetCore {
            $splatReport = @{
                Vm     = @{
                    name    = "vm-1"
                    created = [DateTimeOffset]::UtcNow.AddMinutes(-13).ToString("o")
                    tags    = @{ runnerPool = "potatoqualitee" }
                }
                Runner = $null
                Reason = "pool potatoqualitee is 3 above desired capacity"
            }
            $report = Write-FleetVmRemoval @splatReport 6>&1
            "$report" | Should -Match "servedJob=Unknown reason=pool potatoqualitee"

            $idleRunner = @{
                name   = "vm-1"
                status = "online"
                busy   = $false
            }
            $splatReport.Runner = $idleRunner
            $report = Write-FleetVmRemoval @splatReport 6>&1
            "$report" | Should -Match "servedJob=Unknown "

            $splatReport.Runner = $null
            $splatReport.Vm.tags.registeredAt = [DateTimeOffset]::UtcNow.AddMinutes(-10).ToString("o")
            $report = Write-FleetVmRemoval @splatReport 6>&1
            "$report" | Should -Match "servedJob=True "
            $splatReport.Runner = $idleRunner
            $report = Write-FleetVmRemoval @splatReport 6>&1
            "$report" | Should -Match "servedJob=False "
            $script:Fleet.DryRun = $true
            $report = Write-FleetVmRemoval @splatReport 6>&1
            "$report" | Should -Match "servedJob=Unknown "
            $script:Fleet.DryRun = $false
            $splatReport.Runner.status = "offline"
            $report = Write-FleetVmRemoval @splatReport 6>&1
            "$report" | Should -Match "servedJob=Unknown "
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

    It "leaves transport errors outside the workflow listing retry" {
        InModuleScope FleetCore {
            $requests = New-Object -TypeName System.Collections.Queue
            $requests.Enqueue("pending")
            $read = {
                param($Status)
                $null = $requests.Dequeue()
                throw (New-TransientFleetException -Message "transport exhausted")
            }
            { Get-ReleasedCiRun -ReadStatus $read } | Should -Throw "*transport exhausted*"
        }
    }

    It "stops at the first incomplete runner page" {
        InModuleScope FleetCore {
            $pages = New-Object -TypeName System.Collections.Queue
            $pages.Enqueue(@{ runners = @(); total_count = 1 })
            $splatPage = @{
                Collection = "runners"
                PageSize   = 100
                ReadPage   = { $pages.Dequeue() }
            }
            { Read-FleetGitHubListing @splatPage } | Should -Throw "*Incomplete runners listing*"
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
                RunnerLabels    = @((Get-FleetConfig).FLEETS -split "\s+" | ForEach-Object { $PSItem.Split("=")[1] })
                DemandPools     = @("potatoqualitee", "andreasjordan", "niphlod", "community")
            }
            $script:emptyState = @{
                Vms     = @()
                Runners = @()
            }
        }
    }

    It "routes a full MSDN matrix to its own fleet only" {
        InModuleScope FleetCore {
            $runId = 49834861514
            $path = "repos/dataplat/dbatools/actions/runs/$runId/attempts/1/jobs"
            try {
                $matrix = @(Get-FleetGitHubItem -Path $path -Collection "jobs" | Where-Object { $PSItem.labels -contains "self-hosted" })
            } catch {
                if ($PSItem.Exception.Message -match "status code.*\b404\b") {
                    Set-ItResult -Skipped -Because "GitHub no longer retains the first attempt of MSDN run $runId"
                    return
                }
                throw
            }
            $matrix.Count | Should -BeGreaterThan 1
            $queued = @(
                foreach ($job in $matrix) {
                    $job.labels | Should -Contain "dbatools-modern-msdn"
                    $job.run_id | Should -Be $runId
                    $job.run_attempt | Should -Be 1
                    @{
                        id          = $job.id
                        run_id      = $job.run_id
                        run_attempt = $job.run_attempt
                        labels      = $job.labels
                        status      = "queued"
                    }
                }
            )
            $lanes = @($matrix.labels | Where-Object { $PSItem -like "dbatools-pool-*" } | Sort-Object -Unique)
            $lanes.Count | Should -Be 1
            $pool = $lanes[0].Substring($script:Fleet.PoolLabelPrefix.Length)
            $script:Fleet.DemandPools | Should -Contain $pool
            $cap = if ($pool -eq "community") { $script:Fleet.CommunityCount } else { $script:Fleet.MaintainerCount }
            $saved = $script:Fleet
            $script:Fleet = $saved.Clone()
            try {
                $script:msdnJobs = $queued
                Mock Get-ReleasedCiRun { @{ id = $script:msdnJobs[0].run_id; run_attempt = 1 } }
                Mock Get-FleetGitHubItem {
                    $Collection | Should -Be "jobs"
                    $Path | Should -Be "repos/dataplat/dbatools/actions/runs/$($script:msdnJobs[0].run_id)/attempts/1/jobs"
                    $script:msdnJobs
                }
                foreach ($label in "dbatools-modern", "dbatools-modern-msdn") {
                    $script:Fleet.RunnerLabel = $label
                    $jobs = @(Get-ReleasedCiJob)
                    $splatQueue = @{
                        State   = $script:emptyState
                        Desired = [ordered]@{}
                        Jobs    = $jobs
                    }
                    $plan = Get-FleetPoolPlan @splatQueue
                    $plan.UncertainPools | Should -BeNullOrEmpty
                    if ($label -eq "dbatools-modern") {
                        $jobs.Count | Should -Be 0
                    } else {
                        $jobs.id | Sort-Object | Should -Be @($matrix.id | Sort-Object)
                    }
                    foreach ($lane in $script:Fleet.DemandPools) {
                        $target = if ($label -eq "dbatools-modern-msdn" -and $lane -eq $pool) {
                            [math]::Min($cap, $matrix.Count)
                        } else {
                            0
                        }
                        $plan.Desired.Contains($lane) | Should -BeTrue
                        $plan.Desired[$lane] | Should -Be $target
                    }
                }
            } finally {
                $script:Fleet = $saved
                Remove-Variable -Name msdnJobs -Scope Script -ErrorAction Ignore
            }
        }
    }

    It "rescans earlier statuses after a short final listing and discards the first sweep" {
        InModuleScope FleetCore {
            # Ask GitHub itself for a short page. Bound the search to recent
            # successful pushes so the result fits below the API search limit.
            $path = "repos/dataplat/dbatools/actions/workflows/ci-azure.yml/runs?event=push&status=success"
            $recent = Invoke-GhJson -Path "$path&per_page=2" -Operation "read recent CI pushes"
            @($recent.workflow_runs).Count | Should -Be 2
            $since = ([DateTimeOffset]$recent.workflow_runs[1].created_at).UtcDateTime.ToString("yyyy-MM-ddTHH:mm:ssZ")
            $query = "$path&created=%3E%3D$since"
            $splatShort = @{
                Collection = "workflow_runs"
                PageSize   = 100
                ReadPage   = {
                    param($Page)
                    Invoke-GhJson -Path "$query&per_page=1&page=$Page" -Operation "read CI pushes"
                }
            }

            # Replay a run moving into queued after we passed that status.
            # The older run seen only on the abandoned sweep must disappear.
            $statuses = New-Object -TypeName System.Collections.Queue
            $readStatus = {
                param($Status)
                $statuses.Enqueue($Status)
                if ($Status -eq "queued") {
                    if ($statuses.Count -lt 4) {
                        $recent.workflow_runs[1]
                    } else {
                        $recent.workflow_runs[0]
                    }
                } elseif ($Status -eq "in_progress" -and $statuses.Count -eq 4) {
                    Read-FleetGitHubListing @splatShort
                }
            }
            $runs = @(Get-ReleasedCiRun -ReadStatus $readStatus)
            @($runs).Count | Should -Be 1
            $runs[0].id | Should -Be $recent.workflow_runs[0].id
            $sweep = @("pending", "waiting", "queued", "in_progress")
            $statuses.ToArray() | Should -Be ($sweep + $sweep)

            # A second partial listing can arrive during rapid transitions.
            # Only the last full sweep contributes runs.
            $statuses.Clear()
            $twiceShort = {
                param($Status)
                $statuses.Enqueue($Status)
                if ($Status -eq "pending" -and $statuses.Count -lt 3) {
                    Read-FleetGitHubListing @splatShort
                } elseif ($Status -eq "queued") {
                    $recent.workflow_runs[0]
                }
            }
            $runs = @(Get-ReleasedCiRun -ReadStatus $twiceShort)
            $runs.Count | Should -Be 1
            $runs[0].id | Should -Be $recent.workflow_runs[0].id
            $statuses.ToArray() | Should -Be (@("pending", "pending") + $sweep)

            $statuses.Clear()
            $alwaysShort = {
                param($Status)
                $statuses.Enqueue($Status)
                Read-FleetGitHubListing @splatShort
            }
            { Get-ReleasedCiRun -ReadStatus $alwaysShort } | Should -Throw "*Incomplete workflow_runs listing*"
            $statuses.ToArray() | Should -Be @("pending", "pending", "pending")
        }
    }

    # Small PRs can now be a single job. Exercise pagination and two
    # distinct assignments with a full development matrix instead.
    It "replays the release and completion of the same real development matrix" {
        InModuleScope FleetCore {
            $listing = Invoke-GhJson -Path "repos/dataplat/dbatools/actions/workflows/ci-azure.yml/runs?event=push&status=success&per_page=10" -Operation "read successful CI runs"
            $matrix = @()
            foreach ($run in $listing.workflow_runs | Where-Object run_attempt -EQ 1) {
                $path = "repos/dataplat/dbatools/actions/runs/$($run.id)/attempts/1/jobs"
                $splatPages = @{
                    Path       = $path
                    Collection = "jobs"
                    PageSize   = 5
                }
                $jobs = @(Get-FleetGitHubItem @splatPages)
                $base = $jobs.labels | Where-Object { $PSItem -in $script:Fleet.RunnerLabels } | Select-Object -First 1
                $matrix = @($jobs | Where-Object { $base -and $PSItem.labels -contains $base -and $PSItem.runner_id } | Sort-Object completed_at -Descending)
                if ($matrix.Count -ge 2 -and $jobs.Count -gt $splatPages.PageSize) {
                    break
                }
            }
            $jobs.Count | Should -BeGreaterThan $splatPages.PageSize
            $matrix.Count | Should -BeGreaterThan 1
            $base | Should -Not -BeNullOrEmpty
            $script:Fleet.RunnerLabel = $base
            $pageRequests = New-Object -TypeName System.Collections.Queue
            $shortJobs = @{
                Collection = "jobs"
                PageSize   = 100
                ReadPage   = {
                    param($Page)
                    $pageRequests.Enqueue($Page)
                    Invoke-GhJson -Path "${path}?per_page=1&page=$Page" -Operation "read one job"
                }
            }
            { Read-FleetGitHubListing @shortJobs } | Should -Throw "*Incomplete jobs listing*"
            $pageRequests.Count | Should -Be 1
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

            # Reuse a real assignment as a completed VM while another job waits.
            # The prior job is retained by GitHub until the whole attempt finishes.
            $served = $matrix[0]
            $served.runner_name | Should -Not -BeNullOrEmpty
            $splatReplay.State = @{
                Runners = @()
                Vms     = @(
                    @{
                        name    = $served.runner_name
                        created = ([DateTimeOffset]$served.started_at).AddMinutes(-1).ToString("o")
                        tags    = @{ runnerPool = $pool }
                    }
                )
            }
            $splatReplay.Jobs = @(
                $served
                @{ id = $matrix[1].id; labels = $matrix[1].labels; status = "queued" }
            )
            # A real completed assignment can outlive the VM registration tag.
            $splatRemoval = @{
                Vm     = $splatReplay.State.Vms[0]
                Runner = $null
                Reason = "pool $pool is 1 above desired capacity"
            }
            $report = Write-FleetVmRemoval @splatRemoval 6>&1
            "$report" | Should -Match "servedJob=Unknown "
            $script:Fleet.ServedVms = @{}
            $splatReplay.ServedVms = $script:Fleet.ServedVms
            $splatRemoval.Runner = @{ name = $served.runner_name; status = "offline"; busy = $false }
            $splatReplay.State.Runners = @($splatRemoval.Runner)
            $registered = Get-FleetPoolPlan @splatReplay
            $registered.Spent.Count | Should -Be 0
            $report = Write-FleetVmRemoval @splatRemoval 6>&1
            "$report" | Should -Match "servedJob=True "
            $splatRemoval.Runner = $null
            $splatReplay.State.Runners = @()
            $waiting = Get-FleetPoolPlan @splatReplay
            $report = Write-FleetVmRemoval @splatRemoval 6>&1
            "$report" | Should -Match "servedJob=True "
            $splatRemoval.Vm.created = ([DateTimeOffset]$served.started_at).AddMinutes(1).ToString("o")
            $report = Write-FleetVmRemoval @splatRemoval 6>&1
            "$report" | Should -Match "servedJob=Unknown "
            $splatRemoval.Vm.created = ([DateTimeOffset]$served.started_at).AddMinutes(-1).ToString("o")
            $waiting.Desired[$pool] | Should -Be 1
            $allocation = Get-UnallocatedVmPlan -State $splatReplay.State -Plan $waiting
            $inventory = @{
                State             = $splatReplay.State
                Nominal           = 1
                ProvisioningState = "Succeeded"
            }
            Get-FleetGrowthStep -Snapshot $inventory -Allocation $allocation | Should -Be 2

            # At the next workflow's release, the completed job has fallen out
            # of the active scan. Read its exact attempt from GitHub and replay
            # the scale-out decision while the old VM is still in inventory.
            $splatReplay.Jobs = @($splatReplay.Jobs[1])
            $nextRun = Get-FleetPoolPlan @splatReplay
            $splatHandoff = @{
                State = $inventory.State
                Plan  = $nextRun
            }
            $withoutHistory = Get-UnallocatedVmPlan @splatHandoff
            Get-FleetGrowthStep -Snapshot $inventory -Allocation $withoutHistory | Should -BeNullOrEmpty
            $splatHistory = @{
                State        = $inventory.State
                Plan         = $nextRun
                WorkflowRuns = @($run)
                Now          = [DateTimeOffset]$run.updated_at
            }
            $splatHandoff.PreviouslySpentVm = @(Get-RecentlySpentFleetVm @splatHistory)
            $splatHandoff.PreviouslySpentVm | Should -Be $served.runner_name
            $withHistory = Get-UnallocatedVmPlan @splatHandoff
            Get-FleetGrowthStep -Snapshot $inventory -Allocation $withHistory | Should -Be 2
            $nextRun.Spent.Count | Should -Be 0

            # On the next pass Azure can list the replacement while its
            # predecessor is still updating and the VMSS is still scaling.
            $inventory.State.Vms[0].provisioning = "Updating"
            $inventory.State.Vms += @{
                name         = "replacement"
                created      = ([DateTimeOffset]$run.updated_at).ToString("o")
                provisioning = "Creating"
            }
            $inventory.ProvisioningState = "Updating"
            $inventory.Nominal = 2
            $splatHandoff.PreviouslySpentVm = @(Get-RecentlySpentFleetVm @splatHistory)
            $replacement = Get-UnallocatedVmPlan @splatHandoff
            $replacement.Assignments.Vm.name | Should -Be "replacement"
            $replacement.Assignments.Pool | Should -Be $pool
            $replacement.Surplus | Should -BeNullOrEmpty
            Get-FleetGrowthStep -Snapshot $inventory -Allocation $replacement | Should -BeNullOrEmpty
            $splatHandoff.PreviouslySpentVm = @()
            $unverified = Get-UnallocatedVmPlan @splatHandoff
            $unverified.Surplus | Should -BeNullOrEmpty
            $inventory.State.Vms += @{
                name         = "surplus"
                created      = ([DateTimeOffset]$run.updated_at).AddSeconds(1).ToString("o")
                provisioning = "Creating"
            }
            $unverified = Get-UnallocatedVmPlan @splatHandoff
            $unverified.Surplus | Should -Be "surplus"
            $inventory.ProvisioningState = "Succeeded"

            # A matching runner registration or a newer VM lifetime must
            # protect the slot from a historical job with the same runner name.
            $inventory.State.Runners = @(@{ name = $served.runner_name; status = "offline"; busy = $false })
            Get-RecentlySpentFleetVm @splatHistory | Should -BeNullOrEmpty
            $inventory.State.Runners = @()
            $inventory.State.Vms[0].created = ([DateTimeOffset]$served.started_at).AddSeconds(1).ToString("o")
            Get-RecentlySpentFleetVm @splatHistory | Should -BeNullOrEmpty

            $splatReplay.State = $script:emptyState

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

            # Replay those released jobs alongside a second pool. Throttling
            # growth must leave the released target intact for later passes.
            $quotaSnapshot = @{
                State             = $script:emptyState
                Nominal           = 0
                ProvisioningState = "Succeeded"
                Location          = "eastus"
                Sku               = "Standard_D4ds_v5"
            }
            $script:Fleet.ResourceGroup = "dbatools-ci"
            $script:Fleet.Vmss = "dbatools-runners"
            $script:Fleet.SubscriptionId = "test-subscription"
            $script:QuotaReadDeniedUntil["https://management.azure.com/subscriptions/test-subscription/providers/Microsoft.Compute/locations/eastus/usages"] = [DateTimeOffset]::UtcNow.AddHours(1)
            $target = $released.Desired[$pool] + 10
            Get-FleetFinalCapacityStep -Snapshot $quotaSnapshot -Target $target | Should -Be ([math]::Min(16, $target))
            $released.Desired[$pool] | Should -Be ([math]::Min($cap, $matrix.Count))

            # A different pool's last idle VM can drain. Leave the final
            # nominal slot unused unless it covers the entire shortfall.
            $oldPool = if ($pool -eq "community") { "potatoqualitee" } else { "community" }
            $inventory.State = @{
                Vms     = @(@{ name = "last"; tags = @{ runnerPool = $oldPool } })
                Runners = @(@{ name = "last"; status = "online"; busy = $false })
            }
            $allocation = Get-UnallocatedVmPlan -State $inventory.State -Plan $released
            $inventory.Nominal = 34
            Get-FleetGrowthStep -Snapshot $inventory -Allocation $allocation | Should -BeNullOrEmpty
            $inventory.Nominal = 35 - $released.Desired[$pool]
            Get-FleetGrowthStep -Snapshot $inventory -Allocation $allocation | Should -Be 35

            # A completed run drops out of the scan. Count the unregistered
            # VM toward its pool until bootstrap can determine its fate.
            $inventory.State.Vms[0].tags.runnerPool = $pool
            $inventory.State.Vms[0].provisioning = "Succeeded"
            $inventory.State.Runners = @()
            $inventory.Nominal++
            $pending = Get-UnallocatedVmPlan -State $inventory.State -Plan $released
            $pending.Missing | Should -Be ($released.Desired[$pool] - 1)
            Get-FleetGrowthStep -Snapshot $inventory -Allocation $pending | Should -BeNullOrEmpty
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
