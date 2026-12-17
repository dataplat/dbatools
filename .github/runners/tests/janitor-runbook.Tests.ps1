BeforeAll {
    $script:JanitorPath = (Resolve-Path "$PSScriptRoot/../janitor-runbook.ps1").Path
    $script:Now = (Get-Date).ToUniversalTime()
}

Describe "janitor runner protection" {
    BeforeDiscovery {
        $incompleteTimestampCases = @(
            @{ Case = "a date without a time"; NewTimestamp = { param($now) $now.ToString("yyyy-MM-dd") } }
            @{ Case = "a time without a zone"; NewTimestamp = { param($now) $now.AddMinutes(-5).ToString("yyyy-MM-ddTHH:mm:ss") } }
            @{ Case = "a DateTime of unspecified kind"; NewTimestamp = { param($now) [datetime]::SpecifyKind($now.AddMinutes(-5), [DateTimeKind]::Unspecified) } }
        )
        $unreadablePushCases = @(
            @{ Case = "the commit comes back without a message"; Payload = @{ head = "nomessage" }; Messages = @{ "nomessage" = $null } }
            @{ Case = "the push has no head SHA"; Payload = @{ ref = "refs/heads/feature" }; Messages = @{ } }
        )
    }

    BeforeEach {
        $script:RemovedVms = @()
        $script:RemovedNics = @()
        $script:RemovedPips = @()
        $script:Events = @()
        $script:Runs = @()
        $script:Vms = @()
        $script:Nics = @()
        $script:Pips = @()
        $script:ResourceCreatedAt = @{ }
        $script:ResourceTags = @{ }
        $script:CommitMessages = @{ }
        $script:CommitLookups = @()
        $script:RunsUnavailable = $false

        function Connect-AzAccount {
            param([switch]$Identity, [string]$WarningAction)
        }

        function Invoke-RestMethod {
            param(
                [string]$Uri,
                [hashtable]$Headers,
                [int]$TimeoutSec
            )
            if ($Uri -like "*/events?*") {
                # like the real cmdlet, emit the top-level JSON array as one Object[]
                return , @($script:Events)
            }
            if ($Uri -match "/commits/([^/?]+)$") {
                $sha = $Matches[1]
                $script:CommitLookups += $sha
                if (-not $script:CommitMessages.ContainsKey($sha)) {
                    throw "404 Not Found: commit $sha"
                }
                return [pscustomobject]@{ commit = [pscustomobject]@{ message = $script:CommitMessages[$sha] } }
            }
            if ($script:RunsUnavailable) {
                throw "503 Service Unavailable"
            }
            [pscustomobject]@{ workflow_runs = $script:Runs }
        }

        function Start-Sleep {
            param([int]$Seconds)
        }

        function Get-AzVM {
            param([string]$ResourceGroupName)
            $script:Vms
        }

        function Remove-AzVM {
            param(
                [string]$ResourceGroupName,
                [string]$Name,
                [switch]$Force
            )
            $script:RemovedVms += $Name
        }

        function Get-AzNetworkInterface {
            param([string]$ResourceGroupName)
            $script:Nics
        }

        function Remove-AzNetworkInterface {
            param(
                [string]$ResourceGroupName,
                [string]$Name,
                [switch]$Force
            )
            $script:RemovedNics += $Name
        }

        function Get-AzPublicIpAddress {
            param([string]$ResourceGroupName)
            $script:Pips
        }

        function Get-AzVmss {
            param(
                [string]$ResourceGroupName,
                [string]$VMScaleSetName,
                [string]$ErrorAction
            )
        }

        function Remove-AzPublicIpAddress {
            param(
                [string]$ResourceGroupName,
                [string]$Name,
                [switch]$Force
            )
            $script:RemovedPips += $Name
        }

        function Get-AzResource {
            param(
                [string]$ResourceId,
                [switch]$ExpandProperties,
                [string]$ErrorAction
            )
            [pscustomobject]@{
                CreatedTime = $script:ResourceCreatedAt[$ResourceId]
                Tags        = $script:ResourceTags[$ResourceId]
            }
        }
    }

    It "uses the scheduled partner group for VM and network inventory" {
        $script:groups = @()
        function Get-AzVM { param($ResourceGroupName) $script:groups += $ResourceGroupName }
        function Get-AzNetworkInterface { param($ResourceGroupName) $script:groups += $ResourceGroupName }
        function Get-AzPublicIpAddress { param($ResourceGroupName) $script:groups += $ResourceGroupName }
        function Get-AzVmss { param($ResourceGroupName) $script:groups += $ResourceGroupName }
        . $script:JanitorPath -ResourceGroup "fixture" -HardCapHours 4 | Out-Null
        $script:groups.Count | Should -BeGreaterOrEqual 4
        $script:groups | Sort-Object -Unique | Should -Be "fixture"
    }

    BeforeDiscovery {
        $eligibility = @(
            @{ EventName = "push"; Branch = "development"; Bot = $false; Cap = 0; ExpectedDeletes = 0 }
            @{ EventName = "push"; Branch = "Development"; Bot = $false; Cap = 0; ExpectedDeletes = 1 }
            @{ EventName = "workflow_dispatch"; Branch = "test"; Bot = $false; Cap = 0; ExpectedDeletes = 0 }
            @{ EventName = "workflow_dispatch"; Branch = "test"; Bot = $true; Cap = 0; ExpectedDeletes = 1 }
            @{ EventName = "pull_request"; Branch = "test"; Bot = $false; Cap = 4; ExpectedDeletes = 1 }
            @{ EventName = "pull_request"; Branch = "test"; Bot = $false; Cap = 0; ExpectedDeletes = 0 }
        )
    }

    It "handles <EventName> on <Branch> with bot=<Bot> and cap=<Cap>" -ForEach $eligibility {
        $lane = (Import-PowerShellDataFile "$PSScriptRoot/../controller/fleet-config.psd1").OPT_IN_PUSH_USERS
        $login = if ($Bot) { "controller[bot]" } else { $lane }
        $script:Runs = @(
            [pscustomobject]@{
                actor         = @{ login = $login }
                display_title = "ci-azure [pool:$lane]"
                event         = $EventName
                head_branch   = $Branch
                status        = "in_progress"
                updated_at    = $script:Now.ToString("o")
            }
        )
        $script:Vms = @(
            [pscustomobject]@{
                Name        = "dbatools-runners_old"
                TimeCreated = $script:Now.AddHours(-5)
                Tags        = @{ runnerPool = $lane }
            }
        )
        . $script:JanitorPath -HardCapHours $Cap | Out-Null
        $script:RemovedVms.Count | Should -Be $ExpectedDeletes
    }

    It "honors the manual circuit only on the tagged sponsorship scale set (<FleetName>, tagged=<Tagged>)" -ForEach @(
        @{ FleetName = "sponsorship"; Tagged = $true; Expected = 1 }
        @{ FleetName = "sponsorship"; Tagged = $false; Expected = 0 }
        @{ FleetName = "msdn"; Tagged = $true; Expected = 0 }
    ) {
        $entries = (Get-Content "$PSScriptRoot/../azure-environments.json" -Raw | ConvertFrom-Json).environments
        $entry = $entries.$FleetName
        $script:ScaleSet = @{
            Id   = "/subscriptions/$($entry.subscriptionId)/resourceGroups/$($entry.resourceGroup)/providers/Microsoft.Compute/virtualMachineScaleSets/$($entry.vmss)"
            Name = $entry.vmss
            Tags = @{ fleetHeartbeat = $script:Now.ToString("o") }
            Sku  = @{ Capacity = 1 }
        }
        if ($Tagged) {
            $script:ScaleSet.Tags.fleetCircuitOpenAt = $script:Now.ToString("o")
        }
        $script:Updates = @()
        $script:ScaleReads = 0
        function Get-AzVmss {
            param($ResourceGroupName, $VMScaleSetName, $ErrorAction)
            $script:ScaleReads++
            $script:ScaleSet
        }
        function Update-AzVmss {
            param($ResourceGroupName, $Name, $VirtualMachineScaleSet)
            $script:Updates += $VirtualMachineScaleSet.Sku.Capacity
        }
        $lane = (Import-PowerShellDataFile "$PSScriptRoot/../controller/fleet-config.psd1").OPT_IN_PUSH_USERS
        $script:Runs = @(
            [pscustomobject]@{
                actor         = @{ login = $lane }
                display_title = "ci-azure"
                event         = "workflow_dispatch"
                status        = "in_progress"
                updated_at    = $script:Now.ToString("o")
            }
        )
        $script:Vms = @(
            [pscustomobject]@{
                Name        = "dbatools-runners_new"
                TimeCreated = $script:Now.AddMinutes(-10)
                Tags        = @{ runnerPool = $lane }
            }
            [pscustomobject]@{ Name = "ps3smoke-123"; TimeCreated = $script:Now.AddMinutes(-10) }
        )
        . $script:JanitorPath | Out-Null
        $script:RemovedVms.Count | Should -Be $Expected
        $script:ScaleReads | Should -Be 2
        $script:Updates.Count | Should -Be $Expected
        if ($Expected) {
            $script:RemovedVms | Should -Be "dbatools-runners_new"
            $script:Updates | Should -Be 0
        }
    }

    It "protects the active lane instead of the newest runners from another lane" {
        $script:Runs = @(
            [pscustomobject]@{
                actor         = [pscustomobject]@{ login = "andreasjordan" }
                display_title = "ci-azure"
                event         = "pull_request"
                status        = "in_progress"
                updated_at    = $script:Now.ToString("o")
            }
        )
        $andreasVms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_andreas-$PSItem"
                    TimeCreated = $script:Now.AddHours(-6)
                    Tags        = @{ runnerPool = "andreasjordan" }
                }
            })
        $niphVms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_niph-$PSItem"
                    TimeCreated = $script:Now.AddHours(-5)
                    Tags        = @{ runnerPool = "niphlod" }
                }
            })
        $script:Vms = @($andreasVms + $niphVms)

        . $script:JanitorPath | Out-Null

        @($script:RemovedVms | Where-Object { $PSItem -like "*andreas*" }).Count | Should -Be 0
        @($script:RemovedVms | Where-Object { $PSItem -like "*niph*" }).Count | Should -Be 10
    }

    It "preserves ten maintainer runners for a CI run completed within the grace period" {
        $script:Runs = @(
            [pscustomobject]@{
                actor         = [pscustomobject]@{ login = "andreasjordan" }
                display_title = "ci-azure"
                event         = "pull_request"
                status        = "completed"
                updated_at    = $script:Now.AddMinutes(-19).ToString("o")
            }
        )
        $script:Vms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_andreas-$PSItem"
                    TimeCreated = $script:Now.AddHours(-6)
                    Tags        = @{ runnerPool = "andreasjordan" }
                }
            })

        . $script:JanitorPath | Out-Null

        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "keeps live lanes protected when a run carries an unreadable timestamp" {
        # The completed niphlod run cannot be dated; it only stops counting as recent,
        # while the live andreasjordan and community lanes keep their runners past the
        # 4h cap for excess capacity.
        $script:Runs = @(
            [pscustomobject]@{
                actor         = [pscustomobject]@{ login = "andreasjordan" }
                display_title = "ci-azure"
                event         = "pull_request"
                status        = "in_progress"
                updated_at    = $script:Now.ToString("o")
            }
            [pscustomobject]@{
                actor         = [pscustomobject]@{ login = "a-contributor" }
                display_title = "ci-azure"
                event         = "pull_request"
                status        = "in_progress"
                updated_at    = $script:Now.ToString("o")
            }
            [pscustomobject]@{
                actor         = [pscustomobject]@{ login = "niphlod" }
                display_title = "ci-azure"
                event         = "pull_request"
                status        = "completed"
                updated_at    = "not a timestamp"
            }
        )
        $andreasVms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_andreas-$PSItem"
                    TimeCreated = $script:Now.AddHours(-6)
                    Tags        = @{ runnerPool = "andreasjordan" }
                }
            })
        $communityVms = @(1..5 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_community-$PSItem"
                    TimeCreated = $script:Now.AddHours(-6)
                    Tags        = @{ runnerPool = "community" }
                }
            })
        $script:Vms = @($andreasVms + $communityVms)

        $warnings = . $script:JanitorPath 3>&1 | Where-Object { $PSItem -is [System.Management.Automation.WarningRecord] }

        @($warnings | Where-Object { $PSItem.Message -like "unreadable GitHub timestamp*" }).Count | Should -BeGreaterThan 0
        $mode | Should -Be "active"
        $activeMaintainers | Should -Be @("andreasjordan")
        $communityLive | Should -BeTrue
        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "applies the age caps to every lane when GitHub cannot be read" {
        # The runs request fails after the events arrived; the runners are past every
        # fallback age cap, community included.
        $script:RunsUnavailable = $true
        $script:Runs = @(
            [pscustomobject]@{
                actor         = [pscustomobject]@{ login = "andreasjordan" }
                display_title = "ci-azure"
                event         = "pull_request"
                status        = "in_progress"
                updated_at    = $script:Now.ToString("o")
            }
        )
        $andreasVms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_andreas-$PSItem"
                    TimeCreated = $script:Now.AddHours(-14)
                    Tags        = @{ runnerPool = "andreasjordan" }
                }
            })
        $communityVms = @(1..5 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_community-$PSItem"
                    TimeCreated = $script:Now.AddHours(-14)
                    Tags        = @{ runnerPool = "community" }
                }
            })
        $script:Vms = @($andreasVms + $communityVms)

        . $script:JanitorPath 3>$null | Out-Null

        $mode | Should -Be "github-unreachable"
        @($script:RemovedVms | Where-Object { $PSItem -like "*andreas*" }).Count | Should -Be 10
        @($script:RemovedVms | Where-Object { $PSItem -like "*community*" }).Count | Should -Be 5
    }

    It "drops the lanes it marked when the check fails after classifying them" {
        # The live runs mark andreasjordan and community active. The updated_at of a
        # stranger's completed run is first read by the community classification, after
        # the maintainer lanes and the live community lane are marked, and it cannot even
        # be turned into a string.
        $unconvertible = [pscustomobject]@{ }
        $splatThrowingToString = @{
            MemberType = "ScriptMethod"
            Name       = "ToString"
            Value      = { throw "unexpected failure" }
            Force      = $true
        }
        $unconvertible | Add-Member @splatThrowingToString
        $script:Runs = @(
            [pscustomobject]@{
                actor         = [pscustomobject]@{ login = "andreasjordan" }
                display_title = "ci-azure"
                event         = "pull_request"
                status        = "in_progress"
                updated_at    = $script:Now.ToString("o")
            }
            [pscustomobject]@{
                actor         = [pscustomobject]@{ login = "a-contributor" }
                display_title = "ci-azure"
                event         = "pull_request"
                status        = "in_progress"
                updated_at    = $script:Now.ToString("o")
            }
            [pscustomobject]@{
                actor         = [pscustomobject]@{ login = "a-stranger" }
                display_title = "ci-azure"
                event         = "pull_request"
                status        = "completed"
                updated_at    = $unconvertible
            }
        )
        $andreasVms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_andreas-$PSItem"
                    TimeCreated = $script:Now.AddHours(-14)
                    Tags        = @{ runnerPool = "andreasjordan" }
                }
            })
        $communityVms = @(1..5 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_community-$PSItem"
                    TimeCreated = $script:Now.AddHours(-14)
                    Tags        = @{ runnerPool = "community" }
                }
            })
        $script:Vms = @($andreasVms + $communityVms)

        $warnings = . $script:JanitorPath 3>&1 | Where-Object { $PSItem -is [System.Management.Automation.WarningRecord] }

        @($warnings | Where-Object { $PSItem.Message -like "GitHub activity check failed*" }).Count | Should -Be 1
        $mode | Should -Be "github-unreachable"
        @($script:RemovedVms | Where-Object { $PSItem -like "*andreas*" }).Count | Should -Be 10
        @($script:RemovedVms | Where-Object { $PSItem -like "*community*" }).Count | Should -Be 5
    }

    It "keeps the stale mode when the last activity cannot be dated for the log" {
        # The created_at of a stranger's event is read only for the stale log line.
        $unconvertible = [pscustomobject]@{ }
        $splatThrowingToString = @{
            MemberType = "ScriptMethod"
            Name       = "ToString"
            Value      = { throw "unexpected failure" }
            Force      = $true
        }
        $unconvertible | Add-Member @splatThrowingToString
        $script:Events = @(
            [pscustomobject]@{
                actor      = [pscustomobject]@{ login = "a-stranger" }
                type       = "WatchEvent"
                created_at = $unconvertible
                payload    = [pscustomobject]@{ }
            }
        )

        $warnings = . $script:JanitorPath 3>&1 | Where-Object { $PSItem -is [System.Management.Automation.WarningRecord] }

        @($warnings | Where-Object { $PSItem.Message -like "GitHub activity check failed*" }) | Should -BeNullOrEmpty
        @($warnings | Where-Object { $PSItem.Message -like "could not date the last activity*" }).Count | Should -Be 1
        $mode | Should -Be "stale"
    }

    It "applies the conservative caps when an unreadable completed run is the only possible activity" {
        # The runners are 2h old: past the 1h stale cap, within the 3h and 13h caps.
        $script:Runs = @(
            [pscustomobject]@{
                actor         = [pscustomobject]@{ login = "niphlod" }
                display_title = "ci-azure"
                event         = "pull_request"
                status        = "completed"
                updated_at    = "not a timestamp"
            }
        )
        $script:Vms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_niph-$PSItem"
                    TimeCreated = $script:Now.AddHours(-2)
                    Tags        = @{ runnerPool = "niphlod" }
                }
            })

        . $script:JanitorPath 3>$null | Out-Null

        $mode | Should -Be "activity-unknown"
        $runnerMaxHours | Should -BeIn @(3, 13)
        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "treats a completed run as unknown activity when its timestamp is <Case>" -ForEach $incompleteTimestampCases {
        # Read as midnight, or in the wrong zone, today's completed run could look
        # expired and the lane stale.
        $script:Runs = @(
            [pscustomobject]@{
                actor         = [pscustomobject]@{ login = "niphlod" }
                display_title = "ci-azure"
                event         = "pull_request"
                status        = "completed"
                updated_at    = & $NewTimestamp $script:Now
            }
        )
        $script:Vms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_niph-$PSItem"
                    TimeCreated = $script:Now.AddHours(-2)
                    Tags        = @{ runnerPool = "niphlod" }
                }
            })

        . $script:JanitorPath 3>$null | Out-Null

        $mode | Should -Be "activity-unknown"
        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "reads the commit when the listed head commit lacks its message" {
        $script:Events = @(
            [pscustomobject]@{
                actor      = [pscustomobject]@{ login = "potatoqualitee" }
                type       = "PushEvent"
                created_at = $script:Now.AddMinutes(-5).ToString("o")
                payload    = [pscustomobject]@{
                    head    = "listed"
                    commits = @([pscustomobject]@{ sha = "listed"; message = $null })
                }
            }
        )
        $script:CommitMessages = @{ "listed" = "Get-DbaDatabase - Fix a thing [do ci]" }

        . $script:JanitorPath 3>$null | Out-Null

        $script:CommitLookups | Should -Be @("listed")
        $activeMaintainers | Should -Be @("potatoqualitee")
    }

    It "treats a [do ci] candidate push as unknown when <Case>" -ForEach $unreadablePushCases {
        $script:Events = @(
            [pscustomobject]@{
                actor      = [pscustomobject]@{ login = "potatoqualitee" }
                type       = "PushEvent"
                created_at = $script:Now.AddMinutes(-5).ToString("o")
                payload    = [pscustomobject]$Payload
            }
        )
        $script:CommitMessages = $Messages
        $script:Vms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_potato-$PSItem"
                    TimeCreated = $script:Now.AddHours(-2)
                    Tags        = @{ runnerPool = "potatoqualitee" }
                }
            })

        . $script:JanitorPath 3>$null | Out-Null

        $mode | Should -Be "activity-unknown"
        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "applies the conservative caps when an undatable push is the only possible activity" {
        $script:Events = @(
            [pscustomobject]@{
                actor      = [pscustomobject]@{ login = "niphlod" }
                type       = "PushEvent"
                created_at = "not a timestamp"
                payload    = [pscustomobject]@{ head = "abc" }
            }
        )
        $script:Vms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_niph-$PSItem"
                    TimeCreated = $script:Now.AddHours(-2)
                    Tags        = @{ runnerPool = "niphlod" }
                }
            })

        . $script:JanitorPath 3>$null | Out-Null

        $mode | Should -Be "activity-unknown"
        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "reads DateTime timestamps under a day-first culture" {
        # PowerShell 7 delivers the GitHub timestamps as DateTime; the 13th fails a
        # culture-bound reparse in en-GB. The clock is frozen on the 13th so the recent
        # push is the only reason the lane is protected; misread, the lane goes stale
        # or falls back to the 3h night cap and its 6h-old runners die.
        $frozenNow = [datetime]::SpecifyKind([datetime]"2026-11-13T03:50:00", [DateTimeKind]::Utc)
        function Get-Date {
            $frozenNow
        }
        $script:Events = @(
            [pscustomobject]@{
                actor      = [pscustomobject]@{ login = "niphlod" }
                type       = "PushEvent"
                created_at = $frozenNow.AddMinutes(-5)
                payload    = [pscustomobject]@{ head = "abc" }
            }
        )
        $script:Vms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_niph-$PSItem"
                    TimeCreated = $frozenNow.AddHours(-6)
                    Tags        = @{ runnerPool = "niphlod" }
                }
            })

        $originalCulture = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo("en-GB")
            . $script:JanitorPath 3>$null | Out-Null
        } finally {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = $originalCulture
        }

        $mode | Should -Be "active"
        $activeMaintainers | Should -Be @("niphlod")
        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "reads the [do ci] marker of a push from its head commit" {
        # The events API sends a push with its head SHA and no commit list.
        $script:Events = @(
            [pscustomobject]@{
                actor      = [pscustomobject]@{ login = "potatoqualitee" }
                type       = "PushEvent"
                created_at = $script:Now.AddMinutes(-5).ToString("o")
                payload    = [pscustomobject]@{ head = "c0ffee"; ref = "refs/heads/feature" }
            }
        )
        $script:CommitMessages = @{ "c0ffee" = "Get-DbaDatabase - Fix a thing [do ci]" }
        $script:Vms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_potato-$PSItem"
                    TimeCreated = $script:Now.AddHours(-6)
                    Tags        = @{ runnerPool = "potatoqualitee" }
                }
            })

        . $script:JanitorPath | Out-Null

        $activeMaintainers | Should -Be @("potatoqualitee")
        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "does not look up pushes of a lane a live run already proves active" {
        $script:Runs = @(
            [pscustomobject]@{
                actor         = [pscustomobject]@{ login = "potatoqualitee" }
                display_title = "ci-azure [do ci]"
                event         = "push"
                status        = "in_progress"
                head_commit   = [pscustomobject]@{ message = "Fix a thing [do ci]" }
                updated_at    = $script:Now.ToString("o")
            }
        )
        $script:Events = @(
            [pscustomobject]@{
                actor      = [pscustomobject]@{ login = "potatoqualitee" }
                type       = "PushEvent"
                created_at = $script:Now.AddMinutes(-5).ToString("o")
                payload    = [pscustomobject]@{ head = "unreadable"; ref = "refs/heads/feature" }
            }
        )
        $script:Vms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_potato-$PSItem"
                    TimeCreated = $script:Now.AddHours(-6)
                    Tags        = @{ runnerPool = "potatoqualitee" }
                }
            })

        . $script:JanitorPath 3>$null | Out-Null

        $script:CommitLookups | Should -BeNullOrEmpty
        $mode | Should -Be "active"
        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "keeps protecting other lanes when a push cannot be read" {
        $script:Runs = @(
            [pscustomobject]@{
                actor         = [pscustomobject]@{ login = "andreasjordan" }
                display_title = "ci-azure"
                event         = "pull_request"
                status        = "in_progress"
                updated_at    = $script:Now.ToString("o")
            }
        )
        $script:Events = @(
            [pscustomobject]@{
                actor      = [pscustomobject]@{ login = "potatoqualitee" }
                type       = "PushEvent"
                created_at = $script:Now.AddMinutes(-5).ToString("o")
                payload    = [pscustomobject]@{ head = "unreadable"; ref = "refs/heads/feature" }
            }
        )
        $script:Vms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_andreas-$PSItem"
                    TimeCreated = $script:Now.AddHours(-6)
                    Tags        = @{ runnerPool = "andreasjordan" }
                }
            })

        $warnings = . $script:JanitorPath 3>&1 | Where-Object { $PSItem -is [System.Management.Automation.WarningRecord] }

        $script:CommitLookups | Should -Be @("unreadable", "unreadable", "unreadable")
        @($warnings | Where-Object { $PSItem.Message -like "commit lookup for push unreadable failed*" }).Count | Should -Be 1
        $mode | Should -Be "active"
        $activeMaintainers | Should -Be @("andreasjordan")
        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "applies the conservative caps when an unreadable push is the only possible activity" {
        # No workflow run lists the push yet. The runners are 2h old: past the 1h stale
        # cap, within the 3h and 13h conservative caps.
        $script:Events = @(
            [pscustomobject]@{
                actor      = [pscustomobject]@{ login = "potatoqualitee" }
                type       = "PushEvent"
                created_at = $script:Now.AddMinutes(-5).ToString("o")
                payload    = [pscustomobject]@{ head = "unreadable"; ref = "refs/heads/feature" }
            }
        )
        $script:Vms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_potato-$PSItem"
                    TimeCreated = $script:Now.AddHours(-2)
                    Tags        = @{ runnerPool = "potatoqualitee" }
                }
            })

        . $script:JanitorPath 3>$null | Out-Null

        $mode | Should -Be "activity-unknown"
        $runnerMaxHours | Should -BeIn @(3, 13)
        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "does not count a push whose head commit lacks the [do ci] marker" {
        $script:Events = @(
            [pscustomobject]@{
                actor      = [pscustomobject]@{ login = "potatoqualitee" }
                type       = "PushEvent"
                created_at = $script:Now.AddMinutes(-5).ToString("o")
                payload    = [pscustomobject]@{ head = "beef"; ref = "refs/heads/feature" }
            }
        )
        $script:CommitMessages = @{ "beef" = "Get-DbaDatabase - Fix a thing" }

        . $script:JanitorPath | Out-Null

        $mode | Should -Be "stale"
        $activeMaintainers | Should -BeNullOrEmpty
    }

    It "counts a maintainer push from the events feed as activity" {
        $script:Events = @(
            [pscustomobject]@{
                actor      = [pscustomobject]@{ login = "niphlod" }
                type       = "PushEvent"
                created_at = $script:Now.AddMinutes(-5).ToString("o")
                payload    = [pscustomobject]@{ head = "abc"; commits = @() }
            }
            [pscustomobject]@{
                actor      = [pscustomobject]@{ login = "someone-else" }
                type       = "WatchEvent"
                created_at = $script:Now.AddMinutes(-90).ToString("o")
                payload    = [pscustomobject]@{ }
            }
        )
        $script:Vms = @(1..10 | ForEach-Object {
                [pscustomobject]@{
                    Name        = "dbatools-runners_niph-$PSItem"
                    TimeCreated = $script:Now.AddHours(-6)
                    Tags        = @{ runnerPool = "niphlod" }
                }
            })

        . $script:JanitorPath | Out-Null

        $mode | Should -Be "active"
        $activeMaintainers | Should -Be @("niphlod")
        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "uses expired smoke tags only for matching unattached resources without creation times" {
        $expired = $script:Now.AddHours(-1).ToString("yyyy-MM-ddTHH:mm:ssZ")
        $future = $script:Now.AddHours(1).ToString("yyyy-MM-ddTHH:mm:ssZ")
        $script:Nics = @()
        $script:Pips = @()
        foreach ($number in 156..162) {
            $name = "ps3smoke-$number"
            $tags = @{
                smokeRunId     = "123456789"
                smokeRunNumber = "$number"
                smokeExpiresAt = $expired
            }
            switch ($number) {
                157 { $tags.smokeExpiresAt = $future }
                158 { $tags.smokeRunNumber = "156" }
                159 { $tags.smokeExpiresAt = "yesterday" }
                160 { $tags.Remove("smokeRunId") }
                161 { $tags = @{} }
            }
            $nic = "${name}VMNic"
            $pip = "${name}PublicIP"
            $script:ResourceTags[$nic] = $tags
            $script:ResourceTags[$pip] = $tags
            $script:Nics += [pscustomobject]@{ Name = $nic; Id = $nic; VirtualMachine = ($number -eq 162) }
            $script:Pips += [pscustomobject]@{ Name = $pip; Id = $pip; IpConfiguration = ($number -eq 162) }
        }
        $script:Vms = @(
            [pscustomobject]@{ Name = "ps3smoke-157"; Tags = $script:ResourceTags["ps3smoke-157VMNic"] }
        )

        . $script:JanitorPath | Out-Null

        $script:RemovedNics | Should -Be @("ps3smoke-156VMNic")
        $script:RemovedPips | Should -Be @("ps3smoke-156PublicIP")
        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "keeps the two-hour smoke VM cap even with malformed or far-future tags" {
        $script:Vms = @(
            foreach ($number in 163..166) {
                $expiry = $script:Now.AddHours(24).ToString("yyyy-MM-ddTHH:mm:ssZ")
                if ($number % 2 -eq 0) {
                    $expiry = "invalid"
                }
                [pscustomobject]@{
                    Name        = "ps3smoke-$number"
                    TimeCreated = if ($number -le 164) { $script:Now.AddHours(-3) }
                    Tags        = @{
                        smokeRunId     = "123456789"
                        smokeRunNumber = "$number"
                        smokeExpiresAt = $expiry
                    }
                }
            }
        )

        . $script:JanitorPath | Out-Null

        $script:RemovedVms | Should -Be @("ps3smoke-163", "ps3smoke-164", "ps3smoke-165", "ps3smoke-166")
    }

    It "deletes only orphaned networking older than the provisioning grace period" {
        $oldNicId = "/subscriptions/test/resourceGroups/dbatools-ci/providers/Microsoft.Network/networkInterfaces/old-Nic-1"
        $youngNicId = "/subscriptions/test/resourceGroups/dbatools-ci/providers/Microsoft.Network/networkInterfaces/young-Nic-1"
        $oldPipId = "/subscriptions/test/resourceGroups/dbatools-ci/providers/Microsoft.Network/publicIPAddresses/instancepublicip-old"
        $youngPipId = "/subscriptions/test/resourceGroups/dbatools-ci/providers/Microsoft.Network/publicIPAddresses/instancepublicip-young"
        $script:Nics = @(
            [pscustomobject]@{
                Name           = "old-Nic-1"
                Id             = $oldNicId
                VirtualMachine = $null
            }
            [pscustomobject]@{
                Name           = "young-Nic-1"
                Id             = $youngNicId
                VirtualMachine = $null
            }
        )
        $script:Pips = @(
            [pscustomobject]@{
                Name            = "instancepublicip-old"
                Id              = $oldPipId
                IpConfiguration = $null
            }
            [pscustomobject]@{
                Name            = "instancepublicip-young"
                Id              = $youngPipId
                IpConfiguration = $null
            }
        )
        $script:ResourceCreatedAt = @{
            $oldNicId   = $script:Now.AddMinutes(-30)
            $youngNicId = $script:Now.AddMinutes(-2)
            $oldPipId   = $script:Now.AddMinutes(-30)
            $youngPipId = $script:Now.AddMinutes(-2)
        }

        . $script:JanitorPath | Out-Null

        $script:RemovedNics | Should -Be @("old-Nic-1")
        $script:RemovedPips | Should -Be @("instancepublicip-old")
    }
}

Describe "janitor against the live GitHub API" {
    # The real Invoke-RestMethod talks to api.github.com, the boundary whose response
    # shape hid the unrolled events feed; only Azure stays stubbed, with an empty
    # resource group so nothing can be deleted.
    BeforeEach {
        $script:RemovedVms = @()

        function Connect-AzAccount {
            param([switch]$Identity, [string]$WarningAction)
        }

        function Get-AzVM {
            param([string]$ResourceGroupName)
        }

        function Remove-AzVM {
            param(
                [string]$ResourceGroupName,
                [string]$Name,
                [switch]$Force
            )
            $script:RemovedVms += $Name
        }

        function Get-AzNetworkInterface {
            param([string]$ResourceGroupName)
        }

        function Get-AzPublicIpAddress {
            param([string]$ResourceGroupName)
        }

        function Get-AzVmss {
            param(
                [string]$ResourceGroupName,
                [string]$VMScaleSetName,
                [string]$ErrorAction
            )
        }
    }

    It "reads the events feed and the workflow runs without falling back" {
        $warnings = . $script:JanitorPath 3>&1 | Where-Object { $PSItem -is [System.Management.Automation.WarningRecord] }

        @($warnings | Where-Object { $PSItem.Message -like "GitHub activity check failed*" }) | Should -BeNullOrEmpty
        # activity-unknown is a correct outcome too: the commit of a recent push to a
        # since force-pushed or deleted branch answers 404
        $mode | Should -BeIn @("active", "stale", "activity-unknown")
        $events.Count | Should -BeGreaterThan 1
        $parsed = @($events | ForEach-Object { ConvertTo-JanitorUtc -Value $PSItem.created_at } | Where-Object { $null -ne $PSItem -and $PSItem -gt $utcNow.AddDays(-120) -and $PSItem -le $utcNow.AddMinutes(5) })
        $parsed.Count | Should -Be $events.Count
        $workflowRuns = @($runResponse.workflow_runs)
        $workflowRuns.Count | Should -BeGreaterThan 1
        $parsedRuns = @($workflowRuns | ForEach-Object { ConvertTo-JanitorUtc -Value $PSItem.updated_at } | Where-Object { $null -ne $PSItem -and $PSItem -gt $utcNow.AddDays(-365) -and $PSItem -le $utcNow.AddMinutes(5) })
        $parsedRuns.Count | Should -Be $workflowRuns.Count
        $script:RemovedVms | Should -BeNullOrEmpty
    }

    It "reads the message of a pushed commit from its head SHA" {
        . $script:JanitorPath 3>$null | Out-Null
        $pushEvent = [pscustomobject]@{
            payload = [pscustomobject]@{ head = "f60caabe92c95a1baa0bd35c1ed546dfa4b345ff" }
        }

        Get-JanitorPushMessage -ActivityEvent $pushEvent | Should -BeLike "Get-DbaUptime - Let the instance measure its uptime*"
    }
}
