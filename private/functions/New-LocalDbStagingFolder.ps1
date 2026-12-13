function New-LocalDbStagingFolder {
    # Creates the folder in which Install-DbaLocalDb downloads and stages installation media
    # before it runs them elevated. The temporary folder is not guaranteed to be private (TEMP
    # or TMP can point to a shared folder), so the new folder gets an access list of its own
    # that does not inherit from its parent: only SYSTEM, the Administrators and the current
    # user. The folder is used only after the access list and its emptiness were verified.
    $stagingPath = Join-Path ([System.IO.Path]::GetTempPath()) "dbatools-localdb-$([guid]::NewGuid())"
    $splatStagingFolder = @{
        Path        = $stagingPath
        ItemType    = "Directory"
        ErrorAction = "Stop"
    }
    $null = New-Item @splatStagingFolder

    $allowedSids = @(
        (New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::LocalSystemSid, $null)).Value,
        (New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid, $null)).Value,
        [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    )
    $folderSecurity = New-Object System.Security.AccessControl.DirectorySecurity
    $folderSecurity.SetAccessRuleProtection($true, $false)
    $inheritance = [System.Security.AccessControl.InheritanceFlags]"ContainerInherit, ObjectInherit"
    foreach ($allowedSid in $allowedSids) {
        $identity = New-Object System.Security.Principal.SecurityIdentifier($allowedSid)
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($identity, "FullControl", $inheritance, "None", "Allow")
        $folderSecurity.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $stagingPath -AclObject $folderSecurity -ErrorAction Stop

    $appliedSecurity = Get-Acl -LiteralPath $stagingPath
    $appliedRules = @($appliedSecurity.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
    $foreignRules = @($appliedRules | Where-Object { $PSItem.IdentityReference.Value -notin $allowedSids })
    $content = @(Get-ChildItem -LiteralPath $stagingPath -Force -ErrorAction Stop)
    if (-not $appliedSecurity.AreAccessRulesProtected -or $foreignRules.Count -gt 0 -or $content.Count -gt 0) {
        Remove-Item -LiteralPath $stagingPath -Recurse -Force -ErrorAction SilentlyContinue
        throw "Could not make the staging folder $stagingPath private to the current user and the administrators."
    }
    $stagingPath
}
