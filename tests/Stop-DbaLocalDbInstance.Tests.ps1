#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Stop-DbaLocalDbInstance",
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
                "Timeout",
                "NoWait",
                "Kill",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }

        It "rejects empty names and negative timeouts before loading LocalDB" {
            { Stop-DbaLocalDbInstance -Name "" } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
            { Stop-DbaLocalDbInstance -Name "x" -Timeout -1 } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
        }

        It "refuses -Name together with -InputObject, given directly or piped, before loading LocalDB" {
            @(Stop-DbaLocalDbInstance -Name "a" -InputObject "b").Count | Should -Be 0
            $WarnVar | Should -Match "not both and not neither"
            @("b" | Stop-DbaLocalDbInstance -Name "a").Count | Should -Be 0
            $WarnVar | Should -Match "not both and not neither"
            @(Stop-DbaLocalDbInstance).Count | Should -Be 0
            $WarnVar | Should -Match "not both and not neither"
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
        $testName = "dbatoolsci_stop_$(Get-Random)"
        $created = $false
        $null = & $localDb create $testName
        if ($LASTEXITCODE -ne 0) {
            throw "Could not create LocalDB instance $testName."
        }
        $created = $true
        $null = & $localDb start $testName
        if ($LASTEXITCODE -ne 0) {
            throw "Could not start LocalDB instance $testName."
        }
        # The engine starts a new error.log on every start. A SHUTDOWN writes message 6006 to it,
        # "Server shut down by request from login ..." or "Server shut down by NOWAIT request from login ...",
        # and a killed process writes no such line. That tells the shutdown modes apart.
        $errorLogPath = "$env:LOCALAPPDATA\Microsoft\Microsoft SQL Server Local DB\Instances\$testName\error.log"

        # SHUTDOWN waits for running statements, so a running WAITFOR of 20 seconds delays the shutdown.
        # Returns the open connection; the caller disposes it.
        function Start-DelayedQuery {
            $connectionString = "Data Source=(localdb)\$testName;Integrated Security=True;Encrypt=False"
            $delayConnection = New-Object Microsoft.Data.SqlClient.SqlConnection $connectionString
            $delayConnection.Open()
            $delayCommand = $delayConnection.CreateCommand()
            $delayCommand.CommandText = "WAITFOR DELAY '00:00:20'"
            $delayCommand.CommandTimeout = 120
            $null = $delayCommand.ExecuteNonQueryAsync()
            Start-Sleep -Seconds 1
            $delayConnection
        }

        # Waits until a delayed shutdown has finished.
        function Wait-InstanceStopped {
            $deadline = (Get-Date).AddSeconds(60)
            while ((Get-DbaLocalDbInstance -Name $testName).State -ne "Stopped" -and (Get-Date) -lt $deadline) {
                Start-Sleep -Milliseconds 500
            }
        }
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
        # Every test starts from a running instance.
        $null = & $localDb start $testName
        if ($LASTEXITCODE -ne 0) {
            throw "Could not start LocalDB instance $testName."
        }
        if ((Get-DbaLocalDbInstance -Name $testName).State -ne "Running") {
            throw "LocalDB instance $testName is not running before the test."
        }
    }

    It "leaves the instance running with WhatIf" {
        $result = @(Stop-DbaLocalDbInstance -Name $testName -WhatIf)
        $result.Count | Should -Be 0
        (Get-DbaLocalDbInstance -Name $testName).State | Should -Be "Running"
    }

    It "stops the instance from the pipeline and reports it unchanged on a repeated call" {
        (Get-DbaLocalDbInstance -Name $testName).State | Should -Be "Running"
        $result = @(Get-DbaLocalDbInstance -Name $testName | Stop-DbaLocalDbInstance)
        $WarnVar | Should -BeNullOrEmpty
        $result.Count | Should -Be 1
        $result[0].Name | Should -Be $testName
        $result[0].State | Should -Be "Stopped"
        $result[0].NamedPipe | Should -BeNullOrEmpty
        $errorLog = Get-Content -LiteralPath $errorLogPath -Raw
        $errorLog | Should -Match "Server shut down by request from login"

        $repeated = @(Stop-DbaLocalDbInstance -Name $testName)
        $WarnVar | Should -BeNullOrEmpty
        $repeated.Count | Should -Be 1
        $repeated[0].State | Should -Be "Stopped"
    }

    It "shuts down with NoWait" {
        $result = @(Stop-DbaLocalDbInstance -Name $testName -NoWait)
        $WarnVar | Should -BeNullOrEmpty
        $result[0].State | Should -Be "Stopped"
        $errorLog = Get-Content -LiteralPath $errorLogPath -Raw
        $errorLog | Should -Match "Server shut down by NOWAIT request from login"
    }

    It "terminates the engine process with Kill" {
        $result = @(Stop-DbaLocalDbInstance -Name $testName -Kill)
        $WarnVar | Should -BeNullOrEmpty
        $result[0].State | Should -Be "Stopped"
        # The log exists, because the engine wrote its startup, but holds no SHUTDOWN.
        $errorLog = Get-Content -LiteralPath $errorLogPath -Raw
        $errorLog | Should -Match "Recovery is complete|SQL Server is now ready"
        $errorLog | Should -Not -Match "Server shut down by"
    }

    It "returns without waiting with Timeout 0 and the instance stops afterwards" {
        # SHUTDOWN waits for running statements, so a WAITFOR of 20 seconds delays the shutdown.
        # With Timeout 0 the command has to return while the instance is still running.
        $delayConnection = Start-DelayedQuery
        try {
            $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
            $result = @(Stop-DbaLocalDbInstance -Name $testName -Timeout 0)
            $stopwatch.Stop()
            $WarnVar | Should -BeNullOrEmpty
            $result.Count | Should -Be 1
            $stopwatch.Elapsed.TotalSeconds | Should -BeLessThan 10
            $result[0].State | Should -Be "Running"

            Wait-InstanceStopped
            (Get-DbaLocalDbInstance -Name $testName).State | Should -Be "Stopped"
        } finally {
            $delayConnection.Dispose()
        }
    }

    It "warns and outputs nothing when the instance does not stop within a positive Timeout" {
        $delayConnection = Start-DelayedQuery
        try {
            $result = @(Stop-DbaLocalDbInstance -Name $testName -Timeout 1)
            $result.Count | Should -Be 0
            $WarnVar | Should -Match "did not stop within 1 seconds"
        } finally {
            $delayConnection.Dispose()
            Wait-InstanceStopped
        }
    }

    It "throws with EnableException when the instance does not stop within a positive Timeout" {
        $delayConnection = Start-DelayedQuery
        try {
            $splatStopTimeout = @{
                Name            = $testName
                Timeout         = 1
                EnableException = $true
            }
            { $null = Stop-DbaLocalDbInstance @splatStopTimeout } | Should -Throw "*did not stop within 1 seconds*"
        } finally {
            $delayConnection.Dispose()
            Wait-InstanceStopped
        }
    }

    It "stops nothing when the instance is removed while waiting for confirmation" {
        # The command prompts for real, and LocalDB removes the instance while the prompt waits.
        # The instance of the other tests stays in place.
        $removedName = "dbatoolsci_stopremoved_$(Get-Random)"
        $null = & $localDb create $removedName
        $LASTEXITCODE | Should -Be 0
        $null = & $localDb start $removedName
        $LASTEXITCODE | Should -Be 0
        try {
            $module = Get-Module dbatools | Where-Object ModuleType -eq "Script"
            $splatRemoveDuringConfirmation = @{
                ScriptBlock = { param($Name) Stop-DbaLocalDbInstance -Name $Name -Confirm }
                Parameters  = @{ Name = $removedName }
                Program     = @(
                    @{ FilePath = $localDb; ArgumentList = "stop", $removedName, "-k" },
                    @{ FilePath = $localDb; ArgumentList = "delete", $removedName }
                )
            }
            $confirmed = & $module { param($Splat) Invoke-TestConfirmation @Splat } $splatRemoveDuringConfirmation
            $confirmed.PromptCount | Should -Be 1
            $confirmed.Output.Count | Should -Be 0
            $confirmedWarnings = $confirmed.Warnings -join " "
            $confirmedWarnings | Should -Match "was removed while waiting for confirmation"
            $confirmedWarnings | Should -Match "It was not stopped"
            @(Get-DbaLocalDbInstance -Name $removedName).Count | Should -Be 0
        } finally {
            if (@(Get-DbaLocalDbInstance -Name $removedName).Count -gt 0) {
                $null = & $localDb stop $removedName -k
                $null = & $localDb delete $removedName
            }
        }
    }

    It "warns about a missing instance" {
        $result = @(Stop-DbaLocalDbInstance -Name "$testName-missing")
        $result.Count | Should -Be 0
        $WarnVar | Should -Match "does not exist"
    }
}
