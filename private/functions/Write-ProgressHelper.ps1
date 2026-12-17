function Write-ProgressHelper {
    # thanks adam!
    # https://www.adamtheautomator.com/building-progress-bar-powershell-scripts/
    param (
        [int]$StepNumber,
        [string]$Activity,
        [string]$Message,
        [int]$TotalSteps,
        [Alias("NoProgress")]
        [switch]$ExcludePercent,
        [int]$Id,
        [int]$ParentId = -1,
        [switch]$Completed,
        [switch]$Owned
    )

    $callStack = @(Get-PSCallStack)
    $caller = $callStack[1].Command

    if (-not $Activity) {
        $Activity = switch ($caller) {
            "Export-DbaInstance" {
                "Performing instance export for $instance"
            }
            "Start-DbaMigration" {
                "Performing instance migration"
            }
            "Install-DbaSqlWatch" {
                "Installing SQLWatch"
            }
            "Invoke-DbaDbLogShipRecovery" {
                "Performing log shipping recovery"
            }
            "Invoke-DbaDbMirroring" {
                "Setting up mirroring"
            }
            "New-DbaAvailabilityGroup" {
                "Adding new availability group"
            }
            "Sync-DbaAvailabilityGroup" {
                "Syncing availability group"
            }
            default {
                "Executing $caller"
            }
        }
    }

    # With -Owned the bar belongs to the invocation of the calling command, and -Id and -ParentId are not used (#10548).
    # The owner is the first function on the call stack above the helper. The frame of a scriptblock of ForEach-Object
    # and the like reports the function that holds it. The InvocationInfo of a function is one object for begin, process
    # and end of an invocation, and another one for the next invocation of the same command.
    $ownerIndex = -1
    if ($Owned) {
        for ($frameIndex = 1; $frameIndex -lt $callStack.Count; $frameIndex++) {
            if ($callStack[$frameIndex].InvocationInfo.MyCommand -is [System.Management.Automation.FunctionInfo]) {
                $ownerIndex = $frameIndex
                break
            }
        }
    }
    if ($ownerIndex -ge 0) {
        $owner = $callStack[$ownerIndex].InvocationInfo

        # The frame that runs a pipeline reports the whole statement of the pipeline as its position while the pipeline
        # runs, and the invocation of every stage lies in it. Scripts without a file, such as those of a host or of
        # [scriptblock]::Create, can share line and column numbers, so the text of the statement on the line of the
        # invocation must also be the text of that line.
        $isInStatement = {
            param($Statement, $Invocation)
            $line = $Invocation.ScriptLineNumber
            $column = $Invocation.OffsetInLine
            $isInside = $Statement -and "$($Statement.File)" -eq "$($Invocation.ScriptName)" -and ($line -gt $Statement.StartLineNumber -or ($line -eq $Statement.StartLineNumber -and $column -ge $Statement.StartColumnNumber)) -and ($line -lt $Statement.EndLineNumber -or ($line -eq $Statement.EndLineNumber -and $column -le $Statement.EndColumnNumber))
            if ($isInside) {
                $statementLine = @($Statement.Text -split "\r?\n")[$line - $Statement.StartLineNumber]
                $lineStart = 0
                if ($line -eq $Statement.StartLineNumber) {
                    $lineStart = $Statement.StartColumnNumber - 1
                }
                $invocationLine = "$($Invocation.Line)"
                $isInside = $lineStart + $statementLine.Length -le $invocationLine.Length -and $invocationLine.Substring($lineStart, $statementLine.Length) -eq $statementLine
            }
            $isInside
        }
        $isSameStatement = {
            param($First, $Second)
            $First -and $Second -and "$($First.File)" -eq "$($Second.File)" -and $First.StartOffset -eq $Second.StartOffset -and $First.EndOffset -eq $Second.EndOffset
        }

        # The index of the frame that runs the invocation of a frame. It lies below every frame of that invocation: the frames
        # of its scriptblocks report it as well, and a scriptblock of ForEach-Object behind another command runs on top of
        # the frames of that command. A stage of a pipeline is off the call stack while another stage runs: in its begin
        # and end, and while an upstream stage produces its input. A downstream stage processes its input on top of the
        # frames that produce it, of upstream stages or of the commands that run in them, and those frames run other
        # statements. So the caller of a stage is the first frame below it that runs the statement holding its invocation.
        # A host runs the stages of its own pipeline directly, with no such frame below them.
        $getCallerIndex = {
            param($FrameIndex)
            $invocation = $callStack[$FrameIndex].InvocationInfo
            $nextIndex = $FrameIndex + 1
            for ($laterIndex = $FrameIndex + 1; $laterIndex -lt $callStack.Count; $laterIndex++) {
                if ([object]::ReferenceEquals($callStack[$laterIndex].InvocationInfo, $invocation)) {
                    $nextIndex = $laterIndex + 1
                }
            }
            if ($invocation.PipelineLength -gt 1) {
                while ($nextIndex -lt $callStack.Count -and -not (& $isInStatement $callStack[$nextIndex].Position $invocation)) {
                    $nextIndex++
                }
            }
            $nextIndex
        }
        $callerIndex = & $getCallerIndex $ownerIndex
        $isStage = $owner.PipelineLength -gt 1
        $callerInvocation = $null
        $callerStatement = $null
        if ($callerIndex -lt $callStack.Count) {
            $callerInvocation = $callStack[$callerIndex].InvocationInfo
            $callerStatement = $callStack[$callerIndex].Position
        }
        $bottomInvocation = $callStack[$callStack.Count - 1].InvocationInfo

        # The open owned bars of each runspace, oldest first. The registry is keyed by runspace, because the call stack
        # that decides about ownership is one of a runspace.
        if (-not $script:progressOwnedBars) {
            $script:progressOwnedBars = [hashtable]::Synchronized(@{ })
        }
        $runspaceKey = "$([System.Management.Automation.Runspaces.Runspace]::DefaultRunspace.InstanceId)"
        $openBars = @()
        $endedBars = @()
        $ownBar = $null
        foreach ($bar in @($script:progressOwnedBars[$runspaceKey] | Where-Object { $PSItem })) {
            # A command that is not on the call stack has ended, unless it is a stage of a pipeline that still runs: its
            # caller still runs the statement of the pipeline, or for a stage that a host runs, the host runs a pipeline
            # of the same length. A new invocation at the position of the stage in the same pipeline means that the
            # pipeline runs again, as in a loop, so the earlier run has ended.
            $isRunning = $false
            foreach ($stackFrame in $callStack) {
                if ([object]::ReferenceEquals($stackFrame.InvocationInfo, $bar.Owner)) {
                    $isRunning = $true
                    break
                }
            }
            if (-not $isRunning -and $bar.IsStage) {
                if ($bar.CallerInvocation) {
                    foreach ($stackFrame in $callStack) {
                        if ([object]::ReferenceEquals($stackFrame.InvocationInfo, $bar.CallerInvocation) -and (& $isSameStatement $stackFrame.Position $bar.CallerStatement)) {
                            $isRunning = $true
                            break
                        }
                    }
                } else {
                    $isRunning = $bottomInvocation.PipelineLength -eq $bar.Owner.PipelineLength
                }
                if ($isRunning -and $isStage -and $bar.Owner.PipelineLength -eq $owner.PipelineLength -and $bar.Owner.PipelinePosition -eq $owner.PipelinePosition) {
                    if ($bar.CallerInvocation) {
                        $isRunning = -not ([object]::ReferenceEquals($bar.CallerInvocation, $callerInvocation) -and (& $isSameStatement $bar.CallerStatement $callerStatement))
                    } else {
                        $isRunning = [bool]$callerInvocation
                    }
                }
            }
            if ($isRunning) {
                $openBars += $bar
                if ([object]::ReferenceEquals($bar.Owner, $owner)) {
                    $ownBar = $bar
                }
            } else {
                $endedBars += $bar
            }
        }
        # A bar whose invocation has ended without completing it is completed now, the newest first, so that no child
        # is left on the screen without its parent.
        [array]::Reverse($endedBars)
        $completedBars = $endedBars

        if ($Completed) {
            if ($ownBar) {
                # The bar and the bars below it, the newest first: the host keeps a child on the screen when its parent
                # is completed first. The bars of other stages of the same pipeline are no children and stay.
                $ownTree = @()
                $keptBars = @()
                foreach ($bar in $openBars) {
                    $ancestor = $bar
                    while ($ancestor -and -not [object]::ReferenceEquals($ancestor, $ownBar)) {
                        $ancestor = $ancestor.Parent
                    }
                    if ($ancestor) {
                        $ownTree += $bar
                    } else {
                        $keptBars += $bar
                    }
                }
                [array]::Reverse($ownTree)
                $completedBars += $ownTree
                $openBars = $keptBars
            }
        } else {
            if (-not $ownBar) {
                # The Id is chosen once per invocation: the lowest one from 100 on that no open owned bar of this
                # runspace uses, which keeps it apart from the fixed Ids of direct Write-Progress calls. The parent is
                # the bar of the nearest command that runs this one, found from caller to caller: never a stage of a
                # pipeline that only produces the input of one of them.
                $usedIds = @($openBars | ForEach-Object { $PSItem.Id })
                $newId = 100
                while ($newId -in $usedIds) {
                    $newId++
                }
                $parentBar = $null
                $ancestorIndex = $callerIndex
                while ($ancestorIndex -lt $callStack.Count -and -not $parentBar) {
                    foreach ($bar in $openBars) {
                        if ([object]::ReferenceEquals($bar.Owner, $callStack[$ancestorIndex].InvocationInfo)) {
                            $parentBar = $bar
                            break
                        }
                    }
                    if (-not $parentBar) {
                        $ancestorIndex = & $getCallerIndex $ancestorIndex
                    }
                }
                $ownBar = [PSCustomObject]@{
                    Owner            = $owner
                    CallerInvocation = $callerInvocation
                    CallerStatement  = $callerStatement
                    IsStage          = $isStage
                    Id               = $newId
                    Parent           = $parentBar
                    Activity         = $Activity
                }
                $openBars += $ownBar
            }
            $ownBar.Activity = $Activity
            $Id = $ownBar.Id
            $ParentId = -1
            if ($ownBar.Parent) {
                $ParentId = $ownBar.Parent.Id
            }
        }

        foreach ($bar in $completedBars) {
            $splatOwnedCompletion = @{
                Id       = $bar.Id
                Activity = $bar.Activity
            }
            Write-Progress @splatOwnedCompletion -Completed
        }
        if ($openBars.Count -gt 0) {
            $script:progressOwnedBars[$runspaceKey] = $openBars
        } else {
            $script:progressOwnedBars.Remove($runspaceKey)
        }
        if ($Completed) {
            return
        }
    }

    # The host identifies a bar by its Id, not by its Activity text, so the completion must carry the Id of the bar it ends
    $splatProgress = @{
        Id       = $Id
        ParentId = $ParentId
        Activity = $Activity
    }
    # Write-Progress refuses an empty Status and shows its own default text without one
    if ($Message) {
        $splatProgress.Status = $Message
    }

    if ($Completed) {
        Write-Progress -Id $Id -Activity $Activity -Completed
    } elseif ($ExcludePercent) {
        Write-Progress @splatProgress
    } else {
        if (-not $TotalSteps -and $caller -ne "<ScriptBlock>") {
            if (-not $script:progressHelperTotalSteps) {
                $script:progressHelperTotalSteps = @{ }
            }
            if (-not $script:progressHelperTotalSteps.ContainsKey($caller)) {
                # Count only the calls that report a step, not the ones that complete the bar or show no percentage
                $callerCommand = Get-Command -Module dbatools -Name $caller -ErrorAction SilentlyContinue
                $stepCalls = 0
                if ($callerCommand) {
                    $stepCalls = @($callerCommand.Definition -split "`n" | Where-Object { $PSItem -match "Write-ProgressHelper" -and $PSItem -notmatch "-Completed|-ExcludePercent|-NoProgress" }).Count
                }
                $script:progressHelperTotalSteps[$caller] = $stepCalls
            }
            $TotalSteps = $script:progressHelperTotalSteps[$caller]
        }
        if (-not $TotalSteps) {
            $percentComplete = 0
        } else {
            # Write-Progress refuses a percentage above 100, which a step counter that outruns its total would produce
            $percentComplete = [System.Math]::Min(100, [System.Math]::Max(0, [int](($StepNumber / $TotalSteps) * 100)))
        }
        Write-Progress @splatProgress -PercentComplete $percentComplete
    }
}
