Register-DbatoolsConfigValidation -Name "daclocation" -ScriptBlock {
    param (
        $Value
    )

    $Result = New-Object PSObject -Property @{
        Success = $True
        Value   = $null
        Message = ""
    }

    # Where the commands that decrypt passwords open the dedicated admin connection: Remote from the machine that runs
    # dbatools, Local on the host of the instance. The value is returned in this spelling whatever case was passed in.
    $location = "Remote", "Local" | Where-Object { $PSItem -eq "$Value" }
    if (-not $location) {
        $Result.Message = "Not a location of the dedicated admin connection, use Remote or Local: $Value"
        $Result.Success = $False
        return $Result
    }

    $Result.Value = $location

    return $Result
}
