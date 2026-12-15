function Export-DbaLinkedServer {
    <#
    .SYNOPSIS
        Generates T-SQL scripts to recreate linked server configurations with their login credentials.

    .DESCRIPTION
        Creates executable T-SQL scripts from existing linked server definitions, including remote login mappings and passwords. Perfect for migrating linked servers between environments, creating disaster recovery scripts, or documenting your linked server landscape. When passwords are included, the function decrypts the stored credentials so the generated scripts contain actual working passwords rather than placeholder values.

        Decrypting those passwords requires DAC access to the instance and Windows administrator access to its host. On SQL Server Express, the DAC is not available unless the instance is started with trace flag 7806.

        The command opens or reuses the dedicated admin connection (DAC) from the machine it runs on. When that machine is different from the host of the instance, enable remote admin connections on the instance (Set-DbaSpConfigure -SqlInstance <instance> -Name RemoteDacConnectionsEnabled -Value 1) and make the DAC TCP listener reachable from that machine. SQL Server listens for the DAC on TCP port 1434 when that port is available; otherwise it assigns a port during startup. Check the SQL Server error log for the active DAC port.

        The service master key is read and unprotected on the Windows host of the instance. When that host is remote, this uses PowerShell remoting. When the command runs directly on the host, everything runs locally, so remote admin connections and PowerShell remoting are not required.

        To do without remote admin connections and a reachable DAC port, set the configuration commands.passworddecryption.dac to Local (Set-DbatoolsConfig -FullName commands.passworddecryption.dac -Value Local). The command then opens no DAC itself, and the passwords are read over a DAC on the host of the instance, through PowerShell remoting like the service master key. That DAC uses Windows authentication as the remoting identity (-Credential, or the current user), which must be sysadmin on the instance; -SqlCredential is not used for it. When the command runs on the host itself, nothing goes through PowerShell remoting and -Credential is not used: the DAC opens as the current user, as the service master key is read. To open it there with -SqlCredential, keep the default Remote, which on the host itself uses ADMIN:localhost and needs no remote admin connections either. A failover cluster instance still needs remote admin connections enabled. A DAC that is passed in as -SqlInstance is used either way.

        Use -ExcludePassword to skip password decryption entirely; no DAC is opened and the Windows host is not accessed then.

    .PARAMETER SqlInstance
        Source SQL Server. You must have sysadmin access and server version must be SQL Server version 2005 or higher.

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Credential
        Login to the target OS using alternative credentials. Accepts credential objects (Get-Credential)

        Only used when passwords are being exported, as it requires access to the Windows OS via PowerShell remoting to decrypt the passwords.

    .PARAMETER Path
        Specifies the directory where the linked server export file will be created. Defaults to the configured DbatoolsExport path.
        Use this when you need the script saved to a specific folder location for organization or deployment purposes.

    .PARAMETER FilePath
        Specifies the complete file path and name for the exported T-SQL script, including the .sql extension.
        Use this when you need precise control over the output filename and location, overriding the automatic naming from Path parameter.

    .PARAMETER LinkedServer
        Specifies one or more linked server names to export, supporting wildcards for pattern matching. If not specified, all linked servers on the instance will be exported.
        Use this when you need to export specific linked servers rather than the entire linked server configuration from an instance.

    .PARAMETER InputObject
        Accepts linked server objects piped from Get-DbaLinkedServer, allowing you to filter and process specific linked servers before export.
        Use this when you want to chain commands together, such as first getting linked servers with specific criteria then exporting only those results.

    .PARAMETER ExcludePassword
        Excludes actual passwords from the exported script, replacing them with placeholder values for security purposes.
        Use this when sharing scripts across environments or with team members where you need the linked server structure but want to protect sensitive credentials.
        Also use it when the dedicated admin connection or PowerShell remoting described above is not available, because the export then needs neither.

    .PARAMETER Append
        Adds the exported linked server scripts to an existing file instead of overwriting it.
        Use this when combining multiple linked server exports into a single deployment script or building comprehensive migration scripts over multiple runs.

    .PARAMETER Passthru
        Returns the generated T-SQL script to the PowerShell pipeline instead of saving to file.
        Use this to capture the script in a variable, pipe to other commands, or display directly in the console.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: LinkedServer
        Author: Chrissy LeMaire (@cl), netnerds.net

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

        Requires:
        - sysadmin access on SQL Server
        - unless -ExcludePassword is used: DAC access to the instance, and Windows administrator access on its host

    .LINK
        https://dbatools.io/Export-DbaLinkedServer

    .EXAMPLE
        PS C:\> Export-DbaLinkedServer -SqlInstance sql2017 -Path C:\temp\ls.sql

        Exports the linked servers, including passwords, from sql2017 to the file C:\temp\ls.sql

    .EXAMPLE
        PS C:\> Export-DbaLinkedServer -SqlInstance sql2017 -Path C:\temp\ls.sql -ExcludePassword

        Exports the linked servers, without passwords, from sql2017 to the file C:\temp\ls.sql

    .EXAMPLE
        PS C:\> Export-DbaLinkedServer -SqlInstance sql2017 -Passthru

        Returns the T-SQL script for linked servers to the console instead of writing to a file

    .OUTPUTS
        System.String (when -Passthru is specified or when no -Path/-FilePath is provided)

        Returns the generated T-SQL script as a string or array of strings. The script contains the necessary T-SQL commands to recreate the linked server configuration on another SQL Server instance.

        System.IO.FileInfo (when -Path or -FilePath is specified)

        Returns file information for the exported T-SQL script file. Properties include:
        - FullName: Complete file path including filename
        - Name: The filename (e.g., "sql2017_linkedservers.sql")
        - Directory: The directory where the file is located
        - Length: File size in bytes
        - LastWriteTime: Timestamp of when the file was created or last modified

    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory, ValueFromPipeline)]
        [DbaInstanceParameter[]]$SqlInstance,
        [string[]]$LinkedServer,
        [PSCredential]$SqlCredential,
        [PSCredential]$Credential,
        [string]$Path = (Get-DbatoolsConfigValue -FullName 'Path.DbatoolsExport'),
        [Alias("OutFile", "FileName")]
        [string]$FilePath,
        [switch]$ExcludePassword,
        [switch]$Append,
        [switch]$Passthru,
        [Microsoft.SqlServer.Management.Smo.LinkedServer[]]$InputObject,
        [switch]$EnableException
    )
    begin {
        $null = Test-ExportDirectory -Path $Path
    }
    process {
        if (Test-FunctionInterrupt) { return }

        if ($IsLinux -or $IsMacOS) {
            Stop-Function -Message "This command is not supported on Linux or macOS"
            return
        }

        foreach ($instance in $SqlInstance) {
            # The dedicated admin connection is closed in the finally: the continue for nothing to export, the -Continue for a
            # failed decryption or write, a throw under EnableException and a stopped pipeline skipped the disconnect at the end, and
            # SQL Server allows only one dedicated admin connection per instance. The finally starts before the connection opens:
            # the linked servers are read through it, and the -Continue for a failed read left the connection open.
            $dacOpened = $false
            try {
                try {
                    # Do we need a dedicated admin connection to the source for password retrieval?
                    # If passwords are excluded, we don't need a DAC
                    if ($ExcludePassword) { $dacNeeded = $false } else { $dacNeeded = $true }

                    # Do we have a dedicated admin connection already?
                    $dacConnected = Test-DacConnection -InputObject $instance

                    # With the configuration commands.passworddecryption.dac set to Local, Get-DecryptedObject reads the passwords over a
                    # dedicated admin connection on the host, so none is opened here. One that is passed in is still used.
                    if ($dacNeeded -and -not $dacConnected -and (Get-DbatoolsConfigValue -FullName "commands.passworddecryption.dac") -eq "Local") {
                        Write-Message -Level Verbose -Message "The passwords are read over a dedicated admin connection on the host."
                        $dacNeeded = $false
                    }

                    if ($dacNeeded) {
                        if ($dacConnected) {
                            Write-Message -Level Verbose -Message "Reusing dedicated admin connection for password retrieval."
                            $server = $instance.InputObject
                        } else {
                            Write-Message -Level Verbose -Message "Opening dedicated admin connection for password retrieval."
                            try {
                                $server = Connect-DbaInstance -SqlInstance $instance -SqlCredential $SqlCredential -MinimumVersion 9 -DedicatedAdminConnection -WarningAction SilentlyContinue
                            } catch {
                                $splatDacFailure = @{
                                    Message     = (Get-DacFailureMessage -SqlInstance $instance)
                                    Category    = "ConnectionError"
                                    ErrorRecord = $_
                                    Target      = $instance
                                    Continue    = $true
                                }
                                Stop-Function @splatDacFailure
                            }
                            $dacOpened = $true
                        }
                    } else {
                        Write-Message -Level Verbose -Message "Opening or reusing normal connection because passwords are excluded or read on the host."
                        $server = Connect-DbaInstance -SqlInstance $instance -SqlCredential $SqlCredential -MinimumVersion 9
                    }
                    $InputObject = $server.LinkedServers
                } catch {
                    Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $instance -Continue
                }

                if ($LinkedServer) {
                    $InputObject = $InputObject | Where-Object Name -in $LinkedServer
                }

                if (-not $InputObject) {
                    Write-Message -Level Verbose -Message "Nothing to export"
                    continue
                }

                $FilePath = Get-ExportFilePath -Path $PSBoundParameters.Path -FilePath $PSBoundParameters.FilePath -Type sql -ServerName $instance

                $sql = @()

                if ($ExcludePassword) {
                    $sql += $InputObject.Script()
                } else {
                    # Without the passwords the script holds a placeholder for them, and it would overwrite a good export, so
                    # nothing is written or returned for this instance when they cannot be read.
                    $splatDecryptLinkedServer = @{
                        SqlInstance     = $server
                        Credential      = $Credential
                        Type            = "LinkedServer"
                        EnableException = $true
                    }
                    try {
                        $decrypted = Get-DecryptedObject @splatDecryptLinkedServer
                    } catch {
                        $splatDecryptFailure = @{
                            Message     = "Failed to decrypt the linked server passwords on $instance, so nothing is exported for it. Use -ExcludePassword to export the linked servers without the passwords."
                            ErrorRecord = $_
                            Target      = $instance
                            Continue    = $true
                        }
                        Stop-Function @splatDecryptFailure
                    }

                    foreach ($ls in $InputObject) {
                        $currentls = $decrypted | Where-Object Name -eq $ls.Name
                        if ($currentls.Password) {
                            $tempsql = $ls.Script()
                            foreach ($map in $currentls) {
                                if ($map.Identity -isnot [dbnull]) {
                                    $rmtuser = $map.Identity.Replace("'", "''")
                                    $password = $map.Password.Replace("'", "''")
                                }
                                $tempsql = $tempsql.Replace(' /* For security reasons the linked server remote logins password is changed with ######## */', '')
                                $tempsql = $tempsql.Replace("rmtuser=N'$rmtuser',@rmtpassword='########'", "rmtuser=N'$rmtuser',@rmtpassword='$password'")
                            }
                            $sql += $tempsql
                        } else {
                            $sql += $ls.Script()
                        }
                    }
                }
                if ($Passthru) {
                    $sql
                } elseif ($Path -or $FilePath) {
                    try {
                        if ($Append) {
                            Add-Content -Path $FilePath -Value $sql
                        } else {
                            Set-Content -Path $FilePath -Value $sql
                        }
                        Get-ChildItem -Path $FilePath
                    } catch {
                        Stop-Function -Message "Can't write to $FilePath" -ErrorRecord $_ -Continue
                    }
                } else {
                    $sql
                }
            } finally {
                if ($dacOpened) {
                    $null = $server | Disconnect-DbaInstance -WhatIf:$false
                }
            }
        }
    }
}