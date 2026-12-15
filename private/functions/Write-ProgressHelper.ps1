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
    # The owner is the first function on the call stack above the helper, which skips the scriptblocks of ForEach-Object
    # and the like. Its InvocationInfo is one object for begin, process and end of an invocation, and another one for
    # the next invocation of the same command.
    $owner = $null
    if ($Owned) {
        for ($frameIndex = 1; $frameIndex -lt $callStack.Count; $frameIndex++) {
            if ($callStack[$frameIndex].InvocationInfo.MyCommand -is [System.Management.Automation.FunctionInfo]) {
                $owner = $callStack[$frameIndex].InvocationInfo
                break
            }
        }
    }
    if ($owner) {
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
            $ownerIsRunning = $false
            foreach ($frame in $callStack) {
                if ([object]::ReferenceEquals($frame.InvocationInfo, $bar.Owner)) {
                    $ownerIsRunning = $true
                    break
                }
            }
            if ($ownerIsRunning) {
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
        for ($barIndex = $endedBars.Count - 1; $barIndex -ge 0; $barIndex--) {
            $splatEndedBar = @{
                Id        = $endedBars[$barIndex].Id
                Activity  = $endedBars[$barIndex].Activity
                Completed = $true
            }
            Write-Progress @splatEndedBar
        }

        if ($Completed) {
            if ($ownBar) {
                # The host keeps a child on the screen when its parent is completed first, so the bars opened after
                # this one, which are its children, are completed before it, the newest first.
                $ownIndex = 0
                while (-not [object]::ReferenceEquals($openBars[$ownIndex], $ownBar)) {
                    $ownIndex++
                }
                for ($barIndex = $openBars.Count - 1; $barIndex -ge $ownIndex; $barIndex--) {
                    $splatOwnedCompletion = @{
                        Id        = $openBars[$barIndex].Id
                        Activity  = $openBars[$barIndex].Activity
                        Completed = $true
                    }
                    Write-Progress @splatOwnedCompletion
                }
                $openBars = @($openBars | Select-Object -First $ownIndex)
            }
        } else {
            if (-not $ownBar) {
                # The Id is chosen once per invocation: the lowest one from 100 on that no open owned bar of this
                # runspace uses, which keeps it apart from the fixed Ids of direct Write-Progress calls. The newest open
                # owned bar is the parent, as it belongs to the innermost command that is still running.
                $usedIds = @($openBars | ForEach-Object { $PSItem.Id })
                $newId = 100
                while ($newId -in $usedIds) {
                    $newId++
                }
                $newParentId = -1
                if ($openBars.Count -gt 0) {
                    $newParentId = $openBars[$openBars.Count - 1].Id
                }
                $ownBar = [PSCustomObject]@{
                    Owner    = $owner
                    Id       = $newId
                    ParentId = $newParentId
                    Activity = $Activity
                }
                $openBars += $ownBar
            }
            $ownBar.Activity = $Activity
            $Id = $ownBar.Id
            $ParentId = $ownBar.ParentId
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
