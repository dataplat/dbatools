#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Write-ProgressHelper",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    BeforeAll {
        # The helper runs in a runspace of its own, created by the PowerShell API without a host. There the
        # real Write-Progress sends every record into Streams.Progress, with its own parameter validation,
        # whatever $ProgressPreference or console host the test run itself has. Nothing is mocked.
        $testModulePath = (Get-Module -Name $ModuleName | Select-Object -First 1).Path
        $testRunspace = [runspacefactory]::CreateRunspace()
        $testRunspace.Open()
        $importShell = [powershell]::Create()
        $importShell.Runspace = $testRunspace
        $importedModule = $importShell.AddCommand("Import-Module").AddParameter("Name", $testModulePath).AddParameter("PassThru").Invoke() | Select-Object -First 1
        $importShell.Dispose()
        # Get-Module can return more than one module named dbatools there, so the scripts use this one
        $testRunspace.SessionStateProxy.SetVariable("progressTestModule", $importedModule)

        # Runs the scriptblock inside the dbatools module in the test runspace, or outside of it with -OutsideModule,
        # and returns its output, errors and progress records
        function Invoke-ProgressScript ([scriptblock]$ScriptBlock, [switch]$OutsideModule) {
            $shell = [powershell]::Create()
            $shell.Runspace = $testRunspace
            if ($OutsideModule) {
                $null = $shell.AddScript($ScriptBlock.ToString())
            } else {
                $null = $shell.AddScript("& `$progressTestModule { $($ScriptBlock.ToString()) }")
            }
            $thrown = $output = $null
            try {
                $output = $shell.Invoke()
            } catch {
                $thrown = $PSItem.Exception.InnerException
            }
            [PSCustomObject]@{
                Output  = @($output)
                Records = @($shell.Streams.Progress)
                Errors  = @($shell.Streams.Error) + @($thrown | Where-Object { $PSItem })
            }
            $shell.Dispose()
        }

        # The records as "<owner> <record type> <Id>". Without -Activity a bar shows "Executing <command>", and the commands
        # of the tests of owned bars are named Invoke-Owned<owner>.
        function Get-OwnedSequence ([object[]]$Records) {
            ($Records | ForEach-Object { "{0} {1} {2}" -f ($PSItem.Activity -replace "^Executing Invoke-Owned", ""), $PSItem.RecordType, $PSItem.ActivityId }) -join ", "
        }
    }

    AfterAll {
        $testRunspace.Dispose()
    }

    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Invoke-ProgressScript -ScriptBlock { (Get-Command Write-ProgressHelper).Parameters.Keys }).Output
            $expectedParameters = @(
                "StepNumber",
                "Activity",
                "Message",
                "TotalSteps",
                "ExcludePercent",
                "Id",
                "ParentId",
                "Completed",
                "Owned"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    Context "Owned bars" {
        It "Completes the child bar it owns and leaves the parent bar running" {
            $result = Invoke-ProgressScript -ScriptBlock {
                Write-ProgressHelper -Id 1 -Activity "Parent" -StepNumber 1 -TotalSteps 2 -Message "Parent step"
                Write-ProgressHelper -Id 2 -ParentId 1 -Activity "Child" -StepNumber 1 -TotalSteps 2 -Message "Child step"
                Write-ProgressHelper -Id 2 -Activity "Child" -Completed
            }
            $result.Errors | Should -BeNullOrEmpty
            $childRecord = $result.Records | Where-Object ActivityId -eq 2 | Select-Object -First 1
            $childRecord.ParentActivityId | Should -Be 1
            $completedIds = ($result.Records | Where-Object RecordType -eq "Completed").ActivityId
            $completedIds | Should -Be @(2)
        }

        It "Completes the bar of its Id, whatever Activity text the completion carries" {
            $result = Invoke-ProgressScript -ScriptBlock {
                Write-ProgressHelper -Id 3 -Activity "Started with this text" -StepNumber 1 -TotalSteps 2 -Message "Step"
                Write-ProgressHelper -Id 3 -Completed
            }
            $result.Errors | Should -BeNullOrEmpty
            $completedRecord = $result.Records | Where-Object RecordType -eq "Completed"
            $completedRecord.ActivityId | Should -Be 3
        }
    }

    Context "Values Write-Progress refuses" {
        It "Caps the percentage at 100 when the step number outruns the total" {
            $result = Invoke-ProgressScript -ScriptBlock { Write-ProgressHelper -StepNumber 150 -TotalSteps 100 -Message "Too far" }
            $result.Errors | Should -BeNullOrEmpty
            $result.Records[0].PercentComplete | Should -Be 100
        }

        It "Writes the bar when the message is empty" {
            $result = Invoke-ProgressScript -ScriptBlock {
                Write-ProgressHelper -Activity "Empty message" -StepNumber 1 -TotalSteps 2 -Message ""
                Write-ProgressHelper -Activity "Empty message" -ExcludePercent -Message ""
            }
            $result.Errors | Should -BeNullOrEmpty
            $result.Records.Count | Should -Be 2
        }
    }

    Context "Activity and total steps from the caller" {
        It "Uses the activity text of the caller once" {
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-DbaDbLogShipRecovery {
                    Write-ProgressHelper -StepNumber 1 -TotalSteps 2 -Message "Step"
                }
                Invoke-DbaDbLogShipRecovery
            }
            $result.Errors | Should -BeNullOrEmpty
            $result.Records[0].Activity | Should -BeExactly "Performing log shipping recovery"
        }

        It "Counts only the calls of the caller that report a step" {
            # Defined inside the module, so the helper finds it as a dbatools command and counts its calls
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-ProgressHelperStepCaller {
                    Write-ProgressHelper -StepNumber 1 -Message "First step"
                    Write-ProgressHelper -StepNumber 2 -Message "Second step"
                    Write-ProgressHelper -Completed
                }
                Invoke-ProgressHelperStepCaller
            }
            $result.Errors | Should -BeNullOrEmpty
            $result.Records[0].PercentComplete | Should -Be 50
            $result.Records[1].PercentComplete | Should -Be 100
        }

        It "Writes the bar without a percentage when the caller is not a dbatools command" {
            # Defined outside the module, so Get-Command -Module dbatools cannot find it
            $result = Invoke-ProgressScript -OutsideModule -ScriptBlock {
                function Invoke-ProgressHelperForeignCaller {
                    & $progressTestModule Write-ProgressHelper -StepNumber 1 -Message "Step"
                }
                Invoke-ProgressHelperForeignCaller
            }
            $result.Errors | Should -BeNullOrEmpty
            $result.Records[0].PercentComplete | Should -Be 0
        }
    }

    Context "Bars that belong to the calling invocation" {
        It "Gives a nested command an Id of its own under the bar of its caller, and leaves that bar running" {
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-OwnedInner {
                    [CmdletBinding()]
                    param()
                    process {
                        try {
                            Write-ProgressHelper -Owned -Activity "Inner" -ExcludePercent -Message "Inner step"
                        } finally {
                            Write-ProgressHelper -Owned -Completed
                        }
                    }
                }
                function Invoke-OwnedOuter {
                    [CmdletBinding()]
                    param()
                    process {
                        try {
                            Write-ProgressHelper -Owned -Activity "Outer" -ExcludePercent -Message "Before"
                            Invoke-OwnedInner
                            Write-ProgressHelper -Owned -Activity "Outer" -ExcludePercent -Message "After"
                        } finally {
                            Write-ProgressHelper -Owned -Completed
                        }
                    }
                }
                Invoke-OwnedOuter
            }
            $result.Errors | Should -BeNullOrEmpty
            ($result.Records | ForEach-Object { "$($PSItem.Activity) $($PSItem.RecordType)" }) -join ", " | Should -Be "Outer Processing, Inner Processing, Inner Completed, Outer Processing, Outer Completed"
            $outerIds = @($result.Records | Where-Object Activity -eq "Outer" | Select-Object -ExpandProperty ActivityId -Unique)
            $innerRecords = @($result.Records | Where-Object Activity -eq "Inner")
            $outerIds | Should -HaveCount 1
            $innerRecords.ActivityId | Should -Not -Contain $outerIds[0]
            ($innerRecords | Where-Object RecordType -eq "Processing").ParentActivityId | Should -Be $outerIds[0]
        }

        It "Completes a bar that a nested command left behind at the next call of its caller" {
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-OwnedLeaver {
                    [CmdletBinding()]
                    param()
                    process {
                        Write-ProgressHelper -Owned -Activity "Left" -ExcludePercent -Message "Never completed"
                    }
                }
                function Invoke-OwnedCaller {
                    [CmdletBinding()]
                    param()
                    process {
                        try {
                            Write-ProgressHelper -Owned -Activity "Caller" -ExcludePercent -Message "Step 1"
                            Invoke-OwnedLeaver
                            Write-ProgressHelper -Owned -Activity "Caller" -ExcludePercent -Message "Step 2"
                        } finally {
                            Write-ProgressHelper -Owned -Completed
                        }
                    }
                }
                Invoke-OwnedCaller
            }
            $result.Errors | Should -BeNullOrEmpty
            # The bar is completed when the caller draws its next step, not only when the caller completes its own bar
            ($result.Records | ForEach-Object { "$($PSItem.Activity) $($PSItem.RecordType)" }) -join ", " | Should -Be "Caller Processing, Left Processing, Left Completed, Caller Processing, Caller Completed"
        }

        It "Keeps one Id for begin, process and end of an invocation, and frees it at the completion" {
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-OwnedSpan {
                    [CmdletBinding()]
                    param([Parameter(ValueFromPipeline)]$Item)
                    begin {
                        Write-ProgressHelper -Owned -Activity "Span" -ExcludePercent -Message "Begin"
                    }
                    process {
                        $Item | ForEach-Object { Write-ProgressHelper -Owned -Activity "Span" -ExcludePercent -Message "Item $PSItem" }
                    }
                    end {
                        Write-ProgressHelper -Owned -Completed
                    }
                }
                1..3 | Invoke-OwnedSpan
                1 | Invoke-OwnedSpan
            }
            $result.Errors | Should -BeNullOrEmpty
            ($result.Records | ForEach-Object { $PSItem.RecordType }) -join ", " | Should -Be "Processing, Processing, Processing, Processing, Completed, Processing, Processing, Completed"
            @($result.Records | Select-Object -ExpandProperty ActivityId -Unique) | Should -HaveCount 1
        }

        It "Counts the steps of the caller for an owned bar as well" {
            # Defined inside the module, so the helper finds it as a dbatools command and counts its calls
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-OwnedStepCaller {
                    [CmdletBinding()]
                    param()
                    process {
                        try {
                            Write-ProgressHelper -Owned -StepNumber 1
                            Write-ProgressHelper -Owned -StepNumber 2
                        } finally {
                            Write-ProgressHelper -Owned -Completed
                        }
                    }
                }
                Invoke-OwnedStepCaller
            }
            $result.Errors | Should -BeNullOrEmpty
            $result.Records[0].PercentComplete | Should -Be 50
            $result.Records[1].PercentComplete | Should -Be 100
        }

        It "Keeps the bars of two stages of one pipeline apart from begin to end" {
            # The begin of the downstream stage runs while the upstream stage is not on the call stack, and so do the
            # process and end of the upstream stage while the downstream stage is not. The downstream stage draws its
            # first bar in a scriptblock, whose frame reports the stage as well.
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-OwnedSource {
                    [CmdletBinding()]
                    param()
                    begin {
                        Write-ProgressHelper -Owned -Message "Begin"
                    }
                    process {
                        foreach ($item in 1, 2) {
                            Write-ProgressHelper -Owned -Message "Item $item"
                            $item
                        }
                    }
                    end {
                        Write-ProgressHelper -Owned -Completed
                    }
                }
                function Invoke-OwnedSink {
                    [CmdletBinding()]
                    param([Parameter(ValueFromPipeline)]$Item)
                    begin {
                        "Begin" | ForEach-Object { Write-ProgressHelper -Owned -Message $PSItem }
                    }
                    process {
                        Write-ProgressHelper -Owned -Message "Item $Item"
                    }
                    end {
                        Write-ProgressHelper -Owned -Completed
                    }
                }
                Invoke-OwnedSource | Invoke-OwnedSink
            }
            $result.Errors | Should -BeNullOrEmpty
            # One Id for each stage, one completion at the end of each, and neither stage is the parent of the other
            Get-OwnedSequence -Records $result.Records | Should -Be "Source Processing 100, Sink Processing 101, Source Processing 100, Sink Processing 101, Source Processing 100, Sink Processing 101, Source Completed 100, Sink Completed 101"
            @($result.Records | Where-Object ParentActivityId -ne -1) | Should -BeNullOrEmpty
        }

        It "Does not make a stage that draws first in process a child of the stage that feeds it" {
            # The downstream stage processes its input on top of the upstream stage, so the upstream stage is on the call
            # stack when the downstream stage draws its first bar
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-OwnedFeeder {
                    [CmdletBinding()]
                    param()
                    process {
                        try {
                            foreach ($item in 1, 2) {
                                Write-ProgressHelper -Owned -Message "Item $item"
                                $item
                            }
                        } finally {
                            Write-ProgressHelper -Owned -Completed
                        }
                    }
                }
                function Invoke-OwnedConsumer {
                    [CmdletBinding()]
                    param([Parameter(ValueFromPipeline)]$Item)
                    process {
                        Write-ProgressHelper -Owned -Message "Item $Item"
                    }
                    end {
                        Write-ProgressHelper -Owned -Completed
                    }
                }
                Invoke-OwnedFeeder | Invoke-OwnedConsumer
            }
            $result.Errors | Should -BeNullOrEmpty
            Get-OwnedSequence -Records $result.Records | Should -Be "Feeder Processing 100, Consumer Processing 101, Feeder Processing 100, Consumer Processing 101, Feeder Completed 100, Consumer Completed 101"
            @($result.Records | Where-Object ParentActivityId -ne -1) | Should -BeNullOrEmpty
        }

        It "Does not make a stage a child of a command that produces its input in a scriptblock of ForEach-Object" {
            # ForEach-Object has no frame of its own. The command in its scriptblock is no stage of the pipeline, and the
            # downstream stage processes the output of that command on top of it.
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-OwnedEmitter {
                    [CmdletBinding()]
                    param()
                    process {
                        try {
                            Write-ProgressHelper -Owned -Message "Step"
                            1
                        } finally {
                            Write-ProgressHelper -Owned -Completed
                        }
                    }
                }
                function Invoke-OwnedReceiver {
                    [CmdletBinding()]
                    param([Parameter(ValueFromPipeline)]$Item)
                    process {
                        Write-ProgressHelper -Owned -Message "Item $Item"
                    }
                    end {
                        Write-ProgressHelper -Owned -Completed
                    }
                }
                1, 2 | ForEach-Object { Invoke-OwnedEmitter } | Invoke-OwnedReceiver | Out-Null
            }
            $result.Errors | Should -BeNullOrEmpty
            Get-OwnedSequence -Records $result.Records | Should -Be "Emitter Processing 100, Receiver Processing 101, Emitter Completed 100, Emitter Processing 100, Receiver Processing 101, Emitter Completed 100, Receiver Completed 101"
            @($result.Records | Where-Object ParentActivityId -ne -1) | Should -BeNullOrEmpty
        }

        It "Does not take a statement of another script without a file for the one that runs a stage" {
            # The upstream stage and the pipeline come from two scripts without a file. The invocation of the downstream
            # stage, line 6 column 29 of the second, lies within the line and columns of the statement of the first that
            # produces its input, line 6 columns 9 to 38.
            $result = Invoke-ProgressScript -ScriptBlock {
                $sourceLines = @(
                    "function Invoke-OwnedOverlapSource {",
                    "    [CmdletBinding()]",
                    "    param()",
                    "    process {",
                    "        Write-ProgressHelper -Owned -Message Step",
                    "        Write-Output -InputObject 1, 2",
                    "    }",
                    "    end {",
                    "        Write-ProgressHelper -Owned -Completed",
                    "    }",
                    "}"
                )
                . ([scriptblock]::Create($sourceLines -join "`n"))
                function Invoke-OwnedOverlapSink {
                    [CmdletBinding()]
                    param([Parameter(ValueFromPipeline)]$Item)
                    process {
                        Write-ProgressHelper -Owned -Message "Item $Item"
                    }
                    end {
                        Write-ProgressHelper -Owned -Completed
                    }
                }
                $pipelineLines = @("", "", "", "", "", "Invoke-OwnedOverlapSource | Invoke-OwnedOverlapSink")
                & ([scriptblock]::Create($pipelineLines -join "`n"))
            }
            $result.Errors | Should -BeNullOrEmpty
            Get-OwnedSequence -Records $result.Records | Should -Be "OverlapSource Processing 100, OverlapSink Processing 101, OverlapSink Processing 101, OverlapSource Completed 100, OverlapSink Completed 101"
            @($result.Records | Where-Object ParentActivityId -ne -1) | Should -BeNullOrEmpty
        }

        It "Does not make a command a child of the stage behind which it draws in a scriptblock of ForEach-Object" {
            # The scriptblock of ForEach-Object runs on top of the frames of the producer, which lie between the frame of
            # the scriptblock and the frame of the command that holds both
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-OwnedProducer {
                    [CmdletBinding()]
                    param()
                    process {
                        try {
                            Write-ProgressHelper -Owned -Message "Step"
                            1, 2
                        } finally {
                            Write-ProgressHelper -Owned -Completed
                        }
                    }
                }
                function Invoke-OwnedConsumerCaller {
                    [CmdletBinding()]
                    param()
                    process {
                        try {
                            Invoke-OwnedProducer | ForEach-Object { Write-ProgressHelper -Owned -Message "Item $PSItem" }
                        } finally {
                            Write-ProgressHelper -Owned -Completed
                        }
                    }
                }
                Invoke-OwnedConsumerCaller
            }
            $result.Errors | Should -BeNullOrEmpty
            Get-OwnedSequence -Records $result.Records | Should -Be "Producer Processing 100, ConsumerCaller Processing 101, ConsumerCaller Processing 101, Producer Completed 100, ConsumerCaller Completed 101"
            @($result.Records | Where-Object ParentActivityId -ne -1) | Should -BeNullOrEmpty
        }

        It "Gives a command that a stage without a bar calls the bar of the command that runs the pipeline as its parent" {
            # The stage processes its input on top of the upstream stage, which has a bar but does not run the command
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-OwnedNestedCommand {
                    [CmdletBinding()]
                    param()
                    process {
                        try {
                            Write-ProgressHelper -Owned -Message "Step"
                        } finally {
                            Write-ProgressHelper -Owned -Completed
                        }
                    }
                }
                function Invoke-OwnedPlainSink {
                    [CmdletBinding()]
                    param([Parameter(ValueFromPipeline)]$Item)
                    process {
                        Invoke-OwnedNestedCommand
                    }
                }
                function Invoke-OwnedFeedingSource {
                    [CmdletBinding()]
                    param()
                    process {
                        try {
                            Write-ProgressHelper -Owned -Message "Step"
                            1
                        } finally {
                            Write-ProgressHelper -Owned -Completed
                        }
                    }
                }
                function Invoke-OwnedPipelineCaller {
                    [CmdletBinding()]
                    param()
                    process {
                        try {
                            Write-ProgressHelper -Owned -Message "Step"
                            Invoke-OwnedFeedingSource | Invoke-OwnedPlainSink
                        } finally {
                            Write-ProgressHelper -Owned -Completed
                        }
                    }
                }
                Invoke-OwnedPipelineCaller
            }
            $result.Errors | Should -BeNullOrEmpty
            Get-OwnedSequence -Records $result.Records | Should -Be "PipelineCaller Processing 100, FeedingSource Processing 101, NestedCommand Processing 102, NestedCommand Completed 102, FeedingSource Completed 101, PipelineCaller Completed 100"
            ($result.Records | Where-Object { $PSItem.RecordType -eq "Processing" -and $PSItem.ActivityId -ne 100 }).ParentActivityId | Should -Be @(100, 100)
        }

        It "Keeps the parent of a stage that a stage of another pipeline of the same length runs" {
            # The parent is written on one line with its call, so that the pipeline in the parent and the pipeline that
            # runs the parent have the same length, the same script and the same line
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-OwnedLineChild {
                    [CmdletBinding()]
                    param([Parameter(ValueFromPipeline)]$Item)
                    process {
                        Write-ProgressHelper -Owned -Message "Item $Item"
                    }
                    end {
                        Write-ProgressHelper -Owned -Completed
                    }
                }
                function Invoke-OwnedLineParent { [CmdletBinding()] param() process { try { Write-ProgressHelper -Owned -Message "Step"; Write-Output 1 | Invoke-OwnedLineChild } finally { Write-ProgressHelper -Owned -Completed } } }; Invoke-OwnedLineParent | Out-Null
            }
            $result.Errors | Should -BeNullOrEmpty
            Get-OwnedSequence -Records $result.Records | Should -Be "LineParent Processing 100, LineChild Processing 101, LineChild Completed 101, LineParent Completed 100"
            ($result.Records | Where-Object { $PSItem.ActivityId -eq 101 -and $PSItem.RecordType -eq "Processing" }).ParentActivityId | Should -Be 100
        }

        It "Completes the bar that a stage left behind once the command that ran the pipeline has ended" {
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-OwnedStageLeaver {
                    [CmdletBinding()]
                    param([Parameter(ValueFromPipeline)]$Item)
                    process {
                        Write-ProgressHelper -Owned -Message "Never completed"
                    }
                }
                function Invoke-OwnedStageRunner {
                    [CmdletBinding()]
                    param()
                    process {
                        Invoke-OwnedStageLeaver -Item 1 | Out-Null
                    }
                }
                function Invoke-OwnedNext {
                    [CmdletBinding()]
                    param()
                    process {
                        try {
                            Write-ProgressHelper -Owned -Message "Step"
                        } finally {
                            Write-ProgressHelper -Owned -Completed
                        }
                    }
                }
                Invoke-OwnedStageRunner
                Invoke-OwnedNext
            }
            $result.Errors | Should -BeNullOrEmpty
            Get-OwnedSequence -Records $result.Records | Should -Be "StageLeaver Processing 100, StageLeaver Completed 100, Next Processing 100, Next Completed 100"
        }

        It "Completes the bar that a stage left behind when its caller runs the pipeline again or goes on to the next one" {
            $result = Invoke-ProgressScript -ScriptBlock {
                function Invoke-OwnedStageLeaver {
                    [CmdletBinding()]
                    param([Parameter(ValueFromPipeline)]$Item)
                    process {
                        Write-ProgressHelper -Owned -Message "Item $Item"
                    }
                }
                function Invoke-OwnedStageNext {
                    [CmdletBinding()]
                    param([Parameter(ValueFromPipeline)]$Item)
                    process {
                        try {
                            Write-ProgressHelper -Owned -Message "Item $Item"
                        } finally {
                            Write-ProgressHelper -Owned -Completed
                        }
                    }
                }
                function Invoke-OwnedStageRunner {
                    [CmdletBinding()]
                    param()
                    process {
                        foreach ($item in 1, 2) {
                            Invoke-OwnedStageLeaver -Item $item | Out-Null
                        }
                        Invoke-OwnedStageNext -Item 3 | Out-Null
                    }
                }
                Invoke-OwnedStageRunner
            }
            $result.Errors | Should -BeNullOrEmpty
            Get-OwnedSequence -Records $result.Records | Should -Be "StageLeaver Processing 100, StageLeaver Completed 100, StageLeaver Processing 100, StageLeaver Completed 100, StageNext Processing 100, StageNext Completed 100"
        }
    }

    Context "Bars of the stages of a pipeline that a host runs directly" {
        BeforeAll {
            # The host runs the commands of its pipeline with no frame below them. The commands are defined outside of the
            # module, so that the host can run them, and call the helper inside it. The sink never completes its bar.
            $defineShell = [powershell]::Create()
            try {
                $defineShell.Runspace = $testRunspace
                $null = $defineShell.AddScript({
                        function global:Invoke-OwnedHostSource {
                            [CmdletBinding()]
                            param()
                            begin {
                                & $progressTestModule Write-ProgressHelper -Owned -Message "Begin"
                            }
                            process {
                                1
                            }
                            end {
                                & $progressTestModule Write-ProgressHelper -Owned -Completed
                            }
                        }
                        function global:Invoke-OwnedHostSink {
                            [CmdletBinding()]
                            param([Parameter(ValueFromPipeline)]$Item)
                            process {
                                & $progressTestModule Write-ProgressHelper -Owned -Message "Never completed"
                            }
                        }
                        function global:Invoke-OwnedHostNext {
                            [CmdletBinding()]
                            param()
                            process {
                                try {
                                    & $progressTestModule Write-ProgressHelper -Owned -Message "Step"
                                } finally {
                                    & $progressTestModule Write-ProgressHelper -Owned -Completed
                                }
                            }
                        }
                    }.ToString()).Invoke()
            } finally {
                $defineShell.Dispose()
            }

            $pipelineShell = [powershell]::Create()
            try {
                $pipelineShell.Runspace = $testRunspace
                $null = $pipelineShell.AddCommand("Invoke-OwnedHostSource").AddCommand("Invoke-OwnedHostSink").Invoke()
                $pipelineRecords = @($pipelineShell.Streams.Progress)
                $pipelineErrors = @($pipelineShell.Streams.Error)
            } finally {
                $pipelineShell.Dispose()
            }

            $nextShell = [powershell]::Create()
            try {
                $nextShell.Runspace = $testRunspace
                $null = $nextShell.AddCommand("Invoke-OwnedHostNext").Invoke()
                $nextRecords = @($nextShell.Streams.Progress)
                $nextErrors = @($nextShell.Streams.Error)
            } finally {
                $nextShell.Dispose()
            }
        }

        AfterAll {
            $cleanupShell = [powershell]::Create()
            try {
                $cleanupShell.Runspace = $testRunspace
                $null = $cleanupShell.AddScript("Remove-Item -Path Function:\Invoke-OwnedHost*").Invoke()
            } finally {
                $cleanupShell.Dispose()
            }
        }

        It "Keeps the bars of two stages that a host runs apart" {
            $pipelineErrors | Should -BeNullOrEmpty
            Get-OwnedSequence -Records $pipelineRecords | Should -Be "HostSource Processing 100, HostSink Processing 101, HostSource Completed 100"
        }

        It "Completes the bar that a stage left behind at the next command of the host" {
            $nextErrors | Should -BeNullOrEmpty
            Get-OwnedSequence -Records $nextRecords | Should -Be "HostSink Completed 101, HostNext Processing 100, HostNext Completed 100"
        }
    }
}
