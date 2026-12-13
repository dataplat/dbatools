function Import-ComputerCertificate {
    # The caller approves each target before handing off the in-memory PFX.
    [CmdletBinding()]
    param (
        [DbaInstanceParameter]$ComputerName,
        [PSCredential]$Credential,
        [byte[]]$CertificateData,
        [SecureString]$SecurePassword,
        [string]$Store,
        [string]$Folder,
        [string[]]$Flag
    )

    if ("NonExportable" -in $Flag) {
        # It needs at least one flag
        $Flag = @($Flag | Where-Object { $PSItem -notin "Exportable", "NonExportable" })
        if ("EphemeralKeySet" -notin $Flag -and "PersistKeySet" -notin $Flag) {
            $Flag += "PersistKeySet"
        }
    }

    # Ensure the correct store is used
    if ($Store -eq "LocalMachine") {
        $Flag += "MachineKeySet"
    } else {
        $Flag += "UserKeySet"
    }
    $flags = $Flag -join ","
    Write-Message -Level Verbose -Message "Flags: $flags"

    #region Remoting Script
    $scriptBlock = {
        param (
            $CertificateData,
            [SecureString]$SecurePassword,
            $Store,
            $Folder,
            $flags
        )

        # Use X509Certificate2Collection to import the full certificate chain
        $certCollection = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2Collection
        Write-Verbose -Message "Importing certificate chain to $Store\$Folder using flags: $flags"
        $tempStore = New-Object System.Security.Cryptography.X509Certificates.X509Store -ArgumentList $Folder, $Store
        try {
            $tempStore.Open("ReadWrite")
            # Previously this happened on the caller as described below. Keep the SecureString until import instead.
            # Convert SecureString to plain text for passing to remote scriptblock
            # (PowerShell remoting encrypts the connection, so this is safe)
            $plainPassword = $null
            $ptr = [IntPtr]::Zero
            try {
                if ($SecurePassword) {
                    $ptr = [System.Runtime.InteropServices.Marshal]::SecureStringToGlobalAllocUnicode($SecurePassword)
                    $plainPassword = [System.Runtime.InteropServices.Marshal]::PtrToStringUni($ptr)
                }
                $certCollection.Import($CertificateData, $plainPassword, $flags)
            } finally {
                # Always clean up the plain text password from memory
                $plainPassword = $null
                if ($ptr -ne [IntPtr]::Zero) {
                    [System.Runtime.InteropServices.Marshal]::ZeroFreeGlobalAllocUnicode($ptr)
                }
            }

            # Import all certificates in the chain
            foreach ($cert in $certCollection) {
                $tempStore.Add($cert)
                Write-Verbose -Message "Imported certificate: $($cert.Subject) (Thumbprint: $($cert.Thumbprint))"
            }

            Write-Verbose -Message "Searching Cert:\$Store\$Folder for imported certificates"
            foreach ($cert in $certCollection) {
                $storeCert = Get-Item -LiteralPath "Cert:\$Store\$Folder\$($cert.Thumbprint)" -ErrorAction Stop
                # HasPrivateKey and FriendlyName belong to the store entry and are lost when the certificate goes back through a
                # WinRM session. The serializer drops a note property that has the name of a property of the certificate, so
                # they travel as HasKey and FriendlyNameValue.
                $properties = @{
                    HasKey            = $storeCert.HasPrivateKey
                    FriendlyNameValue = $storeCert.FriendlyName
                    ComputerName      = $env:COMPUTERNAME
                    Store             = $Store
                    Folder            = $Folder
                }
                $storeCert | Add-Member -NotePropertyMembers $properties -PassThru
            }
        } finally {
            $tempStore.Close()
            foreach ($importedCert in $certCollection) {
                $importedCert.Reset()
            }
        }
    }
    #endregion Remoting Script

    $splatImport = @{
        ComputerName = $ComputerName
        Credential   = $Credential
        ScriptBlock  = $scriptBlock
        ArgumentList = $CertificateData, $SecurePassword, $Store, $Folder, $flags
        ErrorAction  = "Stop"
    }
    Invoke-Command2 @splatImport
}
