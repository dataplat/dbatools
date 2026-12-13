function New-LocalDbStagingFolder {
    # Creates the folder in which Install-DbaLocalDb downloads and stages installation media
    # before it runs them elevated. The temporary folder is not guaranteed to be private (TEMP
    # or TMP can point to a shared folder), so the new folder gets an access list of its own
    # that does not inherit from its parent: only SYSTEM, the Administrators and the current
    # user. The folder is used only after the access list and its emptiness were verified.
    $stagingPath = Join-Path ([System.IO.Path]::GetTempPath()) "dbatools-localdb-$([guid]::NewGuid())"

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
        $splatAccessRule = @{
            TypeName     = "System.Security.AccessControl.FileSystemAccessRule"
            ArgumentList = $identity, "FullControl", $inheritance, "None", "Allow"
        }
        $folderSecurity.AddAccessRule((New-Object @splatAccessRule))
    }

    # Both ways of creating the folder with its access list do nothing when the folder exists.
    if (Test-Path -LiteralPath $stagingPath) {
        throw "The staging folder $stagingPath already exists."
    }
    # The folder gets its access list when it is created, so it never has the permissions of the
    # temporary folder. The .NET Framework has an overload of Directory.CreateDirectory for it,
    # .NET has FileSystemAclExtensions.CreateDirectory.
    $directoryOverload = [System.IO.Directory].GetMethod("CreateDirectory", [type[]]@([string], [System.Security.AccessControl.DirectorySecurity]))
    if ($directoryOverload) {
        $null = [System.IO.Directory]::CreateDirectory($stagingPath, $folderSecurity)
    } else {
        $null = [System.IO.FileSystemAclExtensions]::CreateDirectory($folderSecurity, $stagingPath)
    }

    try {
        $appliedSecurity = Get-Acl -LiteralPath $stagingPath
        $appliedRules = @($appliedSecurity.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
        $foreignRules = @($appliedRules | Where-Object { $PSItem.IdentityReference.Value -notin $allowedSids })
        $splatStagingContent = @{
            LiteralPath = $stagingPath
            Force       = $true
            ErrorAction = "Stop"
        }
        $content = @(Get-ChildItem @splatStagingContent)
        if (-not $appliedSecurity.AreAccessRulesProtected -or $foreignRules.Count -gt 0 -or $content.Count -gt 0) {
            throw "Could not make the staging folder $stagingPath private to the current user and the administrators."
        }
    } catch {
        $splatRemoveStaging = @{
            LiteralPath = $stagingPath
            Recurse     = $true
            Force       = $true
            ErrorAction = "SilentlyContinue"
        }
        Remove-Item @splatRemoveStaging
        throw
    }
    $stagingPath
}
