# Plan on the hosted runner. Loading dbatools requires the Windows test environment,
# so find callers from the checked-out sources without importing the module.
function Get-AzureRelatedTest {
    param($ModuleBase, $ChangedFiles, $Tests)

    $sources = @()
    $selected = @{}
    foreach ($path in $ChangedFiles) {
        if ($path -match "\.md$") {
            continue
        }
        if (-not (Test-Path -LiteralPath (Join-Path $ModuleBase $path) -PathType Leaf)) {
            return
        }
        # The Windows runner-tests workflow covers fleet logic separately.
        # Keep the module smoke check and continue checking every other path.
        # Changes to the matrix planner, image or bootstrap still need all lanes.
        # Only the general module check scans PowerShell files under .claude/.
        if ($path -clike ".claude/*" -or
            $path -cmatch "^\.github/runners/(?:controller/|tests/[^/]+\.Tests\.ps1$|(?:runner-policy|janitor-runbook)\.ps1$)") {
            $selected["dbatools.Tests.ps1"] = $true
            continue
        }
        if ($path -match "^tests/([\w.-]+\.Tests\.ps1)$") {
            # A change to a test alone does not change all users of the command.
            $selected[$Matches[1]] = $true
        } elseif ($path -match "^(?:public|private/functions)/([\w-]+)\.ps1$") {
            $sources += $Matches[1]
        } else {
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
            return
        }
    }
    $Tests | Where-Object { $selected[$PSItem.Name] }
}

function Split-AzureSingleTest {
    param(
        [string[]]$Files,
        [hashtable]$Seconds
    )

    # A second SINGLE job repeats about two minutes of prep, SQL and harness work.
    # Preserve the old PR fan-out ceiling even for a few very expensive tests.
    $setup = 120
    $sspi = "Connect-DbaInstance.WindowsSspi.Tests.ps1"
    $families = @{}
    $weights = @{}
    $total = 0
    foreach ($name in $Files | Sort-Object -Culture en-US) {
        $weight = $Seconds[$name]
        if (-not $weight) {
            # Mean SINGLE file cost, including the per-file Pester invocation.
            $weight = 6
        }
        if ($name -eq $sspi) {
            $weight += 18
        }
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
                $seconds = @{}
                $path = Join-Path $PSScriptRoot "azure-test-seconds.csv"
                if (Test-Path -LiteralPath $path) {
                    foreach ($sample in Import-Csv -LiteralPath $path) {
                        $value = 0
                        if ($sample.File -and [int]::TryParse($sample.Seconds, [ref]$value) -and $value -gt 0) {
                            $seconds[$sample.File] = [math]::Min(3600, $value)
                        }
                    }
                }
                $workers = @(Split-AzureSingleTest -Files $files.Name -Seconds $seconds)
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
                Write-Host "$($row.label) selected $(@($names).Count) file(s)"
            }
            $rows += $row
        }
    }
    if (-not $rows.Count) {
        throw "An authorized build must have at least one test job."
    }
    [pscustomobject]@{ include = $rows }
}
