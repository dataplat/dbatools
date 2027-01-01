function Copy-DbaDbMail {
    <#
    .SYNOPSIS
        Copies Database Mail configuration including profiles, accounts, mail servers and settings between SQL Server instances.

    .DESCRIPTION
        Migrates the complete Database Mail setup from a source SQL Server to one or more destination servers. This includes mail profiles (which group accounts for specific purposes), mail accounts (SMTP configurations), mail servers (SMTP server details and credentials), and global configuration values like account retry attempts and maximum file size.

        Database Mail is commonly used for automated alerts, backup notifications, job failure reports, and maintenance notifications. This function saves significant manual configuration time when setting up new servers, standardizing mail configurations across environments, or migrating to new hardware.

        The function preserves all SMTP authentication details including encrypted passwords, handles name conflicts with optional force replacement, and can enable Database Mail on the destination if it's enabled on the source. You can migrate specific component types or the entire configuration in one operation.

        Decrypting the stored passwords requires DAC access to the source instance and Windows administrator access to the source host. On SQL Server Express, the DAC is not available unless the instance is started with trace flag 7806.

        The command opens or reuses the dedicated admin connection (DAC) from the machine it runs on. When that machine is different from the source host, enable remote admin connections on the source instance (Set-DbaSpConfigure -SqlInstance <source instance> -Name RemoteDacConnectionsEnabled -Value 1) and make the DAC TCP listener reachable from that machine. SQL Server listens for the DAC on TCP port 1434 when that port is available; otherwise it assigns a port during startup. Check the SQL Server error log for the active DAC port.

        The service master key is read and unprotected on the source Windows host. When the source host is remote, this uses PowerShell remoting. When the command runs directly on the source host, everything runs locally, so remote admin connections and PowerShell remoting are not required.

        To do without remote admin connections and a reachable DAC port, set the configuration commands.passworddecryption.dac to Local (Set-DbatoolsConfig -FullName commands.passworddecryption.dac -Value Local). The command then opens no DAC itself, and the passwords are read over a DAC on the source host, through PowerShell remoting like the service master key. That DAC uses Windows authentication as the remoting identity (-Credential, or the current user), which must be sysadmin on the source instance; -SourceSqlCredential is not used for it. When the command runs on the source host itself, nothing goes through PowerShell remoting and -Credential is not used: the DAC opens as the current user, as the service master key is read. To open it there with -SourceSqlCredential, keep the default Remote, which on the source host itself uses ADMIN:localhost and needs no remote admin connections either. A failover cluster instance still needs remote admin connections enabled. A DAC that is passed in as -Source is used either way.

        Use -ExcludePassword to skip password decryption entirely; no DAC is opened and the Windows host is not accessed then.

    .PARAMETER Source
        Specifies the source SQL Server instance containing the Database Mail configuration to copy. The function reads all mail profiles, accounts, mail servers, and configuration values from this instance.
        You must have sysadmin privileges to access the MSDB database where Database Mail settings are stored.

    .PARAMETER SourceSqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Destination
        Specifies one or more destination SQL Server instances where the Database Mail configuration will be copied. Accepts an array to migrate to multiple servers simultaneously.
        You must have sysadmin privileges on each destination to create mail profiles, accounts, and server configurations in MSDB.

    .PARAMETER DestinationSqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Credential
        Login to the target OS using alternative credentials. Accepts credential objects (Get-Credential)

        Only used when passwords are being exported, as it requires access to the Windows OS via PowerShell remoting to decrypt the passwords.

    .PARAMETER Type
        Limits migration to specific Database Mail component types instead of copying everything. Choose 'ConfigurationValues' for global settings like retry attempts and file size limits, 'Profiles' for mail profile definitions, 'Accounts' for SMTP account configurations, or 'MailServers' for SMTP server details.
        Use this when you only need to sync specific components or when troubleshooting individual Database Mail layers.

    .PARAMETER ExcludePassword
        Copies credential definitions without the actual password values.
        Use this in security-conscious environments where password decryption is restricted or when passwords should be manually reset after migration.
        Also use it when the dedicated admin connection or PowerShell remoting described above is not available, because the copy then needs neither.

    .PARAMETER WhatIf
        If this switch is enabled, no actions are performed but informational messages will be displayed that explain what would happen if the command were to run.

    .PARAMETER Confirm
        If this switch is enabled, you will be prompted for confirmation before executing any operations that change state.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .PARAMETER Force
        Overwrites existing Database Mail objects on the destination that have matching names from the source. Without this switch, existing profiles, accounts, or mail servers are skipped to prevent accidental data loss.
        Use this when updating existing Database Mail configurations or when you need to replace outdated settings with current ones from the source server.

    .NOTES
        Tags: Migration, Mail
        Author: Chrissy LeMaire (@cl), netnerds.net

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

        Requires: sysadmin access on SQL Servers, and unless -ExcludePassword is used DAC access to the source instance plus Windows administrator access on the source host

    .OUTPUTS
        PSCustomObject (MigrationObject)

        Returns one object per Database Mail component migrated (configuration, profile, account, or mail server). Each object tracks the migration status of a single component.

        Properties:
        - DateTime: Timestamp when the migration operation was performed (Dataplat.Dbatools.Utility.DbaDateTime)
        - SourceServer: The source SQL Server instance name
        - DestinationServer: The destination SQL Server instance name
        - Name: The name of the Database Mail component being migrated (profile name, account name, server name, or "Server Configuration")
        - Type: Category of the component migrated - "Mail Configuration", "Mail Profile", "Mail Account", or "Mail Server"
        - Status: Migration result status - "Successful", "Skipped", or "Failed"
        - Notes: Additional details about the migration outcome (reason for skip, error message, etc.). Null if no additional notes.

    .LINK
        https://dbatools.io/Copy-DbaDbMail

    .EXAMPLE
        PS C:\> Copy-DbaDbMail -Source sqlserver2014a -Destination sqlcluster

        Copies all database mail objects from sqlserver2014a to sqlcluster using Windows credentials. If database mail objects with the same name exist on sqlcluster, they will be skipped.

    .EXAMPLE
        PS C:\> Copy-DbaDbMail -Source sqlserver2014a -Destination sqlcluster -SourceSqlCredential $cred

        Copies all database mail objects from sqlserver2014a to sqlcluster using SQL credentials for sqlserver2014a and Windows credentials for sqlcluster.

    .EXAMPLE
        PS C:\> Copy-DbaDbMail -Source sqlserver2014a -Destination sqlcluster -WhatIf

        Shows what would happen if the command were executed.

    .EXAMPLE
        PS C:\> Copy-DbaDbMail -Source sqlserver2014a -Destination sqlcluster -EnableException

        Performs execution of function, and will throw a terminating exception if something breaks

    #>
    [cmdletbinding(DefaultParameterSetName = "Default", SupportsShouldProcess, ConfirmImpact = "Medium")]
    param (
        [parameter(Mandatory)]
        [DbaInstanceParameter]$Source,
        [PSCredential]$SourceSqlCredential,
        [parameter(Mandatory)]
        [DbaInstanceParameter[]]$Destination,
        [PSCredential]$DestinationSqlCredential,
        [PSCredential]$Credential,
        [Parameter(ParameterSetName = 'SpecificTypes')]
        [ValidateSet('ConfigurationValues', 'Profiles', 'Accounts', 'MailServers')]
        [string[]]$Type,
        [switch]$ExcludePassword,
        [switch]$Force,
        [switch]$EnableException
    )
    begin {
        if ($Force) { $ConfirmPreference = 'none' }
        function Copy-DbaDbMailConfig {
            [cmdletbinding(SupportsShouldProcess)]
            param ()

            Write-Message -Message "Migrating mail server configuration values." -Level Verbose
            $copyMailConfigStatus = [PSCustomObject]@{
                SourceServer      = $sourceServerName
                DestinationServer = $destServer.Name
                Name              = "Server Configuration"
                Type              = "Mail Configuration"
                Status            = $null
                Notes             = $null
                DateTime          = [Dataplat.Dbatools.Utility.DbaDateTime](Get-Date)
            }
            if ($pscmdlet.ShouldProcess($destinstance, "Migrating all mail server configuration values.")) {
                try {
                    $sql = $mail.ConfigurationValues.Script() | Out-String
                    $sql = $sql -replace [Regex]::Escape("'$source'"), "'$destinstance'"
                    Write-Message -Message $sql -Level Debug
                    $destServer.Query($sql) | Out-Null
                    $mail.ConfigurationValues.Refresh()
                    $copyMailConfigStatus.Status = "Successful"
                    $copyMailConfigStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                } catch {
                    $copyMailConfigStatus.Status = "Failed"
                    $copyMailConfigStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                    Write-Message -Level Verbose -Message "Unable to update mail server configuration on $destinstance | $PSItem"
                    return
                }
            }
        }

        function Copy-DbaDatabaseAccount {
            [cmdletbinding(SupportsShouldProcess)]
            $sourceAccounts = $sourceServer.Mail.Accounts
            $destAccounts = $destServer.Mail.Accounts

            Write-Message -Message "Migrating accounts." -Level Verbose
            foreach ($account in $sourceAccounts) {
                $accountName = [string]$account.name
                $newAccountName = $accountName -replace [Regex]::Escape($source), $destinstance
                Write-Message -Message "Updating account name from '$accountName' to '$newAccountName'." -Level Verbose
                $copyMailAccountStatus = [PSCustomObject]@{
                    SourceServer      = $sourceServerName
                    DestinationServer = $destServer.Name
                    Name              = $accountName
                    Type              = "Mail Account"
                    Status            = $null
                    Notes             = $null
                    DateTime          = [Dataplat.Dbatools.Utility.DbaDateTime](Get-Date)
                }

                if ($destAccounts.name -contains $newAccountName) {
                    if ($force -eq $false) {
                        If ($pscmdlet.ShouldProcess($destinstance, "Account '$newAccountName' exists at destination. Use -Force to drop and migrate.")) {
                            $copyMailAccountStatus.Status = "Skipped"
                            $copyMailAccountStatus.Notes = "Already exists on destination"
                            $copyMailAccountStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                            Write-Message -Message "Account $newAccountName exists at destination. Use -Force to drop and migrate." -Level Verbose
                        }
                        continue
                    }

                    If ($pscmdlet.ShouldProcess($destinstance, "Dropping account '$newAccountName' and recreating.")) {
                        try {
                            Write-Message -Message "Dropping account '$newAccountName'." -Level Verbose
                            $destServer.Mail.Accounts[$newAccountName].Drop()
                            $destServer.Mail.Accounts.Refresh()
                        } catch {
                            $copyMailAccountStatus.Status = "Failed"
                            $copyMailAccountStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                            Write-Message -Level Verbose -Message "Issue dropping and recreating mail account $newAccountName on $destinstance | $PSItem"
                            continue
                        }
                    }
                }

                if ($pscmdlet.ShouldProcess($destinstance, "Migrating account '$accountName'.")) {
                    try {
                        Write-Message -Message "Copying mail account '$accountName'." -Level Verbose
                        $sql = $account.Script() | Out-String
                        $sql = $sql -replace "(?<=@account_name=N'[\d\w\s']*)$sourceRegEx(?=[\d\w\s']*',)", $destinstance
                        Write-Message -Message $sql -Level Debug
                        $destServer.Query($sql) | Out-Null
                        $copyMailAccountStatus.Status = "Successful"
                    } catch {
                        $copyMailAccountStatus.Status = "Failed"
                        $copyMailAccountStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                        Write-Message -Level Verbose -Message "Issue copying mail account $accountName to $destinstance | $PSItem"
                        continue
                    }
                    $copyMailAccountStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                }
            }
        }

        function Copy-DbaDbMailProfile {

            $sourceProfiles = $sourceServer.Mail.Profiles
            $destProfiles = $destServer.Mail.Profiles

            Write-Message -Message "Migrating mail profiles." -Level Verbose
            foreach ($profile in $sourceProfiles) {

                $profileName = [string]$profile.name
                $newProfileName = $profileName -replace [Regex]::Escape($source), $destinstance
                Write-Message -Message "Updating profile name from '$profileName' to '$newProfileName'." -Level Verbose
                $copyMailProfileStatus = [PSCustomObject]@{
                    SourceServer      = $sourceServerName
                    DestinationServer = $destServer.Name
                    Name              = $profileName
                    Type              = "Mail Profile"
                    Status            = $null
                    Notes             = $null
                    DateTime          = [Dataplat.Dbatools.Utility.DbaDateTime](Get-Date)
                }

                if ($destProfiles.name -contains $newProfileName) {
                    if ($force -eq $false) {
                        If ($pscmdlet.ShouldProcess($destinstance, "Profile '$newProfileName' exists at destination. Use -Force to drop and migrate.")) {
                            $copyMailProfileStatus.Status = "Skipped"
                            $copyMailProfileStatus.Notes = "Already exists on destination"
                            $copyMailProfileStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                            Write-Message -Message "Profile '$newProfileName' exists at destination. Use -Force to drop and migrate." -Level Verbose
                        }
                        continue
                    }

                    If ($pscmdlet.ShouldProcess($destinstance, "Dropping profile '$newProfileName' and recreating.")) {
                        try {
                            Write-Message -Message "Dropping profile '$newProfileName'." -Level Verbose
                            $destServer.Mail.Profiles[$newProfileName].Drop()
                            $destServer.Mail.Profiles.Refresh()
                        } catch {
                            $copyMailProfileStatus.Status = "Failed"
                            $copyMailProfileStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                            Write-Message -Level Verbose -Message "Issue dropping mail profile $newProfileName on $destinstance | $PSItem"
                            continue
                        }
                    }
                }

                if ($pscmdlet.ShouldProcess($destinstance, "Migrating mail profile '$profileName'.")) {
                    try {
                        Write-Message -Message "Copying mail profile '$profileName'." -Level Verbose
                        $sql = $profile.Script() | Out-String
                        $sql = $sql -replace "(?<=@account_name=N'[\d\w\s']*)$sourceRegEx(?=[\d\w\s']*',)", $destinstance
                        $sql = $sql -replace "(?<=@profile_name=N'[\d\w\s']*)$sourceRegEx(?=[\d\w\s']*',)", $destinstance
                        Write-Message -Message $sql -Level Debug
                        $destServer.Query($sql) | Out-Null
                        $destServer.Mail.Profiles.Refresh()
                        $copyMailProfileStatus.Status = "Successful"
                        $copyMailProfileStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                    } catch {
                        $copyMailProfileStatus.Status = "Failed"
                        $copyMailProfileStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                        Write-Message -Level Verbose -Message "Issue copying mail profile $profileName to $destinstance | $PSItem"
                        continue
                    }
                }
            }
        }

        function Copy-DbaDbMailServer {
            [cmdletbinding(SupportsShouldProcess)]
            $sourceMailServers = $sourceServer.Mail.Accounts.MailServers
            $destMailServers = $destServer.Mail.Accounts.MailServers

            # $credentialAccounts and $decryptedCredentials, the passwords of the mail servers, are read once in process,
            # before anything changes on a destination.
            Write-Message -Message "Migrating mail servers." -Level Verbose
            foreach ($mailServer in $sourceMailServers) {
                $mailServerName = [string]$mailServer.name
                $copyMailServerStatus = [PSCustomObject]@{
                    SourceServer      = $sourceServerName
                    DestinationServer = $destServer.Name
                    Name              = $mailServerName
                    Type              = "Mail Server"
                    Status            = $null
                    Notes             = $null
                    DateTime          = [Dataplat.Dbatools.Utility.DbaDateTime](Get-Date)
                }

                if ($destMailServers.name -contains $mailServerName) {
                    if ($force -eq $false) {
                        if ($pscmdlet.ShouldProcess($destinstance, "Mail server $mailServerName exists at destination. Use -Force to drop and migrate.")) {
                            $copyMailServerStatus.Status = "Skipped"
                            $copyMailServerStatus.Notes = "Already exists on destination"
                            $copyMailServerStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                            Write-Message -Message "Mail server $mailServerName exists at destination. Use -Force to drop and migrate." -Level Verbose
                        }
                        continue
                    }

                    If ($pscmdlet.ShouldProcess($destinstance, "Dropping mail server $mailServerName and recreating.")) {
                        try {
                            Write-Message -Message "Dropping mail server $mailServerName." -Level Verbose
                            $destServer.Mail.Accounts.MailServers[$mailServerName].Drop()
                        } catch {
                            $copyMailServerStatus.Status = "Failed"
                            $copyMailServerStatus.Notes = (Get-ErrorMessage -Record $_)
                            $copyMailServerStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                            Write-Message -Level Verbose -Message "Failed to drop and recreate mail server $mailServerName on $destinstance | $PSItem"
                            continue
                        }
                    }
                }

                if ($pscmdlet.ShouldProcess($destinstance, "Migrating account mail server $mailServerName.")) {
                    try {
                        Write-Message -Message "Copying mail server $mailServerName." -Level Verbose
                        $sql = $mailServer.Script() | Out-String
                        $sql = $sql -replace "(?<=@account_name=N'[\d\w\s']*)$sourceRegEx(?=[\d\w\s']*',)", $destinstance
                        # This is written before the password is part of the script, because the messages are kept in the log files.
                        Write-Message -Message $sql -Level Debug
                        if (-not $ExcludePassword) {
                            $credentialName = ($credentialAccounts | Where-Object { $_.account_id -eq $mailServer.Parent.ID }).credential_name
                            if ($credentialName) {
                                $decryptedCred = $decryptedCredentials | Where-Object { $_.Name -eq $credentialName }
                                if ($decryptedCred) {
                                    $password = $decryptedCred.Password.Replace("'", "''")
                                    # The method Replace() takes the password literally, -replace would expand a $$ or $& in it.
                                    $sql = $sql.Replace("@password=N''", "@password=N'$password'")
                                } else {
                                    Write-Message -Level Warning -Message "Failed to get mail server password, it will need to be entered manually on the destination."
                                }
                            }
                        }
                        $destServer.Query($sql) | Out-Null
                        $copyMailServerStatus.Status = "Successful"
                        $copyMailServerStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                    } catch {
                        $copyMailServerStatus.Status = "Failed"
                        $copyMailServerStatus.Notes = (Get-ErrorMessage -Record $_)
                        $copyMailServerStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                        Write-Message -Level Verbose -Message "Issue copying mail server $mailServerName on $destinstance | $PSItem"
                        continue
                    }
                }
            }
        }

    }
    process {
        if (Test-FunctionInterrupt) { return }
        # The dedicated admin connection is opened here and closed in the finally, not in begin and end: a throw under
        # EnableException, Ctrl+C and Select-Object -First skip the end block, also before process has started, and SQL
        # Server allows only one dedicated admin connection per instance. The command takes no pipeline input, so process
        # runs once.
        $dacOpened = $false
        try {
            try {
                # Do we need a dedicated admin connection to the source for password retrieval?
                # If passwords are excluded, we don't need a DAC
                if ($ExcludePassword) { $dacNeeded = $false } else { $dacNeeded = $true }

                # Do we have a dedicated admin connection already?
                $dacConnected = Test-DacConnection -InputObject $Source

                # With the configuration commands.passworddecryption.dac set to Local, Get-DecryptedObject reads the passwords over a
                # dedicated admin connection on the host, so none is opened here. One that is passed in is still used.
                if ($dacNeeded -and -not $dacConnected -and (Get-DbatoolsConfigValue -FullName "commands.passworddecryption.dac") -eq "Local") {
                    Write-Message -Level Verbose -Message "The passwords are read over a dedicated admin connection on the host."
                    $dacNeeded = $false
                }

                if ($dacNeeded) {
                    if ($dacConnected) {
                        Write-Message -Level Verbose -Message "Reusing dedicated admin connection for password retrieval."
                        $sourceServer = $Source.InputObject
                    } else {
                        Write-Message -Level Verbose -Message "Opening dedicated admin connection for password retrieval."
                        try {
                            $sourceServer = Connect-DbaInstance -SqlInstance $Source -SqlCredential $SourceSqlCredential -MinimumVersion 9 -DedicatedAdminConnection -WarningAction SilentlyContinue
                        } catch {
                            $splatDacFailure = @{
                                Message     = (Get-DacFailureMessage -SqlInstance $Source)
                                Category    = "ConnectionError"
                                ErrorRecord = $_
                                Target      = $Source
                            }
                            Stop-Function @splatDacFailure
                            return
                        }
                        $dacOpened = $true
                    }
                } else {
                    Write-Message -Level Verbose -Message "Opening or reusing normal connection because passwords are excluded or read on the host."
                    $sourceServer = Connect-DbaInstance -SqlInstance $Source -SqlCredential $SourceSqlCredential -MinimumVersion 9
                }
                $sourceServerName = $sourceServer.DomainInstanceName
            } catch {
                Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $Source
                return
            }
            $mail = $sourceServer.mail
            $sourceRegEx = [RegEx]::Escape($source)

            # Without the passwords, -Force would replace a working account on the destination with one whose mail server has
            # none, so nothing is copied when they cannot be read. The accounts are copied before the mail servers, so the
            # passwords are read before the first destination changes.
            $credentialAccounts = @()
            $decryptedCredentials = $null
            if (-not $ExcludePassword -and (-not $Type -or $Type -contains "MailServers")) {
                Write-Message -Message "Getting mail server credentials." -Level Verbose
                $sql = "SELECT credentials.name AS credential_name, sysmail_server.account_id FROM sys.credentials JOIN msdb.dbo.sysmail_server ON credentials.credential_id = sysmail_server.credential_id"
                $credentialAccounts = @($sourceServer.Query($sql))
                if ($credentialAccounts.Count -gt 0) {
                    $splatDecryptMailServer = @{
                        SqlInstance     = $sourceServer
                        Credential      = $Credential
                        Type            = "Credential"
                        EnableException = $true
                    }
                    try {
                        $decryptedCredentials = Get-DecryptedObject @splatDecryptMailServer | Where-Object { $_.Name -in $credentialAccounts.credential_name }
                    } catch {
                        $splatDecryptFailure = @{
                            Message     = "Failed to decrypt the passwords of the mail servers on $sourceServerName, so no Database Mail object is copied. Use -ExcludePassword to copy them without the passwords."
                            ErrorRecord = $_
                            Target      = $sourceServer
                        }
                        Stop-Function @splatDecryptFailure
                        return
                    }
                }
            }

            foreach ($destinstance in $Destination) {
                try {
                    $destServer = Connect-DbaInstance -SqlInstance $destinstance -SqlCredential $DestinationSqlCredential -MinimumVersion 9
                } catch {
                    Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $destinstance -Continue
                }

                if ($type.Count -gt 0) {

                    switch ($type) {
                        "ConfigurationValues" {
                            Copy-DbaDbMailConfig
                            $destServer.Mail.ConfigurationValues.Refresh()
                        }

                        "Profiles" {
                            Copy-DbaDbMailProfile
                            $destServer.Mail.Profiles.Refresh()
                        }

                        "Accounts" {
                            Copy-DbaDatabaseAccount
                            $destServer.Mail.Accounts.Refresh()
                        }

                        "mailServers" {
                            Copy-DbaDbMailServer
                        }
                    }

                    continue
                }

                Copy-DbaDbMailConfig
                $destServer.Mail.ConfigurationValues.Refresh()
                Copy-DbaDatabaseAccount
                $destServer.Mail.Accounts.Refresh()
                Copy-DbaDbMailProfile
                $destServer.Mail.Profiles.Refresh()
                Copy-DbaDbMailServer

                # Check Database Mail configuration on source and destination
                $sourceDbMailConfig = Get-DbaSpConfigure -SqlInstance $sourceServer -Name "Database Mail XPs"
                $destDbMailConfig = Get-DbaSpConfigure -SqlInstance $destServer -Name "Database Mail XPs"

                $sourceDbMailEnabled = $sourceDbMailConfig.ConfiguredValue
                $destDbMailEnabled = $destDbMailConfig.ConfiguredValue

                Write-Message -Message "Source Database Mail XPs: $sourceDbMailEnabled" -Level Verbose
                Write-Message -Message "Destination Database Mail XPs: $destDbMailEnabled" -Level Verbose

                $enableDBMailStatus = [PSCustomObject]@{
                    SourceServer      = $sourceServerName
                    DestinationServer = $destServer.Name
                    Name              = "Database Mail XPs"
                    Type              = "Mail Configuration"
                    Status            = $null
                    Notes             = $null
                    DateTime          = [Dataplat.Dbatools.Utility.DbaDateTime](Get-Date)
                }

                if ($sourceDbMailEnabled -eq 1 -and $destDbMailEnabled -eq 0) {
                    if ($pscmdlet.ShouldProcess($destinstance, "Enabling Database Mail XPs")) {
                        try {
                            Write-Message -Message "Enabling Database Mail XPs on $destServer." -Level Verbose
                            $null = Set-DbaSpConfigure -SqlInstance $destServer -Name "Database Mail XPs" -Value 1
                            $enableDBMailStatus.Status = "Successful"
                            $enableDBMailStatus.Notes = "Database Mail XPs enabled on destination"
                        } catch {
                            $enableDBMailStatus.Status = "Failed"
                            $enableDBMailStatus.Notes = (Get-ErrorMessage -Record $_)
                            Write-Message -Level Warning -Message "Cannot enable Database Mail XPs on $destinstance | $PSItem"
                        }
                        $enableDBMailStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                    }
                } elseif ($sourceDbMailEnabled -eq 0) {
                    $enableDBMailStatus.Status = "Skipped"
                    $enableDBMailStatus.Notes = "Database Mail XPs not enabled on source"
                    Write-Message -Level Warning -Message "Database Mail XPs is not enabled on source instance $sourceServer. It will not be enabled on destination."
                    $enableDBMailStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                } elseif ($destDbMailEnabled -eq 1) {
                    $enableDBMailStatus.Status = "Skipped"
                    $enableDBMailStatus.Notes = "Database Mail XPs already enabled on destination"
                    Write-Message -Message "Database Mail XPs is already enabled on destination $destServer." -Level Verbose
                    $enableDBMailStatus | Select-DefaultView -Property DateTime, SourceServer, DestinationServer, Name, Type, Status, Notes -TypeName MigrationObject
                }
            }
        } finally {
            if ($dacOpened) {
                $null = $sourceServer | Disconnect-DbaInstance -WhatIf:$false
                $dacOpened = $false
            }
        }
    }
}
