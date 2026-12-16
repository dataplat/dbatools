function Get-DbaCommandStructureFinding {
    <#
    .SYNOPSIS
        Static checks for the command invariants in CLAUDE.md that the AST can prove.

    .DESCRIPTION
        Used by the "command structure" Describe in dbatools.Tests.ps1, and by its fixtures, which is
        why it lives in its own file. It needs no SQL Server and does not load the module.

        Rule 1: a Stop-Function call that can execute continue needs a local target - a loop or a
        switch in the same function or scriptblock, carrying the label when -ContinueLabel is used.
        Stop-Function continues with -Continue (default mode) and with -SilentlyContinue (under
        EnableException), so either switch requires the target. The search for the target stops at a
        function or scriptblock boundary: a loop around a helper definition or a callback is not proof,
        because the continue then binds to whatever loop is running when it executes. A plain continue
        or break is held to the same rule, with a trap as a further target, because without a target
        of its own PowerShell looks for one up the call stack: it skips an item of a loop of the caller,
        or ends the whole calling script when there is none.

        Rule 3: when begin can set the command's interrupt flag, process starts with
        if (Test-FunctionInterrupt) { return }. Stop-Function sets the flag in its caller's scope
        whenever it does not continue, which in the default mode means every call without -Continue,
        -SilentlyContinue alone included. A call counts when it runs in the command's own scope:
        directly in begin, or in a scriptblock that is dot-sourced or handed to ForEach-Object,
        Where-Object, .ForEach() or .Where(). A helper function, & { }, Invoke-Command and .Invoke()
        run in a new scope, so the flag they set never reaches Test-FunctionInterrupt. Any other way to
        run a scriptblock is reported for review, not assumed safe. A call with -Continue counts too
        when a try with a catch, or a trap, in begin encloses it and EnableException is not $false:
        Stop-Function then sets the flag and throws, and begin goes on after the catch. The guard counts
        only in the exact shape if (Test-FunctionInterrupt) { return }, without arguments or
        redirections.

        A switch whose value cannot be read statically (-Continue:$variable, a splat whose value at the
        call is not certain) counts as set. A splat is resolved only from a single hashtable literal that
        certainly reaches the call and is never changed; see $resolveSplat. Findings are objects with
        Rule, File, Function, Line and Message.

    .PARAMETER Ast
        The parsed file.

    .PARAMETER File
        The name to report the findings under.

    .PARAMETER StopFunctionParameter
        The parameters of Stop-Function: every name and alias as a key, the parameter name as its value.
        A call parameter is resolved the way PowerShell binds it - name, alias, then unique prefix - and
        one that resolves to nothing, or to more than one parameter, is reported, because that call
        fails with a parameter binding error.
    #>
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast,
        [Parameter(Mandatory)]
        [string]$File,
        [Parameter(Mandatory)]
        [hashtable]$StopFunctionParameter
    )

    # A call parameter as the Stop-Function parameter it binds to, or $null.
    $resolveParameter = {
        param($Name)
        if ($StopFunctionParameter.ContainsKey($Name)) { return $StopFunctionParameter[$Name] }
        $candidates = @($StopFunctionParameter.Keys | Where-Object { $PSItem.StartsWith($Name, [System.StringComparison]::OrdinalIgnoreCase) } | ForEach-Object { $StopFunctionParameter[$PSItem] } | Select-Object -Unique)
        if ($candidates.Count -eq 1) { return $candidates[0] }
        return $null
    }

    $sameScopeCommands = @("ForEach-Object", "%", "foreach", "Where-Object", "?", "where")
    $newScopeCommands = @("Invoke-Command", "icm")

    # The innermost function around a node, or $null for top-level code.
    $getFunction = {
        param($Node)
        $parent = $Node.Parent
        while ($parent) {
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return $parent }
            $parent = $parent.Parent
        }
        return $null
    }

    $getFunctionName = {
        param($Node)
        $function = & $getFunction $Node
        if ($function) { return $function.Name }
        return "<script>"
    }

    # How a scriptblock literal is run: "same" (the enclosing scope), "new" (a scope of its own) or
    # "unresolved" (anything the check does not know).
    $getInvocationScope = {
        param($ScriptBlockExpression)
        $parent = $ScriptBlockExpression.Parent
        if ($parent -is [System.Management.Automation.Language.CommandAst]) {
            if ($parent.CommandElements[0] -eq $ScriptBlockExpression) {
                if ($parent.InvocationOperator -eq "Dot") { return "same" }
                if ($parent.InvocationOperator -eq "Ampersand") { return "new" }
                return "unresolved"
            }
            $commandName = $parent.GetCommandName()
            if ($commandName -in $sameScopeCommands) { return "same" }
            if ($commandName -in $newScopeCommands) { return "new" }
            return "unresolved"
        }
        if ($parent -is [System.Management.Automation.Language.CommandParameterAst]) {
            $command = $parent.Parent
            if ($command.GetCommandName() -in $sameScopeCommands) { return "same" }
            if ($command.GetCommandName() -in $newScopeCommands) { return "new" }
            return "unresolved"
        }
        if ($parent -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) {
            $memberName = $parent.Member.Value
            if ($parent.Expression -eq $ScriptBlockExpression -and $memberName -in "Invoke", "InvokeReturnAsIs") { return "new" }
            if ($parent.Arguments -contains $ScriptBlockExpression -and $memberName -in "ForEach", "Where") { return "same" }
        }
        return "unresolved"
    }

    # The value of a hashtable entry or a switch argument: "true", "false" or "unknown".
    $getBooleanState = {
        param($ValueAst)
        $expression = $ValueAst
        if ($expression -is [System.Management.Automation.Language.PipelineAst] -and $expression.PipelineElements.Count -eq 1) {
            $expression = $expression.PipelineElements[0]
        }
        if ($expression -is [System.Management.Automation.Language.CommandExpressionAst]) {
            $expression = $expression.Expression
        }
        if ($expression -is [System.Management.Automation.Language.VariableExpressionAst]) {
            if ($expression.VariablePath.UserPath -eq "true") { return "true" }
            if ($expression.VariablePath.UserPath -eq "false") { return "false" }
        }
        return "unknown"
    }

    # The label text of a -ContinueLabel value, or "unknown".
    $getLabel = {
        param($ValueAst)
        $expression = $ValueAst
        if ($expression -is [System.Management.Automation.Language.PipelineAst] -and $expression.PipelineElements.Count -eq 1) {
            $expression = $expression.PipelineElements[0]
        }
        if ($expression -is [System.Management.Automation.Language.CommandExpressionAst]) {
            $expression = $expression.Expression
        }
        if ($expression -is [System.Management.Automation.Language.StringConstantExpressionAst]) { return $expression.Value }
        return "unknown"
    }

    # A variable name without its scope qualifier, so $script:splat and $splat count as one name.
    $getVariableName = {
        param($VariableAst)
        $VariableAst.VariablePath.UserPath -replace "^(global|local|private|script|using|variable):", ""
    }

    $variableCommands = @("Set-Variable", "sv", "set", "New-Variable", "nv", "Remove-Variable", "rv", "Clear-Variable", "clv", "Get-Variable", "gv", "Invoke-Expression", "iex")

    # Whether Inner lies within the source text of Outer.
    $isWithin = {
        param($Inner, $Outer)
        $Inner.Extent.StartOffset -ge $Outer.Extent.StartOffset -and $Inner.Extent.EndOffset -le $Outer.Extent.EndOffset
    }

    # The hashtable literal a splat of a Stop-Function call is built from, as an object with Hashtable
    # (the HashtableAst, or $null) and Reason (why it cannot be resolved). An unresolved splat counts
    # as setting every switch. The splat is resolved only from the assignment that certainly reaches
    # the call with nothing able to change the value in between:
    # - The definition is the last assignment of the variable before the call in the function, a plain
    #   $name = @{ } at statement level of a block that encloses the call. A scriptblock between the
    #   block and the call must be one whose invocation the check knows.
    # - Every other use of the variable that can change it (an assignment, a key assignment, a method
    #   call, [ref], ++, handing the hashtable to a command or another variable) is a write. Only
    #   splatting it, reading a key and expanding it in a string are reads. No write may lie between
    #   the definition and the end of the call, none in a loop or scriptblock between the block and the
    #   call (the next iteration runs it before the call), and none in a nested function or scriptblock
    #   that does not enclose the definition (it can run between the two).
    # - No variable cmdlet names the variable or a name the check cannot read, no Invoke-Expression,
    #   and the name is no command argument (such as -OutVariable).
    $resolveSplat = {
        param($CommandAst, $SplatName)
        $unresolved = {
            param($Reason)
            [PSCustomObject]@{
                Hashtable = $null
                Reason    = $Reason
            }
        }

        $scopeNode = & $getFunction $CommandAst
        if (-not $scopeNode) { $scopeNode = $Ast }

        $uses = @($scopeNode.FindAll({
                    param($Node)
                    $Node -is [System.Management.Automation.Language.VariableExpressionAst] -and (& $getVariableName $Node) -eq $SplatName
                }, $true))
        $writes = @(foreach ($use in $uses) {
                if ($use.Splatted) { continue }
                $useParent = $use.Parent
                if ($useParent -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) { continue }
                $isRead = $false
                if ($useParent -is [System.Management.Automation.Language.MemberExpressionAst] -and $useParent -isnot [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $useParent.Expression -eq $use) { $isRead = $true }
                if ($useParent -is [System.Management.Automation.Language.IndexExpressionAst] -and $useParent.Target -eq $use) { $isRead = $true }
                if ($isRead -and $useParent.Parent -is [System.Management.Automation.Language.UnaryExpressionAst] -and $useParent.Parent.TokenKind -in "PlusPlus", "MinusMinus", "PostfixPlusPlus", "PostfixMinusMinus") { $isRead = $false }
                if ($isRead) {
                    # A key read on the left of an assignment is a key assignment.
                    $assignment = $useParent.Parent
                    while ($assignment -and $assignment -isnot [System.Management.Automation.Language.AssignmentStatementAst]) { $assignment = $assignment.Parent }
                    if ($assignment -and (& $isWithin $use $assignment.Left)) { $isRead = $false }
                }
                if (-not $isRead) { $use }
            })

        $assignments = @($scopeNode.FindAll({
                    param($Node)
                    if ($Node -isnot [System.Management.Automation.Language.AssignmentStatementAst] -or $Node.Extent.StartOffset -ge $CommandAst.Extent.StartOffset) { return $false }
                    foreach ($write in $writes) {
                        if (& $isWithin $write $Node.Left) { return $true }
                    }
                    return $false
                }, $true) | Sort-Object -Property { $PSItem.Extent.StartOffset })
        if (-not $assignments) {
            return (& $unresolved "splat @$SplatName is not assigned before the call in the same function")
        }

        $definition = $assignments[-1]
        $right = $definition.Right
        $isPlain = $definition.Operator -eq "Equals" -and
        $definition.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
        $definition.Left.VariablePath.UserPath -eq $SplatName
        if (-not $isPlain) {
            return (& $unresolved "splat @$SplatName is changed at line $($definition.Extent.StartLineNumber) before the call")
        }
        if ($right -isnot [System.Management.Automation.Language.CommandExpressionAst] -or $right.Expression -isnot [System.Management.Automation.Language.HashtableAst]) {
            return (& $unresolved "splat @$SplatName is not assigned a hashtable literal at line $($definition.Extent.StartLineNumber), its last assignment before the call")
        }

        # The assignment reaches the call only when it is a statement of a block that encloses the call
        # and comes first. Loops and scriptblocks between the block and the call are collected, because
        # they can run a write after the call and then the call again.
        $definitionBlock = $definition.Parent
        $reaches = $false
        $repeated = @()
        if ($definition.Extent.EndOffset -le $CommandAst.Extent.StartOffset -and ($definitionBlock -is [System.Management.Automation.Language.StatementBlockAst] -or $definitionBlock -is [System.Management.Automation.Language.NamedBlockAst])) {
            $parent = $CommandAst.Parent
            while ($parent) {
                if ($parent -eq $definitionBlock) {
                    $reaches = $true
                    break
                }
                if ($parent -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) {
                    if ((& $getInvocationScope $parent) -eq "unresolved") { break }
                    $repeated += $parent
                }
                if ($parent -is [System.Management.Automation.Language.LoopStatementAst]) { $repeated += $parent }
                $parent = $parent.Parent
            }
        }
        if (-not $reaches) {
            return (& $unresolved "splat @$SplatName is last assigned at line $($definition.Extent.StartLineNumber) in a branch, loop, try or scriptblock the call is not part of, so the assignment is not certain to reach the call")
        }

        $nestedBodies = @($scopeNode.FindAll({
                    param($Node)
                    ($Node -is [System.Management.Automation.Language.FunctionDefinitionAst] -or $Node -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) -and $Node -ne $scopeNode -and -not (& $isWithin $definition $Node)
                }, $true))
        foreach ($write in $writes) {
            if ($write -eq $definition.Left) { continue }
            $between = $write.Extent.StartOffset -ge $definition.Extent.EndOffset -and $write.Extent.StartOffset -lt $CommandAst.Extent.EndOffset
            $inRepeated = @($repeated | Where-Object { & $isWithin $write $PSItem }).Count -gt 0
            $inNested = @($nestedBodies | Where-Object { & $isWithin $write $PSItem }).Count -gt 0
            if ($between -or $inRepeated -or $inNested) {
                return (& $unresolved "splat @$SplatName can be changed at line $($write.Extent.StartLineNumber) after its assignment at line $($definition.Extent.StartLineNumber) and before the call")
            }
        }

        $variableCommandCalls = @($scopeNode.FindAll({
                    param($Node)
                    if ($Node -isnot [System.Management.Automation.Language.CommandAst]) { return $false }
                    $commandName = $Node.GetCommandName()
                    if ($commandName -in "Invoke-Expression", "iex") { return $true }
                    if ($commandName -notin $variableCommands) { return $false }
                    # The name is the argument of -Name, or else the first positional argument.
                    $elements = $Node.CommandElements
                    $nameValue = $null
                    for ($i = 1; $i -lt $elements.Count; $i++) {
                        $element = $elements[$i]
                        if ($element -is [System.Management.Automation.Language.CommandParameterAst]) {
                            if ("Name".StartsWith($element.ParameterName, [System.StringComparison]::OrdinalIgnoreCase)) {
                                $nameValue = $element.Argument
                                if (-not $nameValue -and $i -lt $elements.Count - 1) { $nameValue = $elements[$i + 1] }
                                break
                            }
                            if (-not $element.Argument) { $i++ }
                            continue
                        }
                        $nameValue = $element
                        break
                    }
                    if ($nameValue -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) { return $true }
                    return ($nameValue.Value -eq $SplatName)
                }, $true))
        if ($variableCommandCalls) {
            return (& $unresolved "splat @$SplatName can be changed by $($variableCommandCalls[0].GetCommandName()) at line $($variableCommandCalls[0].Extent.StartLineNumber)")
        }

        # The name as a command argument, such as -OutVariable splatStop, can write the variable too.
        $nameArguments = @($scopeNode.FindAll({
                    param($Node)
                    $Node -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $Node.Value -eq $SplatName -and ($Node.Parent -is [System.Management.Automation.Language.CommandAst] -or $Node.Parent -is [System.Management.Automation.Language.CommandParameterAst])
                }, $true))
        if ($nameArguments) {
            return (& $unresolved "splat @$SplatName is named as a command argument at line $($nameArguments[0].Extent.StartLineNumber), which can write it")
        }

        [PSCustomObject]@{
            Hashtable = $right.Expression
            Reason    = $null
        }
    }

    # The arguments of a Stop-Function call as a hashtable of parameter name to "true", "false",
    # "unknown" or, for -ContinueLabel, the label text. Missing keys are parameters not passed.
    $getStopFunctionArguments = {
        param($CommandAst)
        $arguments = New-Object -TypeName System.Collections.Hashtable
        $problems = @()
        $elements = $CommandAst.CommandElements
        for ($i = 1; $i -lt $elements.Count; $i++) {
            $element = $elements[$i]
            if ($element -is [System.Management.Automation.Language.VariableExpressionAst] -and $element.Splatted) {
                $splatName = & $getVariableName $element
                $resolvedSplat = & $resolveSplat $CommandAst $splatName
                if (-not $resolvedSplat.Hashtable) {
                    $problems += $resolvedSplat.Reason
                    foreach ($name in "Continue", "SilentlyContinue", "ContinueLabel", "EnableException") { $arguments[$name] = "unknown" }
                    continue
                }
                foreach ($pair in $resolvedSplat.Hashtable.KeyValuePairs) {
                    $key = & $resolveParameter $pair.Item1.Value
                    if (-not $key) {
                        $problems += "splat @$splatName has the key $($pair.Item1.Extent.Text), which binds to no Stop-Function parameter"
                        continue
                    }
                    if ($key -eq "ContinueLabel") {
                        $arguments[$key] = & $getLabel $pair.Item2
                    } else {
                        $arguments[$key] = & $getBooleanState $pair.Item2
                    }
                }
                continue
            }
            if ($element -isnot [System.Management.Automation.Language.CommandParameterAst]) { continue }
            $name = & $resolveParameter $element.ParameterName
            if (-not $name) {
                $problems += "parameter -$($element.ParameterName) binds to no Stop-Function parameter, so the call fails"
                foreach ($switchName in "Continue", "SilentlyContinue") { $arguments[$switchName] = "unknown" }
                continue
            }
            if ($name -in "Continue", "SilentlyContinue") {
                if ($element.Argument) {
                    $arguments[$name] = & $getBooleanState $element.Argument
                } else {
                    $arguments[$name] = "true"
                }
            } elseif ($name -eq "ContinueLabel") {
                $labelValue = $element.Argument
                if (-not $labelValue -and $i -lt $elements.Count - 1) {
                    $i++
                    $labelValue = $elements[$i]
                }
                $arguments[$name] = & $getLabel $labelValue
            } elseif ($name -eq "EnableException") {
                # A [bool], so the value is the colon argument or the next element.
                $enableValue = $element.Argument
                if (-not $enableValue -and $i -lt $elements.Count - 1 -and $elements[$i + 1] -isnot [System.Management.Automation.Language.CommandParameterAst]) {
                    $i++
                    $enableValue = $elements[$i]
                }
                if ($enableValue) {
                    $arguments[$name] = & $getBooleanState $enableValue
                } else {
                    $arguments[$name] = "unknown"
                }
            } elseif (-not $element.Argument -and $name -ne "OverrideExceptionMessage" -and $i -lt $elements.Count - 1 -and $elements[$i + 1] -isnot [System.Management.Automation.Language.CommandParameterAst]) {
                # Every other parameter takes the next element as its value.
                $i++
            }
        }
        [PSCustomObject]@{
            Arguments = $arguments
            Problems  = $problems
        }
    }

    $newFinding = {
        param($Rule, $Node, $Message)
        [PSCustomObject]@{
            Rule     = $Rule
            File     = $File
            Function = & $getFunctionName $Node
            Line     = $Node.Extent.StartLineNumber
            Message  = $Message
        }
    }

    $stopCalls = @($Ast.FindAll({
                param($Node)
                $Node -is [System.Management.Automation.Language.CommandAst] -and $Node.GetCommandName() -eq "Stop-Function"
            }, $true))

    $callInfo = New-Object -TypeName System.Collections.Hashtable
    foreach ($call in $stopCalls) {
        $parsed = & $getStopFunctionArguments $call
        $callInfo[$call] = $parsed.Arguments
        foreach ($problem in $parsed.Problems) {
            & $newFinding "Arguments" $call "Stop-Function cannot be checked: $problem"
        }
    }

    #region Rule 1
    foreach ($call in $stopCalls) {
        $arguments = $callInfo[$call]
        $mayContinue = $arguments["Continue"] -in "true", "unknown" -or $arguments["SilentlyContinue"] -in "true", "unknown"
        if (-not $mayContinue) { continue }

        $label = $arguments["ContinueLabel"]
        if ($label -eq "unknown") {
            & $newFinding "1" $call "Stop-Function can continue, and its -ContinueLabel target cannot be read statically"
            continue
        }

        $hasTarget = $false
        $parent = $call.Parent
        while ($parent) {
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst] -or $parent -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) { break }
            if ($parent -is [System.Management.Automation.Language.LoopStatementAst] -or $parent -is [System.Management.Automation.Language.SwitchStatementAst]) {
                if (-not $label -or $parent.Label -eq $label) {
                    $hasTarget = $true
                    break
                }
            }
            $parent = $parent.Parent
        }
        if ($hasTarget) { continue }

        if ($label) {
            $message = "Stop-Function can continue, and no loop or switch labeled :$label encloses it in the same function or scriptblock"
        } else {
            $message = "Stop-Function can continue, and no loop or switch encloses it in the same function or scriptblock"
        }
        & $newFinding "1" $call $message
    }

    # A plain continue or break needs the same local target (#10806). A trap is a target as well: there
    # continue resumes after the statement that failed and break ends the scope, both without leaving it.
    $jumps = @($Ast.FindAll({
                param($Node)
                $Node -is [System.Management.Automation.Language.ContinueStatementAst] -or $Node -is [System.Management.Automation.Language.BreakStatementAst]
            }, $true))
    foreach ($jump in $jumps) {
        if ($jump -is [System.Management.Automation.Language.ContinueStatementAst]) {
            $keyword = "continue"
        } else {
            $keyword = "break"
        }

        $label = $null
        if ($jump.Label) {
            $label = & $getLabel $jump.Label
        }
        if ($label -eq "unknown") {
            & $newFinding "1" $jump "$keyword names a label that cannot be read statically, so its target cannot be checked"
            continue
        }

        $hasTarget = $false
        $parent = $jump.Parent
        while ($parent) {
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst] -or $parent -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) { break }
            if ($parent -is [System.Management.Automation.Language.LoopStatementAst] -or $parent -is [System.Management.Automation.Language.SwitchStatementAst]) {
                if (-not $label -or $parent.Label -eq $label) {
                    $hasTarget = $true
                    break
                }
            }
            if ($parent -is [System.Management.Automation.Language.TrapStatementAst] -and -not $label) {
                $hasTarget = $true
                break
            }
            $parent = $parent.Parent
        }
        if ($hasTarget) { continue }

        if ($label) {
            $message = "$keyword names :$label, and no loop or switch with that label encloses it in the same function or scriptblock"
        } else {
            $message = "$keyword has no loop, switch or trap around it in the same function or scriptblock"
        }
        & $newFinding "1" $jump $message
    }
    #endregion Rule 1

    #region Rule 3
    $isGuard = {
        param($Statement)
        if ($Statement -isnot [System.Management.Automation.Language.IfStatementAst]) { return $false }
        if ($Statement.Clauses.Count -ne 1 -or $Statement.ElseClause) { return $false }
        $condition = $Statement.Clauses[0].Item1
        $body = $Statement.Clauses[0].Item2
        if ($condition -isnot [System.Management.Automation.Language.PipelineAst] -or $condition.PipelineElements.Count -ne 1) { return $false }
        $conditionCommand = $condition.PipelineElements[0]
        if ($conditionCommand -isnot [System.Management.Automation.Language.CommandAst] -or $conditionCommand.GetCommandName() -ne "Test-FunctionInterrupt") { return $false }
        # Only the bare call returns its result to the condition: a redirection such as > $null discards
        # the $true, and an argument fails the call, so both leave the condition false.
        if ($conditionCommand.CommandElements.Count -ne 1 -or $conditionCommand.Redirections.Count -ne 0 -or $conditionCommand.InvocationOperator -ne "Unknown") { return $false }
        if ($condition.PSObject.Properties["Background"] -and $condition.Background) { return $false }
        if ($body.Statements.Count -ne 1) { return $false }
        $returnStatement = $body.Statements[0]
        return ($returnStatement -is [System.Management.Automation.Language.ReturnStatementAst] -and -not $returnStatement.Pipeline)
    }

    $functions = @($Ast.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true))
    foreach ($function in $functions) {
        $beginBlock = $function.Body.BeginBlock
        if (-not $beginBlock) { continue }

        $flagCalls = @()
        foreach ($call in $stopCalls) {
            # -Continue sets the flag only on its throwing path: under EnableException, without
            # -SilentlyContinue, Stop-Function sets the flag and throws. That matters only when begin
            # can catch the exception and go on, so such a call counts when a try with a catch, or a
            # trap, in begin encloses it. EnableException counts as possible unless it is $false,
            # because Stop-Function takes the value of the caller when it is not passed.
            $arguments = $callInfo[$call]
            $continueOnly = $arguments["Continue"] -eq "true"
            if ($continueOnly -and ($arguments["SilentlyContinue"] -eq "true" -or $arguments["EnableException"] -eq "false")) { continue }

            # Walk up to the begin block and decide in which scope the call runs. A nested function
            # on the way means a scope of its own; a scriptblock depends on how it is run.
            $scope = "same"
            $insideBegin = $false
            $canResume = $false
            $parent = $call.Parent
            while ($parent) {
                if ($parent -eq $beginBlock) {
                    $insideBegin = $true
                    if ($parent.Traps) { $canResume = $true }
                    break
                }
                if ($parent -is [System.Management.Automation.Language.TryStatementAst] -and $parent.CatchClauses.Count -gt 0 -and $call.Extent.StartOffset -ge $parent.Body.Extent.StartOffset -and $call.Extent.EndOffset -le $parent.Body.Extent.EndOffset) {
                    $canResume = $true
                }
                if ($parent -is [System.Management.Automation.Language.StatementBlockAst] -and $parent.Traps) { $canResume = $true }
                if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) { break }
                if ($parent -is [System.Management.Automation.Language.ScriptBlockExpressionAst] -and $scope -eq "same") {
                    $scope = & $getInvocationScope $parent
                }
                $parent = $parent.Parent
            }
            if (-not $insideBegin -or $scope -eq "new") { continue }
            if ($continueOnly -and -not $canResume) { continue }

            if ($scope -eq "unresolved") {
                & $newFinding "3" $call "Stop-Function in begin runs in a scriptblock whose scope the check cannot determine; review whether it can set the interrupt flag of $($function.Name)"
                continue
            }
            $flagCalls += $call
        }
        if (-not $flagCalls) { continue }

        $flagLine = $flagCalls[0].Extent.StartLineNumber
        $processBlock = $function.Body.ProcessBlock
        if (-not $processBlock) {
            & $newFinding "3" $flagCalls[0] "begin of $($function.Name) can set the interrupt flag (line $flagLine), and there is no process block to guard"
            continue
        }

        $statements = $processBlock.Statements
        if ($statements.Count -gt 0 -and (& $isGuard $statements[0])) { continue }

        $laterGuard = @($statements | Where-Object { & $isGuard $PSItem })
        if ($laterGuard) {
            $message = "begin of $($function.Name) can set the interrupt flag (line $flagLine), and the process guard is not the first statement (line $($laterGuard[0].Extent.StartLineNumber))"
        } else {
            $message = "begin of $($function.Name) can set the interrupt flag (line $flagLine), and process does not start with if (Test-FunctionInterrupt) { return }"
        }
        & $newFinding "3" $processBlock $message
    }
    #endregion Rule 3
}

function Get-DbaStopFunctionParameterMap {
    <#
    .SYNOPSIS
        Every parameter name and alias of Stop-Function, mapped to the parameter name, read from its
        source so the checks follow the function when it changes.
    #>
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $stopFunctionAst = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
    $definition = $stopFunctionAst.Find({ param($Node) $Node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -eq "Stop-Function" }, $true)
    # Parameter names are case-insensitive; a Hashtable from New-Object is not, unlike @{ }.
    $map = New-Object -TypeName System.Collections.Hashtable -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($parameter in $definition.Body.ParamBlock.Parameters) {
        $parameterName = $parameter.Name.VariablePath.UserPath
        $map[$parameterName] = $parameterName
        foreach ($attribute in ($parameter.Attributes | Where-Object { $PSItem.TypeName.Name -eq "Alias" })) {
            foreach ($alias in $attribute.PositionalArguments) {
                $map[$alias.Value] = $parameterName
            }
        }
    }
    $map
}

function Get-DbaBareQueryFinding {
    <#
    .SYNOPSIS
        Finds the Query() calls whose value goes to the output of their function.

    .DESCRIPTION
        Used by the "command structure" Describe in dbatools.Tests.ps1, and by its fixtures.

        The Query() script methods of the SMO Server and Database objects (xml\dbatools.Types.ps1xml)
        return the first table of the result, which is $null for a batch without a result set. A call
        whose value nothing takes writes that $null into the output of the command (#10794).

        The check follows the value of every .Query(...) call up the tree, the way PowerShell passes it
        on. It goes on through statement blocks, subexpressions, parentheses, array literals, the
        bodies of if, switch, loop, try, catch, finally and trap, and the last command of a pipeline.
        It is taken when it is assigned, cast, redirected to a file or $null, piped on to a further
        command, returned or thrown, used as an argument, an operand or the object of a member, or used
        as the condition of an if, a loop or a switch. A scriptblock passes its output on to what runs
        it - a command or a method it is an argument of, & or . - so a call in the scriptblock of
        ForEach-Object is followed further, while one in a scriptblock that is assigned counts as
        taken. A call whose value reaches its function is a finding; findings are objects with Rule,
        File, Function, Line and Message.

    .PARAMETER Ast
        The parsed file.

    .PARAMETER File
        The name to report the findings under.
    #>
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast,
        [Parameter(Mandatory)]
        [string]$File
    )

    # $true when the parent passes the value of the child on, $false when it takes it.
    $passesOn = {
        param($Parent, $Child)
        if ($Parent -is [System.Management.Automation.Language.CommandBaseAst]) {
            $toFile = $Parent.Redirections | Where-Object { $PSItem -is [System.Management.Automation.Language.FileRedirectionAst] -and $PSItem.FromStream -in "Output", "All" }
            if ($toFile) { return $false }
            if ($Parent -is [System.Management.Automation.Language.CommandExpressionAst]) { return $true }
            # A command passes on the output of a scriptblock it runs, never the value of an argument.
            return ($Child -is [System.Management.Automation.Language.ScriptBlockExpressionAst] -or $Child -is [System.Management.Automation.Language.CommandParameterAst])
        }
        if ($Parent -is [System.Management.Automation.Language.CommandParameterAst] -or $Parent -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) {
            return ($Child -is [System.Management.Automation.Language.ScriptBlockExpressionAst])
        }
        if ($Parent -is [System.Management.Automation.Language.PipelineAst]) {
            return ($Parent.PipelineElements[$Parent.PipelineElements.Count - 1] -eq $Child)
        }
        if ($Parent -is [System.Management.Automation.Language.IfStatementAst]) {
            foreach ($clause in $Parent.Clauses) {
                if ($clause.Item1 -eq $Child) { return $false }
            }
            return $true
        }
        if ($Parent -is [System.Management.Automation.Language.SwitchStatementAst]) {
            if ($Parent.Condition -eq $Child) { return $false }
            foreach ($clause in $Parent.Clauses) {
                if ($clause.Item1 -eq $Child) { return $false }
            }
            return $true
        }
        if ($Parent -is [System.Management.Automation.Language.LoopStatementAst]) {
            return ($Parent.Body -eq $Child)
        }
        $passingTypes = @(
            [System.Management.Automation.Language.ScriptBlockExpressionAst],
            [System.Management.Automation.Language.ScriptBlockAst],
            [System.Management.Automation.Language.NamedBlockAst],
            [System.Management.Automation.Language.StatementBlockAst],
            [System.Management.Automation.Language.SubExpressionAst],
            [System.Management.Automation.Language.ArrayExpressionAst],
            [System.Management.Automation.Language.ParenExpressionAst],
            [System.Management.Automation.Language.ArrayLiteralAst],
            [System.Management.Automation.Language.TryStatementAst],
            [System.Management.Automation.Language.CatchClauseAst],
            [System.Management.Automation.Language.TrapStatementAst]
        )
        foreach ($passingType in $passingTypes) {
            if ($Parent -is $passingType) { return $true }
        }
        return $false
    }

    $calls = $Ast.FindAll({
            param($Node)
            $Node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
            $Node.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
            $Node.Member.Value -eq "Query"
        }, $true)

    foreach ($call in $calls) {
        $child = $call
        $parent = $call.Parent
        while ($parent -and $parent -isnot [System.Management.Automation.Language.FunctionDefinitionAst] -and (& $passesOn $parent $child)) {
            $child = $parent
            $parent = $parent.Parent
        }
        if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
            $functionName = $parent.Name
        } elseif (-not $parent) {
            $functionName = "<script>"
        } else {
            continue
        }
        [PSCustomObject]@{
            Rule     = "Query"
            File     = $File
            Function = $functionName
            Line     = $call.Extent.StartLineNumber
            Message  = "the value of Query() goes to the output, and it is `$null for a batch without a result set"
        }
    }
}

function Get-DbaProgressCompletionFinding {
    <#
    .SYNOPSIS
        Finds the progress bars that the block drawing them does not complete in a finally.

    .DESCRIPTION
        Used by the "command structure" Describe in dbatools.Tests.ps1, and by its fixtures.

        A bar stays on the screen of the user until a completed record with its Id arrives (#10548). A
        throw, a stopped pipeline (Ctrl+C) and Select-Object -First skip a completion on the success
        path, and a bar drawn in begin is never completed when process does not run, because the
        pipeline is empty. So every bar that a function draws with Write-Progress or
        Write-ProgressHelper has to be completed by the finally of a try that encloses the drawing call,
        or of the try that is the very next statement after it - the shape draw; try { } finally { }.
        A call in a scriptblock, such as the row handler of a bulk copy, runs at a time the check cannot
        place, so for it a completion in any finally of the same named block - begin, process or end -
        of the function counts. A call in a nested function counts for the nested function.

        The host knows a bar by its Id, not by its text, so the check matches Ids, compared as written
        without blanks and case. The Id of a call is the argument of -Id, by name or by position, or 0
        without one, which is the default of both commands. A splat carries every Id that its function
        puts into the hashtable, with a literal or with an assignment to the Id key, and 0 when there is
        none; each of them has to be completed. Only a bare -Completed, in any abbreviation, or
        -Completed:$true completes a bar; a call with any other value of it, or with Completed in a
        splat, counts as drawing one. Findings are objects with Rule, File, Function, Line and Message.

    .PARAMETER Ast
        The parsed file.

    .PARAMETER File
        The name to report the findings under.
    #>
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast,
        [Parameter(Mandatory)]
        [string]$File
    )

    # The innermost function around a node, or $null for top-level code.
    $getFunction = {
        param($Node)
        $parent = $Node.Parent
        while ($parent) {
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return $parent }
            $parent = $parent.Parent
        }
        return $null
    }

    # The Ids that a function puts into the hashtable of a splat: from a literal assigned to the
    # variable, and from an assignment to its Id key by index or by member.
    $splatIdCache = @{ }
    $getSplatId = {
        param($Function, $VariableName)
        $cacheKey = "$($Function.Extent.StartOffset):$VariableName"
        if ($splatIdCache.ContainsKey($cacheKey)) { return $splatIdCache[$cacheKey] }
        $isVariable = {
            param($Node)
            $Node -is [System.Management.Automation.Language.VariableExpressionAst] -and $Node.VariablePath.UserPath -eq $VariableName
        }
        $isIdKey = {
            param($Node)
            $Node -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $Node.Value -eq "Id"
        }
        $assignments = $Function.Body.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)
        $ids = @(foreach ($assignment in $assignments) {
                if ((& $getFunction $assignment) -ne $Function) { continue }
                $left = $assignment.Left
                if (& $isVariable $left) {
                    if ($assignment.Right -isnot [System.Management.Automation.Language.CommandExpressionAst]) { continue }
                    $hashtable = $assignment.Right.Expression
                    if ($hashtable -is [System.Management.Automation.Language.ConvertExpressionAst]) { $hashtable = $hashtable.Child }
                    if ($hashtable -isnot [System.Management.Automation.Language.HashtableAst]) { continue }
                    foreach ($pair in $hashtable.KeyValuePairs) {
                        if (& $isIdKey $pair.Item1) { $pair.Item2.Extent.Text }
                    }
                } elseif ($left -is [System.Management.Automation.Language.IndexExpressionAst] -and (& $isVariable $left.Target) -and (& $isIdKey $left.Index)) {
                    $assignment.Right.Extent.Text
                } elseif ($left -is [System.Management.Automation.Language.MemberExpressionAst] -and (& $isVariable $left.Expression) -and (& $isIdKey $left.Member)) {
                    $assignment.Right.Extent.Text
                }
            })
        $splatIdCache[$cacheKey] = $ids
        return $ids
    }

    $calls = @($Ast.FindAll({
                param($Node)
                $Node -is [System.Management.Automation.Language.CommandAst] -and $Node.GetCommandName() -in "Write-Progress", "Write-ProgressHelper"
            }, $true))

    # The switches of both commands, which take no value, and the position of -Id: Write-Progress
    # declares Activity, Status and Id at the positions 0 to 2, Write-ProgressHelper declares no
    # positions, so all its parameters except the switches are positional in the order of its param
    # block, which puts Id at 4.
    $progressSwitches = @("Completed", "ExcludePercent", "NoProgress")
    $idPosition = @{
        "Write-Progress"       = 2
        "Write-ProgressHelper" = 4
    }

    $sites = foreach ($call in $calls) {
        # Up to the function: the outermost named block on the way is the one of the function, not one
        # of a scriptblock inside it.
        $function = $null
        $block = $null
        $inFinally = $false
        $inScriptBlock = $false
        $child = $call
        $parent = $call.Parent
        while ($parent) {
            if ($parent -is [System.Management.Automation.Language.TryStatementAst] -and $parent.Finally -eq $child) { $inFinally = $true }
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
                $function = $parent
                break
            }
            if ($parent -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) { $inScriptBlock = $true }
            if ($parent -is [System.Management.Automation.Language.NamedBlockAst]) { $block = $parent }
            $child = $parent
            $parent = $parent.Parent
        }
        if (-not $function) { continue }

        $isCompletion = $false
        $idText = $null
        $splatNames = @()
        $positionalArguments = @()
        $elements = $call.CommandElements
        for ($i = 1; $i -lt $elements.Count; $i++) {
            $element = $elements[$i]
            if ($element -is [System.Management.Automation.Language.CommandParameterAst]) {
                $parameterName = $element.ParameterName
                $isSwitch = @($progressSwitches | Where-Object { $PSItem.StartsWith($parameterName, [System.StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
                $hasValueElement = -not $isSwitch -and -not $element.Argument -and $i + 1 -lt $elements.Count -and $elements[$i + 1] -isnot [System.Management.Automation.Language.CommandParameterAst]
                if ("Completed".StartsWith($parameterName, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $isCompletion = -not $element.Argument -or $element.Argument.Extent.Text -eq "`$true"
                } elseif ("Id".StartsWith($parameterName, [System.StringComparison]::OrdinalIgnoreCase)) {
                    if ($element.Argument) {
                        $idText = $element.Argument.Extent.Text
                    } elseif ($hasValueElement) {
                        $idText = $elements[$i + 1].Extent.Text
                    }
                }
                # The next element is the value of this parameter, not a positional argument
                if ($hasValueElement) { $i++ }
            } elseif ($element -is [System.Management.Automation.Language.VariableExpressionAst] -and $element.Splatted) {
                $splatNames += $element.VariablePath.UserPath
            } else {
                $positionalArguments += $element
            }
        }
        if ($null -eq $idText -and $positionalArguments.Count -gt $idPosition[$call.GetCommandName()]) {
            $idText = $positionalArguments[$idPosition[$call.GetCommandName()]].Extent.Text
        }

        if ($null -ne $idText) {
            $ids = @($idText)
        } else {
            $ids = @(foreach ($splatName in $splatNames) { & $getSplatId $function $splatName })
            if (-not $ids) { $ids = @("0") }
        }
        [PSCustomObject]@{
            Call          = $call
            Function      = $function
            Block         = $block
            InFinally     = $inFinally
            InScriptBlock = $inScriptBlock
            IsCompletion  = $isCompletion
            Ids           = @($ids | ForEach-Object { ($PSItem -replace "\s", "").ToLowerInvariant() } | Select-Object -Unique)
        }
    }

    $completions = @($sites | Where-Object IsCompletion)

    # $true when the finally of the try completes every Id, by calls of the function itself.
    $finallyCompletes = {
        param($Try, $Function, $Ids)
        $finallyExtent = $Try.Finally.Extent
        $completedIds = @($completions | Where-Object { $PSItem.Function -eq $Function -and $PSItem.Call.Extent.StartOffset -ge $finallyExtent.StartOffset -and $PSItem.Call.Extent.EndOffset -le $finallyExtent.EndOffset } | ForEach-Object { $PSItem.Ids })
        return (@($Ids | Where-Object { $PSItem -notin $completedIds }).Count -eq 0)
    }

    foreach ($site in ($sites | Where-Object { -not $PSItem.IsCompletion })) {
        # A try around the call, up to the function. Its own finally does not count for a call in it.
        $covered = $false
        $child = $site.Call
        $parent = $site.Call.Parent
        while ($parent -and $parent -ne $site.Function) {
            if ($parent -is [System.Management.Automation.Language.TryStatementAst] -and $parent.Finally -and $parent.Finally -ne $child -and (& $finallyCompletes $parent $site.Function $site.Ids)) {
                $covered = $true
                break
            }
            $child = $parent
            $parent = $parent.Parent
        }
        if ($covered) { continue }

        # The try that is the very next statement after the one of the call.
        $statement = $site.Call
        while ($statement.Parent -and $statement.Parent -isnot [System.Management.Automation.Language.StatementBlockAst] -and $statement.Parent -isnot [System.Management.Automation.Language.NamedBlockAst]) {
            $statement = $statement.Parent
        }
        if ($statement.Parent) {
            $siblings = @($statement.Parent.Statements)
            $index = [array]::IndexOf($siblings, $statement)
            if ($index -ge 0 -and $index + 1 -lt $siblings.Count) {
                $nextStatement = $siblings[$index + 1]
                if ($nextStatement -is [System.Management.Automation.Language.TryStatementAst] -and $nextStatement.Finally -and (& $finallyCompletes $nextStatement $site.Function $site.Ids)) { continue }
            }
        }

        # A call in a scriptblock: any finally of the same block of the function.
        if ($site.InScriptBlock) {
            $blockIds = @($completions | Where-Object { $PSItem.InFinally -and $PSItem.Function -eq $site.Function -and $PSItem.Block -eq $site.Block } | ForEach-Object { $PSItem.Ids })
            if (@($site.Ids | Where-Object { $PSItem -notin $blockIds }).Count -eq 0) { continue }
        }

        $blockName = "$($site.Block.BlockKind)".ToLowerInvariant()
        [PSCustomObject]@{
            Rule     = "Progress"
            File     = $File
            Function = $site.Function.Name
            Line     = $site.Call.Extent.StartLineNumber
            Message  = "$($site.Call.GetCommandName()) draws the bar with Id $($site.Ids -join " and ") in $blockName, and no finally of a try around it or right after it completes it"
        }
    }
}
