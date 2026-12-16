function Get-DecryptedObject {
    <#
    .SYNOPSIS
        Internal function.

    .DESCRIPTION
        Decrypts credentials or linked server passwords from a SQL Server instance using the service master key.
        This is necessary because SQL Server does not allow retrieval of plaintext passwords for security reasons.
        By leveraging the service master key and the encryption mechanism used by SQL Server, this function can extract the actual passwords for credentials and linked servers.

        Two connections to the instance are needed and by default both are established from the machine running the command:
        - The dedicated admin connection (DAC) passed in as SqlInstance, needed to read master.sys.syslnklgns and sys.sysobjvalues. Callers open it with Connect-DbaInstance -DedicatedAdminConnection, which uses ADMIN:localhost for a local instance and a remote DAC otherwise. Only the remote case needs remote admin connections enabled and the DAC port reachable.
        - Access to the Windows host, needed to unprotect the service master key with the entropy stored in the registry. Invoke-Command2 uses PowerShell remoting for a remote host and runs the script block locally otherwise.

        Up to dbatools 2.7 this function opened a local DAC itself from inside the PowerShell remoting session, which did not need remote admin connections. That was removed in #10174 so that one DAC can be opened early and shared across all commands that need it, because SQL Server only allows one DAC per instance.

        The configuration commands.passworddecryption.dac brings that back as an option (#10549). Set to Local, the callers open no DAC and pass in a normal connection. This function then runs the password query over a DAC on the host, through Invoke-Command2 like the service master key, and at the DAC port that SQL Server writes to the registry when it starts:
        - tcp:127.0.0.1,<port> for a standalone instance. A DAC over the loopback address needs neither remote admin connections nor SQL Browser.
        - tcp:<virtual network name>,<port> for a failover cluster instance, on the node that owns it. Its DAC does not listen on the loopback address, so remote admin connections must be enabled.
        That DAC uses Windows authentication as the remoting identity, and it is the only DAC of the whole operation. On the host itself, Invoke-Command2 opens no remoting session and does not use -Credential, so there the DAC opens as the current user, as the service master key is read. A DAC that is passed in is always used, because SQL Server allows only one per instance.

        This function is used by the following public functions:
        - Copy-DbaCredential
        - Copy-DbaDbMail
        - Copy-DbaLinkedServer
        - Export-DbaCredential
        - Export-DbaLinkedServer

        This function is heavily based on Antti Rantasaari's script at http://goo.gl/wpqSib
        (currently pointing to: https://www.netspi.com/decrypting-mssql-database-link-server-passwords/)
        Antti Rantasaari 2014, NetSPI
        License: BSD 3-Clause http://opensource.org/licenses/BSD-3-Clause

    .PARAMETER SqlInstance
        Dedicated admin connection (DAC) to the SQL Server instance. A normal connection makes this function read the passwords over a DAC on the host, see the description.

    .PARAMETER Credential
        This command requires access to the Windows OS via PowerShell remoting. Use this credential to connect to Windows using alternative credentials.

    .PARAMETER Type
        LinkedServer or Credential - what type of object to decrypt.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    #>
    param (
        [Parameter(Mandatory)]
        [Microsoft.SqlServer.Management.Smo.Server]$SqlInstance,
        [pscredential]$Credential,
        [Parameter(Mandatory)]
        [ValidateSet("LinkedServer", "Credential")]
        [string]$Type,
        [switch]$EnableException
    )

    $server = $SqlInstance
    $sourceName = $server.DomainInstanceName

    # Query Service Master Key from the database - remove padding from the key
    # key_id 102 eq service master key, thumbprint 3 means encrypted with machinekey
    Write-Message -Level Verbose -Message "Querying service master key"
    try {
        $sql = "SELECT SUBSTRING(crypt_property, 9, DATALENGTH(crypt_property) - 8) AS smk FROM sys.key_encryptions WHERE key_id = 102 AND thumbprint = 0x0300000001"
        $smkBytes = $server.Query($sql).smk
        if (-not $smkBytes) {
            $sql = "SELECT SUBSTRING(crypt_property, 9, DATALENGTH(crypt_property) - 8) AS smk FROM sys.key_encryptions WHERE key_id = 102 AND thumbprint = 0x03"
            $smkBytes = $server.Query($sql).smk
        }
    } catch {
        Stop-Function -Message "Can't execute query on $sourceName" -Target $server -ErrorRecord $_
        return
    }

    $fullComputerName = Resolve-DbaComputerName -ComputerName $server -Credential $Credential
    $serviceInstanceId = $server.ServiceInstanceId

    Write-Message -Level Verbose -Message "Decrypt the service master key"
    try {
        $serviceKey = Invoke-Command2 -Raw -ComputerName $fullComputerName -Credential $Credential -ArgumentList $serviceInstanceId, $smkBytes {
            $serviceInstanceId = $args[0]
            $smkBytes = $args[1]
            Add-Type -AssemblyName System.Security
            Add-Type -AssemblyName System.Core
            $entropy = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\$serviceInstanceId\Security\").Entropy
            $serviceKey = [System.Security.Cryptography.ProtectedData]::Unprotect($smkBytes, $entropy, 'LocalMachine')
            return $serviceKey
        }
    } catch {
        Stop-Function -Message "Can't unprotect registry data on $sourceName. Do you have administrative access to the Windows registry on $($sourceName)? Otherwise, we're out of ideas." -Target $sourceName
        return
    }

    # Choose the encryption algorithm based on the SMK length - 3DES for 2008, AES for 2012
    # Choose IV length based on the algorithm
    Write-Message -Level Verbose -Message "Choose the encryption algorithm based on the SMK length - 3DES for 2008, AES for 2012"

    if (($serviceKey.Length -ne 16) -and ($serviceKey.Length -ne 32)) {
        Write-Message -Level Verbose -Message "ServiceKey found: $serviceKey.Length"
        Stop-Function -Message "Unknown key size. Do you have administrative access to the Windows registry on $($sourceName)? Otherwise, we're out of ideas." -Target $sourceName
        return
    }

    if ($serviceKey.Length -eq 16) {
        $decryptor = New-Object System.Security.Cryptography.TripleDESCryptoServiceProvider
        $ivlen = 8
    } elseif ($serviceKey.Length -eq 32) {
        $decryptor = New-Object System.Security.Cryptography.AESCryptoServiceProvider
        $ivlen = 16
    }

    $sql = switch ($Type) {
        "LinkedServer" {
            "SELECT sysservers.srvname AS Name,
                NULL AS Quotename,
                syslnklgns.name AS [Identity],
                SUBSTRING(syslnklgns.pwdhash, 5, $ivlen) AS iv,
                SUBSTRING(syslnklgns.pwdhash, $($ivlen + 5), DATALENGTH(syslnklgns.pwdhash) - $($ivlen + 4)) AS pass,
                NULL AS MappedClassType,
                NULL AS ProviderName
            FROM master.sys.syslnklgns
                INNER JOIN master.sys.sysservers
                ON syslnklgns.srvid = sysservers.srvid
            WHERE LEN(syslnklgns.pwdhash) > 0"
        }
        "Credential" {
            "SELECT cred.name AS Name,
                QUOTENAME(cred.name) AS Quotename,
                cred.credential_identity AS [Identity],
                SUBSTRING(obj.imageval, 5, $ivlen) AS iv,
                SUBSTRING(obj.imageval, $($ivlen + 5), DATALENGTH(obj.imageval) - $($ivlen + 4)) AS pass,
                cred.target_type AS MappedClassType,
                cp.name AS ProviderName
            FROM sys.credentials cred
                INNER JOIN sys.sysobjvalues obj
                ON cred.credential_id = obj.objid
                LEFT OUTER JOIN sys.cryptographic_providers cp
                ON cred.target_id = cp.provider_id
            WHERE valclass = 28
                AND valnum = 2"
        }
    }

    if (Test-DacConnection -InputObject $server) {
        Write-Message -Level Verbose -Message "Query password information from the Db."
        try {
            $results = $server.Query($sql)
        } catch {
            Stop-Function -Message "Can't execute password query on $sourceName." -Target $server -ErrorRecord $_
            return
        }
    } else {
        # The caller opened no dedicated admin connection, because the configuration commands.passworddecryption.dac is Local.
        if ($server.IsClustered) {
            # A failover cluster instance does not listen for the DAC on the loopback address of its node, and SQL Server
            # treats a DAC over its virtual network name as remote. dbatools does not switch the setting on by itself.
            if ($server.Configuration.RemoteDacConnectionsEnabled.RunValue -ne 1) {
                Stop-Function -Message "$sourceName is a failover cluster instance, which accepts a dedicated admin connection on its host only with remote admin connections enabled: Set-DbaSpConfigure -SqlInstance $sourceName -Name RemoteDacConnectionsEnabled -Value 1" -Target $server
                return
            }
            $dacHost = $server.NetName
        } else {
            $dacHost = "127.0.0.1"
        }

        Write-Message -Level Verbose -Message "Query password information over a dedicated admin connection on $fullComputerName."
        try {
            # ErrorAction Stop turns an error thrown on a remote host into a terminating one here, as it is on the local host.
            $splatHostDac = @{
                Raw          = $true
                ComputerName = $fullComputerName
                Credential   = $Credential
                ArgumentList = $serviceInstanceId, $dacHost, $sql
                ErrorAction  = "Stop"
            }
            $passwordXml = Invoke-Command2 @splatHostDac -ScriptBlock {
                $serviceInstanceId = $args[0]
                $dacHost = $args[1]
                $sql = $args[2]
                # SQL Server writes the port of the DAC to the registry when it starts listening for it. Connecting to that port
                # needs no SQL Browser, which otherwise is the only way to find the DAC port of a named instance.
                $dacPort = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\$serviceInstanceId\MSSQLServer\SuperSocketNetLib\AdminConnection\Tcp" -ErrorAction SilentlyContinue).TcpDynamicPorts
                if (-not $dacPort) {
                    throw "Found no port of the dedicated admin connection in the registry of $env:COMPUTERNAME. SQL Server writes it when it listens for the DAC, which SQL Server Express does only with trace flag 7806."
                }
                $dacAddress = "tcp:$dacHost,$dacPort"
                $connection = New-Object System.Data.SqlClient.SqlConnection "Data Source=$dacAddress;Integrated Security=True;Pooling=False"
                try {
                    try {
                        $connection.Open()
                    } catch {
                        # The message names the host and the address, so that a caller that passes on only the error still tells
                        # where the DAC failed.
                        $openException = $_.Exception
                        if ($openException.InnerException) {
                            $openException = $openException.InnerException
                        }
                        throw "Could not open the dedicated admin connection on $env:COMPUTERNAME over $($dacAddress): $($openException.Message)"
                    }
                    $command = New-Object System.Data.SqlClient.SqlCommand $sql, $connection
                    $table = New-Object System.Data.DataTable "Passwords"
                    $table.Load($command.ExecuteReader())
                    # PowerShell remoting turns DBNull into an empty string, and Export-DbaLinkedServer tells a missing remote user
                    # by DBNull. As XML with its schema, the rows come back as they are, with DBNull and the binary columns.
                    $writer = New-Object System.IO.StringWriter
                    $table.WriteXml($writer, [System.Data.XmlWriteMode]::WriteSchema)
                    $writer.ToString()
                } finally {
                    $connection.Dispose()
                }
            }
            $passwordTable = New-Object System.Data.DataTable
            $null = $passwordTable.ReadXml((New-Object System.IO.StringReader $passwordXml))
            $results = $passwordTable.Rows
        } catch {
            $splatHostDacFailure = @{
                Message     = "Could not read the passwords over a dedicated admin connection on the host of $sourceName."
                Target      = $server
                ErrorRecord = $_
            }
            Stop-Function @splatHostDacFailure
            return
        }
    }

    Write-Message -Level Verbose -Message "Go through each row in results"
    foreach ($result in $results) {
        # decrypt the password using the service master key and the extracted IV
        $decryptor.Padding = "None"
        $decrypt = $decryptor.Createdecryptor($serviceKey, $result.iv)
        $stream = New-Object System.IO.MemoryStream ( , $result.pass)
        $crypto = New-Object System.Security.Cryptography.CryptoStream $stream, $decrypt, "Write"

        $crypto.Write($result.pass, 0, $result.pass.Length)
        [byte[]]$decrypted = $stream.ToArray()

        # convert decrypted password to unicode
        $encode = New-Object System.Text.UnicodeEncoding

        # Print results - removing the weird padding (8 bytes in the front, some bytes at the end)...
        $i = 8; foreach ($b in $decrypted) { if ($decrypted[$i] -ne 0 -and $decrypted[$i + 1] -ne 0 -or $i -eq $decrypted.Length) { $i -= 1; break; }; $i += 1; }
        $decrypted = $decrypted[8 .. $i]

        [PSCustomObject]@{
            Name            = $result.Name
            Quotename       = $result.Quotename
            Identity        = $result.Identity
            Password        = $encode.GetString($decrypted)
            MappedClassType = $result.MappedClassType
            ProviderName    = $result.ProviderName
        }
    }
}