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
                GitHubToken     = $env:GITHUB_TOKEN
                DemandPools     = @()
            }
        }
    }

    It "leaves every legacy target intact by default" {
        $defaults = Import-PowerShellDataFile -Path "$PSScriptRoot/../controller/fleet-config.psd1"
        $defaults["DEMAND_POOLS"] | Should -BeNullOrEmpty
        InModuleScope FleetCore {
            $desired = [ordered]@{
                potatoqualitee = 10
                community      = 3
            }
            Update-ReleasedPoolTarget -Desired $desired
            $desired.potatoqualitee | Should -Be 10
            $desired.community | Should -Be 3
        }
    }

    It "reads a real completed attempt without buying any replacements" -Skip:(-not $env:GITHUB_TOKEN) {
        InModuleScope FleetCore {
            $listing = Invoke-GhJson -Path "repos/dataplat/dbatools/actions/workflows/ci-azure.yml/runs?status=success&per_page=1" -Operation "read latest successful CI run"
            $run = $listing.workflow_runs[0]
            $path = "repos/dataplat/dbatools/actions/runs/$($run.id)/attempts/$($run.run_attempt)/jobs"
            $jobs = @(Get-FleetGitHubItem -Path $path -Collection "jobs")
            $jobs.Count | Should -BeGreaterThan 0
            $splatAttempt = @{
                Pool  = Get-CiRunLane -Run $run -Maintainers $script:Fleet.Maintainers
                Jobs  = $jobs
                Limit = 10
            }
            Get-ReleasedRunnerCount @splatAttempt | Should -Be 0
        }
    }

    It "sizes only the selected pools from the live queue and keeps the configured caps" -Skip:(-not $env:GITHUB_TOKEN) {
        InModuleScope FleetCore {
            $script:Fleet.DemandPools = @("potatoqualitee", "community")
            $desired = [ordered]@{
                potatoqualitee = -1
                andreasjordan  = 10
                niphlod        = 0
                community      = -1
            }
            $state = @{
                Vms     = @()
                Runners = @()
            }
            Update-ReleasedPoolTarget -Desired $desired -State $state
            $desired.potatoqualitee | Should -BeIn (0..10)
            $desired.community | Should -BeIn (0..5)
            $desired.andreasjordan | Should -Be 10
            $desired.niphlod | Should -Be 0
        }
    }
}
