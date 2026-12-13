function ConvertTo-LocalDbTarget {
    # Turns the -Name values and the piped objects of Start-, Stop- and Remove-DbaLocalDbInstance
    # into targets. A piped report keeps the computer it was read on and the owner it names, so
    # that a report of another computer or of another Windows user is never applied to the
    # instance of the current user that happens to have the same name.
    param (
        [string[]]$Name,
        [object[]]$InputObject
    )

    foreach ($item in $Name) {
        [PSCustomObject]@{
            Name           = $item
            ReportOwner    = $null
            ReportOwnerSid = $null
            ReportComputer = $null
        }
    }

    foreach ($item in $InputObject) {
        if ($null -eq $item) {
            continue
        }
        if ($item -is [string]) {
            [PSCustomObject]@{
                Name           = $item
                ReportOwner    = $null
                ReportOwnerSid = $null
                ReportComputer = $null
            }
            continue
        }

        # Reports of Get-DbaLocalDbInstance carry MachineName; the output of
        # Remove-DbaLocalDbInstance carries the computer in ComputerName. The ComputerName of a
        # report is the (localdb) prefix, not a computer.
        $properties = $item.PSObject.Properties
        $reportComputer = $null
        if ($properties["MachineName"] -and $properties["MachineName"].Value) {
            $reportComputer = "$($properties["MachineName"].Value)"
        } elseif ($properties["ComputerName"] -and $properties["ComputerName"].Value -and "$($properties["ComputerName"].Value)" -ne "(localdb)") {
            $reportComputer = "$($properties["ComputerName"].Value)"
        }
        $reportOwner = $null
        if ($properties["Owner"] -and $properties["Owner"].Value) {
            $reportOwner = "$($properties["Owner"].Value)"
        }
        # The SID identifies the account even when an account with the same name was created again.
        $reportOwnerSid = $null
        if ($properties["OwnerSid"] -and $properties["OwnerSid"].Value) {
            $reportOwnerSid = "$($properties["OwnerSid"].Value)"
        }
        $itemName = $null
        if ($properties["Name"] -and $properties["Name"].Value) {
            $itemName = "$($properties["Name"].Value)"
        }

        [PSCustomObject]@{
            Name           = $itemName
            ReportOwner    = $reportOwner
            ReportOwnerSid = $reportOwnerSid
            ReportComputer = $reportComputer
        }
    }
}
