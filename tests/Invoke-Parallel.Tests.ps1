#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Invoke-Parallel",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    BeforeAll {
        $commandPath = Join-Path -Path $PSScriptRoot -ChildPath "../private/functions/flowcontrol/Invoke-Parallel.ps1"
        $runFailure = {
            param($commandPath)
            . $commandPath
            1 | Invoke-Parallel -ScriptBlock {
                Write-Warning "Before failure"
                throw "Worker failed"
            }
        }
        $failureShell = [powershell]::Create()
        $null = $failureShell.AddScript($runFailure).AddArgument($commandPath).Invoke()
    }

    AfterAll {
        $failureShell.Dispose()
    }

    It "preserves diagnostics written before a worker throws" {
        $failureShell.Streams.Error.Exception.Message | Should -BeLike "*Worker failed*"
        $failureShell.Streams.Warning.Message | Should -Be "Before failure"
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "When called from a PowerShell API host" {
        BeforeAll {
            $commandPath = Join-Path -Path $PSScriptRoot -ChildPath "../private/functions/flowcontrol/Invoke-Parallel.ps1"
            $runParallel = {
                param($commandPath)
                . $commandPath

                # The worker reports the result of a job running in a separate PowerShell process.
                $splatParallel = @{
                    Activity    = "Overall progress"
                    Verbose     = $true
                    ScriptBlock = {
                        $jobResult = Start-Job -ScriptBlock { "Job output" } | Receive-Job -Wait -AutoRemoveJob
                        $jobResult
                        Write-Warning "Worker received $jobResult"
                        Write-Verbose "Worker verbose"
                        Write-Information "Worker information" -Tags "Worker"
                        Write-Progress -Activity "Worker progress" -Status "Running"
                    }
                }
                1 | Invoke-Parallel @splatParallel
                Write-Warning "Caller warning"
            }
            $apiShell = [powershell]::Create()
            $results = $apiShell.AddScript($runParallel).AddArgument($commandPath).Invoke()
        }

        AfterAll {
            $apiShell.Dispose()
        }

        It "keeps worker output separate from the diagnostic streams" {
            $apiShell.Streams.Error | Should -BeNullOrEmpty
            @($results).Count | Should -Be 1
            $results[0] | Should -Be "Job output"
        }

        It "forwards the worker warning once and preserves the caller warning after the pool closes" {
            $apiShell.Streams.Warning.Message | Should -Be @("Worker received Job output", "Caller warning")
        }

        It "forwards verbose messages and tagged information records" {
            $apiShell.Streams.Verbose.Message | Should -Contain "Worker verbose"
            $information = $apiShell.Streams.Information | Where-Object MessageData -eq "Worker information"
            @($information).Count | Should -Be 1
            $information.Tags | Should -Contain "Worker"
        }

        It "completes the overall progress bar without replaying worker progress" {
            $progress = $apiShell.Streams.Progress | Where-Object Activity -eq "Overall progress"
            @($progress)[-1].RecordType | Should -Be "Completed"
            $apiShell.Streams.Progress.Activity | Should -Not -Contain "Worker progress"
        }
    }

    Context "When a console worker enables its own diagnostics" {
        BeforeAll {
            $commandPath = Join-Path -Path $PSScriptRoot -ChildPath "../private/functions/flowcontrol/Invoke-Parallel.ps1"
            $consoleScriptPath = Join-Path -Path $TestDrive -ChildPath "invoke-parallel-console.ps1"
            # Windows PowerShell sends diagnostics as CLIXML when launched with -EncodedCommand.
            $consoleScript = @'
param($CommandPath)
. $CommandPath

$workerScript = {
    Write-Verbose "Worker $_ verbose" -Verbose
    Microsoft.PowerShell.Utility\Write-Information "Worker $_ visible information" -InformationAction Continue
    Write-Information "Worker $_ silent information" -InformationAction SilentlyContinue
    Write-Host "Worker $_ host message"
    Write-Warning "Worker $_ redirected diagnostic warning" -WarningAction Continue 3>$null
    Write-Verbose "Worker $_ redirected diagnostic verbose" -Verbose 4>$null
    Write-Information "Worker $_ redirected diagnostic information" -InformationAction Continue 6>$null
    Write-Host "Worker $_ redirected diagnostic host" 6>$null
}
1..2 | Invoke-Parallel -Throttle 2 -ScriptBlock $workerScript
3..4 | Invoke-Parallel -Throttle 2 -ScriptBlock $workerScript -InformationAction Continue
$workerWarnings = {
    Write-Warning "Worker $_ ordinary warning"
    Write-Warning "Worker $_ explicitly enabled warning" -WarningAction Continue
    "Worker $_ result"
}
5 | Invoke-Parallel -ScriptBlock $workerWarnings -WarningAction SilentlyContinue 3>&1
6 | Invoke-Parallel -ScriptBlock $workerWarnings -WarningAction Ignore 3>&1
'@
            Set-Content -LiteralPath $consoleScriptPath -Value $consoleScript -Encoding UTF8
            $executableName = if ($PSVersionTable.PSEdition -eq "Desktop") { "powershell.exe" } else { "pwsh" }
            $executable = Join-Path -Path $PSHOME -ChildPath $executableName
            $consoleOutput = & $executable -NoProfile -NonInteractive -OutputFormat Text -File $consoleScriptPath $commandPath | Out-String
            $consoleExitCode = $LASTEXITCODE
        }

        It "shows worker-enabled diagnostics once and keeps silent information off the console" {
            $consoleExitCode | Should -Be 0
            foreach ($worker in 1..4) {
                [regex]::Matches($consoleOutput, "Worker $worker verbose").Count | Should -Be 1
                [regex]::Matches($consoleOutput, "Worker $worker visible information").Count | Should -Be 1
                [regex]::Matches($consoleOutput, "Worker $worker host message").Count | Should -Be 1
            }
            [regex]::Matches($consoleOutput, "silent information").Count | Should -Be 0
        }

        It "keeps diagnostics redirected to null inside the worker" {
            $consoleExitCode | Should -Be 0
            [regex]::Matches($consoleOutput, "redirected diagnostic").Count | Should -Be 0
        }

        It "suppresses ordinary worker warnings when the caller opts out" {
            $consoleExitCode | Should -Be 0
            foreach ($worker in 5..6) {
                [regex]::Matches($consoleOutput, "Worker $worker explicitly enabled warning").Count | Should -Be 1
                [regex]::Matches($consoleOutput, "Worker $worker result").Count | Should -Be 1
            }
            [regex]::Matches($consoleOutput, "ordinary warning").Count | Should -Be 0
        }
    }

    Context "When a worker error stops the caller" {
        BeforeAll {
            $commandPath = Join-Path -Path $PSScriptRoot -ChildPath "../private/functions/flowcontrol/Invoke-Parallel.ps1"
            $runStrict = {
                param($commandPath)
                . $commandPath

                $splatStrict = @{
                    ErrorAction       = "Stop"
                    WarningAction     = "Stop"
                    InformationAction = "Stop"
                    ScriptBlock       = {
                        $jobResult = Start-Job -ScriptBlock { "Job output" } | Receive-Job -Wait -AutoRemoveJob
                        Write-Warning "Worker received $jobResult" -WarningAction Continue
                        Write-Verbose "Verbose before failure" -Verbose
                        Write-Information "Information before failure" -Tags "Worker"
                        Write-Error "First worker error"
                        throw "Later worker failure"
                    }
                }
                try {
                    1 | Invoke-Parallel @splatStrict
                    "Caller continued"
                } catch {
                    $PSItem.Exception.Message
                }
            }
            $strictShell = [powershell]::Create()
            $null = $strictShell.AddScript($runStrict).AddArgument($commandPath)
        }

        AfterAll {
            $strictShell.Dispose()
        }

        It "preserves the first stopping error and forwards diagnostics issued before it" {
            $strictResult = $strictShell.Invoke()
            @($strictResult).Count | Should -Be 1
            $strictResult[0] | Should -Be "First worker error"
            $strictShell.Streams.Warning.Message | Should -Be "Worker received Job output"
            $strictShell.Streams.Verbose.Message | Should -Contain "Verbose before failure"
            $information = $strictShell.Streams.Information | Where-Object MessageData -eq "Information before failure"
            @($information).Count | Should -Be 1
            $information.Tags | Should -Contain "Worker"
        }
    }

    Context "When one worker stops the caller while a sibling is active" {
        BeforeAll {
            $commandPath = Join-Path -Path $PSScriptRoot -ChildPath "../private/functions/flowcontrol/Invoke-Parallel.ps1"
            $runSiblings = {
                param($commandPath)
                . $commandPath

                $siblingReady = New-Object System.Threading.ManualResetEventSlim
                $job = Start-Job -ScriptBlock { Start-Sleep -Seconds 15 }
                try {
                    $splatParallel = @{
                        ErrorAction = "Stop"
                        Throttle    = 2
                        Parameter   = @{ Ready = $siblingReady; Job = $job }
                        ScriptBlock = {
                            if ($PSItem -eq 1) {
                                if (-not $Parameter.Ready.Wait(10000)) {
                                    throw "Sibling did not issue diagnostics"
                                }
                                Write-Error "Stopping worker error"
                            } else {
                                Write-Warning "Sibling warning"
                                Write-Verbose "Sibling verbose" -Verbose
                                Write-Information "Sibling information" -Tags "Sibling"
                                $Parameter.Ready.Set()
                                $null = Wait-Job -Job $Parameter.Job
                            }
                        }
                    }
                    1..2 | Invoke-Parallel @splatParallel
                } catch {
                    $PSItem.Exception.Message
                } finally {
                    Remove-Job -Job $job -Force
                    $siblingReady.Dispose()
                }
            }
            $siblingShell = [powershell]::Create()
            $null = $siblingShell.AddScript($runSiblings).AddArgument($commandPath)
        }

        AfterAll {
            $siblingShell.Dispose()
        }

        It "preserves the first error and forwards diagnostics from the sibling exactly once" {
            $result = $siblingShell.Invoke()
            @($result).Count | Should -Be 1
            $result[0] | Should -Be "Stopping worker error"
            $siblingShell.Streams.Warning.Message | Should -Be "Sibling warning"
            @($siblingShell.Streams.Verbose | Where-Object Message -eq "Sibling verbose").Count | Should -Be 1
            $information = $siblingShell.Streams.Information | Where-Object MessageData -eq "Sibling information"
            @($information).Count | Should -Be 1
            $information.Tags | Should -Contain "Sibling"
        }
    }

    Context "When a worker times out waiting for a background job" {
        BeforeAll {
            $commandPath = Join-Path -Path $PSScriptRoot -ChildPath "../private/functions/flowcontrol/Invoke-Parallel.ps1"
            $runTimeout = {
                param($commandPath)
                . $commandPath

                $backgroundJob = Start-Job -ScriptBlock { Start-Sleep -Seconds 30 }
                try {
                    $splatTimeout = @{
                        RunspaceTimeout = 4
                        Parameter       = $backgroundJob
                        Verbose         = $true
                        ScriptBlock     = {
                            Write-Warning "Worker waiting for its job"
                            Write-Verbose "Verbose before timeout"
                            Write-Information "Information before timeout" -Tags "Worker"
                            $null = Wait-Job -Job $Parameter
                        }
                    }
                    1 | Invoke-Parallel @splatTimeout
                } finally {
                    Remove-Job -Job $backgroundJob -Force
                }
            }
            $timeoutShell = [powershell]::Create()
            $null = $timeoutShell.AddScript($runTimeout).AddArgument($commandPath)
        }

        AfterAll {
            $timeoutShell.Dispose()
        }

        It "reports the timeout and forwards diagnostics already issued by the worker" {
            $null = $timeoutShell.Invoke()
            @($timeoutShell.Streams.Error).Count | Should -Be 1
            $timeoutShell.Streams.Error[0].Exception.Message | Should -BeLike "Runspace timed out*"
            $timeoutShell.Streams.Warning.Message | Should -Be "Worker waiting for its job"
            $timeoutShell.Streams.Verbose.Message | Should -Contain "Verbose before timeout"
            $information = $timeoutShell.Streams.Information | Where-Object MessageData -eq "Information before timeout"
            @($information).Count | Should -Be 1
            $information.Tags | Should -Contain "Worker"
        }
    }
}
