# Plan on the hosted runner. Loading dbatools requires the Windows test environment,
# so find callers from the checked-out sources without importing the module.

# The Azure job runs the module, its tests and the harness under tests/. It reads
# nothing else of the checkout except through dbatools.Tests.ps1, whose style check
# scans every PowerShell file for byte order marks, tabs and trailing spaces.
# "general" is a PowerShell file that only this check reads, "none" a file that no
# test reads. No answer means that the tests read the path or that nobody mapped it.
function Get-AzureUnreadScope {
    param($ModuleBase, [string]$Path)

    # Provisioning tools run outside the Windows test job. The image build
    # driver is one of these tools, but the scripts baked into the image are not.
    $fleetTools = @(
        ".github/runners/azure-environments.json"
        ".github/runners/build-modern-image.ps1"
        ".github/runners/controller-infra.ps1"
        ".github/runners/Copy-FleetSecret.ps1"
        ".github/runners/debug.ps1"
        ".github/runners/deploy-controller.ps1"
        ".github/runners/fleet-environment.ps1"
        ".github/runners/fleet-request.ps1"
        ".github/runners/Get-AzureEnvironmentChoice.ps1"
        ".github/runners/infra.ps1"
        ".github/runners/janitor-infra.ps1"
        ".github/runners/Register-FleetWebhook.ps1"
    )
    # Other workflows, the scripts and images of the other suites, and editor, agent
    # and repository settings. The list names what is known to be unread, so a new
    # file under .github/ stays unmapped. Two files there do reach the worker:
    # ci-azure.yml defines the job and appveyor.prep runs install-dbatools-library.ps1
    # with the pin in dbatools-library-version.json. en-us/ is no part of the list either:
    # Find-DbaCommand.Tests.ps1 rebuilds its index from the help file there.
    $unread = @(
        "^\.(?:aider|claude|devcontainer|vscode)/"
        "^\.github/(?:ISSUE_TEMPLATE|docker|prompts)/"
        "^\.github/workflows/(?!ci-azure\.yml$)"
        "^\.github/scripts/(?!install-dbatools-library\.ps1$)"
        "^\.github/(?:CODEOWNERS|FUNDING\.yml|actionlint\.yaml|dependabot\.yml|smo-resource-floors\.json)$"
        "^\.(?:gitignore|markdownlint\.json)$"
    ) -join "|"
    # Markdown is documentation, except in a folder of the module. dbatools.psm1 imports
    # every file of private/configurations and opt, whatever its extension.
    if ($Path -match "\.md$" -and $Path -cnotmatch "^(?:bin|opt|private|public|xml)/") {
        return "none"
    }
    $exists = Test-Path -LiteralPath (Join-Path $ModuleBase $Path) -PathType Leaf
    if ($Path -cnotmatch $unread) {
        # The Windows runner-tests workflow covers fleet logic separately.
        # Keep the module smoke check and continue checking every other path.
        # Changes to the matrix planner, image or bootstrap still need all lanes.
        # Only the general module check scans PowerShell files under .claude/.
        $fleet = $Path -cin $fleetTools -or
            $Path -cmatch "^\.github/runners/(?:controller/|tests/[^/]+\.Tests\.ps1$|(?:runner-policy|janitor-runbook)\.ps1$)"
        # A deleted fleet file keeps the full suite.
        if (-not $fleet -or -not $exists) {
            return
        }
    }
    # Nothing is left to scan of a deleted file.
    if ($exists -and $Path -match "\.ps[dm]?1$") {
        return "general"
    }
    "none"
}

function Get-AzureRelatedTest {
    param($ModuleBase, $ChangedFiles, $Tests)

    $sources = @()
    $nestedHelpers = @()
    $selected = @{}
    foreach ($path in $ChangedFiles) {
        $scope = Get-AzureUnreadScope -ModuleBase $ModuleBase -Path $path
        if ($scope -eq "none") {
            continue
        }
        if (-not $scope -and -not (Test-Path -LiteralPath (Join-Path $ModuleBase $path) -PathType Leaf)) {
            Write-Host "Full suite required for missing or deleted path: $path"
            return
        }
        # The general test dot-sources the command structure analyzer.
        if ($scope -eq "general" -or $path -ceq "tests/dbatools.CommandStructure.ps1") {
            $selected["dbatools.Tests.ps1"] = $true
            continue
        }
        if ($path -match "^tests/([\w.-]+\.Tests\.ps1)$") {
            # A change to a test alone does not change all users of the command.
            $selected[$Matches[1]] = $true
        } elseif ($path -match "^(?:public/|private/functions/(?<folder>[\w-]+/)*)(?<command>[\w-]+)\.ps1$") {
            $sources += $Matches.command
            if ($Matches.folder) {
                $nestedHelpers += $Matches.command
            }
        } else {
            Write-Host "Full suite required for unmapped path: $path"
            return
        }
    }
    if (-not $sources.Count -and -not $selected.Count) {
        return
    }
    $selected["dbatools.Tests.ps1"] = $true
    if (-not $sources.Count) {
        $Tests | Where-Object { $selected[$PSItem.Name] }
        return
    }

    # A nested helper can also run at module import or inside the test harness.
    # These entry points have no command-specific test to follow below.
    if ($nestedHelpers.Count) {
        $splatPrivate = @{
            LiteralPath = "$ModuleBase/private"
            Include     = @("*.ps1", "*.psm1")
            File        = $true
            Recurse     = $true
        }
        $sharedScripts = @(
            Get-Item -LiteralPath "$ModuleBase/dbatools.psm1"
            Get-ChildItem @splatPrivate | Where-Object FullName -NotMatch "[\\/]private[\\/]functions[\\/]"
        )
        $sharedUse = $sharedScripts | Select-String -Pattern $nestedHelpers -SimpleMatch | Select-Object -First 1
        if ($sharedUse) {
            Write-Host "Full suite required for $($sharedUse.Pattern) referenced in $($sharedUse.FileName)."
            return
        }
    }

    # Include transitive callers and private helpers. Retain the harness's
    # conservative text match (including references in diagnostic strings).
    $callers = @{}
    foreach ($folder in @("public", "private/functions")) {
        $source = Join-Path $ModuleBase $folder
        $splatScripts = @{
            LiteralPath = $source
            Filter      = "*.ps1"
            Recurse     = $true
            File        = $true
        }
        foreach ($file in Get-ChildItem @splatScripts) {
            $tokens = $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
            if ($errors) {
                Write-Warning "Cannot reliably determine dependencies for $($file.Name)."
                return
            }
            $commands = $ast.FindAll({
                    $args[0] -is [System.Management.Automation.Language.CommandAst]
                }, $true)
            $references = @(
                foreach ($command in $commands) {
                    $command.GetCommandName()
                }
                # Legacy discovery also includes command names followed by
                # a space in messages. Keep that coverage alongside direct calls.
                $code = $ast.Extent.Text -replace "(?s)<#.*?#>", ""
                foreach ($mention in [regex]::Matches($code, "\w+-[\w-]+(?= |[},)])")) {
                    $mention.Value
                }
            )
            foreach ($callee in $references) {
                if (-not $callee -or $callee -eq $file.BaseName) {
                    continue
                }
                if (-not $callers.ContainsKey($callee)) {
                    $callers[$callee] = @{}
                }
                $callers[$callee][$file.BaseName] = $true
            }
        }
    }

    # Resolve each root independently. A known file in a mixed change must
    # never hide a helper for which we cannot establish any coverage.
    $byCommand = @{}
    foreach ($test in $Tests) {
        $byCommand[$test.Name.Split(".")[0]] += @($test.Name)
    }
    foreach ($source in $sources) {
        $found = $false
        $visited = @{}
        $pending = New-Object System.Collections.Queue
        $pending.Enqueue($source)
        while ($pending.Count) {
            $name = $pending.Dequeue()
            if ($visited[$name]) {
                continue
            }
            $visited[$name] = $true
            foreach ($fileName in $byCommand[$name]) {
                $selected[$fileName] = $true
                $found = $true
            }
            foreach ($caller in $callers[$name].Keys) {
                $pending.Enqueue($caller)
            }
        }
        if (-not $found) {
            Write-Host "No enabled test found for $source or its callers."
            return
        }
    }
    $Tests | Where-Object { $selected[$PSItem.Name] }
}

# Name what a plan tests: the plan itself and every file of the checkout that a test
# can read, with its mode and content. Equal keys mean the same tests on the same
# files, so a result can stand for both. A file that no test reads is left out, and a
# change to it keeps the key. Compare checkouts, never the heads of a PR: the tests run
# on the merge commit, which also changes when development moves or when a push takes
# a file back to its state on development.
function Get-AzureTestInputKey {
    param(
        [Parameter(Mandatory)]
        [string]$ModuleBase,
        [Parameter(Mandatory)]
        [string]$HeadSha,
        [Parameter(Mandatory)]
        [string]$Plan
    )

    # No key means that no result is reused, so every failure here runs the tests.
    $entries = @()
    if ($HeadSha -match "^[a-f0-9]{40}$" -and (git -C $ModuleBase rev-parse HEAD) -eq $HeadSha) {
        $entries = @(git -C $ModuleBase ls-tree -r $HeadSha)
    }
    if ($LASTEXITCODE -ne 0 -or -not $entries.Count) {
        Write-Warning "Git could not list the files of the planned checkout. No earlier result is reused."
        $global:LASTEXITCODE = 0
        return
    }
    $read = foreach ($entry in $entries) {
        # Mode, type and object id, then a tab and the path.
        $path = ($entry -split "\t", 2)[1]
        if ((Get-AzureUnreadScope -ModuleBase $ModuleBase -Path $path) -ne "none") {
            $entry
        }
    }
    $text = (@($read) + $Plan) -join "`n"
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha256.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($text))
    } finally {
        $sha256.Dispose()
    }
    -join ($hash | ForEach-Object { $PSItem.ToString("x2") })
}

function Get-AzureTestSeconds {
    param([string]$Name, [hashtable]$Seconds)

    $weight = $Seconds[$Name]
    if (-not $weight) {
        # Mean SINGLE file cost, including the per-file Pester invocation.
        $weight = 6
    }
    if ($Name -eq "Connect-DbaInstance.WindowsSspi.Tests.ps1") {
        $weight += 18
    }
    $weight
}

function Split-AzureSingleTest {
    param(
        [string[]]$Files,
        [hashtable]$Seconds,
        [int]$TargetSeconds
    )

    # A second SINGLE job repeats about two minutes of prep, SQL and harness work.
    # Preserve the old PR fan-out ceiling even for a few very expensive tests.
    $setup = 120
    $families = @{}
    $weights = @{}
    $total = 0
    foreach ($name in $Files | Sort-Object -Culture en-US) {
        $weight = Get-AzureTestSeconds -Name $name -Seconds $Seconds
        $total += $weight
        $noun = $name -replace "^[^-]+-", ""
        if (-not $families[$noun]) {
            $families[$noun] = @{
                Name    = $noun
                Files   = @()
                Seconds = 0
            }
        }
        $families[$noun].Files += $name
        $families[$noun].Seconds += $weight
        $weights[$name] = $weight
    }

    # Keep related verbs together unless the family alone exceeds the startup budget.
    # A file is indivisible, including its BeforeAll and AfterAll.
    $units = foreach ($family in $families.Values) {
        if ($family.Seconds -gt $setup) {
            foreach ($name in $family.Files) {
                [pscustomobject]@{
                    Name    = $name
                    Files   = @($name)
                    Seconds = $weights[$name]
                }
            }
        } else {
            [pscustomobject]$family
        }
    }

    $cap = [math]::Min(5, [int][math]::Ceiling($Files.Count / 5))
    if ($TargetSeconds -gt 0) {
        $cap = [math]::Min($cap, [int][math]::Ceiling($total / $TargetSeconds))
    }
    # Compare ideal finish times. A worker cannot shorten an indivisible group.
    $largest = ($units | Measure-Object -Property Seconds -Maximum).Maximum
    # Require at least half the repeated setup time in potential wall-clock savings.
    $parts = 1
    while ($parts -lt $cap) {
        $next = [math]::Max([double]$largest, $total / ($parts + 1))
        if ($total / $parts - $next -lt $setup / 2) {
            break
        }
        $parts++
    }
    $workers = foreach ($index in 1..$parts) {
        [pscustomobject]@{
            Index   = $index
            Seconds = $setup
            Files   = @()
        }
    }
    $splatOrder = @{
        Property = @(
            @{ Expression = "Seconds"; Descending = $true }
            "Name"
        )
        Culture  = "en-US"
    }
    foreach ($unit in $units | Sort-Object @splatOrder) {
        $worker = $workers | Sort-Object Seconds, Index | Select-Object -First 1
        $worker.Files += $unit.Files
        $worker.Seconds += $unit.Seconds
    }
    $workers
}

function Join-AzureTestJob {
    param($Rows, [hashtable]$Seconds, [int]$TargetSeconds)

    # appveyor.sqlserver starts each distinct instance once. Preserve all role
    # mappings (MULTI and COPY use the same engines in opposite directions).
    # Never mix machine-wide changes, HADR, or already balanced SINGLE parts.
    $jobs = @()
    foreach ($row in $Rows) {
        $share = $row.scenario -in @("SINGLE", "MULTI", "COPY", "default") -and
            (-not $row.part -or $row.part -eq "1/1")
        $cost = 0
        $target = $null
        if ($share) {
            foreach ($name in $row.files -split "\|") {
                $cost += Get-AzureTestSeconds -Name $name -Seconds $Seconds
            }
            $target = $jobs | Where-Object Remaining -ge $cost | Select-Object -First 1
        }
        if (-not $target) {
            $jobs += [pscustomobject]@{
                Row       = $row
                Remaining = if ($share) { $TargetSeconds - $cost } else { 0 }
            }
            continue
        }
        foreach ($key in $row.Keys -like "Instance*") {
            $target.Row[$key] = $row[$key]
        }
        $target.Row.files += "|$($row.files)"
        $target.Row.label += " + $($row.label)"
        $target.Row.sspi = $target.Row.sspi -or $row.sspi
        $target.Remaining -= $cost
    }
    $jobs.Row
}

function New-AzureTestMatrix {
    param(
        [Parameter(Mandatory)]
        [string]$ModuleBase,
        [string]$BaseSha,
        [string]$HeadSha,
        [switch]$UseCommitMessage
    )
    $ErrorActionPreference = "Stop"
    $scenarios = [ordered]@{
        SINGLE  = @{ InstanceSingle = "sql2022" }
        MULTI   = [ordered]@{ InstanceMulti1 = "sql2022"; InstanceMulti2 = "sql2017" }
        COPY    = [ordered]@{ InstanceCopy1 = "sql2017"; InstanceCopy2 = "sql2022" }
        HADR    = @{ InstanceHadr = "sql2019" }
        RESTART = @{ InstanceRestart = "sql2019" }
        default = @{}
    }
    $isPullRequest = $BaseSha -or $HeadSha
    $planned = $isPullRequest -or -not $UseCommitMessage
    $groups = @{}
    $seconds = @{}
    $targetSeconds = 0
    if ($planned) {
        . "$ModuleBase/tests/appveyor.common.ps1"
        . "$ModuleBase/tests/pester.groups.ps1"
        $tests = @(Get-ChildItem -File -Path "$ModuleBase/tests/*.Tests.ps1" | Where-Object {
                $PSItem.Name.Split(".")[0] -notin ($TestsRunGroups.disabled + $TestsRunGroups.appveyor_disabled)
            })
        $selected = $tests
        if ($isPullRequest) {
            if ($BaseSha -notmatch "^[a-f0-9]{40}$" -or $HeadSha -notmatch "^[a-f0-9]{40}$" -or
                (git -C $ModuleBase rev-parse HEAD) -ne $HeadSha) {
                throw "Planning requires the PR's exact base and checked-out head."
            }
            $paths = @(git -C $ModuleBase diff --no-renames --name-only $BaseSha $HeadSha --)
            $selected = @()
            if ($LASTEXITCODE -ne 0) {
                # The hosted pwsh wrapper propagates the last native exit code.
                # A failed comparison has a safe full-suite fallback below.
                Write-Warning "Git could not compare the PR revisions. Selecting every enabled test."
                $global:LASTEXITCODE = 0
            } else {
                # A change that no test reads needs no worker at all. An empty
                # comparison is no such change and keeps the full suite below.
                $read = @($paths | Where-Object { (Get-AzureUnreadScope -ModuleBase $ModuleBase -Path $PSItem) -ne "none" })
                if ($paths.Count -and -not $read.Count) {
                    Write-Host "::notice::Tests skipped: this pull request changes no file that an Azure test reads."
                    return [pscustomobject]@{ include = @() }
                }
                $splatSelection = @{
                    ModuleBase   = $ModuleBase
                    ChangedFiles = $paths
                    Tests        = $tests
                }
                $selected = @(Get-AzureRelatedTest @splatSelection | Sort-Object Name -Unique)
            }
            if (-not $selected.Count) {
                Write-Host "Shared changes or no reliable PR selection. Running the full suite."
                $selected = $tests
            }
        }

        $assigned = @{}
        foreach ($scenario in $scenarios.Keys) {
            if ($scenario -eq "default") {
                $files = @($selected | Where-Object { -not $assigned[$PSItem.Name] })
            } else {
                $files = @(Get-TestsForScenario -Scenario $scenario -AllTests $selected)
            }
            foreach ($file in $files) {
                if ($assigned[$file.Name] -or $file.Name -notmatch "^[\w.-]+\.Tests\.ps1$") {
                    throw "Ambiguous test assignment for $($file.Name)"
                }
                $assigned[$file.Name] = $true
            }
            $groups[$scenario] = @($files | Sort-Object Name)
        }

        # Aim for eight minutes of tests per scoped PR worker, plus the two
        # minutes of setup. Never change full, fallback or legacy dispatch plans.
        if ($isPullRequest -and $selected.Count -lt $tests.Count) {
            $targetSeconds = 480
        }
        $path = Join-Path $PSScriptRoot "azure-test-seconds.csv"
        if (Test-Path -LiteralPath $path) {
            foreach ($sample in Import-Csv -LiteralPath $path) {
                $value = 0
                if ($sample.File -and [int]::TryParse($sample.Seconds, [ref]$value) -and $value -gt 0) {
                    $seconds[$sample.File] = [math]::Min(3600, $value)
                }
            }
        }
    }

    $rows = @()
    foreach ($scenario in $scenarios.Keys) {
        $parts = 1
        $files = @($groups[$scenario])
        if ($planned -and -not $files.Count) {
            continue
        }
        if ($scenario -eq "SINGLE") {
            # Avoid five SQL startups for a handful of files. Large selections
            # retain the same five parallel workers as a full development push.
            $parts = 5
            if ($planned) {
                $splatSplit = @{
                    Files         = $files.Name
                    Seconds       = $seconds
                    TargetSeconds = $targetSeconds
                }
                $workers = @(Split-AzureSingleTest @splatSplit)
                $parts = $workers.Count
            }
        }
        for ($index = 0; $index -lt $parts; $index++) {
            $row = [ordered]@{ scenario = $scenario }
            if ($scenario -eq "SINGLE") {
                $row.part = "$($index + 1)/$parts"
            }
            $row += $scenarios[$scenario]
            $row.label = $row.Values -join ", "
            $row.sspi = $scenario -eq "SINGLE" -and $index -eq 0
            if ($planned) {
                $names = $files.Name
                if ($scenario -eq "SINGLE") {
                    $names = $workers[$index].Files
                    $row.sspi = $names -contains "Connect-DbaInstance.WindowsSspi.Tests.ps1"
                }
                $row.files = $names -join "|"
            }
            $rows += $row
        }
    }
    if (-not $rows.Count) {
        throw "An authorized build must have at least one test job."
    }
    if ($targetSeconds) {
        $splatJoin = @{
            Rows          = $rows
            Seconds       = $seconds
            TargetSeconds = $targetSeconds
        }
        $rows = @(Join-AzureTestJob @splatJoin)
    }
    if ($planned) {
        foreach ($row in $rows) {
            Write-Host "$($row.label) selected $(($row.files -split "\|").Count) file(s)"
        }
    }
    [pscustomobject]@{ include = $rows }
}
