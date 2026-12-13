function Add-DbaComputerCertificate {
    <#
    .SYNOPSIS
        Imports X.509 certificates into the Windows certificate store on local or remote computers.

    .DESCRIPTION
        Imports X.509 certificates (including password-protected .pfx files with private keys) into the specified Windows certificate store on one or more computers. This function is essential for SQL Server TLS/SSL encryption setup, Availability Group certificate requirements, and Service Broker security configurations.

        When importing PFX files, the function imports the entire certificate chain, including intermediate certificates. This ensures proper certificate validation and prevents issues when using certificates with Set-DbaNetworkCertificate or other certificate-dependent operations.

        The function handles both certificate files from disk and certificate objects from the pipeline, supports remote installation via PowerShell remoting, and allows you to control import behavior through various flags like exportable/non-exportable private keys. By default, certificates are installed to the LocalMachine\My (Personal) store with exportable and persistent private keys, which is the standard location for SQL Server service certificates.

    .PARAMETER ComputerName
        The target computer or computers where certificates will be installed. Accepts server names, FQDNs, or IP addresses.
        Use this when installing certificates on remote SQL Server hosts or cluster nodes. Defaults to localhost when not specified.

    .PARAMETER Credential
        Allows you to login to $ComputerName using alternative credentials.

    .PARAMETER SourceCredential
        Credentials to reopen the source store when copying an existing certificate from Get-DbaComputerCertificate.
        If Get-DbaComputerCertificate used alternate credentials, pass them here as well. Credential applies to the destination.

    .PARAMETER SecurePassword
        The password for encrypted certificate files (.pfx files with private keys). Required when importing password-protected certificates.
        Also required when copying a private key from a Get-DbaComputerCertificate store entry. The PFX stays in memory.

    .PARAMETER Certificate
        A certificate object from the pipeline or PowerShell variable. Accepts X509Certificate2 objects from Get-ChildItem Cert:\ or other certificate commands.
        Also accepts Get-DbaComputerCertificate output. The command reopens the source store by thumbprint to export the private key,
        then installs the same certificate on each destination. The source certificate and key stay in place.
        A private key must be exportable. A certificate without a private key is copied as a public certificate.
        When the destination is the source store, the command leaves the existing entry alone.

    .PARAMETER Path
        The local file path to the certificate file (.cer, .crt, .pfx, .p12). The file must be accessible from the machine running the command.
        Specify this when installing certificates from files on disk, commonly used for SSL certificates or custom CA certificates.

    .PARAMETER Store
        The certificate store location where certificates will be installed. Options are LocalMachine (system-wide) or CurrentUser (user-specific).
        Use LocalMachine for SQL Server service certificates and system certificates that need to be available to services. Defaults to LocalMachine.

    .PARAMETER Folder
        The certificate store folder within the specified store. Common folders include My (Personal), Root (Trusted Root), and CA (Intermediate).
        Use My for SQL Server SSL certificates and Service Broker certificates. Defaults to My which is the Personal certificate store.

    .PARAMETER Flag
        Controls how certificate private keys are stored and accessed in the Windows certificate store. Determines security and accessibility characteristics.
        Use NonExportable for production SQL Server certificates to prevent private key extraction. Use Exportable when you need to back up or migrate certificates.

        Defaults to: Exportable, PersistKeySet

            EphemeralKeySet
            The key associated with a PFX file is created in memory and not persisted on disk when importing a certificate.

            Exportable
            Imported keys are marked as exportable.

            NonExportable
            Explicitly mark keys as nonexportable.

            PersistKeySet
            The key associated with a PFX file is persisted when importing a certificate.

            UserProtected
            Notify the user through a dialog box or other method that the key is accessed. The Cryptographic Service Provider (CSP) in use defines the precise behavior. NOTE: This can only be used when you add a certificate to localhost, as it causes a prompt to appear.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .PARAMETER WhatIf
        If this switch is enabled, no actions are performed but informational messages will be displayed that explain what would happen if the command were to run.

    .PARAMETER Confirm
        If this switch is enabled, you will be prompted for confirmation before executing any operations that change state.

    .NOTES
        Tags: Certificate, Security
        Author: Chrissy LeMaire (@cl), netnerds.net

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Add-DbaComputerCertificate

    .OUTPUTS
        System.Security.Cryptography.X509Certificates.X509Certificate2

        Returns one certificate object per imported certificate. When importing a PFX file containing a certificate chain, returns multiple objects - one for each certificate in the chain (root, intermediate, and leaf certificates).
        The object is a copy of the properties of the X509Certificate2 (type name Selected.System.Security.Cryptography.X509Certificates.X509Certificate2), also for the local computer, so the methods of the certificate are not available on it.

        Default display properties (via Select-DefaultView):
        - FriendlyName: The friendly name of the certificate (as configured in the certificate store, also for remote computers)
        - DnsNameList: Collection of DNS names the certificate is valid for (Subject Alternative Names)
        - Thumbprint: The SHA-1 hash of the certificate, used as a unique identifier
        - NotBefore: DateTime when the certificate becomes valid
        - NotAfter: DateTime when the certificate expires
        - Subject: The distinguished name of the certificate subject (organization, common name, etc.)
        - Issuer: The distinguished name of the certificate issuer (certification authority)

        Additional properties available on the X509Certificate2 object:
        - ComputerName: Destination computer name
        - Store: Destination store location
        - Folder: Destination folder within the store
        - Archived: Boolean indicating if the certificate is marked as archived in the store
        - Extensions: Collection of X.509 extensions (key usage, extended key usage, etc.)
        - HasPrivateKey: Boolean indicating if the certificate in the store has a private key, also for remote computers
        - IssuerName: X500DistinguishedName object for the issuer
        - PrivateKey: Cryptographic private key object, only for the local computer. It is $null for a remote computer, also when HasPrivateKey is True, and in Windows PowerShell also for a key of a Key Storage Provider (CNG)
        - PublicKey: Cryptographic public key object
        - SerialNumber: Serial number of the certificate
        - SignatureAlgorithm: Algorithm used to sign the certificate
        - SubjectName: X500DistinguishedName object for the subject
        - Version: X.509 version number

        Use Select-Object * to access all properties of the imported certificate objects.

    .EXAMPLE
        PS C:\> Add-DbaComputerCertificate -ComputerName Server1 -Path C:\temp\cert.cer

        Adds the local C:\temp\cert.cer to the remote server Server1 in LocalMachine\My (Personal).

    .EXAMPLE
        PS C:\> $password = Read-Host "Transfer password" -AsSecureString
        PS C:\> Get-DbaComputerCertificate -ComputerName sql01 -Thumbprint $thumbprint | Add-DbaComputerCertificate -ComputerName sql02, sql03 -SecurePassword $password

        Copies an installed certificate and its exportable private key from sql01 to sql02 and sql03 without creating a PFX file.

    .EXAMPLE
        PS C:\> Add-DbaComputerCertificate -Path C:\temp\cert.cer

        Adds the local C:\temp\cert.cer to the local computer's LocalMachine\My (Personal) certificate store.

    .EXAMPLE
        PS C:\> Add-DbaComputerCertificate -ComputerName sql01 -Path C:\temp\sql01.pfx -Confirm:$false -Flag NonExportable

        Adds the local C:\temp\sql01.pfx to sql01's LocalMachine\My (Personal) certificate store and marks the private key as non-exportable. Skips confirmation prompt.

    .EXAMPLE
        PS C:\> $password = Read-Host "Enter the SSL Certificate Password" -AsSecureString
        PS C:\> Add-DbaComputerCertificate -ComputerName sql01 -Path C:\cert\fullchain.pfx -SecurePassword $password
        PS C:\> Get-DbaComputerCertificate -ComputerName sql01 | Where-Object Subject -match "letsencrypt" | Set-DbaNetworkCertificate -SqlInstance sql01

        Imports a Let's Encrypt certificate with the full chain (including intermediate certificates) from a PFX file, then configures SQL Server to use it. The full chain import ensures that Set-DbaNetworkCertificate can properly set permissions on the certificate.

    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "Low")]
    param (
        [DbaInstance[]]$ComputerName = $env:COMPUTERNAME,
        [PSCredential]$Credential,
        [Alias("Password")]
        [SecureString]$SecurePassword,
        [parameter(ValueFromPipeline)]
        [object[]]$Certificate,
        [string]$Path,
        [string]$Store = "LocalMachine",
        [string]$Folder = "My",
        [ValidateSet("EphemeralKeySet", "Exportable", "PersistKeySet", "UserProtected", "NonExportable")]
        [string[]]$Flag = @("Exportable", "PersistKeySet"),
        [switch]$EnableException,
        [PSCredential]$SourceCredential
    )
    begin {
        # Track if we're dealing with a certificate collection from a file
        $collectionData = $null

        if ($Path) {
            if (-not (Test-Path -Path $Path)) {
                Stop-Function -Message "Path ($Path) does not exist." -Category InvalidArgument
                return
            }

            try {
                # Read file bytes and import locally to get certificate collection
                $fileBytes = [System.IO.File]::ReadAllBytes($Path)

                # Use X509Certificate2Collection to import the full certificate chain
                $certCollection = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2Collection

                # Handle password conversion for password-protected certificates (PFX files)
                $plainPassword = $null
                $ptr = [IntPtr]::Zero

                if ($SecurePassword) {
                    # Convert SecureString to plain text password for import/export operations
                    # Using plain text for both Import() and Export() in all PowerShell versions
                    # This is standard practice for .NET certificate operations
                    $ptr = [System.Runtime.InteropServices.Marshal]::SecureStringToGlobalAllocUnicode($SecurePassword)
                    $plainPassword = [System.Runtime.InteropServices.Marshal]::PtrToStringUni($ptr)
                }

                Write-Message -Level Verbose -Message "Importing Path: $Path"
                try {
                    # Import using plain text password (or null for non-password-protected certificates)
                    # Works reliably in all PowerShell versions v3+
                    # This import intentionally doesn't use $flags to allow re-export
                    # Without PersistKeySet, and reset in the finally below: the certificate is meant for the target computer, and with
                    # PersistKeySet every import of a PFX left a copy of its private key in a key store of this computer.
                    $null = $certCollection.Import($fileBytes, $plainPassword, "Exportable")

                    # Export requires plain text password
                    # Export the entire collection as a single PFX to preserve the chain
                    # This re-exports with the password, creating a fresh encrypted byte array that can be passed to remote
                    $collectionData = $certCollection.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::PFX, $plainPassword)

                    # Still set $Certificate so the process block knows we have something to process
                    # If we have a collection from a file, import it as a single unit to preserve the chain
                    $Certificate = , $certCollection
                } finally {
                    # Always clean up the plain text password from memory
                    if ($ptr -ne [IntPtr]::Zero) {
                        [System.Runtime.InteropServices.Marshal]::ZeroFreeGlobalAllocUnicode($ptr)
                    }
                    # Reset deletes the temporary key file now. Without it the file stays until the object is finalized, and in
                    # PowerShell 7 it stayed after the process had ended. The process block only needs $collectionData.
                    foreach ($importedCert in $certCollection) {
                        $importedCert.Reset()
                    }
                }
            } catch {
                Stop-Function -Message "Can't import certificate." -ErrorRecord $_
                return
            }
        }

        # A certificate that comes back from a WinRM session is rebuilt on this side from its raw data, and what belongs to the
        # store entry is lost: HasPrivateKey arrives as False, also when the key is there, and FriendlyName empty. The scriptblock
        # carries both as HasKey and FriendlyNameValue, and this puts them back.
        function Restore-StoreEntryProperty {
            param (
                [Parameter(ValueFromPipeline)]
                [object]$InputObject
            )
            process {
                if ($InputObject.PSObject.Properties["HasKey"]) {
                    Add-Member -Force -InputObject $InputObject -NotePropertyName HasPrivateKey -NotePropertyValue $InputObject.HasKey
                    $InputObject.PSObject.Properties.Remove("HasKey")
                }
                if ($InputObject.PSObject.Properties["FriendlyNameValue"]) {
                    Add-Member -Force -InputObject $InputObject -NotePropertyName FriendlyName -NotePropertyValue $InputObject.FriendlyNameValue
                    $InputObject.PSObject.Properties.Remove("FriendlyNameValue")
                }
                $InputObject
            }
        }

        $splatImport = @{
            Credential     = $Credential
            SecurePassword = $SecurePassword
            Store          = $Store
            Folder         = $Folder
            Flag           = $Flag
        }
        # The identity of each destination, asked once per computer
        $destinationIdentities = @{ }
    }
    process {
        if (Test-FunctionInterrupt) { return }

        if (-not $Certificate) {
            Stop-Function -Message "You must specify either Certificate or Path" -Category InvalidArgument
            return
        }

        # Handle individual certificates from pipeline
        :nextCertificate foreach ($cert in $Certificate) {
            $certData = $collectionData
            if (-not $collectionData -and (-not $cert.RawData -or -not $cert.Thumbprint -or $cert.HasPrivateKey -isnot [bool])) {
                Stop-Function -Message "Provide an X509Certificate2 or a certificate from Get-DbaComputerCertificate." -Continue
            }

            # The store the certificate comes from. Get-DbaComputerCertificate records it, and a certificate read from the Cert:
            # drive of this computer carries it in its provider path. Importing a certificate into its own store would replace the
            # key of the original entry, with -Flag NonExportable by one that cannot be exported any more.
            $sourceComputer = $null
            $sourceAccount = $null
            $sourceStore = $null
            $sourceFolder = $null
            $sourceIdentity = $null
            if (-not $collectionData) {
                if ($cert.ComputerName -and $cert.Store -and $cert.Folder) {
                    $sourceComputer = if ($cert.SourceComputerName) { $cert.SourceComputerName } else { $cert.ComputerName }
                    $sourceAccount = $SourceCredential
                    $sourceStore = $cert.Store
                    $sourceFolder = Get-ComputerCertificateSourceStoreName -Certificate $cert
                } elseif ($cert -is [System.Security.Cryptography.X509Certificates.X509Certificate2] -and $cert.PSParentPath -match "::(CurrentUser|LocalMachine)\\([^\\]+)$") {
                    $sourceComputer = $env:COMPUTERNAME
                    $sourceStore = $Matches[1]
                    $sourceFolder = $Matches[2]
                }
            }

            foreach ($computer in $ComputerName) {
                if ($sourceComputer -and $sourceStore -eq $Store -and $sourceFolder -eq $Folder) {
                    # The names cannot tell: one computer has several, and two computers in different domains can share one.
                    try {
                        if (-not $sourceIdentity) {
                            $splatSourceIdentity = @{
                                ComputerName = $sourceComputer
                                Credential   = $sourceAccount
                                Store        = $sourceStore
                            }
                            $sourceIdentity = Get-ComputerCertificateStoreIdentity @splatSourceIdentity
                        }
                        if (-not $destinationIdentities.ContainsKey($computer.ComputerName)) {
                            $splatDestinationIdentity = @{
                                ComputerName = $computer
                                Credential   = $Credential
                                Store        = $Store
                            }
                            $destinationIdentities[$computer.ComputerName] = Get-ComputerCertificateStoreIdentity @splatDestinationIdentity
                        }
                    } catch {
                        $splatFailure = @{
                            Message     = "Could not tell whether $computer is the source computer of certificate $($cert.Thumbprint)"
                            ErrorRecord = $PSItem
                            Target      = $computer
                            Continue    = $true
                        }
                        Stop-Function @splatFailure
                    }
                    if ($destinationIdentities[$computer.ComputerName] -eq $sourceIdentity) {
                        Write-Message -Level Verbose -Message "Skipping the source store $Store\$Folder on $computer."
                        continue
                    }
                }
                if (-not $PSCmdlet.ShouldProcess("$computer", "Import certificate into $Store\$Folder")) {
                    continue
                }
                if ("UserProtected" -in $Flag -and -not $computer.IsLocalHost) {
                    Stop-Function -Message "UserProtected flag is only valid for localhost because it causes a prompt, skipping for $computer" -Continue
                }
                if (-not $certData) {
                    try {
                        if ($cert -is [System.Security.Cryptography.X509Certificates.X509Certificate2]) {
                            $certData = $cert.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx, $SecurePassword)
                        } elseif (-not $cert.HasPrivateKey) {
                            $certData = $cert.RawData
                        } else {
                            $splatExport = @{
                                Certificate    = $cert
                                SecurePassword = $SecurePassword
                                Credential     = $SourceCredential
                            }
                            $certData = Export-ComputerCertificate @splatExport
                        }
                    } catch {
                        $splatFailure = @{
                            Message       = "Can't export certificate $($cert.Thumbprint)"
                            ErrorRecord   = $PSItem
                            Continue      = $true
                            ContinueLabel = "nextCertificate"
                        }
                        Stop-Function @splatFailure
                    }
                }
                try {
                    $splatImport.ComputerName = $computer
                    $splatImport.CertificateData = $certData
                    Import-ComputerCertificate @splatImport |
                        Restore-StoreEntryProperty |
                        Select-DefaultView -Property FriendlyName, DnsNameList, Thumbprint, NotBefore, NotAfter, Subject, Issuer
                } catch {
                    $splatFailure = @{
                        Message     = "Could not import certificate on $computer"
                        ErrorRecord = $PSItem
                        Target      = $computer
                        Continue    = $true
                    }
                    Stop-Function @splatFailure
                }
            }
        }
    }
}
