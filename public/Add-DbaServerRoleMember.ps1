function Add-DbaServerRoleMember {
    <#
    .SYNOPSIS
        Adds logins or server roles to server-level roles for SQL Server security administration.

    .DESCRIPTION
        Grants server-level role membership to SQL logins or nests server roles within other server roles. Use this command when setting up security permissions, implementing role-based access control, or managing server-level privileges across multiple SQL Server instances. Supports both built-in roles (sysadmin, dbcreator, etc.) and custom server roles, so you don't have to manually assign permissions through SSMS or T-SQL scripts.

    .PARAMETER SqlInstance
        The target SQL Server instance or instances. This can be a collection and receive pipeline input to allow the function to be executed against multiple SQL Server instances.

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER ServerRole
        Specifies the server-level role(s) that will receive new members. Accepts both built-in roles (sysadmin, dbcreator, securityadmin, etc.) and custom server roles.
        Use this when you need to grant server-level permissions by adding logins or nesting roles within these target roles.

    .PARAMETER Login
        Specifies the SQL Server login(s) to be granted membership in the target server roles. Accepts Windows accounts, SQL logins, and Active Directory accounts.
        Use this when you need to give specific users or service accounts server-level permissions rather than nesting entire roles.

    .PARAMETER Role
        Specifies existing server-level role(s) to be nested as members within the target ServerRole(s). Creates a role hierarchy where one role inherits permissions from another.
        Use this when implementing role-based security designs where you want to group permissions through role membership rather than individual login assignments.

    .PARAMETER InputObject
        Accepts server role objects piped from Get-DbaServerRole or New-DbaServerRole commands. Allows you to chain commands together for workflow automation.
        Use this when you want to operate on roles retrieved by other dbatools commands rather than specifying role names as strings.

    .PARAMETER WhatIf
        Shows what would happen if the command were to run. No actions are actually performed.

    .PARAMETER Confirm
        Prompts you for confirmation before executing any changing operations within the command.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Role, Login
        Author: Shawn Melton (@wsmelton)

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Add-DbaServerRoleMember

    .OUTPUTS
        None

        This command does not return any objects. It performs administrative actions to add logins or roles to server-level roles and returns control to the caller. Use the -Verbose switch to see detailed information about the actions being performed, or the -WhatIf switch to preview what would be changed without making modifications.

    .EXAMPLE
        PS C:\> Add-DbaServerRoleMember -SqlInstance server1 -ServerRole dbcreator -Login login1

        Adds login1 to the dbcreator fixed server-level role on the instance server1.

    .EXAMPLE
        PS C:\> Add-DbaServerRoleMember -SqlInstance server1, sql2016 -ServerRole customrole -Login login1

        Adds login1 in customrole custom server-level role on the instance server1 and sql2016.

    .EXAMPLE
        PS C:\> Add-DbaServerRoleMember -SqlInstance server1 -ServerRole customrole -Role dbcreator

        Adds customrole custom server-level role to dbcreator fixed server-level role.

    .EXAMPLE
        PS C:\> $servers = Get-Content C:\servers.txt
        PS C:\> $servers | Add-DbaServerRoleMember -ServerRole sysadmin -Login login1

        Adds login1 to the sysadmin fixed server-level role in every server in C:\servers.txt.

    .EXAMPLE
        PS C:\> Add-DbaServerRoleMember -SqlInstance localhost -ServerRole bulkadmin, dbcreator -Login login1

        Adds login1 on the server localhost to the bulkadmin and dbcreator fixed server-level roles.

    .EXAMPLE
        PS C:\> $roles = Get-DbaServerRole -SqlInstance localhost -ServerRole bulkadmin, dbcreator
        PS C:\> $roles | Add-DbaServerRoleMember -Login login1

        Adds login1 on the server localhost to the bulkadmin and dbcreator fixed server-level roles.

    .EXAMPLE
        PS C:\ $logins = Get-Content C:\logins.txt
        PS C:\ $srvLogins = Get-DbaLogin -SqlInstance server1 -Login $logins
        PS C:\ New-DbaServerRole -SqlInstance server1 -ServerRole mycustomrole -Owner sa | Add-DbaServerRoleMember -Login $logins

        Adds all the logins found in C:\logins.txt to the newly created server-level role mycustomrole on server1.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param (
        [parameter(ValueFromPipeline)]
        [DbaInstance[]]$SqlInstance,
        [PSCredential]$SqlCredential,
        [parameter(ValueFromPipeline)]
        [string[]]$ServerRole,
        [string[]]$Login,
        [string[]]$Role,
        [parameter(ValueFromPipeline)]
        [object[]]$InputObject,
        [switch]$EnableException
    )

    begin {
        if (Test-Bound SqlInstance) {
            $InputObject = $SqlInstance
        }

        # Get-DbaServerRole returns every server role for an empty -ServerRole, as it comes from a lookup that found no role.
        # Only a -ServerRole given with the call is bound here, a piped role name is never empty.
        if ((Test-Bound ServerRole) -and -not ($ServerRole | Where-Object { $PSItem })) {
            Stop-Function -Message "-ServerRole names no server role, so no membership is changed."
            return
        }
    }
    process {
        if (Test-FunctionInterrupt) { return }

        # Checked here and not in begin, because a piped server role is not bound before process.
        if (-not $InputObject) {
            Stop-Function -Message "You must pipe in a ServerRole, Login, or specify a SqlInstance"
            return
        }

        # A piped string binds to -InputObject as well, but it is the name of an instance or, with -SqlInstance, of a server role.
        if ((Test-Bound SqlInstance) -and ($InputObject | Where-Object { $PSItem -is [string] })) {
            $InputObject = $SqlInstance
        }

        foreach ($inputItem in $InputObject) {
            $inputType = $inputItem.GetType().FullName

            if ((Test-Bound ServerRole -Not ) -and ($inputType -ne "Microsoft.SqlServer.Management.Smo.ServerRole")) {
                Stop-Function -Message "You must pipe in a ServerRole or specify a ServerRole."
                return
            }

            # A failed branch leaves the switch with continue, so the roles of the previous input must not be left over.
            $serverRoles = $null
            switch ($inputType) {
                "Dataplat.Dbatools.Parameter.DbaInstanceParameter" {
                    Write-Message -Level Verbose -Message "Processing DbaInstanceParameter through InputObject"
                    try {
                        $serverRoles = Get-DbaServerRole -SqlInstance $inputItem -SqlCredential $SqlCredential -ServerRole $ServerRole -EnableException
                    } catch {
                        Stop-Function -Message "Failure access $inputItem" -ErrorRecord $_ -Target $inputItem -Continue
                    }
                }
                "Microsoft.SqlServer.Management.Smo.Server" {
                    Write-Message -Level Verbose -Message "Processing Server through InputObject"
                    try {
                        $serverRoles = Get-DbaServerRole -SqlInstance $inputItem -SqlCredential $SqlCredential -ServerRole $ServerRole -EnableException
                    } catch {
                        Stop-Function -Message "Failure access $inputItem" -ErrorRecord $_ -Target $inputItem -Continue
                    }
                }
                "Microsoft.SqlServer.Management.Smo.ServerRole" {
                    Write-Message -Level Verbose -Message "Processing ServerRole through InputObject"
                    try {
                        $serverRoles = $inputItem
                    } catch {
                        Stop-Function -Message "Failure access $inputItem" -ErrorRecord $_ -Target $inputItem -Continue
                    }
                }
                default {
                    Stop-Function -Message "InputObject is not a server or role."
                    continue
                }
            }

            foreach ($sr in $serverRoles) {
                $instance = $sr.Parent
                # The members are compared as the server compares names, like the collections of SMO.
                $memberComparer = $instance.GetStringComparer()
                foreach ($l in $Login) {
                    $isMember = $false
                    foreach ($memberName in $sr.EnumMemberNames()) {
                        if ($memberComparer.Compare($memberName, $l) -eq 0) {
                            $isMember = $true
                            break
                        }
                    }
                    if ($isMember) {
                        Write-Message -Level Warning -Message "Login $l is already a member in server-level role: $sr"
                        continue
                    } else {
                        if ($PSCmdlet.ShouldProcess($instance, "Adding login $l to server-level role: $sr")) {
                            Write-Message -Level Verbose -Message "Adding login $l to server-level role: $sr on $instance"
                            try {
                                $sr.AddMember($l)
                            } catch {
                                Stop-Function -Message "Failure adding $l on $instance" -ErrorRecord $_ -Target $sr
                            }
                        }
                    }
                }
                foreach ($r in $Role) {
                    try {
                        # The server of the role, so that -Role also works for a piped server role.
                        $splatRoleLookup = @{
                            SqlInstance     = $instance
                            ServerRole      = $r
                            EnableException = $true
                        }
                        $isServerRole = Get-DbaServerRole @splatRoleLookup
                    } catch {
                        Stop-Function -Message "Failure access $instance" -ErrorRecord $_ -Target $instance
                        continue
                    }
                    if (-not $isServerRole) {
                        Write-Message -Level Warning -Message "$r server-level role was not found on $instance"
                        continue
                    }
                    if ($PSCmdlet.ShouldProcess($instance, "Adding role $r to server-level role: $sr")) {
                        Write-Message -Level Verbose -Message "Adding role $r to server-level role: $sr on $instance"
                        try {
                            $sr.AddMembershipToRole($r)
                        } catch {
                            Stop-Function -Message "Failure adding $r on $instance" -ErrorRecord $_ -Target $sr
                        }
                    }
                }
            }
        }
    }
}