function Get-DbaComputerCertificate {
    <#
    .SYNOPSIS
        Retrieves X.509 certificates from Windows certificate stores that can be used for SQL Server TLS encryption

    .DESCRIPTION
        Scans Windows certificate stores to find X.509 certificates suitable for enabling SQL Server network encryption. By default, returns only certificates with Server Authentication capability from the LocalMachine\My store, which are the certificates SQL Server can actually use for TLS connections. This saves you from manually browsing certificate stores and checking enhanced key usage extensions when configuring Force Encryption or setting up secure SQL Server connections.

    .PARAMETER ComputerName
        Specifies the target computer(s) to scan for certificates. Defaults to localhost.
        Use this when you need to check certificates on remote SQL Server machines or when configuring network encryption across multiple instances.
        For SQL Server clusters, specify each individual cluster node separately since certificates are stored per machine, not per cluster resource.

    .PARAMETER Credential
        Allows you to login to $ComputerName using alternative credentials.

    .PARAMETER Store
        Specifies which Windows certificate store location to search. Defaults to LocalMachine.
        Use LocalMachine for certificates that SQL Server service accounts can access, or CurrentUser for user-specific certificates.
        SQL Server typically requires certificates in LocalMachine store for network encryption to work properly.

    .PARAMETER Folder
        Specifies which certificate folder within the store to search. Defaults to My (Personal certificates).
        Use My for personal certificates with private keys, Root for trusted root certificates, or other folders based on certificate type.
        SQL Server network encryption typically uses certificates from the My folder since they contain the required private keys.

    .PARAMETER Path
        Specifies the file system path to a certificate file (.cer, .crt, .pfx) to load and analyze.
        Use this when you need to examine a certificate file before installing it to a certificate store.
        This bypasses the Store and Folder parameters since the certificate is loaded directly from the file system.
        The file is read on the computer given with ComputerName.

    .PARAMETER Type
        Filters certificates by their intended usage. Service returns only certificates with Server Authentication capability, All returns every certificate.
        Use Service (default) to find certificates that SQL Server can actually use for network encryption and TLS connections.
        Service certificates have the required Enhanced Key Usage extension (1.3.6.1.5.5.7.3.1) that enables them for server authentication scenarios.

    .PARAMETER Thumbprint
        Filters results to return only certificates with the specified thumbprint(s). Accepts multiple thumbprints.
        Use this when you need to verify specific certificates exist or check their properties before configuring SQL Server network encryption.
        The thumbprint is the unique SHA-1 hash identifier that SQL Server uses in its certificate configuration.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Certificate, Security
        Author: Chrissy LeMaire (@cl), netnerds.net

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Get-DbaComputerCertificate

    .OUTPUTS
        System.Security.Cryptography.X509Certificates.X509Certificate2

        Returns one object per certificate found in the specified store and folder. The object is a copy of the properties of the X509Certificate2 (type name Selected.System.Security.Cryptography.X509Certificates.X509Certificate2), also for the local computer, so the methods of the certificate are not available on it. For a private key, pipe the selected store entry to Add-DbaComputerCertificate or Backup-DbaComputerCertificate -Type Pfx with -SecurePassword. These commands reopen the source store by thumbprint.

        Default display properties (via Select-DefaultView):
        - ComputerName: The name of the computer where the certificate is stored
        - Store: The certificate store location (CurrentUser or LocalMachine)
        - Folder: The certificate folder/container name (My, Root, AddressBook, etc.)
        - Name: The friendly name of the certificate (added via Add-Member; FriendlyName carries the same value, also for remote computers)
        - DnsNameList: Collection of DNS names associated with the certificate
        - Thumbprint: The SHA-1 hash fingerprint uniquely identifying the certificate
        - NotBefore: DateTime when the certificate becomes valid
        - NotAfter: DateTime when the certificate expires
        - Subject: The distinguished name of the subject (entity the certificate is issued to)
        - Issuer: The distinguished name of the certificate issuer (CA that signed it)
        - Algorithm: The signature algorithm used by the certificate (added via Add-Member)

        Additional properties available from the X509Certificate2 object:
        - PublicKey: The public key cryptographic information
        - HasPrivateKey: Boolean indicating if the certificate in the store has a private key, also for remote computers
        - EnhancedKeyUsageList: The enhanced key usages of the certificate, including the ones the certificate store adds, also for remote computers
        - SourceComputerName: For a remote store, the address used to connect to the computer, retained for a later export
        - SourceStoreName: The Windows name of the opened store (for example, CA for CertificateAuthority), retained for a later export
        - PrivateKey: The private key object, only for the local computer. It is $null for a remote computer, also when HasPrivateKey is True, and in Windows PowerShell also for a key of a Key Storage Provider (CNG)
        - Version: The X.509 certificate version
        - SerialNumber: The serial number assigned by the issuer
        - SignatureAlgorithm: Algorithm details for the certificate signature
        - Extensions: Collection of certificate extensions
        - SignatureAlgorithmOid: Object identifier for the signature algorithm
        - IssuerName: X500DistinguishedName of the issuer
        - SubjectName: X500DistinguishedName of the subject

    .EXAMPLE
        PS C:\> Get-DbaComputerCertificate

        Gets computer certificates on localhost that are candidates for using with SQL Server's network encryption

    .EXAMPLE
        PS C:\> Get-DbaComputerCertificate -ComputerName sql2016

        Gets computer certificates on sql2016 that are candidates for using with SQL Server's network encryption

    .EXAMPLE
        PS C:\> Get-DbaComputerCertificate -ComputerName sql2016 -Thumbprint 8123472E32AB412ED4288888B83811DB8F504DED, 04BFF8B3679BB01A986E097868D8D494D70A46D6

        Gets computer certificates on sql2016 that match thumbprints 8123472E32AB412ED4288888B83811DB8F504DED or 04BFF8B3679BB01A986E097868D8D494D70A46D6
    #>
    [CmdletBinding()]
    param (
        [parameter(ValueFromPipeline)]
        [DbaInstanceParameter[]]$ComputerName = $env:COMPUTERNAME,
        [PSCredential]$Credential,
        [string[]]$Store = "LocalMachine",
        [string[]]$Folder = "My",
        [ValidateSet("All", "Service")]
        [string]$Type = "Service",
        [string]$Path,
        [string[]]$Thumbprint,
        [switch]$EnableException
    )

    begin {
        #region Scriptblock for remoting
        $scriptBlock = {
            param (
                $Thumbprint,
                $Store,
                $Folder,
                $Path,
                $Type
            )

            if ($Path) {
                $bytes = [System.IO.File]::ReadAllBytes($path)
                # The constructor, because Import() throws "X509Certificate is immutable on this platform" in PowerShell 7.
                $Certificate = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 -ArgumentList @(, $bytes)
                Add-Member -Force -InputObject $Certificate -NotePropertyName HasKey -NotePropertyValue $Certificate.HasPrivateKey
                return $Certificate
            }

            function Get-CoreCertStore {
                [CmdletBinding()]
                param (
                    [ValidateSet("CurrentUser", "LocalMachine")]
                    [string]$Store,
                    [string]$Folder,
                    [ValidateSet("ReadOnly", "ReadWrite")]
                    [string]$Flag = "ReadOnly"
                )

                $storename = [System.Security.Cryptography.X509Certificates.StoreLocation]$Store
                # A folder of the StoreName enum by its enum name, so that CertificateAuthority opens CA. Every other folder, such as
                # WebHosting or Remote Desktop, by its own name. Those used to fail the validation of the parameter, which the catch
                # below hid, so that the folder looked empty.
                # Only an actual name of the enum: -as would also turn a number into one of its values
                if ([System.Enum]::GetNames([System.Security.Cryptography.X509Certificates.StoreName]) -contains $Folder) {
                    $foldername = [System.Security.Cryptography.X509Certificates.StoreName]$Folder
                } else {
                    $foldername = [string]$Folder
                }
                # OpenExistingOnly, so that a misspelled folder is not created by reading it
                $flags = [System.Security.Cryptography.X509Certificates.OpenFlags]"$Flag, OpenExistingOnly"
                $certstore = New-Object System.Security.Cryptography.X509Certificates.X509Store -ArgumentList $foldername, $storename
                $certstore.Open($flags)

                $certstore
            }

            function Get-CoreCertificate {
                [CmdletBinding()]
                param (
                    [ValidateSet("CurrentUser", "LocalMachine")]
                    [string]$Store,
                    [string]$Folder,
                    [ValidateSet("ReadOnly", "ReadWrite")]
                    [string]$Flag = "ReadOnly",
                    [string[]]$Thumbprint
                )

                $splatCoreStore = @{
                    Store  = $Store
                    Folder = $Folder
                    Flag   = $Flag
                }
                $openedStore = Get-CoreCertStore @splatCoreStore
                try {
                    $sourceStoreName = $openedStore.Name
                    $certs = $openedStore.Certificates
                } finally {
                    $openedStore.Close()
                }

                if ($Thumbprint) {
                    $certs = $certs | Where-Object Thumbprint -in $Thumbprint
                }

                foreach ($c in $certs) {
                    Add-Member -Force -InputObject $c -NotePropertyName Algorithm -NotePropertyValue $c.SignatureAlgorithm.FriendlyName
                    Add-Member -Force -InputObject $c -NotePropertyName ComputerName -NotePropertyValue $env:ComputerName
                    # had to add Name because remotely, "FriendlyName" refused to work. no idea why.
                    Add-Member -Force -InputObject $c -NotePropertyName Name -NotePropertyValue $c.FriendlyName.ToString()
                    # HasPrivateKey belongs to the store entry as well, and so do the usages that the store adds to EnhancedKeyUsageList,
                    # as it does for most root certification authorities. The serializer drops a note property that has the name of a
                    # property of the certificate, so they travel as HasKey and EkuList and are put back on the other side.
                    Add-Member -Force -InputObject $c -NotePropertyName HasKey -NotePropertyValue $c.HasPrivateKey
                    Add-Member -Force -InputObject $c -NotePropertyName EkuList -NotePropertyValue $c.EnhancedKeyUsageList
                    Add-Member -Force -InputObject $c -NotePropertyName Store -NotePropertyValue $Store
                    Add-Member -Force -InputObject $c -NotePropertyName SourceStoreName -NotePropertyValue $sourceStoreName
                    Add-Member -Force -InputObject $c -NotePropertyName Folder -NotePropertyValue $Folder -Passthru
                }
            }

            if ($Thumbprint) {
                try {
                    <# DO NOT use Write-Message as this is inside of a script block #>
                    Write-Verbose "Searching Cert:\$Store\$Folder"
                    Get-CoreCertificate -Store $Store -Folder $Folder -Thumbprint $Thumbprint
                } catch {
                    # don't care - there's a weird issue with remoting where an exception gets thrown for no apparent reason
                    # here to avoid an empty catch
                    $null = 1
                }
            } else {
                try {
                    <# DO NOT use Write-Message as this is inside of a script block #>
                    Write-Verbose "Searching Cert:\$Store\$Folder"
                    if ($Type -eq "Service") {
                        Get-CoreCertificate -Store $Store -Folder $Folder | Where-Object EnhancedKeyUsageList -match '1\.3\.6\.1\.5\.5\.7\.3\.1'
                    } else {
                        Get-CoreCertificate -Store $Store -Folder $Folder
                    }
                } catch {
                    # still don't care
                    # here to avoid an empty catch
                    $null = 1
                }
            }
        }
        #endregion Scriptblock for remoting
    }

    process {
        foreach ($computer in $computername) {
            if ($Store -eq "All") {
                try {
                    $Store = Invoke-Command2 -ComputerName $computer -Credential $Credential -ScriptBlock { Get-ChildItem Cert: | Select-Object -ExpandProperty Location } -Raw
                } catch {
                    Stop-Function -Message "Issue connecting to computer" -ErrorRecord $_ -Target $computer -Continue
                }
            }
            if ($Folder -eq "All") {
                try {
                    $Folder = Invoke-Command2 -ComputerName $computer -Credential $Credential -ScriptBlock { Get-ChildItem Cert: | Select-Object -ExpandProperty StoreNames | Select-Object -ExpandProperty Keys } -Raw
                } catch {
                    Stop-Function -Message "Issue connecting to computer" -ErrorRecord $_ -Target $computer -Continue
                }
            }
            foreach ($currentStore in $Store) {
                foreach ($currentFolder in $Folder) {
                    try {
                        # Type goes in as an argument: on a remote computer the scriptblock cannot see the variables of this command.
                        $splatGetCertificate = @{
                            ComputerName = $computer
                            Credential   = $Credential
                            ScriptBlock  = $scriptBlock
                            ArgumentList = $thumbprint, $currentStore, $currentFolder, $Path, $Type
                            ErrorAction  = "Stop"
                        }
                        $certificates = Invoke-Command2 @splatGetCertificate
                    } catch {
                        Stop-Function -Message "Issue connecting to computer" -ErrorRecord $_ -Target $computer -Continue
                    }
                    foreach ($certificate in $certificates) {
                        # Use the caller's address for a later export. The remote store reports only its short computer name.
                        if (-not $computer.IsLocalHost -and -not $Path) {
                            $certificate | Add-Member -NotePropertyName SourceComputerName -NotePropertyValue $computer.ComputerName
                        }
                        # Remoting rebuilds the certificate on this side from its raw bytes, and the friendly name is a
                        # property of the store entry, not of the certificate - so it arrives empty from a remote computer.
                        # The scriptblock carries it over as Name; put it back where callers expect it.
                        if (-not $certificate.FriendlyName -and $certificate.Name) {
                            try {
                                $certificate.FriendlyName = $certificate.Name
                            } catch {
                                Write-Message -Level Verbose -Message "Could not restore the friendly name $($certificate.Name) on the certificate object: $PSItem"
                            }
                        }
                        # The same for HasPrivateKey and EnhancedKeyUsageList. From a remote computer HasPrivateKey arrives as False, also
                        # when the key is there, and EnhancedKeyUsageList holds only the usages written in the certificate itself.
                        if ($certificate.PSObject.Properties["HasKey"]) {
                            Add-Member -Force -InputObject $certificate -NotePropertyName HasPrivateKey -NotePropertyValue $certificate.HasKey
                            $certificate.PSObject.Properties.Remove("HasKey")
                        }
                        if ($certificate.PSObject.Properties["EkuList"]) {
                            Add-Member -Force -InputObject $certificate -NotePropertyName EnhancedKeyUsageList -NotePropertyValue $certificate.EkuList
                            $certificate.PSObject.Properties.Remove("EkuList")
                        }
                        $certificate | Select-DefaultView -Property ComputerName, Store, Folder, Name, DnsNameList, Thumbprint, NotBefore, NotAfter, Subject, Issuer, Algorithm
                    }
                }
            }
        }
    }
}
