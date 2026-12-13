#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Start-DbaLocalDbInstance",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "Name",
                "InputObject",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }

        It "rejects empty names before loading LocalDB" {
            { Start-DbaLocalDbInstance -Name "" } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
            { Start-DbaLocalDbInstance -Name @() } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
        }

        It "refuses -Name together with -InputObject, given directly or piped, before loading LocalDB" {
            @(Start-DbaLocalDbInstance -Name "a" -InputObject "b").Count | Should -Be 0
            $WarnVar | Should -Match "not both and not neither"
            @("b" | Start-DbaLocalDbInstance -Name "a").Count | Should -Be 0
            $WarnVar | Should -Match "not both and not neither"
            @(Start-DbaLocalDbInstance).Count | Should -Be 0
            $WarnVar | Should -Match "not both and not neither"
        }

        It "stops after refusing the input with an explicit -Confirm, without a prompt of its own" {
            # An explicit -Confirm lowers the confirmation preference for everything the command
            # calls, Stop-Function included. A non-interactive session throws on any prompt.
            $libraryBase = (Get-Module dbatools.library | Select-Object -First 1).ModuleBase
            $modulePath = (Get-Module dbatools | Where-Object ModuleType -eq "Script").Path
            $childScript = @"
Import-Module "$libraryBase"
Import-Module "$modulePath"
try {
    `$result = @(Start-DbaLocalDbInstance -Name "a" -InputObject "b" -Confirm -WarningAction SilentlyContinue)
    "returned `$(`$result.Count)"
} catch {
    "threw `$(`$PSItem.Exception.Message)"
}
"@
            $encodedScript = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($childScript))
            $output = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -EncodedCommand $encodedScript
            $output | Should -Contain "returned 0"
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
        $localDb = (Get-Command SqlLocalDB.exe -ErrorAction SilentlyContinue).Source
        if (-not $localDb) {
            $localDb = Get-ChildItem "$env:ProgramFiles\Microsoft SQL Server\*\Tools\Binn\SqlLocalDB.exe" |
                Sort-Object -Property FullName -Descending |
                Select-Object -First 1 -ExpandProperty FullName
        }
        if (-not $localDb) {
            throw "LocalDB integration tests require SqlLocalDB.exe."
        }
        $testName = "dbatoolsci_start_$(Get-Random)"
        $created = $false
        $null = & $localDb create $testName
        if ($LASTEXITCODE -ne 0) {
            throw "Could not create LocalDB instance $testName."
        }
        $created = $true
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
        try {
            if ($created) {
                $null = & $localDb stop $testName -k
                $null = & $localDb delete $testName
                if ($LASTEXITCODE -ne 0) {
                    throw "Could not delete LocalDB instance $testName."
                }
            }
        } finally {
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }
    }

    BeforeEach {
        # Every test starts from a stopped instance.
        $null = & $localDb stop $testName
    }

    It "leaves the instance stopped with WhatIf" {
        $result = @(Start-DbaLocalDbInstance -Name $testName -WhatIf)
        $result.Count | Should -Be 0
        (Get-DbaLocalDbInstance -Name $testName).State | Should -Be "Stopped"
    }

    It "starts the instance from the pipeline, connects and reports it unchanged on a repeated call" {
        $result = @(Get-DbaLocalDbInstance -Name $testName | Start-DbaLocalDbInstance)
        $WarnVar | Should -BeNullOrEmpty
        $result.Count | Should -Be 1
        $result[0].Name | Should -Be $testName
        $result[0].State | Should -Be "Running"
        $result[0].NamedPipe | Should -Match "LOCALDB#"
        $server = $result[0] | Connect-DbaInstance -NonPooledConnection
        try {
            $server.Query("SELECT SERVERPROPERTY('IsLocalDB') AS IsLocalDB").IsLocalDB | Should -Be 1
        } finally {
            if ($server) {
                $server.ConnectionContext.Disconnect()
            }
        }

        $repeated = @(Start-DbaLocalDbInstance -Name $testName)
        $WarnVar | Should -BeNullOrEmpty
        $repeated.Count | Should -Be 1
        $repeated[0].State | Should -Be "Running"
        $repeated[0].NamedPipe | Should -Be $result[0].NamedPipe
    }

    It "warns about a missing instance and continues with the next name" {
        $result = @(Start-DbaLocalDbInstance -Name "$testName-missing", $testName)
        $WarnVar | Should -Match "does not exist"
        $result.Count | Should -Be 1
        $result[0].Name | Should -Be $testName
        $result[0].State | Should -Be "Running"
    }

    # Removing the automatic instance of the runner account resets it. Only do that on the
    # disposable hosted Windows runner, never on a developer's computer.
    Context "Automatic instance" -Skip:($env:RUNNER_ENVIRONMENT -ne "github-hosted") {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = & $localDb stop MSSQLLocalDB -k
            $null = & $localDb delete MSSQLLocalDB
            # The test has to start from an automatic instance that does not exist yet. LocalDB can
            # leave log files in the instance folder, so the system database tells whether it exists.
            $automaticFolder = Join-Path $env:LOCALAPPDATA "Microsoft\Microsoft SQL Server Local DB\Instances\MSSQLLocalDB"
            if (Test-Path -LiteralPath (Join-Path $automaticFolder "master.mdf")) {
                throw "The automatic LocalDB instance could not be deleted before the test."
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            try {
                $null = & $localDb stop MSSQLLocalDB
            } finally {
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }
        }

        It "creates and starts the automatic instance on its first start" {
            $result = @(Start-DbaLocalDbInstance -Name MSSQLLocalDB)
            $WarnVar | Should -BeNullOrEmpty
            $result.Count | Should -Be 1
            $result[0].State | Should -Be "Running"
            $result[0].AutoCreated | Should -BeTrue
        }
    }
}
