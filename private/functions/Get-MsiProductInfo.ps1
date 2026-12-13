function Get-MsiProductInfo {
    # Reads ProductName and ProductVersion from the Property table of a Windows Installer
    # package without installing it. The Windows Installer automation object has no type
    # library that PowerShell can adapt, so its members are called through InvokeMember.
    param (
        [Parameter(Mandatory)]
        [string]$Path
    )

    $installer = $null
    $database = $null
    # Every view and record is released in finally, together with the database and installer.
    $comObjects = @()
    try {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        # Open mode 0 is msiOpenDatabaseModeReadOnly.
        $database = $installer.GetType().InvokeMember("OpenDatabase", "InvokeMethod", $null, $installer, @($Path, 0))
        $properties = @{ }
        foreach ($propertyName in "ProductName", "ProductVersion") {
            $query = "SELECT Value FROM Property WHERE Property = '$propertyName'"
            $view = $database.GetType().InvokeMember("OpenView", "InvokeMethod", $null, $database, @($query))
            $comObjects += $view
            $null = $view.GetType().InvokeMember("Execute", "InvokeMethod", $null, $view, $null)
            $record = $view.GetType().InvokeMember("Fetch", "InvokeMethod", $null, $view, $null)
            if (-not $record) {
                throw "$Path has no $propertyName."
            }
            $comObjects += $record
            $properties[$propertyName] = $record.GetType().InvokeMember("StringData", "GetProperty", $null, $record, @(1))
            $null = $view.GetType().InvokeMember("Close", "InvokeMethod", $null, $view, $null)
        }
        $version = $properties["ProductVersion"] -as [version]
        if (-not $version) {
            throw "$Path has the ProductVersion $($properties["ProductVersion"]), which is not a version."
        }
        [PSCustomObject]@{
            ProductName    = $properties["ProductName"]
            ProductVersion = $version
        }
    } finally {
        # Release the package, otherwise msiexec cannot open it while this session runs.
        foreach ($comObject in ($comObjects + @($database, $installer))) {
            if ($comObject) {
                $null = [System.Runtime.InteropServices.Marshal]::ReleaseComObject($comObject)
            }
        }
    }
}
