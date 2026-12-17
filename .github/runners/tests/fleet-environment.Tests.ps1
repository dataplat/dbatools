#Requires -Version 7.0
BeforeAll {
    $script:root = (Resolve-Path "$PSScriptRoot/..").Path
    . "$script:root/fleet-environment.ps1"
    $script:entries = (Get-Content "$script:root/azure-environments.json" -Raw | ConvertFrom-Json).environments
}

Describe "Fleet environments" -Tag UnitTests {
    It "binds all environments to the controller in order" {
        $names = $script:entries.PSObject.Properties.Name
        $names | Should -Be @("sponsorship", "msdn", "partner")
        $pairs = foreach ($name in $names) {
            if ($name -eq "partner") {
                $fleet = $script:entries.partner
                $fleet.budgetUsd | Should -Be 150
                $fleet.spendLimit.limitUsd | Should -Be 140
                $fleet.subscriptionId | Should -Match "^sha256:[a-f0-9]{64}$"
            } else {
                $fleet = Get-FleetEnvironment -Name $name
                $fleet.Name | Should -Be $name
                $fleet.resourceGroup | Should -Be "dbatools-ci"
            }
            $fleet.storageAccount | Should -MatchExactly "^[a-z0-9]{3,24}$"
            $fleet.keyVault | Should -MatchExactly "^[a-z](?!.*--)[a-z0-9-]{1,22}[a-z0-9]$"
            $fleet.vmss | Should -Be "dbatools-runners"
            "$($fleet.subscriptionId)=$($fleet.runnerLabel)"
        }
        $config = Import-PowerShellDataFile "$script:root/controller/fleet-config.psd1"
        ($pairs -join " ") | Should -BeExactly $config.FLEETS
        $script:entries.msdn.demandPools | Should -Be "$($config.BOOST_USERS) community"
        $script:entries.msdn.spendLimit.limitUsd | Should -Be 125
        $script:entries.msdn.quotaCeilingCores | Should -Be 80
        { Get-FleetEnvironment -Name unknown } | Should -Throw "*sponsorship*msdn*"
    }

    It "refuses to build in either protected resource group even with an explicit gallery" {
        $splatBuild = @{
            Environment          = "msdn"
            ImageVersion         = "1.0.1"
            GalleryResourceGroup = "different"
        }
        function az { throw "unexpected call" }
        { & "$script:root/build-modern-image.ps1" @splatBuild -ResourceGroup "DBATOOLS-ci" } | Should -Throw "*protected*"
        { & "$script:root/build-modern-image.ps1" @splatBuild -ResourceGroup "DBATOOLS-ci-images" } | Should -Throw "*protected*"
        { & "$script:root/build-modern-image.ps1" @splatBuild -ResourceGroup "different" } | Should -Throw "*protected*"
    }

    It "scopes Azure commands and passes both generated passwords on stdin" {
        $files = @(
            "infra", "controller-infra", "deploy-controller", "debug", "build-modern-image",
            "janitor-infra", "fleet-environment", "fleet-request", "Copy-FleetSecret", "Register-FleetWebhook"
        )
        $passwordCount = 0
        foreach ($file in $files) {
            $errors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile("$script:root/$file.ps1", [ref]$null, [ref]$errors)
            $errors | Should -BeNullOrEmpty
            $arrays = @{}
            foreach ($assignment in $ast.FindAll({ param($node) $node -is [Management.Automation.Language.AssignmentStatementAst] }, $true)) {
                if ($assignment.Left.VariablePath -and $assignment.Operator -eq "Equals") {
                    $arrays[$assignment.Left.VariablePath.UserPath] = $assignment.Right.Extent.Text
                }
            }
            $commands = $ast.FindAll({
                    param($node)
                    $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq "az"
                }, $true)
            foreach ($command in $commands) {
                $expanded = foreach ($part in $command.CommandElements) {
                    if ($part.Splatted) {
                        $arrays[$part.VariablePath.UserPath]
                    } else {
                        $part.Extent.Text
                    }
                }
                if ($file -eq "infra" -and $command.CommandElements[1].Value -eq "ad") {
                    $ast.Extent.Text | Should -Match "if \([$]tenantId -ne [$]defaultTenant\)"
                    continue
                }
                ($expanded -join " ") | Should -Match "--subscription\b" -Because "$file line $($command.Extent.StartLineNumber)"
            }
            foreach ($array in $ast.FindAll({ param($node) $node -is [Management.Automation.Language.ArrayLiteralAst] }, $true)) {
                for ($i = 0; $i -lt $array.Elements.Count; $i++) {
                    if ($array.Elements[$i].Value -eq "--admin-password") {
                        $array.Elements[$i + 1].Extent.Text | Should -Be """@-"""
                        $passwordCount++
                    }
                }
            }
        }
        $passwordCount | Should -Be 2
    }

    It "recognizes the Automation schedule service's top-level NotFound only on an optional read" {
        . "$script:root/fleet-request.ps1"
        function az {
            $global:LASTEXITCODE = 0
            [guid]::NewGuid().ToString()
        }
        $reply = @{ StatusCode = 404; Content = "{""code"":""NotFound""}" }
        function Invoke-WebRequest { $reply }
        $splatSchedule = @{
            Fleet = Get-FleetEnvironment -Name msdn
            Path  = "Microsoft.Automation/automationAccounts/dbatools-ci-janitor/schedules/every-1-hours?api-version=2024-10-23"
        }
        Invoke-FleetRequest @splatSchedule -AllowMissing | Should -BeNullOrEmpty
        { Invoke-FleetRequest @splatSchedule } | Should -Throw "*HTTP 404*"
        { Invoke-FleetRequest @splatSchedule -Vault -AllowMissing } | Should -Throw "*HTTP 404*"
        $reply.Content = "{""code"":""AccessDenied""}"
        { Invoke-FleetRequest @splatSchedule -AllowMissing } | Should -Throw "*HTTP 404*"
        $reply.StatusCode = 403
        $reply.Content = "{""code"":""NotFound""}"
        { Invoke-FleetRequest @splatSchedule -AllowMissing } | Should -Throw "*HTTP 403*"
    }

    It "verifies the existing hourly janitor cap from the individual schedule link" {
        $fixture = @{ id = [guid]::NewGuid().ToString(); cap = "4"; reads = 0 }
        function az {
            $global:LASTEXITCODE = 0
            switch ($args[0]) {
                "account" { [guid]::NewGuid().ToString() }
                "role" {
                    if ($args[1] -eq "definition") {
                        "operator"
                    } else {
                        "[{""scope"":""$($args[4])"",""principalId"":""principal"",""roleDefinitionId"":""role/operator""}]"
                    }
                }
                default { throw "Unexpected CLI operation" }
            }
        }
        function Invoke-WebRequest {
            param($Uri, $Method)
            $link = @{
                jobScheduleId = $fixture.id
                schedule      = @{ name = "every-1-hours" }
                runbook       = @{ name = "Remove-RunawayRunner" }
            }
            $data = switch -Wildcard ($Uri) {
                "*/jobSchedules/*" {
                    if ($Method -ne "Get" -or $Uri -notlike "*/jobSchedules/$($fixture.id)?api-version=*") {
                        throw "Unexpected schedule write or id"
                    }
                    $fixture.reads++
                    $link.parameters = @{ HardCapHours = $fixture.cap }
                    @{ properties = $link }
                }
                "*/jobSchedules?api-version=*" { @{ value = @(@{ properties = $link }) } }
                "*/schedules/*" { @{ properties = @{ isEnabled = $true; frequency = "Hour"; interval = 1 } } }
                "*/runbooks/*" { @{ properties = @{ state = "Published" } } }
                "*/automationAccounts/dbatools-ci-janitor?api-version=*" { @{ identity = @{ principalId = "principal" } } }
                default { throw "Unexpected request" }
            }
            @{ StatusCode = 200; Content = ($data | ConvertTo-Json -Depth 6) }
        }
        & "$script:root/janitor-infra.ps1" -Environment msdn
        $fixture.reads | Should -Be 1
        $fixture.cap = "0"
        { & "$script:root/janitor-infra.ps1" -Environment msdn } | Should -Throw "*Unexpected existing janitor link*"
    }

    It "routes the MSDN budget to Owners with no email address under SkipVmss" {
        $fixture = @{ bodies = @(); budgetStatus = 200 }
        function az {
            $global:LASTEXITCODE = 0
            $command = $args -join " "
            switch -Wildcard ($command) {
                "account show *" { "tenant" }
                "group exists *" { "true" }
                "network * show *" { "resource" }
                "identity show *--query id*" { "resource" }
                "identity show *" { "{""clientId"":""app"",""principalId"":""principal""}" }
                "role definition list *" { "operator" }
                "role assignment list *" { "[]" }
                "role assignment create *" { }
                "rest *--method get *" {
                    if ($fixture.budgetStatus -ne 200) {
                        $global:LASTEXITCODE = 1
                        return "ERROR: Not Found({""error"":{""code"":""$($fixture.budgetStatus)"",""message"":""No budget found matching budgetName: dbatools-ci-budget""}})"
                    }
                    "{""startDate"":""2026-01-01"",""endDate"":""2030-01-01""}"
                }
                "rest *--method put *" { $fixture.bodies += ($input | Out-String) }
                default { throw "Unexpected CLI operation" }
            }
        }
        & "$script:root/infra.ps1" -Environment msdn -SkipVmss 6>$null
        $fixture.bodies.Count | Should -Be 3
        ($fixture.bodies -join "") | Should -Not -Match "@"
        $action = $fixture.bodies[1] | ConvertFrom-Json
        $action.properties.armRoleReceivers[0].roleId | Should -Be "8e3af657-a8ff-443c-a75c-2fe8c4bcb635"
        $budget = $fixture.bodies[2] | ConvertFrom-Json
        $budget.properties.amount | Should -Be 125
        $budget.properties.timePeriod.startDate | Should -Be "2026-01-01"
        $budget.properties.notifications.actual100.contactGroups[0] | Should -BeLike "*/dbatools-ci-outage"
        $fixture.bodies = @()
        $fixture.budgetStatus = 404
        & "$script:root/infra.ps1" -Environment msdn -SkipVmss 6>$null
        ($fixture.bodies[2] | ConvertFrom-Json).properties.amount | Should -Be 125
        $fixture.budgetStatus = 403
        { & "$script:root/infra.ps1" -Environment msdn -SkipVmss 6>$null } | Should -Throw "*Cannot verify the budget period*"
        $global:LASTEXITCODE = 0
    }
}

Describe "Fleet secret transport" -Tag UnitTests {
    BeforeEach {
        $fixture = @{}
        $fixture.marker = [guid]::NewGuid().ToString("N")
        $fixture.version = [guid]::NewGuid().ToString("N")
        $fixture.failure = ""
        $fixture.received = $null
        $fixture.hook = $null
        $fixture.targetExists = $false
        $fixture.stage = ""
        function az {
            $global:LASTEXITCODE = 0
            if ($args[0] -eq "account") {
                return $fixture.marker
            }
            if ($args[0] -eq "functionapp") {
                $fixture.query = $args[1 + $args.IndexOf("--query")]
                $fixture.selection = ($input | Out-String).Trim()
                return $fixture.marker
            }
            throw "Unexpected native operation"
        }
        function Invoke-WebRequest {
            param($Uri, $Method, $Body)
            $isTarget = $Uri -like "*-msdn.vault.azure.net/*"
            $code = 200
            if ($Uri -like "*/keys/github-repo-hook*") {
                $fixture.stage = "key"
                $keyInfo = ($Body | ConvertFrom-Json).properties
                if (-not $keyInfo -or $keyInfo.name -ne "github-repo-hook" -or -not $keyInfo.value) {
                    return @{ StatusCode = 400; Content = "{}" }
                }
                $fixture.key = $keyInfo.value
                $data = @{ properties = @{ value = $fixture.key } }
            } elseif ($Uri -like "*/restart*") {
                $fixture.stage = "restart"
                $fixture.restarted = $true
                $data = @{}
            } elseif ($Uri -like "*management.azure.com*") {
                $fixture.stage = "host"
                $data = @{ properties = @{ defaultHostName = "demo.azurewebsites.net" } }
            } elseif ($Method -eq "Put") {
                $fixture.stage = "write"
                $fixture.received = $Body | ConvertFrom-Json
                $data = @{ id = "version/$($fixture.version)"; value = $fixture.received.value }
            } elseif ($isTarget -and -not $fixture.targetExists) {
                $fixture.stage = "target"
                $code = 404
                $data = @{ error = @{ code = "SecretNotFound" } }
            } else {
                $fixture.stage = "source"
                $data = @{ value = $fixture.marker; contentType = "text/plain" }
            }
            if ($fixture.failure -eq $fixture.stage) {
                throw $fixture.marker
            }
            @{ StatusCode = $code; Content = ($data | ConvertTo-Json -Compress) }
        }
        function gh {
            $global:LASTEXITCODE = 0
            if ($args -contains "--input") {
                $fixture.hook = $input | ConvertFrom-Json
                if ($fixture.failure -eq "publish") {
                    $global:LASTEXITCODE = 1
                    $fixture.marker
                }
            } elseif ($fixture.failure -eq "lookup") {
                $global:LASTEXITCODE = 1
                $fixture.marker
            } else {
                "123"
            }
        }
    }

    It "preserves content and type and returns only the new version and name" {
        $splatCopy = @{
            From = "sponsorship"
            To   = "msdn"
            Name = "example"
        }
        $output = & "$script:root/Copy-FleetSecret.ps1" @splatCopy *>&1
        "$output" | Should -Be "example $($fixture.version)"
        $fixture.received.value | Should -BeExactly $fixture.marker
        $fixture.received.contentType | Should -Be "text/plain"
        $fixture.targetExists = $true
        { & "$script:root/Copy-FleetSecret.ps1" @splatCopy } | Should -Throw "*already exists*"
    }

    It "passes both values only in the GitHub request body" {
        $fixture.targetExists = $true
        $output = & "$script:root/Register-FleetWebhook.ps1" -Environment msdn *>&1
        "$output" | Should -Be "123"
        $fixture.query | Should -Be "@-"
        $fixture.selection | Should -Be """github-repo-hook"""
        $fixture.hook.config.secret | Should -BeExactly $fixture.marker
        $fixture.hook.config.url | Should -BeLike "https://demo.azurewebsites.net/api/github-webhook*$($fixture.marker)"
    }

    It "rotates both values and refreshes the vault reference" {
        $output = & "$script:root/Register-FleetWebhook.ps1" -Environment msdn -Rotate *>&1
        "$output" | Should -Be "123"
        $fixture.received.value | Should -Match "^[0-9a-f]{64}$"
        $fixture.key | Should -Match "^[0-9a-f]{64}$"
        $fixture.received.value | Should -Not -Be $fixture.key
        $fixture.hook.config.secret | Should -BeExactly $fixture.received.value
        $fixture.hook.config.url | Should -BeLike "*$($fixture.key)"
        $fixture.restarted | Should -BeTrue
    }

    It "prepares just the vault secret before deployment" {
        $output = & "$script:root/Register-FleetWebhook.ps1" -Environment msdn -SecretOnly *>&1
        $output | Should -BeNullOrEmpty
        $fixture.received.value | Should -Match "^[0-9a-f]{64}$"
        $fixture.hook | Should -BeNullOrEmpty
    }

    BeforeDiscovery {
        $failureCases = @(
            @{ Op = "target"; Hook = $false }
            @{ Op = "source"; Hook = $false }
            @{ Op = "write"; Hook = $false }
            @{ Op = "target"; Hook = $true }
            @{ Op = "write"; Hook = $true }
            @{ Op = "host"; Hook = $true }
            @{ Op = "lookup"; Hook = $true }
            @{ Op = "publish"; Hook = $true }
            @{ Op = "key"; Hook = $true }
            @{ Op = "restart"; Hook = $true }
        )
    }

    It "suppresses sensitive responses on <Op> failure with hook=<Hook>" -ForEach $failureCases {
        $fixture.failure = $Op
        $output = & {
            try {
                if ($Hook) {
                    $rotate = $Op -in @("key", "restart")
                    & "$script:root/Register-FleetWebhook.ps1" -Environment msdn -Rotate:$rotate
                } else {
                    $splatCopy = @{
                        From = "sponsorship"
                        To   = "msdn"
                        Name = "example"
                    }
                    & "$script:root/Copy-FleetSecret.ps1" @splatCopy
                }
            } catch {
                $PSItem.Exception.Message
            }
        } *>&1
        "$output" | Should -Not -Match $fixture.marker
        "$output" | Should -Match "Could not copy|Webhook registration failed"
    }
}
