function Update-SqlPermission {
    <#
        .SYNOPSIS
            Internal function. Updates permission sets, roles, database mappings on server and databases
        .PARAMETER SourceServer
            Source Server
        .PARAMETER SourceLogin
            Source login
        .PARAMETER DestServer
            Destination Server
        .PARAMETER DestLogin
            Destination Login
        .PARAMETER ObjectLevel
            Use Export-DbaUser to update object-level permissions as well
        .PARAMETER EnableException
            Use this switch to disable any kind of verbose messages
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute("PSUseSingularNouns", "")]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute("PSUseShouldProcessForStateChangingFunctions", "")]
    [CmdletBinding(SupportsShouldProcess)]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [object]$SourceServer,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [object]$SourceLogin,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [object]$DestServer,
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [object]$DestLogin,
        [switch]$ObjectLevel,
        [switch]$ExcludeDatabaseMapping,
        [switch]$EnableException
    )

    $destination = $DestServer.DomainInstanceName
    $source = $SourceServer.DomainInstanceName
    $loginName = $SourceLogin.Name
    $newLoginName = $DestLogin.Name

    $saname = Get-SaLoginName -SqlInstance $DestServer

    # The principal_id of each name on the destination, looked up there with the collation of the destination. Not the
    # ID of an SMO object: the collections of a server object keep the objects they loaded once, with their properties,
    # also after Refresh(). A role that another connection renamed and replaced by a new role of the old name kept the
    # ID of the renamed role there, so the two counted as the same role. Refreshing those objects instead would throw
    # away changes of the caller that are not saved with Alter() yet. The keys are the names as given, compared
    # ordinally, so that names which differ only in case stay apart here, whatever the destination makes of them.
    $getDestPrincipalId = {
        param (
            [string[]]$PrincipalName,
            [switch]$ServerRole
        )
        $principalIds = New-Object -TypeName System.Collections.Hashtable -ArgumentList ([System.StringComparer]::Ordinal)
        $nameRows = @()
        for ($nameIndex = 0; $nameIndex -lt $PrincipalName.Count; $nameIndex++) {
            $escapedName = $PrincipalName[$nameIndex].Replace("'", "''")
            $nameRows += "($nameIndex, N'$escapedName')"
        }
        if ($nameRows.Count -eq 0) {
            return $principalIds
        }
        if ($ServerRole) {
            $typeFilter = "sp.type = 'R'"
        } else {
            $typeFilter = "sp.type <> 'R'"
        }
        $principalQuery = "SELECT v.idx, sp.principal_id FROM (VALUES $($nameRows -join ", ")) AS v (idx, name) INNER JOIN sys.server_principals AS sp ON sp.name = v.name WHERE $typeFilter"
        foreach ($principalRow in @($DestServer.Query($principalQuery))) {
            $principalIds[$PrincipalName[[int]$principalRow.idx]] = [int]$principalRow.principal_id
        }
        $principalIds
    }

    # Sync login enabled/disabled state
    if ($SourceLogin.IsDisabled -ne $DestLogin.IsDisabled) {
        if ($Pscmdlet.ShouldProcess($destination, "Setting login $newLoginName IsDisabled to $($SourceLogin.IsDisabled).")) {
            try {
                if ($SourceLogin.IsDisabled) {
                    $DestLogin.Disable()
                } else {
                    $DestLogin.Enable()
                }
                $DestLogin.Alter()
                Write-Message -Level Verbose -Message "Setting login $newLoginName IsDisabled to $($SourceLogin.IsDisabled) on $destination successfully performed."
            } catch {
                Stop-Function -Message "Failed to set login $newLoginName IsDisabled to $($SourceLogin.IsDisabled) on $destination." -Target $DestLogin -ErrorRecord $_
            }
        }
    }

    # Server Roles: sysadmin, bulklogin, etc
    # The memberships come from the logins themselves, so the server answers them by the login and not by a comparison of
    # names in PowerShell, which ignored case: on a case sensitive instance a member whose name differed only in case
    # counted as the login. Every role of the source login is resolved on the destination by its name, with the collation
    # of the destination, and the memberships of the destination login are then compared by the role they resolve to.
    # Comparing role names in PowerShell instead, or in the collection of the source, matched a destination role
    # [adminrole] to a source role [AdminRole] and kept the login in both.
    # The role collection of the destination is loaded fresh: the server object can come from the caller with roles
    # loaded before a role was created, and a role missing there was never visited, so its membership stayed.
    $DestServer.Roles.Refresh()
    $sourceMemberOf = @($SourceLogin.ListMembers())
    $destMemberOf = @($DestLogin.ListMembers())
    # The roles are compared by the principal_id that the destination has for them now, see $getDestPrincipalId.
    $sourceMemberOfIdsByName = & $getDestPrincipalId -PrincipalName $sourceMemberOf -ServerRole
    $destMemberOfIdsByName = & $getDestPrincipalId -PrincipalName $destMemberOf -ServerRole
    $destMemberOfIds = @($destMemberOfIdsByName.Values)

    $keepRoleIds = @()
    foreach ($roleName in $sourceMemberOf) {
        if (-not $sourceMemberOfIdsByName.ContainsKey($roleName)) {
            continue
        }
        $roleId = $sourceMemberOfIdsByName[$roleName]
        $keepRoleIds += $roleId
        $destRole = $DestServer.Roles[$roleName]
        if ($null -eq $destRole -or $destMemberOfIds -contains $roleId) {
            continue
        }
        if ($Pscmdlet.ShouldProcess($destination, "Adding $newLoginName to $($destRole.Name) server role.")) {
            if ($loginName -ne $saname) {
                try {
                    $destRole.AddMember($newLoginName)
                    Write-Message -Level Verbose -Message "Adding $newLoginName to $($destRole.Name) server role on $destination successfully performed."
                } catch {
                    Stop-Function -Message "Failed to add $newLoginName to $($destRole.Name) server role on $destination." -Target $destRole -ErrorRecord $_
                }
            }
        }
    }

    # Remove for Syncs
    # Every role of the destination login that no role of the source login resolves to, also a role that exists on the
    # destination only, because a login updated in place kept such a membership, and with it permissions like CONTROL
    # SERVER of a user-defined role, while a login that -Force drops and recreates loses it.
    # The member to drop is the login on the destination: with a rename, the name of the source login can belong to a
    # different login there.
    foreach ($destRoleName in $destMemberOf) {
        $destRole = $DestServer.Roles[$destRoleName]
        if ($null -eq $destRole -or -not $destMemberOfIdsByName.ContainsKey($destRoleName) -or $keepRoleIds -contains $destMemberOfIdsByName[$destRoleName]) {
            continue
        }
        if ($Pscmdlet.ShouldProcess($destination, "Removing $newLoginName from $($destRole.Name) server role.")) {
            try {
                $destRole.DropMember($newLoginName)
                Write-Message -Level Verbose -Message "Removing $newLoginName from $($destRole.Name) server role on $destination successfully performed."
            } catch {
                Stop-Function -Message "Failed to remove $newLoginName from $($destRole.Name) server role on $destination." -Target $destRole -ErrorRecord $_
            }
        }
    }

    # The owners of jobs and databases on the source are compared as the source compares names. On a case sensitive source,
    # -eq also took what belongs to a login whose name differs only in case, and gave it to this login on the destination.
    $sourceComparer = $SourceServer.GetStringComparer()

    $ownedJobs = $SourceServer.JobServer.Jobs | Where-Object { $sourceComparer.Compare([string]$PSItem.OwnerLoginName, $loginName) -eq 0 }
    foreach ($ownedJob in $ownedJobs) {
        if ($null -ne $DestServer.JobServer.Jobs[$ownedJob.Name]) {
            if ($Pscmdlet.ShouldProcess($destination, "Changing of job owner to $newLoginName for $($ownedJob.Name).")) {
                try {
                    $destOwnedJob = $DestServer.JobServer.Jobs[$ownedJob.Name]
                    $destOwnedJob.Set_OwnerLoginName($newLoginName)
                    $destOwnedJob.Alter()
                    Write-Message -Level Verbose -Message "Changing job owner to $newLoginName for $($ownedJob.Name) on $destination successfully performed."
                } catch {
                    Stop-Function -Message "Failed to change job owner for $($ownedJob.Name) to $newLoginName on $destination." -Target $ownedJob -ErrorRecord $_
                }
            }
        }
    }

    if ($SourceServer.VersionMajor -ge 9 -and $DestServer.VersionMajor -ge 9) {
        <#
            These operations are only supported by SQL Server 2005 and above.
            Securables: Connect SQL, View any database, Administer Bulk Operations, etc.
        #>

        $perms = $SourceServer.EnumServerPermissions($loginName)
        foreach ($perm in $perms) {
            $permState = $perm.PermissionState
            if ($permState -eq "GrantWithGrant") {
                $grantWithGrant = $true;
                $permState = "grant"
            } elseif ($permState -eq "Deny") {
                # Deny takes cascade where Grant takes the grant option. SQL Server refuses a DENY without CASCADE when the
                # login has the permission WITH GRANT OPTION, as a login that already exists on the destination can have it.
                $grantWithGrant = $true
            } else {
                $grantWithGrant = $false
            }

            $permSet = New-Object Microsoft.SqlServer.Management.Smo.ServerPermissionSet($perm.PermissionType)
            if ($Pscmdlet.ShouldProcess($destination, "$permState on $($perm.PermissionType) for $newLoginName.")) {
                try {
                    $DestServer.PSObject.Methods[$permState].Invoke($permSet, $newLoginName, $grantWithGrant)
                    Write-Message -Level Verbose -Message "$permState $($perm.PermissionType) to $newLoginName on $destination successfully performed."
                } catch {
                    Stop-Function -Message "Failed to $permState $($perm.PermissionType) to $newLoginName on $destination." -Target $perm -ErrorRecord $_
                }
            }
        }

        # for Syncs
        # After the loop over the permissions of the source, not inside it: for a source login without any direct server
        # permission, one that gets CONNECT SQL through a server role for example, that loop never ran, so the login on
        # the destination kept every direct permission it had, CONTROL SERVER included.
        $destPerms = $DestServer.EnumServerPermissions($newLoginName)
        foreach ($perm in $destPerms) {
            $permState = $perm.PermissionState
            $sourcePerm = $perms | Where-Object { $_.PermissionType -eq $perm.PermissionType -and $_.PermissionState -eq $permState }

            if ($null -eq $sourcePerm) {
                # The source login has the permission without the grant option, so only the grant option is revoked. The
                # GRANT of the loop above leaves an existing grant option in place, and a REVOKE of the permission itself
                # took it from the login completely, CONNECT SQL included.
                $revokeGrantOnly = $permState -eq "GrantWithGrant" -and [bool]($perms | Where-Object { $_.PermissionType -eq $perm.PermissionType -and $_.PermissionState -eq "Grant" })
                if ($revokeGrantOnly) {
                    $revokeAction = "Revoking the grant option of $($perm.PermissionType)"
                } else {
                    $revokeAction = "Revoking $($perm.PermissionType)"
                }
                if ($Pscmdlet.ShouldProcess($destination, "$revokeAction for $newLoginName.")) {
                    try {
                        $permSet = New-Object Microsoft.SqlServer.Management.Smo.ServerPermissionSet($perm.PermissionType)

                        if ($permState -eq "GrantWithGrant") {
                            $grantWithGrant = $true;
                            $permState = "grant"
                        } else {
                            $grantWithGrant = $false
                        }

                        # As the grantor of the permission. A login can have the same permission from several grantors,
                        # one row each, and a REVOKE without AS takes back only the grant of the current login, or of
                        # sa for a sysadmin, so the grant of another login stayed. With CASCADE, which the grant option
                        # needs, the grants that the login passed on with that grant option go as well, as when the
                        # source login never had it to pass on.
                        $DestServer.PSObject.Methods["Revoke"].Invoke($permSet, $newLoginName, $revokeGrantOnly, $grantWithGrant, $perm.Grantor)
                        Write-Message -Level Verbose -Message "$revokeAction for $newLoginName on $destination successfully performed."
                    } catch {
                        Stop-Function -Message "Failed to revoke $($perm.PermissionType) from $newLoginName on $destination." -Target $perm -ErrorRecord $_
                    }
                }
            }
        }

        # Permissions on logins and server roles, like IMPERSONATE ON LOGIN::sa or CONTROL ON SERVER ROLE. The
        # enumeration above returns the permissions on the server only, so a login that already exists on the destination
        # kept them, while a login that -Force drops and recreates loses them. A created login gets none of them from the
        # source, so here only the ones the source login does not have are revoked, matched by securable and permission.
        # Permissions on endpoints and availability groups stay: they belong to the replica. A secondary grants CONNECT on
        # its endpoint to the service account of the primary, and that login has no such permission on the primary.
        # The securable of a source permission is resolved on the destination by its name, with the collation of the
        # destination, and compared by its principal_id there. Comparing names in PowerShell ignored case, so on a case
        # sensitive destination IMPERSONATE on [scopedlogin] was kept because the source login has it on [ScopedLogin],
        # and it took accents into account, so on an accent insensitive destination the permission on the login that the
        # source writes with accents and the destination without was revoked. Numbers are never compared across instances.
        $securableClasses = "Login", "ServerRole"
        $sourceObjectPerms = $SourceServer.EnumObjectPermissions($loginName) | Where-Object { "$($_.ObjectClass)" -in $securableClasses }
        $destObjectPerms = $DestServer.EnumObjectPermissions($newLoginName) | Where-Object { "$($_.ObjectClass)" -in $securableClasses }
        # The principal_id comes from the destination now, see $getDestPrincipalId: with the ID of a login object that the
        # server object had loaded before another connection renamed that login and created a new one of the old name,
        # the permission of the source on the new login was revoked and the one on the renamed login kept.
        $securableLoginNames = @($sourceObjectPerms | Where-Object ObjectClass -eq "Login" | ForEach-Object { "$($PSItem.ObjectName)" })
        $securableRoleNames = @($sourceObjectPerms | Where-Object ObjectClass -eq "ServerRole" | ForEach-Object { "$($PSItem.ObjectName)" })
        $securableLoginIds = & $getDestPrincipalId -PrincipalName $securableLoginNames
        $securableRoleIds = & $getDestPrincipalId -PrincipalName $securableRoleNames -ServerRole
        $sourceStatesBySecurable = @{ }
        foreach ($perm in $sourceObjectPerms) {
            if ("$($perm.ObjectClass)" -eq "Login") {
                $securableIds = $securableLoginIds
            } else {
                $securableIds = $securableRoleIds
            }
            $securableName = "$($perm.ObjectName)"
            if (-not $securableIds.ContainsKey($securableName)) {
                continue
            }
            $securableKey = "$($perm.ObjectClass) $($securableIds[$securableName]) $($perm.PermissionType)"
            if ($sourceStatesBySecurable.ContainsKey($securableKey)) {
                $sourceStatesBySecurable[$securableKey] += "$($perm.PermissionState)"
            } else {
                $sourceStatesBySecurable[$securableKey] = @("$($perm.PermissionState)")
            }
        }
        foreach ($perm in $destObjectPerms) {
            $objectClass = "$($perm.ObjectClass)"
            $objectPermState = "$($perm.PermissionState)"
            $sourceStates = @()
            $securableKey = "$objectClass $($perm.ObjectID) $($perm.PermissionType)"
            if ($sourceStatesBySecurable.ContainsKey($securableKey)) {
                $sourceStates = $sourceStatesBySecurable[$securableKey]
            }
            # A grant stays when the source login has the permission with or without the grant option.
            if ($sourceStates -contains $objectPermState -or ($objectPermState -eq "Grant" -and $sourceStates -contains "GrantWithGrant")) {
                continue
            }
            # As for the server permissions above: only the grant option goes when the source login has the permission without it.
            $revokeGrantOnly = $objectPermState -eq "GrantWithGrant" -and $sourceStates -contains "Grant"
            if ($revokeGrantOnly) {
                $revokeAction = "Revoking the grant option of $($perm.PermissionType) on $objectClass $($perm.ObjectName)"
            } else {
                $revokeAction = "Revoking $($perm.PermissionType) on $objectClass $($perm.ObjectName)"
            }
            if ($Pscmdlet.ShouldProcess($destination, "$revokeAction for $newLoginName.")) {
                try {
                    if ($objectClass -eq "Login") {
                        $securables = $DestServer.Logins
                    } else {
                        $securables = $DestServer.Roles
                    }
                    # The server object can come from the caller with a collection loaded before the securable was created.
                    if ($null -eq $securables[$perm.ObjectName]) {
                        $securables.Refresh()
                    }
                    # As the grantor of the permission, see the server permissions above.
                    $securables[$perm.ObjectName].Revoke($perm.PermissionType, $newLoginName, $revokeGrantOnly, $objectPermState -eq "GrantWithGrant", $perm.Grantor)
                    Write-Message -Level Verbose -Message "$revokeAction for $newLoginName on $destination successfully performed."
                } catch {
                    Stop-Function -Message "Failed to revoke $($perm.PermissionType) on $objectClass $($perm.ObjectName) from $newLoginName on $destination." -Target $perm -ErrorRecord $_
                }
            }
        }

        # Credential mapping. Credential removal not currently supported for Syncs.
        $loginCredentials = $SourceServer.Credentials | Where-Object { $_.Identity -eq $SourceLogin.Name }
        foreach ($credential in $loginCredentials) {
            if ($null -eq $DestServer.Credentials[$credential.Name]) {
                if ($Pscmdlet.ShouldProcess($destination, "Creating credential $($credential.Name) for $newLoginName.")) {
                    try {
                        $newCred = New-Object Microsoft.SqlServer.Management.Smo.Credential($DestServer, $credential.Name)
                        $newCred.Identity = $newLoginName
                        $newCred.Create()
                        Write-Message -Level Verbose -Message "Creating credential $($credential.Name) for $newLoginName on $destination successfully performed."
                    } catch {
                        Stop-Function -Message "Failed to create credential $($credential.Name) for $newLoginName on $destination." -Target $credential -ErrorRecord $_
                    }
                }
            }
        }
    }

    if ($ExcludeDatabaseMapping) {
        return
    }

    if ($DestServer.VersionMajor -lt 9) {
        Write-Message -Level Warning -Message "SQL Server 2005 or greater required for database mappings.";
        # Return, not continue: this function has no loop here, so a continue went on with the next iteration of the
        # loop of the caller and skipped the rest of it, the result row of Sync-DbaLoginPermission for example.
        return
    }

    # A database principal is a user, and a user can have another name than its login, on each server another one. So the
    # permissions and role memberships below are read and changed by the name of the user, and the users of the two logins
    # are paired per database by their logins, not by their names. With the name of the login, the user kept permissions
    # the source user does not have and did not get the ones it has, a user that only had the name of the login lost its
    # permissions, and a user of another name than on the source was created a second time, which SQL Server refuses.
    # The databases are keys by their exact names: on a case sensitive instance AppDb and appdb are two databases with
    # users of their own, and keys that ignore case gave both databases the user of one of them, in one of them the user
    # of another login. The database of the other server is the one SMO finds by the name with the collation of that
    # server, so it is looked up by its own name.
    $sourceDbUsers = New-Object -TypeName System.Collections.Hashtable -ArgumentList ([System.StringComparer]::Ordinal)
    foreach ($sourceMapping in $SourceLogin.EnumDatabaseMappings()) {
        $sourceDbUsers[$sourceMapping.DbName] = $sourceMapping.Username
    }
    $destDbMappings = $DestLogin.EnumDatabaseMappings()
    $destDbUsers = New-Object -TypeName System.Collections.Hashtable -ArgumentList ([System.StringComparer]::Ordinal)
    foreach ($destMapping in $destDbMappings) {
        $destDbUsers[$destMapping.DbName] = $destMapping.Username
    }

    # For Sync, if info doesn't exist in EnumDatabaseMappings, then no big deal.
    foreach ($db in $destDbMappings) {
        $dbName = $db.DbName
        $destDb = $DestServer.Databases[$dbName]
        $sourceDb = $SourceServer.Databases[$dbName]
        $newDbUsername = $db.Username;
        # Adjust renamed database usernames for old server
        if ($newDbUsername -eq $newLoginName) { $dbUsername = $loginName } else { $dbUsername = $newDbUsername }
        $dbLogin = $db.LoginName

        if ($null -ne $sourceDb) {
            if (-not $sourceDb.IsAccessible) {
                Write-Message -Level Verbose -Message "Database [$($sourceDb.Name)] is not accessible on $source. Skipping."
                continue
            }
            if (-not $destDb.IsUpdateable) {
                Write-Message -Level Verbose -Message "Database [$($sourceDb.Name)] is not updateable on destination. Skipping."
                continue
            }
            if ($null -eq $sourceDb.Users[$dbUsername] -and $null -eq $destDb.Users[$newDbUsername]) {
                if ($Pscmdlet.ShouldProcess($destination, "Dropping user $dbUsername from $dbName.")) {
                    try {
                        $destDb.Users[$newDbUsername].Drop()
                        Write-Message -Level Verbose -Message "Dropping user $newDbUsername (login: $dbLogin) from $dbName on destination successfully performed."
                        Write-Message -Level Verbose -Message "Any schema in $dbaName owned by $newDbUsername may still exist."
                    } catch {
                        Stop-Function -Message "Failed to drop $newDbUsername (login: $dbLogin) from $dbName on destination." -Target $db -ErrorRecord $_
                    }
                }
            }

            # Remove user from role. Role removal not currently supported for Syncs.
            # TODO: reassign if dbo, application roles
            # The members are users and compared exactly, see the database roles in the part that grants.
            foreach ($destRole in $destDb.Roles) {
                $destRoleName = $destRole.Name
                $sourceRole = $sourceDb.Roles[$destRoleName]
                if ($null -eq $sourceRole) {
                    if ($destRole.EnumMembers() -ccontains $newDbUsername) {
                        if ($newDbUsername -ne "dbo") {
                            if ($Pscmdlet.ShouldProcess($destination, "Dropping user $newDbUsername from $destRoleName database role in $dbName.")) {
                                try {
                                    $destRole.DropMember($newDbUsername)
                                    $destDb.Alter()
                                    Write-Message -Level Verbose -Message "Dropping user $newDbUsername (login: $dbLogin) from $destRoleName database role in $dbName on $destination successfully performed."
                                } catch {
                                    Stop-Function -Message "Failed to remove $newDbUsername (login: $dbLogin) from $destRoleName database role in $dbName on $destination." -Target $destRole -ErrorRecord $_
                                }
                            }
                        }
                    }
                }
            }

            # Remove Connect, Alter Any Assembly, etc
            # By the users, see above. A source login without a user in this database has no permission here that could stay.
            # The owner of a database is dbo there, who has every permission and to whom SQL Server grants and revokes none.
            $sourceDbUsername = $sourceDbUsers[$sourceDb.Name]
            if ($newDbUsername -eq "dbo" -or $sourceDbUsername -eq "dbo") {
                $destPerms = @()
            } else {
                $destPerms = $destDb.EnumDatabasePermissions($newDbUsername)
            }
            if ($sourceDbUsername) {
                $perms = $sourceDb.EnumDatabasePermissions($sourceDbUsername)
            } else {
                $perms = @()
            }
            # for Syncs
            foreach ($perm in $destPerms) {
                $permState = $perm.PermissionState
                $sourcePerm = $perms | Where-Object { $_.PermissionType -eq $perm.PermissionType -and $_.PermissionState -eq $permState }
                if ($null -eq $sourcePerm) {
                    if ($Pscmdlet.ShouldProcess($destination, "Revoking $($perm.PermissionType) from $newDbUsername in $dbName.")) {
                        try {
                            $permSet = New-Object Microsoft.SqlServer.Management.Smo.DatabasePermissionSet($perm.PermissionType)

                            if ($permState -eq "GrantWithGrant") {
                                $grantWithGrant = $true;
                                $permState = "grant"
                            } else {
                                $grantWithGrant = $false
                            }

                            # As the grantor of the permission, as for the server permissions: a user has the same permission
                            # from several grantors as one row each, and a REVOKE without AS takes back only the grant of dbo.
                            $destDb.PSObject.Methods["Revoke"].Invoke($permSet, $newDbUsername, $false, $grantWithGrant, $perm.Grantor)
                            Write-Message -Level Verbose -Message "Revoking $($perm.PermissionType) from $newDbUsername in $dbName on $destination successfully performed."
                        } catch {
                            Stop-Function -Message "Failed to revoke $($perm.PermissionType) from $newDbUsername in $dbName on $destination." -Target $perm -ErrorRecord $_
                        }
                    }
                }
            }
        }
    }

    # Adding database mappings and securables
    foreach ($db in $SourceLogin.EnumDatabaseMappings()) {
        $dbName = $db.DbName
        $destDb = $DestServer.Databases[$dbName]
        $sourceDb = $SourceServer.Databases[$dbName]
        $dbUsername = $db.Username;
        # Adjust renamed database usernames for new server
        if ($newLoginName -eq $loginName) { $newDbUsername = $dbUsername } else { $newDbUsername = $newLoginName }
        # A user that the destination login already has in this database is its user, whatever its name, see above. A
        # login can have only one user per database, so a second one under the name of the source user was refused.
        if ($null -ne $destDb -and $destDbUsers[$destDb.Name]) {
            $newDbUsername = $destDbUsers[$destDb.Name]
        }

        if ($null -ne $destDb) {
            if (-not $destDb.IsUpdateable) {
                Write-Message -Level Verbose -Message "Database [$dbName] is not updateable on destination. Skipping."
                continue
            }
            # Only the user of the destination login gets permissions and roles. When that login has no user in this database,
            # its user is created under the name of the source user, see above, and a user of that name that exists already is
            # not its user: it belongs to another login or to none, and it got the permissions and roles of the source user.
            # dbo is the user of the owner, which the part below changes, and gets no permissions or roles.
            $destUser = $destDb.Users[$newDbUsername]
            if ($null -ne $destUser -and -not $destDbUsers[$destDb.Name] -and $newDbUsername -ne "dbo") {
                if ($destUser.Login) {
                    $destUserOwner = "the login $($destUser.Login)"
                } else {
                    $destUserOwner = "no login"
                }
                Stop-Function -Message "Database $dbName on $destination has a user $newDbUsername of $destUserOwner, but the login $newLoginName has no user there. Skipping $dbName for $newLoginName, so that $newDbUsername gets no permissions or roles of $loginName." -Target $destUser -Continue
            }
            if ($null -eq $destUser) {
                if ($Pscmdlet.ShouldProcess($destination, "Adding $newDbUsername to $dbName.")) {
                    $sql = $SourceServer.Databases[$dbName].Users[$dbUsername].Script() | Out-String
                    try {
                        # Through the Invoke script method and not through ExecuteNonQuery of SMO: both run
                        # the statement in that database by issuing a USE on the connection context of the
                        # parent server, but only ours puts the previous database back. See #10555.
                        $destDb.Invoke($sql.Replace("[$dbUsername]", "[$newDbUsername]").Replace("[$loginName]", "[$newLoginName]"))
                        Write-Message -Level Verbose -Message "Adding user $newDbUsername (login: $newLoginName) to $dbName successfully performed."
                        # From now on this is the user of the login in this database. A case sensitive source can have two
                        # databases that the destination finds as one, and the second one has to find this user as the user
                        # of the login, not as a user of another login that the check above skips.
                        $destDbUsers[$destDb.Name] = $newDbUsername
                    } catch {
                        Stop-Function -Message "Failed to add $newDbUsername (login: $newLoginName) to $dbName on $destination." -Target $db -ErrorRecord $_
                    }
                }
            }

            # Db owner
            if ($sourceComparer.Compare([string]$sourceDb.Owner, $loginName) -eq 0) {
                if ($Pscmdlet.ShouldProcess($destination, "Changing $dbName dbowner to $newLoginName.")) {
                    try {
                        if ($dbName -notin 'master', 'msdb', 'tempdb', 'model') {
                            $result = Set-DbaDbOwner -SqlInstance $DestServer -Database $dbName -TargetLogin $newLoginName -EnableException:$EnableException
                            if ($result.Owner -eq $newLoginName) {
                                Write-Message -Level Verbose -Message "Changed $($destDb.Name) owner to $newLoginName."
                            } else {
                                Write-Message -Level Warning -Message "Failed to update $($destDb.Name) owner to $newLoginName."
                            }
                        }
                    } catch {
                        Stop-Function -Message "Failed to update $($destDb.Name) owner to $newLoginName." -ErrorRecord $_
                    }
                }
            }

            if ($ObjectLevel) {
                if ($dbUsername -ne "dbo" -and $newDbUsername -ne "dbo") {
                    $scriptOptions = New-DbaScriptingOption
                    $scriptVersion = $destDb.CompatibilityLevel
                    $scriptOptions.TargetServerVersion = [Microsoft.SqlServer.Management.Smo.SqlServerVersion]::$scriptVersion
                    $scriptOptions.AllowSystemObjects = $false
                    $scriptOptions.IncludeDatabaseRoleMemberships = $true
                    $scriptOptions.ContinueScriptingOnError = $false
                    $scriptOptions.IncludeDatabaseContext = $false
                    $scriptOptions.IncludeIfNotExists = $true
                    $userScript = Export-DbaUser -SqlInstance $SourceServer -Database $dbName -User $dbUsername -Passthru -Template -ScriptingOptionsObject $scriptOptions -EnableException:$EnableException
                    # The placeholders stand between brackets and in string literals, so each name is quoted for both.
                    $userScript = $userScript.Replace("[{templateUser}]", "[" + $newDbUsername.Replace("]", "]]") + "]")
                    $userScript = $userScript.Replace("'{templateUser}'", "'" + $newDbUsername.Replace("'", "''") + "'")
                    $userScript = $userScript.Replace("[{templateLogin}]", "[" + $newLoginName.Replace("]", "]]") + "]")
                    $userScript = $userScript.Replace("'{templateLogin}'", "'" + $newLoginName.Replace("'", "''") + "'")
                    # See the comment above: the Invoke script method puts the database back afterwards.
                    $destDb.Invoke($userScript)
                }
            } else {
                # Database Roles: db_owner, db_datareader, etc
                # The members are users, see above. Both names come from the source database, so they are compared exactly.
                # On the destination as well: on a case sensitive database a user whose name differs only in case is another
                # user, and its membership made the user of the login look like a member, so it was never added.
                foreach ($role in $sourceDb.Roles) {
                    if ($role.EnumMembers() -ccontains $dbUsername) {
                        $roleName = $role.Name
                        $destDbRole = $destDb.Roles[$roleName]

                        if ($null -ne $destDbRole -and $dbUsername -ne "dbo" -and $newDbUsername -ne "dbo" -and $destDbRole.EnumMembers() -cnotcontains $newDbUsername) {
                            if ($Pscmdlet.ShouldProcess($destination, "Adding $newDbUsername to $roleName database role in $dbName.")) {
                                try {
                                    $destDbRole.AddMember($newDbUsername)
                                    $destDb.Alter()
                                    Write-Message -Level Verbose -Message "Adding $newDbUsername to $roleName database role in $dbName on $destination successfully performed."
                                } catch {
                                    Stop-Function -Message "Failed to add $newDbUsername to $roleName database role in $dbName on $destination." -Target $role -ErrorRecord $_
                                }
                            }
                        }
                    }
                }
                # Connect, Alter Any Assembly, etc
                # Of the source user, see above, and none to dbo, see the revoke part.
                if ($dbUsername -eq "dbo" -or $newDbUsername -eq "dbo") {
                    $perms = @()
                } else {
                    $perms = $sourceDb.EnumDatabasePermissions($dbUsername)
                }
                foreach ($perm in $perms) {
                    $permState = $perm.PermissionState
                    if ($permState -eq "GrantWithGrant") {
                        $grantWithGrant = $true;
                        $permState = "grant"
                    } else {
                        $grantWithGrant = $false
                    }
                    $permSet = New-Object Microsoft.SqlServer.Management.Smo.DatabasePermissionSet($perm.PermissionType)

                    if ($Pscmdlet.ShouldProcess($destination, "$permState on $($perm.PermissionType) for $newDbUsername on $dbName")) {
                        try {
                            $destDb.PSObject.Methods[$permState].Invoke($permSet, $newDbUsername, $grantWithGrant)
                            Write-Message -Level Verbose -Message "$permState on $($perm.PermissionType) to $newDbUsername on $dbName on $destination successfully performed."
                        } catch {
                            Stop-Function -Message "Failed to perform $permState on $($perm.PermissionType) to $newDbUsername on $dbName on $destination." -Target $perm -ErrorRecord $_
                        }
                    }
                }
            }
        }
    }
}