function Get-LocalDbInstalledVersion {
    # Lists the LocalDB versions registered on this computer, newest first. Each version key
    # names the instance API DLL of that version, as Microsoft documents for the LocalDB proxy.
    $versions = "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server Local DB\Installed Versions"
    $installed = Get-ChildItem -LiteralPath $versions -ErrorAction SilentlyContinue |
        Where-Object PSChildName -Match "^\d+\.\d+$" |
        Sort-Object { [version]$PSItem.PSChildName } -Descending
    foreach ($versionKey in $installed) {
        $apiPath = $versionKey.GetValue("InstanceAPIPath")
        [PSCustomObject]@{
            Version = [version]$versionKey.PSChildName
            ApiPath = $apiPath
            IsValid = [bool]($apiPath -and (Test-Path -LiteralPath $apiPath -PathType Leaf))
        }
    }
}
