#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "New-AzureTestMatrix",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName {
    BeforeAll {
        . "$PSScriptRoot/../azure-test-matrix.ps1"
        $root = (Resolve-Path "$PSScriptRoot/../../..").Path
        . "$root/tests/appveyor.common.ps1"
        $originalPlan = $env:DBATOOLS_USE_TEST_PLAN
        $originalFiles = $env:DBATOOLS_TEST_FILES

        # Use a real local Git history, including on shallow CI checkouts.
        # Only the diff varies. Discovery reads the repository's actual tests.
        $repo = Join-Path $TestDrive "matrix"
        git init -q $repo
        git -C $repo config core.autocrlf false
        git -C $repo config user.name "CI"
        git -C $repo config user.email "ci@example.invalid"
        foreach ($folder in @("tests", "public", "private")) {
            Copy-Item -Path "$root/$folder" -Destination $repo -Recurse
        }
        Copy-Item -LiteralPath "$root/dbatools.psm1" -Destination $repo
        $null = New-Item -Path "$repo/.claude/hooks" -ItemType Directory -Force
        foreach ($folder in @(".github/workflows", ".github/scripts", ".vscode")) {
            $null = New-Item -Path "$repo/$folder" -ItemType Directory -Force
        }
        Copy-Item -LiteralPath "$root/.github/workflows/azure-migration-tests.yml" -Destination "$repo/.github/workflows"
        $fleet = Join-Path $repo ".github/runners"
        $null = New-Item -Path $fleet -ItemType Directory -Force
        foreach ($item in @("controller", "tests", "image-scripts", "runner-policy.ps1", "janitor-runbook.ps1", "azure-test-matrix.ps1", "bootstrap-runner.ps1")) {
            Copy-Item -Path "$root/.github/runners/$item" -Destination $fleet -Recurse
        }
        git -C $repo add --all
        git -C $repo commit -q -m "Baseline"
        if ($LASTEXITCODE) {
            throw "Could not commit test checkout."
        }

        function Get-PlanForChange {
            param([string[]]$Paths)
            $base = git -C $repo rev-parse HEAD
            foreach ($path in $Paths) {
                Add-Content -LiteralPath (Join-Path $repo $path) -Value " "
            }
            git -C $repo add --all
            git -C $repo commit -q -m "Exercise changed files"
            if ($LASTEXITCODE) {
                throw "Could not commit test change."
            }
            $splatPlan = @{
                ModuleBase = $repo
                BaseSha    = $base
                HeadSha    = git -C $repo rev-parse HEAD
            }
            $matrix = New-AzureTestMatrix @splatPlan
            $matrix | ConvertTo-Json -Depth 5 -Compress | ConvertFrom-Json
        }

        # A PR branch with two pushes and the merge commit that GitHub plans from.
        # Returns the planner arguments with the first push as the tested head.
        function Get-PushedChange {
            param([string[]]$First, [string[]]$Second, [string[]]$Development)
            $base = git -C $repo rev-parse HEAD
            $branch = "push-$([guid]::NewGuid().ToString("N"))"
            git -C $repo checkout -q -b $branch
            foreach ($path in $First) {
                Add-Content -LiteralPath (Join-Path $repo $path) -Value " "
            }
            git -C $repo add --all
            git -C $repo commit -q -m "First push"
            $tested = git -C $repo rev-parse HEAD
            git -C $repo checkout -q --detach $base
            if ($Development) {
                foreach ($path in $Development) {
                    Add-Content -LiteralPath (Join-Path $repo $path) -Value " "
                }
                git -C $repo add --all
                git -C $repo commit -q -m "Development moves on"
                $base = git -C $repo rev-parse HEAD
                git -C $repo checkout -q $branch
                git -C $repo merge -q --no-edit $base
            } else {
                git -C $repo checkout -q $branch
            }
            foreach ($path in $Second) {
                Add-Content -LiteralPath (Join-Path $repo $path) -Value " "
            }
            git -C $repo add --all
            if ($Second) {
                git -C $repo commit -q -m "Second push"
            }
            git -C $repo checkout -q --detach $base
            git -C $repo merge -q --no-edit --no-ff $branch
            if ($LASTEXITCODE) {
                throw "Could not build the merge commit."
            }
            @{
                ModuleBase = $repo
                BaseSha    = git -C $repo rev-parse "HEAD^1"
                HeadSha    = git -C $repo rev-parse HEAD
                TestedSha  = $tested
            }
        }
    }

    AfterEach {
        $env:DBATOOLS_USE_TEST_PLAN = $originalPlan
        $env:DBATOOLS_TEST_FILES = $originalFiles
    }

    It "leaves explicitly scoped dispatches to the legacy worker filter" {
        $matrix = New-AzureTestMatrix -ModuleBase $repo -UseCommitMessage
        $matrix.include.Count | Should -Be 10
        @($matrix.include | Where-Object sspi).Count | Should -Be 1
        $matrix.include[0].sspi | Should -BeTrue
        $matrix.include[0].files | Should -BeNullOrEmpty
    }

    It "plans every development file exactly once on the same workers as a full PR" {
        $matrix = New-AzureTestMatrix -ModuleBase $repo
        $full = Get-PlanForChange -Paths "tests/pester.groups.ps1"
        $matrix.include.Count | Should -Be 10
        $matrix.include.part | Where-Object { $PSItem } | Should -Be @("1/5", "2/5", "3/5", "4/5", "5/5")
        . "$repo/tests/pester.groups.ps1"
        $enabled = Get-ChildItem -File -Path "$repo/tests/*.Tests.ps1" | Where-Object {
            $PSItem.Name.Split(".")[0] -notin ($TestsRunGroups.disabled + $TestsRunGroups.appveyor_disabled)
        }
        $matrix.include.files -split "\|" | Sort-Object | Should -Be @($enabled.Name | Sort-Object)
        $matrix.include.files | Should -Be $full.include.files
        $matrix.include.label | Should -Be $full.include.label
        $sspi = @($matrix.include | Where-Object sspi)
        $sspi.Count | Should -Be 1
        $sspi[0].InstanceSingle | Should -Be "sql2022"
        $sspi[0].files -split "\|" | Should -Contain "Connect-DbaInstance.WindowsSspi.Tests.ps1"
        $single = $matrix.include | Where-Object scenario -EQ SINGLE
        $single.files -split "\|" | Should -Contain "Import-DbaParquet.Tests.ps1"
        $multi = $matrix.include | Where-Object scenario -EQ MULTI
        $multi.InstanceMulti1 | Should -Be "sql2022"
        $multi.InstanceMulti2 | Should -Be "sql2017"
        $copy = $matrix.include | Where-Object scenario -EQ COPY
        $copy.InstanceCopy1 | Should -Be "sql2017"
        $copy.InstanceCopy2 | Should -Be "sql2022"
        $copy.files -split "\|" | Should -Contain "Backup-DbaDatabase.Tests.ps1"
        ($matrix.include | Where-Object scenario -EQ HADR).InstanceHadr | Should -Be "sql2019"
        ($matrix.include | Where-Object scenario -EQ RESTART).InstanceRestart | Should -Be "sql2019"
    }

    It "runs a short selection of SQL tests and the general check on one worker" {
        $paths = @(
            "tests/Get-DbaAgentJob.Tests.ps1"
            "tests/New-DbaAgentJob.Tests.ps1"
            "tests/Remove-DbaAgentJob.Tests.ps1"
            "tests/Get-DbaComputerCertificate.Tests.ps1"
            "tests/New-DbaComputerCertificate.Tests.ps1"
            "tests/Add-DbaComputerCertificate.Tests.ps1"
        )
        $matrix = Get-PlanForChange -Paths $paths
        $matrix.include.Count | Should -Be 1
        $matrix.include[0].InstanceSingle | Should -Be "sql2022"
        $expected = @($paths -replace "^tests/") + "dbatools.Tests.ps1"
        $matrix.include[0].files -split "\|" | Sort-Object | Should -Be @($expected | Sort-Object)
    }

    It "keeps all six files from run 1344 and both COPY instances on one worker" {
        $paths = @(
            "public/Copy-DbaLogin.ps1"
            "public/Get-DbaManagementObject.ps1"
            "public/Invoke-DbaXEReplay.ps1"
            "tests/Copy-DbaLogin.Tests.ps1"
            "tests/Get-DbaManagementObject.Tests.ps1"
            "tests/Invoke-DbaXEReplay.Tests.ps1"
        )
        $matrix = Get-PlanForChange -Paths $paths
        $matrix.include.Count | Should -Be 1
        $row = $matrix.include[0]
        $row.InstanceSingle | Should -Be "sql2022"
        $row.InstanceCopy1 | Should -Be "sql2017"
        $row.InstanceCopy2 | Should -Be "sql2022"
        $row.files -split "\|" | Sort-Object | Should -Be @(
            "Copy-DbaLogin.Tests.ps1"
            "dbatools.Tests.ps1"
            "Get-DbaManagementObject.Tests.ps1"
            "Invoke-DbaXEReplay.Tests.ps1"
            "Start-DbaMigration.Tests.ps1"
            "Sync-DbaAvailabilityGroup.Tests.ps1"
        )
    }

    It "shares the 2017 and 2022 engines but keeps both SQL 2019 scenarios isolated" {
        $paths = @(
            "tests/Get-DbaAgentJob.Tests.ps1"
            "tests/Import-DbaCsv.Tests.ps1"
            "tests/Copy-DbaLogin.Tests.ps1"
            "tests/Add-DbaAgReplica.Tests.ps1"
            "tests/Remove-DbaNetworkCertificate.Tests.ps1"
        )
        $matrix = Get-PlanForChange -Paths $paths
        $matrix.include.Count | Should -Be 3
        $shared = $matrix.include[0]
        $shared.InstanceSingle | Should -Be "sql2022"
        $shared.InstanceMulti1 | Should -Be "sql2022"
        $shared.InstanceMulti2 | Should -Be "sql2017"
        $shared.InstanceCopy1 | Should -Be "sql2017"
        $shared.InstanceCopy2 | Should -Be "sql2022"
        $shared.InstanceHadr | Should -BeNullOrEmpty
        $shared.InstanceRestart | Should -BeNullOrEmpty
        $matrix.include[1].files | Should -Be "Add-DbaAgReplica.Tests.ps1"
        $matrix.include[2].files | Should -Be "Remove-DbaNetworkCertificate.Tests.ps1"
        $expected = @($paths -replace "^tests/") + "dbatools.Tests.ps1"
        $matrix.include.files -split "\|" | Sort-Object | Should -Be @($expected | Sort-Object)
    }

    It "keeps short selections together and still splits expensive selections" {
        $names = 1..16 | ForEach-Object { "Test-DbaSample$PSItem.Tests.ps1" }
        $splatSplit = @{
            Files         = $names
            Seconds       = @{}
            TargetSeconds = 480
        }
        foreach ($name in $names) {
            $splatSplit.Seconds[$name] = 26
        }
        $short = @(Split-AzureSingleTest @splatSplit)
        $short.Count | Should -Be 1
        $short.Files | Sort-Object | Should -Be @($names | Sort-Object)
        foreach ($name in $names) {
            $splatSplit.Seconds[$name] = 50
        }
        $long = @(Split-AzureSingleTest @splatSplit)
        $long.Count | Should -Be 2
        $long.Files | Sort-Object | Should -Be @($names | Sort-Object)
    }

    It "counts the separate SSPI step when deciding whether another scenario fits" {
        $splatJoin = @{
            Rows          = @(
                [ordered]@{
                    scenario       = "SINGLE"
                    label          = "SINGLE, 1/1, sql2022"
                    part           = "1/1"
                    InstanceSingle = "sql2022"
                    files          = "Connect-DbaInstance.WindowsSspi.Tests.ps1"
                    sspi           = $true
                }
                [ordered]@{
                    scenario = "default"
                    label    = "default"
                    files    = "dbatools.Tests.ps1"
                    sspi     = $false
                }
            )
            Seconds       = @{
                "Connect-DbaInstance.WindowsSspi.Tests.ps1" = 1
                "dbatools.Tests.ps1"                        = 95
            }
            TargetSeconds = 113
        }
        @(Join-AzureTestJob @splatJoin).Count | Should -Be 2
        $splatJoin.TargetSeconds = 114
        $jobs = @(Join-AzureTestJob @splatJoin)
        $jobs.Count | Should -Be 1
        $jobs[0].sspi | Should -BeTrue
        $jobs[0].files | Should -Be "Connect-DbaInstance.WindowsSspi.Tests.ps1|dbatools.Tests.ps1"
    }

    It "requests only one worker for an indivisible family exactly at the setup threshold" {
        $names = "Get", "New", "Set", "Remove", "Test", "Find" | ForEach-Object { "$PSItem-DbaExample.Tests.ps1" }
        $weights = @{}
        foreach ($name in $names) {
            $weights[$name] = 20
        }
        $workers = @(Split-AzureSingleTest -Files $names -Seconds $weights)
        $workers.Count | Should -Be 1
        $workers[0].Files | Should -Be @($names | Sort-Object)
    }

    It "splits heavy families by file, keeps small families together and tolerates missing history" {
        $weights = @{
            "New-DbaLarge.Tests.ps1"    = 100
            "Get-DbaLarge.Tests.ps1"    = 90
            "Get-DbaSmall.Tests.ps1"    = 10
            "Remove-DbaSmall.Tests.ps1" = 10
        }
        $names = @($weights.Keys) + @("New-DbaUnknown.Tests.ps1", "Get-DbaUnknown.Tests.ps1")
        $workers = @(Split-AzureSingleTest -Files $names -Seconds $weights)
        $workers.Count | Should -Be 2
        $workers[0].Files | Should -Contain "New-DbaLarge.Tests.ps1"
        $workers[1].Files | Should -Contain "Get-DbaLarge.Tests.ps1"
        $workers[1].Files | Should -Contain "Get-DbaSmall.Tests.ps1"
        $workers[1].Files | Should -Contain "Remove-DbaSmall.Tests.ps1"
        $workers.Seconds | Should -Be @(232, 230)
        $workers.Files | Sort-Object | Should -Be @($names | Sort-Object)
        [array]::Reverse($names)
        $again = @(Split-AzureSingleTest -Files $names -Seconds $weights)
        $again | ConvertTo-Json | Should -Be ($workers | ConvertTo-Json)
        $cold = @(Split-AzureSingleTest -Files $names -Seconds @{})
        $cold.Count | Should -Be 1
        $cold.Files | Sort-Object | Should -Be @($names | Sort-Object)
    }

    It "stops adding workers when the longest file dominates the estimate" {
        $weights = @{}
        $names = 1..16 | ForEach-Object { "Test-DbaSample$PSItem.Tests.ps1" }
        foreach ($name in $names) {
            $weights[$name] = 20
        }
        $weights[$names[0]] = 280
        $workers = @(Split-AzureSingleTest -Files $names -Seconds $weights)
        $workers.Count | Should -Be 2
        $workers.Seconds | Should -Be @(420, 400)
        $workers.Files | Sort-Object | Should -Be @($names | Sort-Object)
    }

    It "keeps direct and transitive restore callers on the PR plan" {
        $matrix = Get-PlanForChange -Paths "public/Get-DbaBackupInformation.ps1"
        $single = $matrix.include | Where-Object scenario -EQ SINGLE
        $names = $single.files -split "\|"
        $names | Should -Contain "Get-DbaBackupInformation.Tests.ps1"
        $names | Should -Contain "Restore-DbaDatabase.Tests.ps1"
        $names | Should -Contain "Export-DbaInstance.Tests.ps1"
        $matrix.include.Count | Should -BeLessThan 10
    }

    It "runs full and scoped MULTI with a blank PR number and stale base in <shell>" -ForEach @(
        @{ shell = "pwsh"; prNumber = "" }
        if ($env:OS -eq "Windows_NT") {
            @{ shell = "powershell.exe"; prNumber = " " }
        }
    ) {
        $matrix = New-AzureTestMatrix -ModuleBase $repo
        $row = $matrix.include | Where-Object scenario -EQ "MULTI"
        git -C $repo update-ref refs/remotes/origin/development HEAD
        if ($LASTEXITCODE) {
            throw "Could not set the image's tracking ref."
        }
        $null = Get-PlanForChange -Paths "tests/dbatools.Tests.ps1"
        git -C $repo diff --name-only origin/development...HEAD | Should -Be "tests/dbatools.Tests.ps1"

        # Windows PowerShell can drop an empty environment variable. Use one
        # space there so the old null-only guard would still trigger PR mode.
        $worker = {
            $ErrorActionPreference = "Stop"
            if ($PSVersionTable.PSVersion -ge [version]"7.5") {
                $env:APPVEYOR_PULL_REQUEST_NUMBER = ""
            }
            $expectedValue = if ($PSVersionTable.PSEdition -eq "Desktop") { " " } else { "" }
            if ($null -eq $env:APPVEYOR_PULL_REQUEST_NUMBER -or $env:APPVEYOR_PULL_REQUEST_NUMBER -ne $expectedValue) {
                throw "The worker did not receive the expected blank PR number."
            }
            . ./tests/appveyor.common.ps1
            $env:APPVEYOR_REPO_COMMIT_MESSAGE_EXTENDED = $null
            $env:APPVEYOR_REPO_COMMIT_MESSAGE = "Full-suite validation run"
            (Get-TestsForBuildScenario -ModuleBase $PWD.Path -Silent).Name
            $env:APPVEYOR_REPO_COMMIT_MESSAGE = "(do =Connect-DbaInstance)"
            (Get-TestsForBuildScenario -ModuleBase $PWD.Path -Silent).Name | ForEach-Object { "scoped: $PSItem" }

            # A real legacy PR should still pick up the one changed test.
            $env:APPVEYOR_PULL_REQUEST_NUMBER = "42"
            $env:SCENARIO = "default"
            $env:APPVEYOR_REPO_COMMIT_MESSAGE = "Full-suite validation run"
            (Get-TestsForBuildScenario -ModuleBase $PWD.Path -Silent).Name | ForEach-Object { "PR: $PSItem" }
        }
        $scriptPath = Join-Path $TestDrive "select-worker.ps1"
        Set-Content -LiteralPath $scriptPath -Value $worker.ToString()
        $start = New-Object -TypeName System.Diagnostics.ProcessStartInfo
        $start.FileName = $shell
        $start.WorkingDirectory = $repo
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $true
        $start.ArgumentList.Add("-NoProfile")
        $start.ArgumentList.Add("-NonInteractive")
        $start.ArgumentList.Add("-File")
        $start.ArgumentList.Add($scriptPath)
        $start.Environment["APPVEYOR_PULL_REQUEST_NUMBER"] = $prNumber
        $start.Environment["APPVEYOR_REPO_BRANCH"] = "development"
        $start.Environment["DBATOOLS_USE_TEST_PLAN"] = "false"
        $start.Environment["SCENARIO"] = $row.scenario
        $start.Environment["PART"] = ""
        $process = [System.Diagnostics.Process]::Start($start)
        try {
            $output = $process.StandardOutput.ReadToEnd().Trim() -split "\r?\n"
            $process.WaitForExit()
            $process.ExitCode | Should -Be 0
        } finally {
            $process.Dispose()
        }

        . "$repo/tests/pester.groups.ps1"
        $enabled = Get-ChildItem -File -Path "$repo/tests/*.Tests.ps1" | Where-Object {
            $PSItem.Name.Split(".")[0] -notin ($TestsRunGroups.disabled + $TestsRunGroups.appveyor_disabled)
        }
        $expected = Get-TestsForScenario -Scenario MULTI -AllTests $enabled
        $output | Where-Object { $PSItem -like "scoped:*" } | Should -Be "scoped: Connect-DbaInstance.Tests.ps1"
        $output | Where-Object { $PSItem -like "PR:*" } | Should -Be "PR: dbatools.Tests.ps1"
        $output | Where-Object { $PSItem -notmatch ":" } | Sort-Object | Should -Be @($expected.Name | Sort-Object)
    }

    It "covers the certificate commands, dependent restart tests and default tests exactly once" {
        $paths = @(
            "public/Add-DbaComputerCertificate.ps1"
            "public/Backup-DbaComputerCertificate.ps1"
            "public/Get-DbaComputerCertificate.ps1"
            "public/New-DbaComputerCertificate.ps1"
            "tests/Add-DbaComputerCertificate.Tests.ps1"
            "tests/Backup-DbaComputerCertificate.Tests.ps1"
        )
        $matrix = Get-PlanForChange -Paths $paths
        $matrix.include.Count | Should -Be 2
        $matrix.include[0].InstanceSingle | Should -Be "sql2022"
        $matrix.include[1].InstanceRestart | Should -Be "sql2019"
        @($matrix.include | Where-Object sspi).Count | Should -Be 0
        $expected = @{
            SINGLE  = @(
                "Add-DbaComputerCertificate"
                "Backup-DbaComputerCertificate"
                "dbatools"
                "Get-DbaComputerCertificate"
                "New-DbaComputerCertificate"
                "Test-DbaComputerCertificateExpiration"
            )
            RESTART = @("Set-DbaNetworkCertificate", "Update-DbaServiceAccount")
        }

        # Each worker only receives its own matrix entry, including on retry.
        $env:DBATOOLS_USE_TEST_PLAN = "true"
        foreach ($row in $matrix.include) {
            $env:DBATOOLS_TEST_FILES = $row.files
            $prep = @(Get-TestsForBuildScenario -ModuleBase $repo -Silent)
            $pesterFiles = @(Get-TestsForBuildScenario -ModuleBase $repo)
            $prep.FullName | Should -Be $pesterFiles.FullName
            $prep.Name | Sort-Object | Should -Be @($expected[$row.scenario] | ForEach-Object { "$PSItem.Tests.ps1" })
        }
    }

    It "keeps the general module check alongside the dedicated fleet suite for controller changes" {
        $paths = @(
            ".github/runners/controller/Modules/FleetCore/FleetCore.psm1"
            ".github/runners/tests/released-runner.Tests.ps1"
        )
        $matrix = Get-PlanForChange -Paths $paths
        $matrix.include.Count | Should -Be 1
        $matrix.include[0].files | Should -Be "dbatools.Tests.ps1"
    }

    It "leaves fleet provisioning to the fleet suite while retaining the module checks" {
        $paths = @(
            ".github/runners/Copy-FleetSecret.ps1"
            ".github/runners/Get-AzureEnvironmentChoice.ps1"
            ".github/runners/Register-FleetWebhook.ps1"
            ".github/runners/azure-environments.json"
            ".github/runners/build-modern-image.ps1"
            ".github/runners/controller-infra.ps1"
            ".github/runners/debug.ps1"
            ".github/runners/deploy-controller.ps1"
            ".github/runners/fleet-environment.ps1"
            ".github/runners/fleet-request.ps1"
            ".github/runners/infra.ps1"
            ".github/runners/janitor-infra.ps1"
        )
        $matrix = Get-PlanForChange -Paths $paths
        $matrix.include.Count | Should -Be 1
        $matrix.include[0].files | Should -Be "dbatools.Tests.ps1"
    }

    It "includes callers of a nested helper alongside command structure and direct test changes" {
        $paths = @(
            "private/functions/flowcontrol/Invoke-Parallel.ps1"
            "tests/dbatools.CommandStructure.ps1"
            "tests/Get-DbaAgentJob.Tests.ps1"
        )
        $matrix = Get-PlanForChange -Paths $paths
        $files = $matrix.include.files -split "\|"
        $files | Should -Contain "dbatools.Tests.ps1"
        $files | Should -Contain "Get-DbaAgentJob.Tests.ps1"
        $files | Should -Contain "Update-DbaInstance.Tests.ps1"
        $files | Should -Contain "Invoke-DbaPfRelog.Tests.ps1"
        $files | Should -Not -Contain "Get-DbaComputerCertificate.Tests.ps1"
    }

    It "runs only the general module check for a PowerShell hook of Claude and its documentation" {
        $paths = @(
            ".claude/hooks/validate-style.ps1"
            ".claude/hooks/README.md"
        )
        $matrix = Get-PlanForChange -Paths $paths
        $matrix.include.Count | Should -Be 1
        $matrix.include[0].scenario | Should -Be "default"
        $matrix.include[0].files | Should -Be "dbatools.Tests.ps1"
    }

    It "requests no worker for a Claude hook that the style check does not scan" {
        $paths = @(
            ".claude/hooks/stop-codex-review.sh"
            ".claude/hooks/README.md"
        )
        $matrix = Get-PlanForChange -Paths $paths
        $matrix.include.Count | Should -Be 0
    }

    It "requests no worker for <Unread>" -ForEach @(
        @{ Unread = ".github/workflows/azure-migration-tests.yml" }
        @{ Unread = ".github/workflows/ci-azure-supersede.yml" }
        @{ Unread = ".github/scripts/Build-MinioCiImage.sh" }
        @{ Unread = ".github/dependabot.yml" }
        @{ Unread = ".github/runners/azure-environments.json" }
        @{ Unread = ".vscode/settings.json" }
        @{ Unread = ".gitignore" }
    ) {
        $matrix = Get-PlanForChange -Paths $Unread
        $matrix.include.Count | Should -Be 0
    }

    It "requests no worker for a deleted workflow" {
        $base = git -C $repo rev-parse HEAD
        git -C $repo rm -q .github/workflows/azure-migration-tests.yml
        $LASTEXITCODE | Should -Be 0
        git -C $repo commit -qm "Remove a workflow"
        $LASTEXITCODE | Should -Be 0
        $splatPlan = @{
            ModuleBase = $repo
            BaseSha    = $base
            HeadSha    = git -C $repo rev-parse HEAD
        }
        $matrix = New-AzureTestMatrix @splatPlan
        @($matrix.include).Count | Should -Be 0
    }

    It "keeps the selection of the other files when a workflow changes with them" {
        $paths = @(
            ".github/workflows/azure-migration-tests.yml"
            ".github/scripts/Build-MinioCiImage.sh"
            "tests/Get-DbaAgentJob.Tests.ps1"
        )
        $matrix = Get-PlanForChange -Paths $paths
        $matrix.include.Count | Should -Be 1
        $matrix.include[0].files -split "\|" | Sort-Object | Should -Be @("dbatools.Tests.ps1", "Get-DbaAgentJob.Tests.ps1")
    }

    It "runs only the general module check for a PowerShell script of another suite" {
        $paths = @(
            ".github/scripts/gh-actions.ps1"
            ".github/workflows/integration-tests.yml"
        )
        $matrix = Get-PlanForChange -Paths $paths
        $matrix.include.Count | Should -Be 1
        $matrix.include[0].files | Should -Be "dbatools.Tests.ps1"
    }

    It "keeps the affected test alongside the general check when Claude settings also change" {
        $matrix = Get-PlanForChange -Paths @(".claude/settings.json", "tests/Get-DbaComputerCertificate.Tests.ps1")
        $matrix.include.Count | Should -Be 1
        $matrix.include[0].files -split "\|" | Sort-Object | Should -Be @("dbatools.Tests.ps1", "Get-DbaComputerCertificate.Tests.ps1")
    }

    It "keeps only the general module check for the policy and janitor" {
        $paths = @(".github/runners/runner-policy.ps1", ".github/runners/janitor-runbook.ps1")
        $matrix = Get-PlanForChange -Paths $paths
        $matrix.include.Count | Should -Be 1
        $matrix.include[0].files | Should -Be "dbatools.Tests.ps1"
    }

    BeforeDiscovery {
        $sharedChanges = @(
            @{ SharedPath = "tests/appveyor.common.ps1" }
            @{ SharedPath = "private/functions/configuration/Read-DbatoolsConfigPersisted.ps1" }
            @{ SharedPath = ".github/runners/azure-test-matrix.ps1" }
            @{ SharedPath = ".github/runners/bootstrap-runner.ps1" }
            @{ SharedPath = ".github/runners/image-scripts/step1-tools.ps1" }
            @{ SharedPath = ".github/runners/tests/helper.ps1" }
            @{ SharedPath = ".github/runners/unknown.ps1" }
            @{ SharedPath = ".github/workflows/ci-azure.yml" }
            @{ SharedPath = ".github/scripts/install-dbatools-library.ps1" }
            @{ SharedPath = ".github/dbatools-library-version.json" }
            @{ SharedPath = ".github/unknown.json" }
        )
    }

    It "keeps full coverage when a controller change also touches <SharedPath>" -ForEach $sharedChanges {
        $matrix = Get-PlanForChange -Paths @(".github/runners/controller/profile.ps1", $SharedPath)
        $matrix.include.Count | Should -Be 10
    }

    It "keeps full coverage for a deleted fleet file" {
        $base = git -C $repo rev-parse HEAD
        git -C $repo rm -q .github/runners/controller/host.json
        $LASTEXITCODE | Should -Be 0
        git -C $repo commit -qm "Remove a controller file"
        $LASTEXITCODE | Should -Be 0
        $splatPlan = @{
            ModuleBase = $repo
            BaseSha    = $base
            HeadSha    = git -C $repo rev-parse HEAD
        }
        $matrix = New-AzureTestMatrix @splatPlan
        $matrix.include.Count | Should -Be 10
    }

    It "plans one default worker for a change to the general test alone" {
        $matrix = Get-PlanForChange -Paths "tests/dbatools.Tests.ps1"
        $matrix.include.Count | Should -Be 1
        $matrix.include[0].scenario | Should -Be "default"
        $matrix.include[0].files | Should -Be "dbatools.Tests.ps1"
    }

    It "loads a retry's files in a fresh worker process, using Windows PowerShell on Windows" {
        $env:DBATOOLS_USE_TEST_PLAN = "true"
        $env:DBATOOLS_TEST_FILES = "Get-DbaComputerCertificate.Tests.ps1|New-DbaComputerCertificate.Tests.ps1"
        $shell = if ($env:OS -eq "Windows_NT") { "powershell.exe" } else { "pwsh" }
        $worker = {
            $ErrorActionPreference = "Stop"
            . ./tests/appveyor.common.ps1
            $files = Get-TestsForBuildScenario -ModuleBase $PWD.Path
            Get-ChildItem -File -Path $files | ForEach-Object Name
        }
        Push-Location $repo
        try {
            $actual = & $shell -NoProfile -NonInteractive -Command $worker.ToString()
            $LASTEXITCODE | Should -Be 0
            $actual | Should -Be @($env:DBATOOLS_TEST_FILES -split "\|")
        } finally {
            Pop-Location
        }
    }

    It "uses full coverage on a mixed change to shared CI code without losing or repeating any file" {
        $matrix = Get-PlanForChange -Paths @("tests/appveyor.common.ps1", "public/Get-DbaBuild.ps1")
        $matrix.include.Count | Should -Be 10
        @($matrix.include | Where-Object sspi).Count | Should -Be 1
        $env:DBATOOLS_USE_TEST_PLAN = "true"
        $actual = foreach ($row in $matrix.include) {
            $env:DBATOOLS_TEST_FILES = $row.files
            Get-TestsForBuildScenario -ModuleBase $repo
        }
        . "$repo/tests/pester.groups.ps1"
        $enabled = Get-ChildItem -File -Path "$repo/tests/*.Tests.ps1" | Where-Object {
            $PSItem.Name.Split(".")[0] -notin ($TestsRunGroups.disabled + $TestsRunGroups.appveyor_disabled)
        }
        $actual.Name | Sort-Object | Should -Be @($enabled.Name | Sort-Object)
        foreach ($scenario in @("SINGLE", "MULTI", "COPY", "HADR", "RESTART")) {
            $expected = Get-TestsForScenario -Scenario $scenario -AllTests $enabled
            $rows = $matrix.include | Where-Object scenario -EQ $scenario
            $rows.files -split "\|" | Sort-Object | Should -Be @($expected.Name | Sort-Object)
        }
    }

    It "keeps a change to the Windows SSPI test scoped and runs its PowerShell 7 check once" {
        $matrix = Get-PlanForChange -Paths "tests/Connect-DbaInstance.WindowsSspi.Tests.ps1"
        $matrix.include.Count | Should -Be 1
        $matrix.include[0].files -split "\|" | Sort-Object | Should -Be @("Connect-DbaInstance.WindowsSspi.Tests.ps1", "dbatools.Tests.ps1")
        $matrix.include[0].sspi | Should -BeTrue
        $matrix.include[0].InstanceSingle | Should -Be "sql2022"
    }

    It "finds a private helper called with parentheses alongside an unrelated test" {
        $matrix = Get-PlanForChange -Paths @("private/functions/ConvertTo-JsDate.ps1", "tests/dbatools.Tests.ps1")
        $files = $matrix.include.files -split "\|"
        $files | Should -Contain "ConvertTo-DbaTimeline.Tests.ps1"
        $files | Should -Contain "dbatools.Tests.ps1"
        $matrix.include.Count | Should -BeLessThan 10
    }

    It "does not let a known test mask an unmapped change" {
        $matrix = Get-PlanForChange -Paths @("private/functions/Unmapped-Helper.ps1", "tests/dbatools.Tests.ps1")
        $matrix.include.Count | Should -Be 10
    }

    It "returns full coverage and a successful native status if the base commit is unavailable" {
        $splatMissing = @{
            ModuleBase = $repo
            BaseSha    = "0" * 40
            HeadSha    = git -C $repo rev-parse HEAD
        }
        $matrix = New-AzureTestMatrix @splatMissing 2>$null
        $LASTEXITCODE | Should -Be 0
        $matrix.include.Count | Should -Be 10
    }

    It "rejects a stale head instead of running tests against a different checkout" {
        $splatStale = @{
            ModuleBase = $repo
            BaseSha    = git -C $repo rev-parse HEAD
            HeadSha    = git -C $repo rev-parse HEAD~1
        }
        { New-AzureTestMatrix @splatStale } | Should -Throw "*checked-out head*"
    }

    It "fails an empty, missing, duplicate or invalid file assignment" {
        $env:DBATOOLS_USE_TEST_PLAN = "true"
        foreach ($value in @("", "missing.Tests.ps1", "dbatools.Tests.ps1|dbatools.Tests.ps1", "../dbatools.Tests.ps1")) {
            $env:DBATOOLS_TEST_FILES = $value
            { Get-TestsForBuildScenario -ModuleBase $repo -Silent } | Should -Throw
        }
    }

    It "finds callers added on development without treating its harness changes as PR changes" {
        $base = git -C $repo rev-parse HEAD
        git -C $repo checkout -q -b feature
        Add-Content -LiteralPath "$repo/private/functions/ConvertTo-JsDate.ps1" -Value " "
        Add-Content -LiteralPath "$repo/.github/runners/controller/profile.ps1" -Value " "
        git -C $repo commit -qam "Change a helper and the fleet controller"
        $LASTEXITCODE | Should -Be 0
        git -C $repo checkout -q -b updated-base $base
        Add-Content -LiteralPath "$repo/tests/appveyor.common.ps1" -Value " "
        Add-Content -LiteralPath "$repo/public/Backup-DbaComputerCertificate.ps1" -Value "ConvertTo-JsDate"
        git -C $repo commit -qam "Change the harness and introduce a caller"
        $LASTEXITCODE | Should -Be 0
        git -C $repo checkout -q feature
        git -C $repo merge -q --no-edit updated-base
        $LASTEXITCODE | Should -Be 0
        git -C $repo checkout -q updated-base
        git -C $repo merge -q --no-edit --no-ff feature
        $LASTEXITCODE | Should -Be 0
        $splatPlan = @{
            ModuleBase = $repo
            BaseSha    = git -C $repo rev-parse "HEAD^1"
            HeadSha    = git -C $repo rev-parse HEAD
        }
        $matrix = New-AzureTestMatrix @splatPlan
        $files = $matrix.include.files -split "\|"
        $files | Should -Not -Contain "appveyor.common.Tests.ps1"
        $files | Should -Contain "Backup-DbaComputerCertificate.Tests.ps1"
        $files | Should -Contain "ConvertTo-DbaTimeline.Tests.ps1"
        $files | Should -Contain "dbatools.Tests.ps1"
        $matrix.include.Count | Should -BeLessThan 10
    }

    It "requests no worker when the push after a passed head only changes another workflow" {
        $splatPush = @{
            First  = "tests/Get-DbaAgentJob.Tests.ps1"
            Second = ".github/workflows/azure-migration-tests.yml", ".github/scripts/Build-MinioCiImage.sh"
        }
        $splatPlan = Get-PushedChange @splatPush
        $matrix = New-AzureTestMatrix @splatPlan
        @($matrix.include).Count | Should -Be 0

        # Without a passed head the same merge commit plans the whole PR.
        $splatPlan.Remove("TestedSha")
        $matrix = New-AzureTestMatrix @splatPlan
        @($matrix.include).Count | Should -Be 1
        $matrix.include[0].files -split "\|" | Sort-Object | Should -Be @("dbatools.Tests.ps1", "Get-DbaAgentJob.Tests.ps1")
    }

    It "plans the whole PR when the push after a passed head changes <Second>" -ForEach @(
        @{ Second = "tests/New-DbaAgentJob.Tests.ps1" }
        @{ Second = ".github/scripts/gh-actions.ps1" }
    ) {
        $splatPlan = Get-PushedChange -First "tests/Get-DbaAgentJob.Tests.ps1" -Second $Second
        $matrix = New-AzureTestMatrix @splatPlan
        $files = $matrix.include.files -split "\|"
        $files | Should -Contain "Get-DbaAgentJob.Tests.ps1"
        $files | Should -Contain "dbatools.Tests.ps1"
    }

    It "does not count the files that the branch took in from development" {
        $splatPush = @{
            First       = "tests/Get-DbaAgentJob.Tests.ps1"
            Development = "tests/appveyor.common.ps1", "public/Get-DbaBuild.ps1"
        }
        $splatPlan = Get-PushedChange @splatPush
        $matrix = New-AzureTestMatrix @splatPlan
        @($matrix.include).Count | Should -Be 0
    }

    It "plans the whole PR and returns a successful native status when the passed head is <Reason>" -ForEach @(
        @{ Reason = "unavailable"; Sha = "0" * 40 }
        @{ Reason = "no commit id"; Sha = "--output=passed" }
    ) {
        $splatPlan = Get-PushedChange -First "tests/Get-DbaAgentJob.Tests.ps1" -Second ".vscode/settings.json"
        $splatPlan.TestedSha = $Sha
        $matrix = New-AzureTestMatrix @splatPlan 2>$null 3>$null
        $LASTEXITCODE | Should -Be 0
        @($matrix.include).Count | Should -Be 1
        Test-Path -LiteralPath "$repo/passed" | Should -BeFalse
    }
}
