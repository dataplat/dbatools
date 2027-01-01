function Test-Bound {
    <#
    .SYNOPSIS
        Tests which parameters PowerShell bound in the calling function.

    .DESCRIPTION
        Counts the requested names in the caller's $PSBoundParameters dictionary. A key counts even
        when its value is $null, $false, 0, an empty string or an empty array.

        A default in a parameter declaration does not bind the parameter. A default supplied through
        $PSDefaultParameterValues does. Check pipeline parameters in process, after binding for each item.

        Use Test-Bound to distinguish an omitted setting from an explicit value. Check the value itself
        before allowing an action. For an optional filter, also check that it contains a usable name
        before passing it to a command that treats an empty filter as a request for all objects.

    .PARAMETER ParameterName
        Parameter names to check. Use the declared names even when the caller used aliases.
        By default, returns true if at least one of the names was bound.

    .PARAMETER Not
        Reverses the result of the count check. With the default limits, returns true if none were bound.
        With And, returns true if at least one was not bound.

    .PARAMETER And
        Requires all named parameters to be bound. Overrides Min.

    .PARAMETER Min
        Minimum number of named parameters that must be bound. Defaults to 1.

    .PARAMETER Max
        Maximum number of named parameters that may be bound. Defaults to the number of names supplied.

    .PARAMETER BoundParameters
        Dictionary to check. Defaults to the calling function's $PSBoundParameters.

    .EXAMPLE
        if (Test-Bound ReadOnly) {
            $fgToModify.ReadOnly = $ReadOnly
        }

        Leaves the setting alone when ReadOnly is omitted. Passing -ReadOnly:$false makes the filegroup writable.

    .EXAMPLE
        if ((Test-Bound Database) -and -not ($Database | Where-Object { $PSItem })) {
            Stop-Function -Message "The Database filter contains no names."
            return
        }

        Stops when an optional string array was bound but contains no nonempty names.
        Test-Bound Database alone returns true even for -Database $null.

    .EXAMPLE
        Test-Bound -Not 'Login', 'Spid', 'ExcludeSpid', 'Host', 'Program', 'Database'

        Returns whether none of the parameters above were specified.

    .EXAMPLE
        Test-Bound -And 'Login', 'Spid', 'ExcludeSpid', 'Host', 'Program', 'Database'

        Returns true only if all six parameters were bound.

    .EXAMPLE
        Test-Bound -ParameterName 'MinimumBuild', 'MaxBehind', 'Latest' -Max 1

        Tests for mutually exclusive but necessary parameters.

    .EXAMPLE
        Test-Bound -ParameterName 'Database', 'AllDatabases', 'ExcludeDatabase' -Min 0 -Max 1

        Tests for mutually exclusive but optional parameters.
    #>
    # Do not be tempted to use [CmdletBinding()] here, this will subtly change the way this function's parameters are bound, and break it.
    param (
        [string[]]
        $ParameterName,

        [Alias('Reverse')]
        [switch]
        $Not,

        [switch]
        $And,

        [int]
        $Min = 1,
        [int]
        $Max = $ParameterName.Length,

        [object]
        $BoundParameters = $($ExecutionContext.SessionState.PSVariable.Get('psboundparameters').Value)
    )

    if (-not $ParameterName) { return $false }
    if (-not $BoundParameters) { return $false }

    if ($And) {
        $Min = $ParameterName.Length
    }

    $usedParameters = 0
    foreach ($name in $ParameterName) {
        if ($BoundParameters.ContainsKey($name)) {
            $usedParameters++
        }
    }

    if ($usedParameters -ge $Min -and $usedParameters -le $Max) {
        $test = $true
    } else {
        $test = $false
    }

    return ((-not $Not) -eq $test)
}