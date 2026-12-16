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
}
