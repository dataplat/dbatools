function Reset-DbaAdmin {
    <#
    .SYNOPSIS
        Regains administrative access to SQL Server instances when passwords or access has been lost

    .DESCRIPTION
        Recovers access to SQL Server instances when you're locked out due to forgotten passwords, disabled accounts, or authentication issues. This emergency recovery tool stops the SQL Server service and restarts it in single-user mode, allowing exclusive access to reset credentials and restore administrative privileges.

        The function handles both standalone and clustered SQL Server instances, working with SQL authentication logins (like sa) and Windows authentication accounts. It automatically enables mixed mode authentication when working with SQL logins and ensures the target login is enabled, unlocked, and granted sysadmin privileges.

        This is accomplished by stopping the SQL services or SQL Clustered Resource Group, then restarting SQL via the command-line using the /mReset-DbaAdmin parameter which starts the server in Single-User mode and only allows this script to connect.

        Once the service is restarted, the following tasks are performed:
        - Login is added if it doesn't exist
        - If login is a Windows User, an attempt is made to ensure it exists
        - If login is a SQL Login, password policy will be set to OFF when creating the login, and SQL Server authentication will be set to Mixed Mode
        - Login will be enabled and unlocked
        - Login will be added to sysadmin role

        If failures occur at any point, a best attempt is made to restart the SQL Server normally. The function uses Microsoft.Data.SqlClient and Get-WmiObject for maximum compatibility across different environments without requiring additional tools.

        For remote SQL Server instances, ensure WinRM is configured and accessible. If remote access isn't possible, run the script locally on the target server. Requires Windows administrator access to the server hosting SQL Server.

        Supports SQL Server 2005 and above on clustered and standalone configurations.

    .PARAMETER SqlInstance
        The target SQL Server instance or instances. SQL Server must be 2005 and above, and can be a clustered or stand-alone instance.

    .PARAMETER SqlCredential
        Instead of using Login and SecurePassword, you can just pass in a credential object.

    .PARAMETER Login
        Specifies the login account to reset or create with sysadmin privileges. Defaults to "sa" if not specified.
        Use this when you need to regain access through a specific account rather than the default sa login. Accepts both SQL authentication logins (like "sqladmin") and Windows authentication accounts (like "DOMAIN\User" or "DOMAIN\Group").
        If the login doesn't exist, it will be created automatically. For Windows logins on remote servers, use domain accounts that the SQL Server can validate, not local machine accounts.

    .PARAMETER SecurePassword
        Provides the password for SQL authentication logins as a SecureString to avoid interactive prompts.
        Use this when automating the reset process or when you don't want to be prompted to enter the password manually. Only required for SQL logins, not Windows authentication accounts.
        The password will be applied during login creation or when resetting an existing SQL login's password.

    .PARAMETER WhatIf
        If this switch is enabled, no actions are performed but informational messages will be displayed that explain what would happen if the command were to run.

    .PARAMETER Confirm
        If this switch is enabled, you will be prompted for confirmation before executing any operations that change state.

    .PARAMETER Force
        Bypasses all confirmation prompts and proceeds with the service restart and login reset operations.
        Use this when you need to automate the recovery process or when you're certain about proceeding without manual confirmation. This includes the high-impact confirmation for stopping and restarting SQL Server services.
        Does not actually drop and recreate logins - the existing description appears to be incorrect for this function.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .OUTPUTS
        Dataplat.Dbatools.Login

        Returns one login object representing the account that was reset or created. The object contains login properties and credentials information for the account that now has sysadmin privileges on the SQL Server instance.

        Properties include:
        - ComputerName: The name of the computer hosting the SQL Server instance
        - InstanceName: The name of the SQL Server instance
        - SqlInstance: The full SQL Server instance name (ComputerName\InstanceName format)
        - Name: The login name (either SQL or Windows authentication account)
        - LoginType: The type of login (SqlLogin or WindowsUser)
        - CreateDate: The date/time the login was created
        - LastLogin: The date/time of the most recent login (if available)
        - IsDisabled: Boolean indicating if the login is disabled
        - IsLocked: Boolean indicating if the login is locked out
        - IsSysAdmin: Boolean indicating if the login has sysadmin privileges (should be True after successful reset)

        If an error occurs during the reset process and the function cannot reconnect to verify the login, no output is returned.

    .NOTES
        Tags: WSMan, Instance, Utility
        Author: Chrissy LeMaire (@cl), netnerds.net

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

        Requires: Admin access to server (not SQL Services),
        Remoting must be enabled and accessible if $instance is not local

    .LINK
        https://dbatools.io/Reset-DbaAdmin

    .EXAMPLE
        PS C:\> Reset-DbaAdmin -SqlInstance sqlcluster -SqlCredential sqladmin

        Prompts for password, then resets the "sqladmin" account password on sqlcluster.

    .EXAMPLE
        PS C:\> Reset-DbaAdmin -SqlInstance sqlserver\sqlexpress -Login ad\administrator -Confirm:$false

        Adds the domain account "ad\administrator" as a sysadmin to the SQL instance.

        If the account already exists, it will be added to the sysadmin role.

        Does not prompt for a password since it is not a SQL login. Does not prompt for confirmation since -Confirm is set to $false.

    .EXAMPLE
        PS C:\> Reset-DbaAdmin -SqlInstance sqlserver\sqlexpress -Login sqladmin -Force

        Skips restart confirmation, prompts for password, then adds a SQL Login "sqladmin" with sysadmin privileges.
        If the account already exists, it will be added to the sysadmin role and the password will be reset.

    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "High")]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute("PSAvoidUsingWMICmdlet", "", Justification = "Using Get-WmiObject for client backwards compatibilty")]
    param (
        [Parameter(Mandatory)]
        [DbaInstanceParameter]$SqlInstance,
        [PSCredential]$SqlCredential,
        [string]$Login = "sa",
        [SecureString]$SecurePassword,
        [switch]$Force,
        [switch]$EnableException
    )

    begin {
        #region Utility functions
        function ConvertTo-PlainText {
            <#
                .SYNOPSIS
                Internal function.
            #>
            [CmdletBinding()]
            param (
                [Parameter(Mandatory)]
                [Security.SecureString]$Password
            )
            $marshal = [Runtime.InteropServices.Marshal]
            $plaintext = $marshal::PtrToStringAuto($marshal::SecureStringToBSTR($Password))
            return $plaintext
        }

        function Invoke-ResetSqlCmd {
            <#
                .SYNOPSIS
                Internal function. Executes a SQL statement against specified computer, and uses "Reset-DbaAdmin" as the Application Name.
            #>
            [OutputType([System.Boolean])]
            [CmdletBinding()]
            param (
                [Parameter(Mandatory)]
                [Alias("ServerInstance", "SqlServer")]
                [DbaInstanceParameter]$instance,
                [string]$sql,
                [switch]$EnableException
            )
            try {
                $connstring = "Data Source=$instance;Integrated Security=True;TrustServerCertificate=true;Connect Timeout=20;Application Name=Reset-DbaAdmin"
                $conn = New-Object Microsoft.Data.SqlClient.SqlConnection $connstring
                $conn.Open()
                $cmd = New-Object Microsoft.Data.sqlclient.sqlcommand($null, $conn)
                $cmd.CommandText = $sql
                $null = $cmd.ExecuteNonQuery()
                $true
            } catch {
                Stop-Function -Message "Failure" -ErrorRecord $_ -EnableException $EnableException
                $false
            } finally {
                $cmd.Dispose()
                $conn.Close()
                $conn.Dispose()
            }
        }
        #endregion Utility functions
        if ($Force) { $ConfirmPreference = 'none' }

        if ($SqlCredential) {
            $Login = $SqlCredential.UserName
            $SecurePassword = $SqlCredential.Password
        }
    }
    process {
        foreach ($instance in $SqlInstance) {
            $stepcounter = 0
            $baseaddress = $instance.ComputerName
            # Get hostname

            if ($instance.IsLocalHost) {
                $ipaddr = "."
                $hostName = $env:COMPUTERNAME
                $baseaddress = $env:COMPUTERNAME
            } else {
                $resolved = Resolve-DbaNetworkName -ComputerName $baseaddress
                $ipaddr = $resolved.IPAddress
                $hostName = $resolved.FullComputerName
            }

            # Setup remote session if server is not local
            if (-not $instance.IsLocalHost) {
                try {
                    $connectionParams = @{
                        ComputerName = $hostName
                        ErrorAction  = "Stop"
                        UseSSL       = (Get-DbatoolsConfigValue -FullName 'PSRemoting.PsSession.UseSSL' -Fallback $false)
                    }

                    [nullable[int]]$Port = Get-DbatoolsConfigValue -FullName 'PSRemoting.PsSession.Port' -Fallback $null
                    if (($null -ne $Port) -and ($Port -gt 0)) {
                        $connectionParams += @{ Port = $Port }
                    }

                    $session = New-PSSession @connectionParams
                } catch {
                    Stop-Function -Continue -ErrorRecord $_ -Message "Can't access $hostName using PSSession. Check your firewall settings and ensure Remoting is enabled or run the script locally."
                }
            }

            Write-Message -Level Verbose -Message "Detecting login type."
            # Is login a Windows login? If so, does it exist?
            if ($Login -match "\\") {
                Write-Message -Level Verbose -Message "Windows login detected. Checking to ensure account is valid."
                $windowslogin = $true
                try {
                    if ($hostName -eq $env:COMPUTERNAME) {
                        $account = New-Object System.Security.Principal.NTAccount($Login)
                        #Variable $sid marked as unused by PSScriptAnalyzer replace with $null to catch output
                        $null = $account.Translate([System.Security.Principal.SecurityIdentifier])
                    } else {
                        Invoke-Command -ErrorAction Stop -Session $session -ArgumentList $Login -ScriptBlock {
                            $account = New-Object System.Security.Principal.NTAccount($args)
                            #Variable $sid marked as unused by PSScriptAnalyzer replace with $null to catch output
                            $null = $account.Translate([System.Security.Principal.SecurityIdentifier])
                        }
                    }
                } catch {
                    Write-Message -Level Warning -Message "Cannot resolve Windows User or Group $Login. Trying anyway."
                }
            }

            # If it's not a Windows login, it's a SQL login, so it needs a password.
            if (-not $windowslogin -and -not $SecurePassword) {
                Write-Message -Level Verbose -Message "SQL login detected"
                do {
                    $password = Read-Host -AsSecureString "Please enter a new password for $Login"
                } while ($password.Length -eq 0)
            }

            If ($SecurePassword) {
                $password = $SecurePassword
            }

            # Get instance and service display name, then get services
            $instanceName = $instance.InstanceName
            if (-not $instanceName) {
                $instanceName = "MSSQLSERVER"
            }
            $displayName = "SQL Server ($instanceName)"

            try {
                if ($hostName -eq $env:COMPUTERNAME) {
                    $instanceServices = Get-Service -ErrorAction Stop | Where-Object { $_.DisplayName -like "*($instanceName)*" -and $_.Status -eq "Running" }
                    $sqlservice = Get-Service -ErrorAction Stop | Where-Object DisplayName -EQ "SQL Server ($instanceName)"
                } else {
                    $instanceServices = Get-Service -ComputerName $ipaddr -ErrorAction Stop | Where-Object { $_.DisplayName -like "*($instanceName)*" -and $_.Status -eq "Running" }
                    $sqlservice = Get-Service -ComputerName $ipaddr -ErrorAction Stop | Where-Object DisplayName -EQ "SQL Server ($instanceName)"
                }
            } catch {
                Stop-Function -Message "Cannot connect to WMI on $hostName or SQL Service does not exist. Check permissions, firewall and SQL Server running status." -ErrorRecord $_ -Target $instance
                return
            }

            if (-not $instanceServices) {
                Stop-Function -Message "Couldn't find SQL Server instance. Check the spelling, ensure the service is running and try again." -Target $instance
                return
            }

            Write-Message -Level Verbose -Message "Attempting to stop SQL Services."

            # Check to see if service is clustered. Clusters don't support -m (since the cluster service
            # itself connects immediately) or -f, so they are handled differently.
            try {
                $checkcluster = Get-Service -ComputerName $ipaddr -ErrorAction Stop | Where-Object { $_.Name -eq "ClusSvc" -and $_.Status -eq "Running" }
            } catch {
                Stop-Function -Message "Can't check services." -Target $instance -ErrorRecord $_
                return
            }

            if ($null -ne $checkcluster) {
                $clusterResource = Get-DbaCmObject -ClassName "MSCluster_Resource" -Namespace "root\mscluster" -ComputerName $hostName | Where-Object { $_.Name.StartsWith("SQL Server") -and $_.OwnerGroup -eq "SQL Server ($instanceName)" }
            }

            try {
                if ($pscmdlet.ShouldProcess($baseaddress, "Stop $instance to restart in single-user mode")) {
                    Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Stopping $instance to restart in single-user mode"
                    # Take SQL Server offline so that it can be started in single-user mode
                    if ($clusterResource.count -gt 0) {
                        $isClustered = $true
                        try {
                            $clusterResource | Where-Object { $_.Name -eq "SQL Server" } | ForEach-Object { $_.TakeOffline(60) }
                        } catch {
                            $clusterResource | Where-Object { $_.Name -eq "SQL Server" } | ForEach-Object { $_.BringOnline(60) }
                            $clusterResource | Where-Object { $_.Name -ne "SQL Server" } | ForEach-Object { $_.BringOnline(60) }
                            Stop-Function -Message "Could not stop the SQL Service. Restarted SQL Service and quit." -ErrorRecord $_ -Target $instance
                            return
                        }
                    } else {
                        try {
                            Stop-Service -InputObject $sqlservice -Force -ErrorAction Stop
                            Write-Message -Level Verbose -Message "Successfully stopped SQL service."
                        } catch {
                            Start-Service -InputObject $instanceServices -ErrorAction Stop
                            Stop-Function -Message "Could not stop the SQL Service. Restarted SQL service and quit." -ErrorRecord $_ -Target $instance
                            return
                        }
                    }
                }

                # /mReset-DbaAdmin Starts an instance of SQL Server in single-user mode and only allows this script to connect.
                if ($pscmdlet.ShouldProcess($baseaddress, "Starting $instance in single-user mode")) {
                    Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Starting $instance in single-user mode"
                    try {
                        if ($instance.IsLocalHost) {
                            $netstart = net start ""$displayName"" /mReset-DbaAdmin 2>&1
                            if ("$netstart" -notmatch "success") {
                                Stop-Function -Message "Restart failure" -Continue
                            }
                        } else {
                            $netstart = Invoke-Command -ErrorAction Stop -Session $session -ArgumentList $displayName -ScriptBlock { net start ""$args"" /mReset-DbaAdmin } 2>&1
                            foreach ($line in $netstart) {
                                if ($line.length -gt 0) {
                                    Write-Message -Level Verbose -Message $line
                                }
                            }
                        }
                    } catch {
                        Stop-Service -InputObject $sqlservice -Force -ErrorAction SilentlyContinue
                        if ($isClustered) {
                            $clusterResource | Where-Object Name -EQ "SQL Server" | ForEach-Object { $_.BringOnline(60) }
                            $clusterResource | Where-Object Name -NE "SQL Server" | ForEach-Object { $_.BringOnline(60) }
                        } else {
                            Start-Service -InputObject $instanceServices -ErrorAction SilentlyContinue
                        }
                        Stop-Function -Message "Couldn't execute net start command. Restarted services and quit." -ErrorRecord $_
                        return
                    }
                }

                if ($pscmdlet.ShouldProcess($baseaddress, "Testing $instance to ensure it's back up")) {
                    Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Testing $instance to ensure it's back up"
                    try {
                        $null = Invoke-ResetSqlCmd -instance $instance -Sql "SELECT 1" -EnableException
                    } catch {
                        try {
                            Start-Sleep 3
                            $null = Invoke-ResetSqlCmd -instance $instance -Sql "SELECT 1" -EnableException
                        } catch {
                            Stop-Service -InputObject $sqlservice -Force -ErrorAction SilentlyContinue
                            if ($isClustered) {
                                $clusterResource | Where-Object { $_.Name -eq "SQL Server" } | ForEach-Object { $_.BringOnline(60) }
                                $clusterResource | Where-Object { $_.Name -ne "SQL Server" } | ForEach-Object { $_.BringOnline(60) }
                            } else {
                                Start-Service -InputObject $instanceServices -ErrorAction SilentlyContinue
                            }
                            Stop-Function -Message "Could not stop the SQL Service. Restarted SQL Service and quit." -ErrorRecord $_
                        }
                    }
                }

                # CREATE LOGIN and ALTER LOGIN take no parameters, so the name and the password are quoted for the T-SQL here.
                $escapedLogin = $Login.Replace("'", "''")
                $loginIdentifier = "[" + $Login.Replace("]", "]]") + "]"
                if (-not $windowslogin) {
                    $escapedPassword = (ConvertTo-PlainText $password).Replace("'", "''")
                }

                # Get login. If it doesn't exist, create it.
                if ($pscmdlet.ShouldProcess($instance, "Adding login $Login if it doesn't exist")) {
                    Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Adding login $Login if it doesn't exist"
                    if ($windowslogin) {
                        $sql = @"
IF NOT EXISTS (SELECT name FROM master.sys.server_principals WHERE name = N'$escapedLogin')
BEGIN CREATE LOGIN $loginIdentifier FROM WINDOWS END
"@
                        if (-not (Invoke-ResetSqlCmd -instance $instance -Sql $sql)) {
                            Write-Message -Level Warning -Message "Couldn't create Windows login."
                        }

                    } elseif ($Login -ne "sa") {
                        # Create new sql user
                        $sql = @"
IF NOT EXISTS (SELECT name FROM master.sys.server_principals WHERE name = N'$escapedLogin')
BEGIN CREATE LOGIN $loginIdentifier WITH PASSWORD = N'$escapedPassword', CHECK_POLICY = OFF, CHECK_EXPIRATION = OFF END
"@
                        if (-not (Invoke-ResetSqlCmd -instance $instance -Sql $sql)) {
                            Write-Message -Level Warning -Message "Couldn't create SQL login."
                        }
                    }
                }

                # If $Login is a SQL Login, Mixed mode authentication is required.
                if ($windowslogin -ne $true) {
                    if ($pscmdlet.ShouldProcess($instance, "Enabling mixed mode authentication for $Login and ensuring account is unlocked")) {
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Enabling mixed mode authentication for $Login and ensuring account is unlocked"
                        $sql = "EXEC xp_instance_regwrite N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\MSSQLServer', N'LoginMode', REG_DWORD, 2"
                        if (-not (Invoke-ResetSqlCmd -instance $instance -Sql $sql)) {
                            Write-Message -Level Warning -Message "Couldn't set to Mixed Mode."
                        }

                        $sql = @"
ALTER LOGIN $loginIdentifier WITH CHECK_POLICY = OFF
ALTER LOGIN $loginIdentifier WITH PASSWORD = N'$escapedPassword' UNLOCK
"@
                        if (-not (Invoke-ResetSqlCmd -instance $instance -Sql $sql)) {
                            Write-Message -Level Warning -Message "Couldn't unlock account."
                        }
                    }
                }

                if ($pscmdlet.ShouldProcess($instance, "Enabling $Login")) {
                    Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Ensuring login is enabled"
                    $sql = "ALTER LOGIN $loginIdentifier ENABLE"
                    if (-not (Invoke-ResetSqlCmd -instance $instance -Sql $sql)) {
                        Write-Message -Level Warning -Message "Couldn't enable login."
                    }
                }

                if ($Login -ne "sa") {
                    if ($pscmdlet.ShouldProcess($instance, "Ensuring $Login exists within sysadmin role")) {
                        Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Ensuring $Login exists within sysadmin role"
                        $sql = "EXEC sp_addsrvrolemember N'$escapedLogin', N'sysadmin'"
                        if (-not (Invoke-ResetSqlCmd -instance $instance -Sql $sql)) {
                            Write-Message -Level Warning -Message "Couldn't add to sysadmin role."
                        }
                    }
                }

                if ($pscmdlet.ShouldProcess($instance, "Finished with login tasks. Restarting")) {
                    Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Finished with login tasks. Restarting."
                    try {
                        Stop-Service -InputObject $sqlservice -Force -ErrorAction Stop
                        if ($isClustered -eq $true) {
                            $clusterResource | Where-Object Name -EQ "SQL Server" | ForEach-Object { $_.BringOnline(60) }
                            $clusterResource | Where-Object Name -NE "SQL Server" | ForEach-Object { $_.BringOnline(60) }
                        } else {
                            Start-Service -InputObject $instanceServices -ErrorAction Stop
                        }
                    } catch {
                        Stop-Function -Message "Failure" -ErrorRecord $_
                    }
                }

                if ($pscmdlet.ShouldProcess($instance, "Logging in to get account information")) {
                    Write-ProgressHelper -StepNumber ($stepCounter++) -Message "Logging in to get account information"
                    if ($SecurePassword) {
                        $cred = New-Object System.Management.Automation.PSCredential ($Login, $SecurePassword)
                        Get-DbaLogin -SqlInstance $instance -SqlCredential $cred -Login $Login
                    } elseif ($SqlCredential) {
                        Get-DbaLogin -SqlInstance $instance -SqlCredential $SqlCredential -Login $Login
                    } else {
                        try {
                            Get-DbaLogin -SqlInstance $instance -SqlCredential $SqlCredential -Login $Login -EnableException
                        } catch {
                            Stop-Function -Message "Password not supplied, tried logging in with Integrated authentication and it failed. Either way, $Login should work now on $instance." -Continue
                        }
                    }
                }
            } finally {
                Write-ProgressHelper -Completed
            }

        }
    }
    end {
        Write-Message -Level Verbose -Message "Script complete."
    }
}