#Requires -Version 7.0
BeforeAll {
    . "$PSScriptRoot/../Get-AzureEnvironmentChoice.ps1"
    $script:environments = (Get-Content "$PSScriptRoot/../azure-environments.json" -Raw | ConvertFrom-Json).environments
    $script:primary = $script:environments.sponsorship.runnerLabel
    $script:secondary = $script:environments.msdn.runnerLabel
}

Describe "Projected cost routing" -Tag UnitTests {
    BeforeEach {
        $script:data = @{
            SignedIn = $true
            State    = "Enabled"
            Hours    = @{}
            Cost     = @()
            Previous = "none"
        }
        $script:splatChoice = @{
            Environments = $script:environments
            Period       = Get-FleetPeriod -Now "2026-12-16T12:00Z" -StartDay 21
            Readings     = $script:data
        }
    }

    BeforeDiscovery {
        $limits = @(
            @{ Amount = 109.99; Last = "sponsorship"; Expected = "msdn" }
            @{ Amount = 110; Last = "sponsorship"; Expected = "sponsorship" }
            @{ Amount = 110; Last = "msdn"; Expected = "msdn" }
            @{ Amount = 124.99; Last = "msdn"; Expected = "msdn" }
            @{ Amount = 125; Last = "msdn"; Expected = "sponsorship" }
            @{ Amount = 125.01; Last = "msdn"; Expected = "sponsorship" }
        )
        $readers = @("SignedIn", "State", "Cost", "Hours", "Previous")
    }

    It "routes <Amount> after <Last> to <Expected>" -ForEach $limits {
        $script:data.Cost = @(@{ Day = "20261201"; Cost = $Amount; Group = "other"; Currency = "USD" })
        $script:data.Previous = $script:environments.$Last.runnerLabel
        (Get-FleetChoice @script:splatChoice).Label | Should -Be $script:environments.$Expected.runnerLabel
    }

    It "overrides either direction only after successful reads" {
        (Get-FleetChoice @script:splatChoice -Pin sponsorship).Label | Should -Be $script:primary
        $script:data.Hours["20261215"] = 300
        (Get-FleetChoice @script:splatChoice).Label | Should -Be $script:primary
        (Get-FleetChoice @script:splatChoice -Pin msdn).Label | Should -Be $script:secondary
        $script:data.State = "Disabled"
        (Get-FleetChoice @script:splatChoice -Pin msdn).Label | Should -Be $script:primary
    }

    It "fails to sponsorship for missing <_>" -ForEach $readers {
        $script:data.Remove($PSItem)
        (Get-FleetChoice @script:splatChoice -Pin msdn).Label | Should -Be $script:primary
    }

    It "rejects a foreign currency" {
        $script:data.Cost = @(@{ Day = "20261201"; Cost = 1; Group = "other"; Currency = "EUR" })
        (Get-FleetChoice @script:splatChoice).Rule | Should -Be "Reader failure"
    }

    It "uses seven days of prior history across a rollover without charging for that history" {
        $script:splatChoice.Period = Get-FleetPeriod -Now "2026-12-21T01:00Z" -StartDay 21
        $script:data.Cost = @(
            @{ Day = "20261213"; Cost = 500; Group = "old"; Currency = "USD" }
            @{ Day = "20261214"; Cost = 2; Group = "other"; Currency = "USD" }
            @{ Day = "20261214"; Cost = 4; Group = "more"; Currency = "USD" }
            @{ Day = "20261221"; Cost = 121; Group = "dbatools-ci"; Currency = "USD" }
            @{ Day = "20261221"; Cost = 1; Group = "other"; Currency = "USD" }
        )
        $script:data.Hours["20261221"] = 2
        $decision = Get-FleetChoice @script:splatChoice
        $decision.Reported | Should -Be 122
        $decision.UnreportedFleet | Should -Be 0
        $decision.UnreportedOther | Should -Be 5
        $decision.Projected | Should -Be 127
        $decision.Label | Should -Be $script:primary
    }

    It "does not subtract previous overestimates from later days" {
        $script:data.Cost = @(
            @{ Day = "20261214"; Cost = 124; Group = "dbatools-ci"; Currency = "USD" }
            @{ Day = "20261216"; Cost = 0.1; Group = "dbatools-ci"; Currency = "USD" }
        )
        $script:data.Hours["20261216"] = 3
        $decision = Get-FleetChoice @script:splatChoice
        $decision.UnreportedFleet | Should -Be 1.25
        $decision.UnreportedOther | Should -Be 0
        $decision.Label | Should -Be $script:primary
    }

    It "starts on the 21st even across the new year" {
        (Get-FleetPeriod -Now "2027-01-20T23:59Z" -StartDay 21).Start.ToString("yyyyMMdd") | Should -Be "20261221"
        (Get-FleetPeriod -Now "2027-01-21T00:00Z" -StartDay 21).Start.ToString("yyyyMMdd") | Should -Be "20270121"
    }
}

Describe "Resource Graph lifetime reconciliation" -Tag UnitTests {
    BeforeEach {
        $script:window = [datetimeoffset]"2026-12-14T00:00Z"
        $script:splatHours = @{
            Now       = $script:window.AddHours(30)
            Window    = $script:window
            Events    = @()
            Inventory = @()
        }
        $script:create = @{ id = "vm"; ts = $script:window.AddHours(22); change = "Create" }
        $script:delete = @{ id = "vm"; ts = $script:window.AddHours(25); change = "Delete" }
    }

    It "clips an older machine, and splits at midnight" {
        $script:splatHours.Inventory = @(@{ id = "vm"; created = $script:window.AddHours(-2) })
        $hours = Get-FleetVmHours @script:splatHours
        $hours["20261214"] | Should -Be 24
        $hours["20261215"] | Should -Be 6
        $script:splatHours.Inventory = @()
        $script:splatHours.Events = @($script:create, $script:delete)
        $hours = Get-FleetVmHours @script:splatHours
        $hours["20261214"] | Should -Be 2
        $hours["20261215"] | Should -Be 1
    }

    It "counts a leading deletion and a new lifetime with a delayed create" {
        $script:splatHours.Events = @($script:delete)
        $script:splatHours.Inventory = @(@{ id = "vm"; created = $script:window.AddHours(27) })
        $hours = Get-FleetVmHours @script:splatHours
        $hours["20261214"] | Should -Be 24
        $hours["20261215"] | Should -Be 4
    }

    It "handles two lives on one day and a confirmed open life" {
        $script:splatHours.Events = @(
            @{ id = "vm"; ts = $script:window.AddHours(3); change = "Create" }
            @{ id = "vm"; ts = $script:window.AddHours(4); change = "Delete" }
            $script:create
        )
        $script:splatHours.Inventory = @(@{ id = "vm"; created = $script:create.ts.AddMinutes(15) })
        $hours = Get-FleetVmHours @script:splatHours
        $hours["20261214"] | Should -Be 3
        $hours["20261215"] | Should -Be 6
    }

    It "counts the earlier of a tag write and VM write reported together as creation" {
        $script:create.ts = $script:window.AddDays(1).AddMilliseconds(-500)
        $script:create.resourceOp = "Microsoft.Resources/tags/write"
        $vmWrite = @{
            id         = "vm"
            ts         = $script:create.ts.AddMilliseconds(676)
            change     = "Create"
            resourceOp = "Microsoft.Compute/virtualMachines/write"
        }
        $script:splatHours.Events = @($script:create, $vmWrite, $script:delete)
        $hours = Get-FleetVmHours @script:splatHours
        $hours["20261214"] | Should -Be ([timespan]::FromMilliseconds(500).TotalHours)
        $hours["20261215"] | Should -Be 1
        $script:splatHours.Events = @($script:create, $vmWrite, $vmWrite, $script:delete)
        { Get-FleetVmHours @script:splatHours } | Should -Throw "*Repeated*"
        $vmWrite.ts = $script:create.ts.AddSeconds(3)
        $script:splatHours.Events = @($script:create, $vmWrite, $script:delete)
        { Get-FleetVmHours @script:splatHours } | Should -Throw "*Repeated*"
    }

    It "accepts the VM write first too, but never two VM writes or a missing operation" {
        $script:create.resourceOp = "Microsoft.Compute/virtualMachines/write"
        $second = $script:create.Clone()
        $second.ts = $script:create.ts.AddSeconds(1)
        $script:splatHours.Events = @($script:create, $second, $script:delete)
        { Get-FleetVmHours @script:splatHours } | Should -Throw "*Repeated*"
        $second.resourceOp = $null
        { Get-FleetVmHours @script:splatHours } | Should -Throw "*Repeated*"
        $second.resourceOp = "Microsoft.Resources/tags/write"
        (Get-FleetVmHours @script:splatHours)["20261214"] | Should -Be 2
    }

    It "rejects repeated events, missing inventory and mismatches" {
        $script:splatHours.Events = @($script:create, $script:create)
        { Get-FleetVmHours @script:splatHours } | Should -Throw "*Repeated*"
        $script:splatHours.Events = @($script:delete, $script:delete)
        { Get-FleetVmHours @script:splatHours } | Should -Throw "*Repeated*"
        $script:splatHours.Events = @($script:create)
        { Get-FleetVmHours @script:splatHours } | Should -Throw "*Unconfirmed*"
        $script:splatHours.Inventory = @(@{ id = "vm"; created = $script:create.ts.AddMinutes(16) })
        { Get-FleetVmHours @script:splatHours } | Should -Throw "*mismatch*"
        $script:splatHours.Events = @($script:delete)
        { Get-FleetVmHours @script:splatHours } | Should -Throw "*predates*"
    }
}

Describe "Decision inputs" -Tag UnitTests {
    It "allows the partner label for modern CI and limits PS3 smoke to the existing fleets" {
        $existing = @($script:primary, $script:secondary)
        $modern = $existing + $script:environments.partner.runnerLabel
        $source = Get-Content "$PSScriptRoot/../../workflows/ci-azure-fleet.yml" -Raw
        $source -match "(?m)^\s+([a-z0-9|-]+)\) ttl=4500 ;;" | Should -BeTrue
        ($Matches[1] -split "\|") | Should -Be $existing
        $source -match "(?m)^\s+([a-z0-9-]+)\) ttl=2100 ;;" | Should -BeTrue
        $Matches[1] | Should -Be $script:environments.partner.runnerLabel
        $labels = Get-Content "$PSScriptRoot/../../actionlint.yaml" | Where-Object { $PSItem -match "^    - dbatools-modern" }
        ($labels -replace "^    - ", "") | Should -Be $modern
    }

    It "keeps credentials out of success and failure output" {
        $script:sentinel = [guid]::NewGuid().ToString()
        Mock Protect-FleetToken { }
        Mock Invoke-RestMethod {
            if ($Method -eq "Post") {
                return @{ access_token = $script:sentinel }
            }
            @{ value = $script:sentinel }
        }
        $result = Connect-FleetReader -Tenant tenant -Client client *>&1
        $result | Should -BeNullOrEmpty
        Should -Invoke Protect-FleetToken -Times 2 -Exactly
        Mock Invoke-RestMethod { throw $script:sentinel } -ParameterFilter { $Method -eq "Post" }
        { Connect-FleetReader -Tenant tenant -Client client } | Should -Throw "Sign-in failed*"
        Mock Invoke-RestMethod { throw $script:sentinel } -ParameterFilter { $Method -ne "Post" }
        { Connect-FleetReader -Tenant tenant -Client client } | Should -Throw "Sign-in failed*"
    }
}

Describe "Azure reader completeness" -Tag UnitTests {
    BeforeEach {
        $script:period = Get-FleetPeriod -Now "2026-12-16T12:00Z" -StartDay 21
        $script:page = @{
            columns  = @("Cost", "UsageDate", "ResourceGroupName", "Currency") | ForEach-Object { @{ name = $PSItem } }
            rows     = @(, @(3.5, 20261214, "dbatools-ci", "USD"))
            nextLink = $null
        }
        Mock Read-FleetArm { @{ properties = $script:page } }
    }

    It "reads every cost page and rejects partial responses" {
        $script:page.nextLink = "https://management.azure.com/next"
        Mock Read-FleetArm {
            $script:page.nextLink = $null
            @{ properties = $script:page }
        } -ParameterFilter { $Uri -eq "https://management.azure.com/next" }
        $rows = @(Read-FleetCost -Subscription example -Period $script:period)
        $rows.Count | Should -Be 2
        $rows[1].Cost | Should -Be 3.5
        $script:page.rows = $null
        { Read-FleetCost -Subscription example -Period $script:period } | Should -Throw "*Incomplete*"
    }

    It "rejects unexpected costs" {
        $script:page.rows[0][3] = "EUR"
        { Read-FleetCost -Subscription example -Period $script:period } | Should -Throw "*Invalid cost*"
        $script:page.columns[1].name = "Wrong"
        { Read-FleetCost -Subscription example -Period $script:period } | Should -Throw "*Incomplete*"
    }

    It "rejects a truncated graph response" {
        Mock Read-FleetArm { @{ data = @(); count = 0; resultTruncated = "true" } }
        { Read-FleetGraph -Subscription example -Query resources } | Should -Throw "*Incomplete*"
    }

    It "leaves the previous route behind when a new period begins" {
        $saved = $env:GITHUB_REPOSITORY
        try {
            $env:GITHUB_REPOSITORY = "example/project"
            Mock Invoke-RestMethod {
                if ($Uri -like "*/jobs") {
                    return @{
                        jobs = @(
                            @{ name = "decide"; conclusion = "success"; completed_at = "2026-11-20T23:59Z" }
                            @{ name = "route dbatools-modern"; conclusion = "success" }
                        )
                    }
                }
                $repo = @{ full_name = "example/project" }
                @{
                    workflow_runs = @(
                        @{
                            id              = 123
                            repository      = $repo
                            head_repository = $repo
                            head_branch     = "development"
                            run_attempt     = 1
                            event           = "schedule"
                            conclusion      = "success"
                        }
                    )
                }
            }
            Read-PreviousFleet -Environments $script:environments -Period $script:period | Should -Be "none"
        } finally {
            $env:GITHUB_REPOSITORY = $saved
        }
    }
}

Describe "Partner routing" -Tag UnitTests {
    BeforeEach {
        $entries = (Get-Content "$PSScriptRoot/../azure-environments.json" -Raw | ConvertFrom-Json).environments
        $entries.partner.resourceGroup = "example"
        $script:splatPartner = @{
            Environments = $entries
            Name         = "partner"
            Period       = Get-FleetPeriod -Now "2026-12-16T12:00Z" -StartDay 1
            Readings     = @{
                SignedIn = $true
                State    = "Enabled"
                Cost     = @(@{ Day = "20261214"; Cost = 139.99; Group = "example"; Currency = "USD" })
                Hours    = @{}
                Previous = $script:secondary
            }
        }
    }

    It "switches at 140 including unreported hours and cannot be pinned past the limit" {
        (Get-FleetChoice @script:splatPartner).Label | Should -Be "dbatools-modern-partner"
        $script:splatPartner.Readings.Hours["20261216"] = 1
        (Get-FleetChoice @script:splatPartner).Label | Should -Be $script:primary
        $script:splatPartner.Readings.Hours = @{}
        $script:splatPartner.Readings.Cost[0].Cost = 140
        (Get-FleetChoice @script:splatPartner -Pin partner).Label | Should -Be $script:primary
    }

    It "adds unbilled partner VM hours even when the group has reported supporting-service costs" {
        $script:splatPartner.Readings.Cost[0].Cost = 137
        $script:splatPartner.Readings.Cost += @{ Day = "20261216"; Cost = 1; Group = "example"; Currency = "USD" }
        $script:splatPartner.Readings.Hours["20261216"] = 6

        $choice = Get-FleetChoice @script:splatPartner
        $choice.Reported | Should -Be 138
        [math]::Round($choice.UnreportedFleet, 2) | Should -Be 2.70d
        [math]::Round($choice.Projected, 2) | Should -Be 140.70d
        $choice.Label | Should -Be $script:primary
    }

    It "refuses partner scale-out when pending compute consumes the reservation margin" {
        Mock Read-PartnerBudget { }
        Mock Read-FleetCost {
            @{ Day = $Period.Today.ToString("yyyyMMdd"); Cost = 1; Group = $ResourceGroup; Currency = "USD" }
            @{ Day = $Period.Start.ToString("yyyyMMdd"); Cost = 135.90d; Group = $ResourceGroup; Currency = "USD" }
        }
        Mock Read-FleetHours { @{} }
        $splatReserve = @{
            Subscription    = "sub"
            ResourceGroup   = "example"
            MinimumExisting = 4
            Additional      = 1
        }
        Test-PartnerSpend @splatReserve | Should -BeTrue

        Mock Read-FleetHours { @{ ($Period.Today.ToString("yyyyMMdd")) = 6 } }
        Test-PartnerSpend @splatReserve | Should -BeFalse
    }

    It "retains MSDN hysteresis after a partner decision" {
        $script:splatPartner.Name = "msdn"
        $script:splatPartner.Readings.Previous = "dbatools-modern-partner"
        $script:splatPartner.Readings.Cost[0].Cost = 120
        (Get-FleetChoice @script:splatPartner).Rule | Should -Be "Waiting to return"
    }

    It "reads only the configured group and rejects foreign charges" {
        Mock Read-FleetArm {
            @{ properties = @{
                columns = @("Cost", "UsageDate", "ResourceGroupName", "Currency") | ForEach-Object { @{ name = $PSItem } }
                rows    = @(, @(1, 20261214, "example", "USD"))
            } }
        }
        $splatRead = @{
            Subscription  = "sub"
            Period        = $script:splatPartner.Period
            ResourceGroup = "example"
        }
        (Read-FleetCost @splatRead).Cost | Should -Be 1
        Should -Invoke Read-FleetArm -ParameterFilter { $Uri.AbsolutePath -like "/subscriptions/sub/resourceGroups/example/providers/*" }
        $splatRead.ResourceGroup = "another"
        { Read-FleetCost @splatRead } | Should -Throw "*Unexpected partner charge*"
    }
}

Describe "Temporary partner VM estimates" -Tag UnitTests {
    BeforeEach {
        $script:trialNow = [datetimeoffset]"2026-12-18T12:00Z"
        $script:splatTrial = @{
            Subscription  = "sub"
            ResourceGroup = "fixture"
            Additional    = 5
        }
        $script:events = @(
            @{ id = "smoke"; change = "Create"; ts = "2026-12-17T22:03:46.256Z" }
            @{ id = "smoke"; change = "Delete"; ts = "2026-12-17T22:07:38.319Z" }
        )
        Mock Get-FleetUtcNow { $script:trialNow }
        Mock Read-PartnerBudget { 0d }
        Mock Read-FleetArm {
            if ($Body.type -eq "ActualCost") {
                return @{ properties = @{
                    columns = @("Cost", "UsageDate", "ResourceGroupName", "Currency") | ForEach-Object { @{ name = $PSItem } }
                    rows    = @()
                } }
            }
            $data = @()
            if ($Body.query -like "resourcechanges*") {
                $data = $script:events
            }
            @{ resultTruncated = "false"; count = $data.Count; data = $data }
        }
    }

    It "allows scale-out with a successful empty bill only while the original VM history is visible" {
        Test-PartnerSpend @script:splatTrial | Should -BeTrue
        $script:events = @()
        Test-PartnerSpend @script:splatTrial | Should -BeFalse
    }

    It "refuses to infer zero from an incomplete VM lifetime or a failed cost query" {
        $script:events = @($script:events[0])
        { Test-PartnerSpend @script:splatTrial } | Should -Throw "*Unconfirmed*"
        Mock Read-FleetArm { throw "cost unavailable" } -ParameterFilter { $Body.type -eq "ActualCost" }
        { Test-PartnerSpend @script:splatTrial } | Should -Throw "*cost unavailable*"
    }

    It "stops scale-out at the UTC deadline even with the complete original history" {
        $script:trialNow = [datetimeoffset]"2026-12-19T19:59:59Z"
        $expires = $null
        Test-PartnerSpend @script:splatTrial -EstimateExpiresAt ([ref]$expires) | Should -BeTrue
        $expires | Should -Be ([datetimeoffset]"2026-12-19T20:00:00Z")
        $script:trialNow = [datetimeoffset]"2026-12-19T20:00:00Z"
        Test-PartnerSpend @script:splatTrial | Should -BeFalse
    }

    It "refuses an estimate when the VM history read crosses the scale-out deadline" {
        $script:trialNow = [datetimeoffset]"2026-12-19T19:59:59Z"
        Mock Read-FleetHours {
            $script:trialNow = [datetimeoffset]"2026-12-19T20:00:00Z"
            $TrialHistory.Value = $true
            @{ "20261217" = 0.064 }
        }
        Test-PartnerSpend @script:splatTrial | Should -BeFalse
    }

    It "allows billed scale-out after the estimate deadline without an expiry" {
        $script:trialNow = [datetimeoffset]"2026-12-19T20:00:00Z"
        Mock Read-FleetCost { @{ Cost = 5; Day = "20261219"; Group = "fixture"; Currency = "USD" } }
        $expires = $null
        Test-PartnerSpend @script:splatTrial -EstimateExpiresAt ([ref]$expires) | Should -BeTrue
        $expires | Should -BeNullOrEmpty
    }

    It "holds the full pool and overhead below 140 and covers larger live inventory" {
        Mock Read-FleetHours {
            $TrialHistory.Value = $true
            @{ "20261217" = 1; "20261218" = 262 }
        }
        # 263 hours * $0.45 + $10 + 5 * $2.25 = $139.60.
        Test-PartnerSpend @script:splatTrial | Should -BeTrue
        Test-PartnerSpend @script:splatTrial -MinimumExisting 1 | Should -BeFalse
        Mock Read-FleetHours {
            $TrialHistory.Value = $true
            @{ "20261217" = 1; "20261218" = 263 }
        }
        # A request for just one VM must still reserve the full pool.
        $script:splatTrial.Additional = 1
        Test-PartnerSpend @script:splatTrial | Should -BeFalse
    }
}

Describe "Azure fleet decision" -Tag UnitTests {
    BeforeEach {
        Copy-Item "$PSScriptRoot/../Get-AzureEnvironmentChoice.ps1" $TestDrive
        Copy-Item "$PSScriptRoot/../fleet-environment.ps1" $TestDrive
        . "$TestDrive/Get-AzureEnvironmentChoice.ps1"
        $config = Get-Content "$PSScriptRoot/../azure-environments.json" -Raw | ConvertFrom-Json
        $sub = [guid]::NewGuid().ToString()
        $bytes = [Text.Encoding]::UTF8.GetBytes($sub)
        $hash = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace("-", "")
        $config.environments.partner.subscriptionId = "sha256:$hash"
        $config | ConvertTo-Json -Depth 10 | Set-Content "$TestDrive/azure-environments.json"
        $settings = @{
            GITHUB_OUTPUT                 = "$TestDrive/$sub-decision"
            GITHUB_STEP_SUMMARY           = "$TestDrive/summary"
            CI_AZURE_PARTNER_ENABLED      = "true"
            CI_AZURE_PARTNER_FIRST_UNTIL  = ""
            CI_AZURE_ENVIRONMENT_PIN      = ""
            CI_AZURE_RG_PARTNER           = "fixture"
            AZURE_SUBSCRIPTION_ID_MSDN    = $config.environments.msdn.subscriptionId
            AZURE_SUBSCRIPTION_ID_PARTNER = $sub
            AZURE_CLIENT_ID_PARTNER       = [guid]::NewGuid().ToString()
            AZURE_CLIENT_ID_MSDN          = [guid]::NewGuid().ToString()
            AZURE_TENANT_ID_PARTNER       = [guid]::NewGuid().ToString()
            AZURE_TENANT_ID_MSDN          = [guid]::NewGuid().ToString()
        }
        $script:savedSettings = @{}
        foreach ($key in $settings.Keys) {
            $script:savedSettings[$key] = [Environment]::GetEnvironmentVariable($key)
            [Environment]::SetEnvironmentVariable($key, $settings[$key])
        }
        $script:msdnCost = 125
        $script:partnerCost = 139
        Mock Connect-FleetReader { }
        Mock Read-PartnerBudget { }
        Mock Read-PreviousFleet { "dbatools-modern-msdn" }
        Mock Read-FleetArm { @{ state = "Enabled" } }
        Mock Read-FleetHours { @{} }
        Mock Read-FleetCost {
            $amount = $script:msdnCost
            if ($ResourceGroup -eq "fixture" -and $Subscription -eq $env:AZURE_SUBSCRIPTION_ID_PARTNER) {
                $amount = $script:partnerCost
            }
            if ($null -ne $amount) {
                @{ Cost = $amount; Day = $Period.Today.ToString("yyyyMMdd"); Group = $ResourceGroup; Currency = "USD" }
            }
        }
    }

    AfterEach {
        foreach ($key in $script:savedSettings.Keys) {
            [Environment]::SetEnvironmentVariable($key, $script:savedSettings[$key])
        }
    }

    It "publishes one partner label only after independent sign-ins" {
        Invoke-FleetDecision
        Get-Content $env:GITHUB_OUTPUT | Should -Be "label=dbatools-modern-partner"
        Should -Invoke Connect-FleetReader -Times 1 -Exactly -ParameterFilter { $Tenant -eq $env:AZURE_TENANT_ID_PARTNER }
        Should -Invoke Connect-FleetReader -Times 1 -Exactly -ParameterFilter { $Tenant -eq $env:AZURE_TENANT_ID_MSDN }
    }

    It "stays on MSDN below 125 without contacting the partner" {
        $script:msdnCost = 124
        Invoke-FleetDecision
        Get-Content $env:GITHUB_OUTPUT | Should -Be "label=dbatools-modern-msdn"
        Should -Invoke Connect-FleetReader -Times 1 -Exactly
    }

    It "tries the partner first during a temporary preference without reading MSDN" {
        $env:CI_AZURE_PARTNER_FIRST_UNTIL = [datetime]::UtcNow.AddHours(1).ToString("yyyy-MM-ddTHH:mm:ssZ")
        $script:msdnCost = 25
        Invoke-FleetDecision
        Get-Content $env:GITHUB_OUTPUT | Should -Be "label=dbatools-modern-partner"
        Should -Invoke Connect-FleetReader -Times 1 -Exactly
        Should -Invoke Connect-FleetReader -Times 1 -Exactly -ParameterFilter { $Tenant -eq $env:AZURE_TENANT_ID_PARTNER }
    }

    It "routes an empty bill with verified history only during the trial, with <_>" -ForEach @(
        "valid estimate", "failed cost request", "no VM history", "unknown spend", "positive spend", "drain hour", "read crosses deadline", "later month"
    ) {
        $scenario = $PSItem
        $env:CI_AZURE_PARTNER_FIRST_UNTIL = "2027-01-02T00:00:00Z"
        $script:msdnCost = 25
        $script:partnerCost = $null
        $script:trialNow = [datetimeoffset]"2026-12-19T18:59:59Z"
        Mock Get-FleetUtcNow { $script:trialNow }
        Mock Read-PartnerBudget { 0d }
        Mock Read-FleetHours {
            $TrialHistory.Value = $true
            @{ "20261217" = 0.064 }
        } -ParameterFilter { $ResourceGroup -eq "fixture" }
        switch ($scenario) {
            "failed cost request" { Mock Read-FleetCost { throw "forbidden" } -ParameterFilter { $ResourceGroup -eq "fixture" } }
            "no VM history" { Mock Read-FleetHours { @{} } -ParameterFilter { $ResourceGroup -eq "fixture" } }
            "unknown spend" { Mock Read-PartnerBudget { } }
            "positive spend" { Mock Read-PartnerBudget { 1d } }
            "drain hour" { $script:trialNow = [datetimeoffset]"2026-12-19T19:00Z" }
            "read crosses deadline" {
                Mock Read-FleetHours {
                    $script:trialNow = [datetimeoffset]"2026-12-19T19:00Z"
                    $TrialHistory.Value = $true
                    @{ "20261217" = 0.064 }
                } -ParameterFilter { $ResourceGroup -eq "fixture" }
            }
            "later month" { $script:trialNow = [datetimeoffset]"2027-01-01T00:00Z" }
        }
        Invoke-FleetDecision
        if ($scenario -eq "valid estimate") {
            Get-Content $env:GITHUB_OUTPUT | Should -Be @(
                "label=dbatools-modern-partner"
                "estimate-expires-at=2026-12-19T19:00:00Z"
            )
            Get-Content $env:GITHUB_STEP_SUMMARY -Raw | Should -Match "Temporary VM estimate"
            Get-Content $env:GITHUB_STEP_SUMMARY -Raw | Should -Not -Match "fixture|0.064"
        } else {
            Get-Content $env:GITHUB_OUTPUT | Should -Be "label=dbatools-modern-msdn"
        }
    }

    It "retains MSDN priority for <_> preferences" -ForEach @("expired", "invalid", "disabled", "pinned") {
        $env:CI_AZURE_PARTNER_FIRST_UNTIL = [datetime]::UtcNow.AddHours(1).ToString("yyyy-MM-ddTHH:mm:ssZ")
        $script:msdnCost = 25
        $expected = "dbatools-modern-msdn"
        switch ($PSItem) {
            "expired" { $env:CI_AZURE_PARTNER_FIRST_UNTIL = "2020-01-01T00:00:00Z" }
            "invalid" { $env:CI_AZURE_PARTNER_FIRST_UNTIL = "2099-12-01" }
            "disabled" { $env:CI_AZURE_PARTNER_ENABLED = "" }
            "pinned" {
                $env:CI_AZURE_ENVIRONMENT_PIN = "sponsorship"
                $expected = "dbatools-modern"
            }
        }
        Invoke-FleetDecision
        Get-Content $env:GITHUB_OUTPUT | Should -Be "label=$expected"
        Should -Invoke Connect-FleetReader -Times 0 -Exactly -ParameterFilter { $Tenant -eq $env:AZURE_TENANT_ID_PARTNER }
    }

    It "checks MSDN if the preferred partner has <_>" -ForEach @("empty bill", "missing budget", "wrong subscription", "hit limit", "unreported compute") {
        $env:CI_AZURE_PARTNER_FIRST_UNTIL = [datetime]::UtcNow.AddHours(1).ToString("yyyy-MM-ddTHH:mm:ssZ")
        $script:msdnCost = 25
        switch ($PSItem) {
            "empty bill" { $script:partnerCost = $null }
            "missing budget" { Mock Read-PartnerBudget { throw "missing" } }
            "wrong subscription" { $env:AZURE_SUBSCRIPTION_ID_PARTNER = $env:AZURE_SUBSCRIPTION_ID_MSDN }
            "hit limit" { $script:partnerCost = 140 }
            "unreported compute" {
                Mock Read-FleetHours { @{ ($Period.Today.ToString("yyyyMMdd")) = 3 } } -ParameterFilter { $ResourceGroup -eq "fixture" }
            }
        }
        Invoke-FleetDecision
        Get-Content $env:GITHUB_OUTPUT | Should -Be "label=dbatools-modern-msdn"
        Should -Invoke Connect-FleetReader -Times 1 -Exactly -ParameterFilter { $Tenant -eq $env:AZURE_TENANT_ID_MSDN }
    }

    It "uses sponsorship when both fleets reach their limits during the preference" {
        $env:CI_AZURE_PARTNER_FIRST_UNTIL = [datetime]::UtcNow.AddHours(1).ToString("yyyy-MM-ddTHH:mm:ssZ")
        $script:partnerCost = 140
        Invoke-FleetDecision
        Get-Content $env:GITHUB_OUTPUT | Should -Be "label=dbatools-modern"
        Should -Invoke Connect-FleetReader -Times 2 -Exactly
    }

    It "uses sponsorship for <_>" -ForEach @("disabled", "limit", "empty bill", "missing budget", "wrong subscription", "unreadable subscription state") {
        switch ($PSItem) {
            "disabled" { $env:CI_AZURE_PARTNER_ENABLED = "" }
            "limit" { $script:partnerCost = 140 }
            "missing budget" { Mock Read-PartnerBudget { throw "missing" } }
            "empty bill" { $script:partnerCost = $null }
            "wrong subscription" { $env:AZURE_SUBSCRIPTION_ID_PARTNER = $env:AZURE_SUBSCRIPTION_ID_MSDN }
            "unreadable subscription state" {
                Mock Read-FleetArm { throw "ARM read failed" } -ParameterFilter {
                    $Uri.AbsolutePath -eq "/subscriptions/$env:AZURE_SUBSCRIPTION_ID_PARTNER"
                }
            }
        }
        Invoke-FleetDecision
        Get-Content $env:GITHUB_OUTPUT | Should -Be "label=dbatools-modern"
        if ($PSItem -eq "unreadable subscription state") {
            Should -Invoke Read-FleetArm -Times 1 -Exactly -ParameterFilter {
                $Uri.AbsolutePath -eq "/subscriptions/$env:AZURE_SUBSCRIPTION_ID_PARTNER"
            }
        }
    }
}

Describe "Partner budget verification" -Tag UnitTests {
    It "requires active group-wide alerts and two distinct recipients at the ceiling" {
        $budget = @{
            category      = "Cost"
            timeGrain     = "Monthly"
            amount        = 150
            currentSpend  = @{ unit = "USD" }
            timePeriod    = @{ startDate = [datetime]::UtcNow.AddDays(-1); endDate = [datetime]::UtcNow.AddYears(1) }
            notifications = @{}
        }
        foreach ($amount in 100, 125, 140, 150) {
            $budget.notifications."actual$amount" = @{
                enabled       = $true
                thresholdType = "Actual"
                operator      = "GreaterThanOrEqualTo"
                threshold     = [math]::Round($amount / 1.5, 6)
                contactEmails = @("one", "two")
            }
        }
        $data = $budget | ConvertTo-Json -Depth 6 | ConvertFrom-Json
        $data | Add-Member -NotePropertyName filter -NotePropertyValue ([pscustomobject]@{})
        Assert-PartnerBudget -Budget $data -Amount 150
        $data.notifications.actual150.contactEmails = @("one", "one")
        { Assert-PartnerBudget -Budget $data -Amount 150 } | Should -Throw "*notification*"
        $data.notifications.actual150.contactEmails = @("one", "two")
        $data.notifications.actual125.enabled = $false
        { Assert-PartnerBudget -Budget $data -Amount 150 } | Should -Throw "*notification*"
        $data.filter = [pscustomobject]@{ tags = @("subset") }
        { Assert-PartnerBudget -Budget $data -Amount 150 } | Should -Throw "*budget*"
    }
}
