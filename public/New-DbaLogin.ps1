function New-DbaLogin {
    <#
    .SYNOPSIS
        Creates SQL Server logins for authentication with configurable security policies and mapping options

    .DESCRIPTION
        Creates new SQL Server logins supporting Windows Authentication, SQL Authentication, certificate-mapped, asymmetric key-mapped, and Azure AD authentication. Handles password policies, expiration settings, SID preservation for migration scenarios, and credential mapping. Can copy existing logins between instances while preserving or modifying security settings, making it essential for user provisioning, migration projects, and security standardization across environments.

    .PARAMETER SqlInstance
        The target SQL Server(s)

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Login
        Specifies the name or names of the logins to create. Accepts arrays for bulk login creation.
        Use domain\username format for Windows Authentication logins, or simple names for SQL Server logins.

    .PARAMETER SecurePassword
        Sets the password for SQL Server Authentication logins as a secure string object.
        Required for new SQL logins unless using HashedPassword or copying from existing login objects.

    .PARAMETER HashedPassword
        Provides a pre-hashed password string for SQL Server logins, allowing password preservation during migrations.
        Use this when copying logins between instances while maintaining the original password hash.

    .PARAMETER InputObject
        Accepts login objects piped from Get-DbaLogin for copying existing logins to new instances.
        Preserves login properties including passwords, SIDs, and security settings from the source login.

    .PARAMETER LoginRenameHashtable
        Maps original login names to new names when piping login objects between instances.
        Use format @{'OldLoginName' = 'NewLoginName'} to rename logins during the copy process.

    .PARAMETER MapToCertificate
        Associates the login with a specific certificate for certificate-based authentication.
        Specify the certificate name that exists in the master database for secure key-based login access.

    .PARAMETER MapToAsymmetricKey
        Links the login to an asymmetric key for public key authentication scenarios.
        Provide the asymmetric key name from master database to enable cryptographic login authentication.

    .PARAMETER MapToCredential
        Connects the login to a server credential for accessing external resources or delegation scenarios.
        Specify the credential name to associate with the login for extended authentication capabilities.

    .PARAMETER Sid
        Forces a specific Security Identifier (SID) for the login instead of generating a new one.
        Essential for login migrations to preserve user-database mappings and avoid orphaned users.

    .PARAMETER DefaultDatabase
        Sets the initial database context when the login connects to SQL Server.
        Defaults to master if not specified; useful for directing users to their primary working database.

    .PARAMETER Language
        Configures the default language for the login's SQL Server session messages and formatting.
        Affects date formats, error messages, and other locale-specific behaviors for the login.

    .PARAMETER PasswordExpirationEnabled
        Enforces Windows password expiration policy for SQL Server logins when combined with password policy enforcement.
        Requires PasswordPolicyEnforced to be enabled; helps maintain consistent password aging across systems.

    .PARAMETER PasswordPolicyEnforced
        Applies Windows password complexity requirements to SQL Server logins including length and character variety.
        Recommended for security compliance; works with domain password policies when available.

    .PARAMETER PasswordMustChange
        Forces the user to set a new password on their first login attempt after account creation.
        Automatically enables password policy and expiration enforcement as prerequisites for this security feature.

    .PARAMETER Disabled
        Creates the login in a disabled state, preventing authentication until manually enabled.
        Useful for preparing accounts before users need access or temporarily suspending login capabilities.

    .PARAMETER DenyWindowsLogin
        Blocks Windows Authentication login access while preserving the login definition for future use.
        Creates the login but prevents actual authentication; often used for security policy enforcement.

    .PARAMETER NewSid
        Generates fresh SIDs when copying logins to the same instance or when SID conflicts exist.
        Prevents SID collision errors during login duplication and ensures unique security identifiers.

    .PARAMETER ExternalProvider
        Configures the login for Microsoft Entra authentication in Azure SQL Database, Azure SQL Managed Instance, or SQL Server 2022 and later.
        Use with Microsoft Entra user principal names or service principal names supported by the target platform.

    .PARAMETER Force
        Removes any existing login with the same name before creating the new one. If the new login cannot be created, the existing one is kept.
        Allows overwriting existing logins without manual cleanup; use carefully to avoid unintended access loss.

    .PARAMETER WhatIf
        Shows what would happen if the command were to run. No actions are actually performed

    .PARAMETER Confirm
        Prompts you for confirmation before executing any changing operations within the command

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Login
        Author: Kirill Kravtsov (@nvarscar)

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/New-DbaLogin

    .OUTPUTS
        Microsoft.SqlServer.Management.Smo.Login

        Returns one Login object for each login successfully created on the specified SQL Server instance(s). The Login object contains all configuration and security properties for the newly created login.

        Default display properties (via Select-DefaultView):
        - ComputerName: The computer name of the SQL Server instance
        - InstanceName: The SQL Server instance name
        - SqlInstance: The full SQL Server instance name (computer\instance)
        - Name: The login account name
        - LoginType: The type of login (SqlLogin, WindowsUser, WindowsGroup, Certificate, AsymmetricKey, ExternalUser, or ExternalGroup)
        - CreateDate: DateTime when the login was created
        - LastLogin: DateTime of the most recent connection (null if never connected or SQL Server 2000)
        - HasAccess: Boolean indicating if the login has permission to connect
        - IsLocked: Boolean indicating if the login is currently locked due to failed authentication attempts
        - IsDisabled: Boolean indicating if the login is disabled
        - MustChangePassword: Boolean indicating if the login must change password on next connection

        Additional properties always available (from SMO Login object):
        - SidString: Hexadecimal string representation of the login's Security Identifier (SID)
        - Sid: Binary Security Identifier of the login
        - DefaultDatabase: The default database for the login when connecting
        - Language: The default language for the login's SQL Server session
        - LoginMode: The authentication mode for the login
        - PasswordExpirationEnabled: Boolean indicating if password expiration policy is enforced
        - PasswordPolicyEnforced: Boolean indicating if Windows password complexity requirements are enforced
        - DenyWindowsLogin: Boolean indicating if Windows Authentication is denied for this login
        - IsSystemObject: Boolean indicating if the login is a system object
        - IsExpired: Boolean indicating if the SQL Server login password has expired (SQL Server 2008+)

        All properties from the base SMO Login object are accessible using Select-Object *.

    .EXAMPLE
        PS C:\> New-DbaLogin -SqlInstance Server1,Server2 -Login Newlogin

        You will be prompted to securely enter the password for a login [Newlogin]. The login would be created on servers Server1 and Server2 with default parameters.

    .EXAMPLE
        PS C:\> $securePassword = Read-Host "Input password" -AsSecureString
        PS C:\> New-DbaLogin -SqlInstance Server1\sql1 -Login Newlogin -SecurePassword $securePassword -PasswordPolicyEnforced -PasswordExpirationEnabled

        Creates a login on Server1\sql1 with a predefined password. The login will have password and expiration policies enforced onto it.

    .EXAMPLE
        PS C:\> Get-DbaLogin -SqlInstance sql1 -Login Oldlogin | New-DbaLogin -SqlInstance sql1 -LoginRenameHashtable @{Oldlogin = 'Newlogin'} -Force -NewSid -Disabled:$false

        Copies a login [Oldlogin] to the same instance sql1 with the same parameters (including password). New login will have a new sid, a new name [Newlogin] and will not be disabled. Existing login [Newlogin] will be removed prior to creation.

    .EXAMPLE
        PS C:\> Get-DbaLogin -SqlInstance sql1 -Login Login1,Login2 | New-DbaLogin -SqlInstance sql2 -PasswordPolicyEnforced -PasswordExpirationEnabled -DefaultDatabase tempdb -Disabled

        Copies logins [Login1] and [Login2] from instance sql1 to instance sql2, but enforces password and expiration policies for the new logins. New logins will also have a default database set to [tempdb] and will be created in a disabled state.

    .EXAMPLE
        PS C:\> New-DbaLogin -SqlInstance sql1 -Login domain\user

        Creates a new Windows Authentication backed login on sql1. The login will be part of the public server role.

    .EXAMPLE
        PS C:\> New-DbaLogin -SqlInstance sql1 -Login domain\user1, domain\user2 -DenyWindowsLogin

        Creates two new Windows Authentication backed login on sql1. The logins would be denied from logging in.

    .EXAMPLE
        PS C:\> New-DbaLogin -SqlInstance sql1 -Login "claudio@********.onmicrosoft.com" -ExternalProvider

        Creates a new login named 'claudio@********.onmicrosoft.com' mapped to Azure Active Directory (AAD).
    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = "Password", ConfirmImpact = "Low")]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute("PSAvoidUsingPlainTextForPassword", "", Justification = "For Parameters Password and MapToCredential")]
    param (
        [parameter(Mandatory, Position = 1)]
        [DbaInstanceParameter[]]$SqlInstance,
        [PSCredential]$SqlCredential,
        [Alias("Name", "LoginName")]
        [parameter(ParameterSetName = "Password", Position = 2)]
        [parameter(ParameterSetName = "PasswordHash")]
        [parameter(ParameterSetName = "MapToCertificate")]
        [parameter(ParameterSetName = "MapToAsymmetricKey")]
        [string[]]$Login,
        [parameter(ValueFromPipeline)]
        [parameter(ParameterSetName = "Password")]
        [parameter(ParameterSetName = "PasswordHash")]
        [parameter(ParameterSetName = "MapToCertificate")]
        [parameter(ParameterSetName = "MapToAsymmetricKey")]
        [object[]]$InputObject,
        [Alias("Rename")]
        [hashtable]$LoginRenameHashtable,
        [parameter(ParameterSetName = "Password", Position = 3)]
        [Alias("Password")]
        [Security.SecureString]$SecurePassword,
        [Alias("Hash", "PasswordHash")]
        [parameter(ParameterSetName = "PasswordHash")]
        [string]$HashedPassword,
        [parameter(ParameterSetName = "MapToCertificate")]
        [string]$MapToCertificate,
        [parameter(ParameterSetName = "MapToAsymmetricKey")]
        [string]$MapToAsymmetricKey,
        [string]$MapToCredential,
        [object]$Sid,
        [Alias("DefaultDB")]
        [parameter(ParameterSetName = "Password")]
        [parameter(ParameterSetName = "PasswordHash")]
        [string]$DefaultDatabase,
        [parameter(ParameterSetName = "Password")]
        [parameter(ParameterSetName = "PasswordHash")]
        [string]$Language,
        [Alias("Expiration", "CheckExpiration")]
        [parameter(ParameterSetName = "Password")]
        [parameter(ParameterSetName = "PasswordHash")]
        [switch]$PasswordExpirationEnabled,
        [Alias("Policy", "CheckPolicy")]
        [parameter(ParameterSetName = "Password")]
        [parameter(ParameterSetName = "PasswordHash")]
        [switch]$PasswordPolicyEnforced,
        [Alias("MustChange")]
        [parameter(ParameterSetName = "Password")]
        [switch]$PasswordMustChange,
        [Alias("Disable")]
        [switch]$Disabled,
        [switch]$DenyWindowsLogin,
        [switch]$NewSid,
        [switch]$ExternalProvider,
        [switch]$Force,
        [switch]$EnableException
    )

    begin {
        if ($Force) { $ConfirmPreference = 'none' }

        if ($Sid) {
            if ($Sid.GetType().Name -ne 'Byte[]') {
                foreach ($symbol in ("$Sid" -replace "^0x", "").ToCharArray()) {
                    if ($symbol -notin "0123456789ABCDEF".ToCharArray()) {
                        Stop-Function -Message "Sid has invalid character '$symbol', cannot proceed." -Category InvalidArgument -EnableException $EnableException
                        return
                    }
                }
                $Sid = Convert-HexStringToByte $Sid
            }
        }

        if ($HashedPassword) {
            if ($HashedPassword.GetType().Name -eq 'Byte[]') {
                $HashedPassword = Convert-ByteToHexString $HashedPassword
            }
        }
    }

    process {
        if (Test-FunctionInterrupt) { return }

        #At least one of those should be specified
        if (!($Login -or $InputObject)) {
            Stop-Function -Message "No logins have been specified." -Category InvalidArgument -EnableException $EnableException
            Return
        }

        if ($PasswordMustChange -and (-not $SecurePassword)) {
            Stop-Function -Message "You need to specified -SecurePassword when using -PasswordMustChange parameter." -Category InvalidArgument -EnableException $EnableException
            Return
        }

        $loginCollection = @()
        if ($InputObject) {
            $loginCollection += $InputObject
            if ($Login) {
                Stop-Function -Message "Parameter -Login is not supported when processing objects from -InputObject. If you need to rename the logins, please use -LoginRenameHashtable." -Category InvalidArgument -EnableException $EnableException
                Return
            }
        } else {
            $loginCollection += $Login
        }
        foreach ($instance in $SqlInstance) {
            try {
                $server = Connect-DbaInstance -SqlInstance $instance -SqlCredential $SqlCredential
            } catch {
                Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $instance -Continue
            }

            foreach ($loginItem in $loginCollection) {
                $usedTsql = $false
                #check if $loginItem is an SMO Login object
                if ($loginItem.GetType().Name -eq 'Login') {
                    #Get all the necessary fields
                    $loginName = $loginItem.Name
                    $loginType = $loginItem.LoginType
                    $currentSid = $loginItem.Sid
                    $currentDefaultDatabase = $loginItem.DefaultDatabase
                    $currentLanguage = $loginItem.Language
                    $currentPasswordExpirationEnabled = $loginItem.PasswordExpirationEnabled
                    $currentPasswordPolicyEnforced = $loginItem.PasswordPolicyEnforced
                    $currentPasswordMustChange = $loginItem.MustChangePassword
                    $currentDisabled = $loginItem.IsDisabled
                    $currentDenyWindowsLogin = $loginItem.DenyWindowsLogin
                    #Get previous password
                    if ($loginType -eq 'SqlLogin' -and !($SecurePassword -or $HashedPassword)) {
                        $sourceServer = $loginItem.Parent
                        switch ($sourceServer.versionMajor) {
                            0 { $sql = "SELECT CONVERT(VARBINARY(256),password) AS hashedpass FROM master.dbo.syslogins WHERE loginname='$loginName'" }
                            8 { $sql = "SELECT CONVERT(VARBINARY(256),password) AS hashedpass FROM dbo.syslogins WHERE name='$loginName'" }
                            9 { $sql = "SELECT CONVERT(VARBINARY(256),password_hash) AS hashedpass FROM sys.sql_logins WHERE name='$loginName'" }
                            default {
                                $sql = "SELECT CAST(CONVERT(VARCHAR(256), CAST(LOGINPROPERTY(name,'PasswordHash')
                                    AS VARBINARY(256)), 1) AS NVARCHAR(MAX)) AS hashedpass
                                    FROM sys.server_principals
                                    WHERE principal_id = $($loginItem.id)"
                            }
                        }

                        try {
                            $hashedPass = $sourceServer.ConnectionContext.ExecuteScalar($sql)
                        } catch {
                            # Same query as above, so it runs on the connection as well. Going through the
                            # master database would leave the connection of the caller there. See #10555.
                            $hashedPassDt = $sourceServer.ConnectionContext.ExecuteWithResults($sql)
                            $hashedPass = $hashedPassDt.Tables[0].Rows[0].Item(0)
                        }

                        if ($hashedPass.GetType().Name -ne "String") {
                            $hashedPass = Convert-ByteToHexString $hashedPass
                        }
                        $currentHashedPassword = $hashedPass
                    }

                    #Get cryptography and attached credentials
                    if ($loginType -eq 'AsymmetricKey') {
                        $currentAsymmetricKey = $loginItem.AsymmetricKey
                    }
                    if ($loginType -eq 'Certificate') {
                        $currentCertificate = $loginItem.Certificate
                    }
                    $currentCredential = $null
                    #This method or property is accessible only while working with SQL Server 2008 or later.
                    if ($sourceServer.versionMajor -gt 9) {
                        if ($loginItem.EnumCredentials()) {
                            $currentCredential = $loginItem.EnumCredentials()
                        }
                    }
                } else {
                    $loginName = $loginItem
                    $currentSid = $currentDefaultDatabase = $currentLanguage = $currentPasswordExpirationEnabled = $currentAsymmetricKey = $currentCertificate = $currentCredential = $currentDisabled = $currentPasswordPolicyEnforced = $currentDenyWindowsLogin = $null

                    if ($PsCmdlet.ParameterSetName -eq "MapToCertificate") { $loginType = 'Certificate' }
                    elseif ($PsCmdlet.ParameterSetName -eq "MapToAsymmetricKey") { $loginType = 'AsymmetricKey' }
                    elseif ($ExternalProvider) { $loginType = 'ExternalUser' } # Before 'SqlLogin' check otherwise will assume it's a SqlLogin and will rquest pwd
                    elseif ($loginItem.IndexOf('\') -eq -1) { $loginType = 'SqlLogin' }
                    else { $loginType = 'WindowsUser' }
                }

                if ((-not $server.IsAzure) -and ($server.LoginMode -ne [Microsoft.SqlServer.Management.Smo.ServerLoginMode]::Mixed) -and ($loginType -eq 'SqlLogin')) {
                    Write-Message -Level Warning -Message "$instance does not have Mixed Mode enabled. [$loginName] is an SQL Login. Enable mixed mode authentication after the migration completes to use this type of login."
                }

                if ($Sid) {
                    $currentSid = $Sid
                }
                if ($DefaultDatabase) {
                    $currentDefaultDatabase = $DefaultDatabase
                }
                if ($Language) {
                    $currentLanguage = $Language
                }
                if ($PSBoundParameters.Keys -contains 'PasswordExpirationEnabled') {
                    $currentPasswordExpirationEnabled = $PasswordExpirationEnabled
                }
                if ($PSBoundParameters.Keys -contains 'PasswordPolicyEnforced') {
                    $currentPasswordPolicyEnforced = $PasswordPolicyEnforced
                }
                if ($PSBoundParameters.Keys -contains 'PasswordMustChange') {
                    $currentPasswordMustChange = $PasswordMustChange
                    # Enforce Expiration and Policy properties as they are needed when we want to use "Must Change" property
                    Write-Message -Level Verbose -Message "Forcing 'Expiration' and 'Policy' properties to 'ON' because MustChange was specified."
                    $currentPasswordExpirationEnabled = $true
                    $currentPasswordPolicyEnforced = $true
                }
                if ($PSBoundParameters.Keys -contains 'MapToAsymmetricKey') {
                    $currentAsymmetricKey = $MapToAsymmetricKey
                }
                if ($PSBoundParameters.Keys -contains 'MapToCertificate') {
                    $currentCertificate = $MapToCertificate
                }
                if ($PSBoundParameters.Keys -contains 'MapToCredential') {
                    $currentCredential = $MapToCredential
                }
                if ($PSBoundParameters.Keys -contains 'Disabled') {
                    $currentDisabled = $Disabled
                }
                if (Test-Bound -Parameter DenyWindowsLogin) {
                    $currentDenyWindowsLogin = $DenyWindowsLogin
                }

                #Apply renaming if necessary
                if ($LoginRenameHashtable.Keys -contains $loginName) {
                    $loginName = $LoginRenameHashtable[$loginName]
                }

                #Requesting password if required
                if ($loginItem.GetType().Name -ne 'Login' -and $loginType -eq 'SqlLogin' -and !($SecurePassword -or $HashedPassword)) {
                    $SecurePassword = Read-Host -AsSecureString -Prompt "Enter a new password for the SQL Server login(s)"
                }

                # Azure SQL Database needs the password itself. This has to be checked before -Force drops an existing login.
                if ($server.DatabaseEngineType -eq "SqlAzureDatabase" -and $loginType -eq "SqlLogin" -and -not $SecurePassword) {
                    Stop-Function -Message "Azure SQL Database does not accept a hashed password. Use -SecurePassword to create login $loginName on $instance." -Target $loginName -Continue
                }

                $dropExistingLogin = $false
                #verify if login exists on the server
                if (($existingLogin = $server.Logins[$loginName])) {
                    if ($force) {
                        if ($Pscmdlet.ShouldProcess($existingLogin, "Dropping existing login $loginName on $instance because -Force was used")) {
                            $dropExistingLogin = $true
                        }
                    } else {
                        Stop-Function -Message "Login $loginName already exists on $instance and -Force was not specified" -Target $loginName -Continue
                    }
                }


                if ($Pscmdlet.ShouldProcess($SqlInstance, "Creating login $loginName on $instance")) {
                    $replaceOpen = $false
                    $ownsTransaction = $false
                    try {
                        if ($dropExistingLogin) {
                            # One transaction for the drop and the create, so the existing login is still there when the
                            # new one cannot be created.
                            # The connection can come from the caller with a transaction of its own. A rollback would take
                            # back the work of the caller as well, so inside that transaction the statements are only taken
                            # back to a savepoint.
                            $ownsTransaction = $server.ConnectionContext.ExecuteScalar("SELECT @@TRANCOUNT") -eq 0
                            if ($ownsTransaction) {
                                $server.ConnectionContext.BeginTransaction()
                            } else {
                                $null = $server.ConnectionContext.ExecuteNonQuery("SAVE TRANSACTION dbatools_NewDbaLogin")
                            }
                            $replaceOpen = $true
                            try {
                                $existingLogin.Drop()
                            } catch {
                                Stop-Function -Message "Could not remove existing login $loginName on $instance, skipping." -Target $loginName -ErrorRecord $_ -Continue
                            }
                        }

                        $quotedLoginName = "[" + $loginName.Replace("]", "]]") + "]"
                        $quotedDefaultDatabase = "[" + "$currentDefaultDatabase".Replace("]", "]]") + "]"
                        $quotedLanguage = "[" + "$currentLanguage".Replace("]", "]]") + "]"
                        $newLogin = New-Object Microsoft.SqlServer.Management.Smo.Login($server, $loginName)
                        $newLogin.LoginType = $loginType

                        $withParams = ""
                        $externalProviderAlterParams = ""

                        if ($loginType -eq 'SqlLogin' -and $currentSid -and !$NewSid) {
                            Write-Message -Level Verbose -Message "Setting $loginName SID"
                            $withParams += ", SID = " + (Convert-ByteToHexString $currentSid)
                            $newLogin.Set_Sid($currentSid)
                        }

                        if ($loginType -in ("WindowsUser", "WindowsGroup", "SqlLogin", "ExternalUser", "ExternalGroup")) {
                            if ($currentDefaultDatabase) {
                                Write-Message -Level Verbose -Message "Setting $loginName default database to $currentDefaultDatabase"
                                if ($loginType -in ("ExternalUser", "ExternalGroup")) {
                                    $externalProviderAlterParams += ", DEFAULT_DATABASE = $quotedDefaultDatabase"
                                } else {
                                    $withParams += ", DEFAULT_DATABASE = $quotedDefaultDatabase"
                                }
                                $newLogin.DefaultDatabase = $currentDefaultDatabase
                            }

                            if ($currentLanguage) {
                                Write-Message -Level Verbose -Message "Setting $loginName language to $currentLanguage"
                                if ($loginType -in ("ExternalUser", "ExternalGroup")) {
                                    $externalProviderAlterParams += ", DEFAULT_LANGUAGE = $quotedLanguage"
                                } else {
                                    $withParams += ", DEFAULT_LANGUAGE = $quotedLanguage"
                                }
                                $newLogin.Language = $currentLanguage
                            }

                            #CHECK_EXPIRATION: default - OFF
                            if ($currentPasswordExpirationEnabled) {
                                $withParams += ", CHECK_EXPIRATION = ON"
                                $newLogin.PasswordExpirationEnabled = $true
                            } elseif ($loginType -eq 'SqlLogin') {
                                $withParams += ", CHECK_EXPIRATION = OFF"
                                $newLogin.PasswordExpirationEnabled = $false
                            }

                            #CHECK_POLICY: default - ON
                            if ($currentPasswordPolicyEnforced) {
                                $withParams += ", CHECK_POLICY = ON"
                                $newLogin.PasswordPolicyEnforced = $true
                            } elseif ($loginType -eq 'SqlLogin') {
                                $withParams += ", CHECK_POLICY = OFF"
                                $newLogin.PasswordPolicyEnforced = $false
                            }

                            # DENY CONNECT SQL
                            if ($currentDenyWindowsLogin) {
                                Write-Message -Level VeryVerbose -Message "Setting $loginName DenyWindowsLogin to $currentDenyWindowsLogin"
                                $newLogin.DenyWindowsLogin = $currentDenyWindowsLogin
                            }

                            #Generate hashed password if necessary
                            if ($SecurePassword) {
                                $currentHashedPassword = Get-PasswordHash $SecurePassword $server.versionMajor
                            } elseif ($HashedPassword) {
                                $currentHashedPassword = $HashedPassword
                            }
                        } elseif ($loginType -eq 'AsymmetricKey') {
                            $newLogin.AsymmetricKey = $currentAsymmetricKey
                        } elseif ($loginType -eq 'Certificate') {
                            $newLogin.Certificate = $currentCertificate
                        }

                        #Add credential
                        if ($currentCredential) {
                            $withParams += ", CREDENTIAL = [" + "$currentCredential".Replace("]", "]]") + "]"
                        }

                        Write-Message -Level Verbose -Message "Adding as login type $loginType"

                        $credentialFailed = $false
                        # Attempt to add login using SMO, then T-SQL
                        try {
                            if ($loginType -in ("WindowsUser", "WindowsGroup", "AsymmetricKey", "Certificate", "ExternalUser", "ExternalGroup")) {
                                if ($withParams) { $withParams = " WITH " + $withParams.TrimStart(',') }
                                $newLogin.Create()
                            } elseif ($loginType -eq "SqlLogin") {
                                $newLogin.Create($currentHashedPassword, [Microsoft.SqlServer.Management.Smo.LoginCreateOptions]::IsHashed)
                            }
                            $newLogin.Refresh()

                            #Adding credential
                            if ($currentCredential) {
                                try {
                                    $newLogin.AddCredential($currentCredential)
                                } catch {
                                    $credentialFailed = $true
                                    $newLogin.Drop()
                                    Stop-Function -Message "Failed to add $loginName to $instance." -Category InvalidOperation -ErrorRecord $_ -Target $instance -Continue
                                }
                            }
                            Write-Message -Level Verbose -Message "Successfully added $loginName to $instance."
                        } catch {
                            if ($credentialFailed) {
                                # With EnableException the failure ends up here. The T-SQL below would create the login without the credential.
                                throw
                            }
                            Write-Message -Level Verbose -Message "Failed to create $loginName on $instance using SMO, trying T-SQL."
                            try {
                                if ($loginType -eq 'AsymmetricKey') { $sql = "CREATE LOGIN $quotedLoginName FROM ASYMMETRIC KEY [" + "$currentAsymmetricKey".Replace("]", "]]") + "]" }
                                elseif ($loginType -eq 'Certificate') { $sql = "CREATE LOGIN $quotedLoginName FROM CERTIFICATE [" + "$currentCertificate".Replace("]", "]]") + "]" }
                                elseif ($loginType -eq 'SqlLogin' -and $server.DatabaseEngineType -eq 'SqlAzureDatabase') {
                                    # Azure SQL doesn't support HASHED so we have to dump out the plain text password :(
                                    $escapedPassword = ($SecurePassword | ConvertFrom-SecurePass) -replace "'", "''"
                                    $sql = "CREATE LOGIN $quotedLoginName WITH PASSWORD = N'$escapedPassword'"
                                } elseif ($loginType -in ('ExternalUser', 'ExternalGroup') -and ($server.DatabaseEngineType -eq 'SqlAzureDatabase' -or $server.DatabaseEngineEdition -eq 'SqlManagedInstance' -or $server.VersionMajor -ge 16)) {
                                    # Azure SQL DB, Azure SQL Managed Instance, and SQL Server 2022+ support FROM EXTERNAL PROVIDER syntax
                                    $sql = "CREATE LOGIN $quotedLoginName FROM EXTERNAL PROVIDER"
                                } elseif ($loginType -eq 'SqlLogin' ) {
                                    $sql = "CREATE LOGIN $quotedLoginName WITH PASSWORD = $currentHashedPassword HASHED" + $withParams
                                } else {
                                    $sql = "CREATE LOGIN $quotedLoginName FROM WINDOWS" + $withParams
                                }
                                $null = $server.Query($sql)
                                $newLogin = $server.logins[$loginName]
                                Write-Message -Level Verbose -Message "Successfully added $loginName to $instance."
                                $usedTsql = $true
                            } catch {
                                Stop-Function -Message "Failed to add $loginName to $instance." -Category InvalidOperation -ErrorRecord $_ -Target $instance -Continue
                            }
                        }

                        if ($usedTsql -and $loginType -in ("ExternalUser", "ExternalGroup") -and $externalProviderAlterParams) {
                            try {
                                $sql = "ALTER LOGIN $quotedLoginName WITH " + $externalProviderAlterParams.TrimStart(',').Trim()
                                $null = $server.Query($sql)
                                $newLogin = $server.Logins[$loginName]
                            } catch {
                                Stop-Function -Message "Failed to configure $loginName on $instance after creation." -Category InvalidOperation -ErrorRecord $_ -Target $instance -Continue
                            }
                        }

                        #Process the Disabled property
                        if ($currentDisabled) {
                            try {
                                $newLogin.Disable()
                                Write-Message -Level Verbose -Message "Login $loginName has been disabled on $instance."
                            } catch {
                                Write-Message -Level Verbose -Message "Failed to disable $loginName on $instance using SMO, trying T-SQL."
                                try {
                                    $sql = "ALTER LOGIN $quotedLoginName DISABLE"
                                    $null = $server.Query($sql)
                                    Write-Message -Level Verbose -Message "Login $loginName has been disabled on $instance."
                                    $usedTsql = $true
                                } catch {
                                    Stop-Function -Message "Failed to disable $loginName on $instance." -Category InvalidOperation -ErrorRecord $_ -Target $instance -Continue
                                }
                            }
                        }
                        #Process the DenyWindowsLogin property
                        if ($currentDenyWindowsLogin -ne $newLogin.DenyWindowsLogin) {
                            try {
                                $newLogin.DenyWindowsLogin = $currentDenyWindowsLogin
                                $newLogin.Alter()
                                Write-Message -Level Verbose -Message "Login $loginName has been denied from logging in on $instance."
                            } catch {
                                Write-Message -Level Verbose -Message "Failed to deny from logging in $loginName on $instance using SMO, trying T-SQL."
                                try {
                                    $sql = "DENY CONNECT SQL TO $quotedLoginName"
                                    $null = $server.Query($sql)
                                    Write-Message -Level Verbose -Message "Login $loginName has been denied from logging in on $instance."
                                    $usedTsql = $true
                                } catch {
                                    Stop-Function -Message "Failed to set deny windows login priviledge $loginName on $instance." -Category InvalidOperation -ErrorRecord $_ -Target $instance -Continue
                                }
                            }
                        }

                        #Process the MustChangePassword property
                        if ($null -ne $currentPasswordMustChange -and $currentPasswordMustChange -ne $newLogin.MustChangePassword) {
                            try {
                                $newLogin.ChangePassword($SecurePassword, $true, $true)
                                Write-Message -Level Verbose -Message "Login $loginName has been marked as must change password."

                                # We need to refresh login after ChangePassword. Otherwise, MustChangePassword will appear as False
                                $server.Logins[$loginName].Refresh()
                            } catch {
                                Write-Message -Level Verbose -Message "Failed to marked as must change password in $loginName on $instance using SMO."
                            }
                        }

                        # Only now, so a login that could not be disabled or denied does not take the place of the existing one.
                        if ($replaceOpen) {
                            if ($ownsTransaction) {
                                $server.ConnectionContext.CommitTransaction()
                            }
                            $replaceOpen = $false
                        }

                        #Display results
                        # If we ever used T-SQL, the smo is some times not up to date and should be refreshed
                        if ($usedTsql) {
                            $server.Logins.Refresh()
                        }

                        Add-TeppCacheItem -SqlInstance $server -Type login -Name $loginName

                        if ($server.DatabaseEngineType -eq "SqlAzureDatabase") {
                            # Get-DbaLogin does not support Azure SQL Database, so the login is returned in the same form here.
                            $newLogin = $server.Logins[$loginName]
                            $azureLoginProperties = @{
                                ComputerName = $server.ComputerName
                                InstanceName = $server.ServiceName
                                SqlInstance  = $server.DomainInstanceName
                                LastLogin    = $null
                                SidString    = Convert-ByteToHexString $newLogin.Sid
                            }
                            $newLogin | Add-Member -NotePropertyMembers $azureLoginProperties -Force
                            Select-DefaultView -InputObject $newLogin -Property ComputerName, InstanceName, SqlInstance, Name, LoginType, CreateDate, LastLogin, HasAccess, IsLocked, IsDisabled, MustChangePassword
                        } else {
                            Get-DbaLogin -SqlInstance $server -Login $loginName
                        }

                    } catch {
                        Stop-Function -Message "Failed to create login $loginName on $instance." -Target $credential -InnerErrorRecord $_ -Continue
                    } finally {
                        # Also reached when the pipeline is stopped.
                        if ($replaceOpen) {
                            try {
                                if ($ownsTransaction) {
                                    $server.ConnectionContext.RollBackTransaction()
                                } elseif ($server.ConnectionContext.ExecuteScalar("SELECT XACT_STATE()") -eq 1) {
                                    # Back to the savepoint only. A transaction of the caller that can no longer commit can
                                    # only be rolled back as a whole, and that is up to the caller.
                                    $null = $server.ConnectionContext.ExecuteNonQuery("ROLLBACK TRANSACTION dbatools_NewDbaLogin")
                                }
                                $server.Logins.Refresh()
                                Write-Message -Level Verbose -Message "The existing login $loginName on $instance was kept."
                            } catch {
                                Write-Message -Level Warning -Message "Could not roll back the transaction on $instance, check login $loginName | $PSItem"
                            }
                        }
                    }
                }
            }
        }
    }
}