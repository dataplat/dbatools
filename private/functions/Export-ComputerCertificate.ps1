function Export-ComputerCertificate {
    # Get-DbaComputerCertificate returns selected properties. RawData alone cannot carry the private key.
    # Export in the source session so the client never has to install the key to forward it.
    # Returns Data, the PFX bytes, and MachineIdentity, which Import-ComputerCertificate compares to recognize the source computer
    # under another name. MachineIdentity is empty for an X509Certificate2, which is exported where it is.
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [object]$Certificate,
        [SecureString]$SecurePassword,
        [PSCredential]$Credential
    )

    if (-not $SecurePassword -or -not $SecurePassword.Length) {
        throw "Specify SecurePassword to protect the private key in the PFX."
    }

    if (-not $Certificate.HasPrivateKey) {
        throw "Certificate $($Certificate.Thumbprint) has no private key."
    }

    if ($Certificate -is [System.Security.Cryptography.X509Certificates.X509Certificate2]) {
        [PSCustomObject]@{
            Data            = $Certificate.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx, $SecurePassword)
            MachineIdentity = $null
        }
        return
    }

    if (-not $Certificate.ComputerName -or -not $Certificate.Store -or -not $Certificate.Folder -or -not $Certificate.Thumbprint) {
        throw "Provide a certificate from Get-DbaComputerCertificate with its computer, store, folder and thumbprint."
    }

    $exportKey = {
        param (
            $Store,
            $Folder,
            $Thumbprint,
            [SecureString]$Password
        )
        $sourceStore = New-Object System.Security.Cryptography.X509Certificates.X509Store -ArgumentList $Folder, $Store
        try {
            $sourceStore.Open("ReadOnly, OpenExistingOnly")
            $matchesByThumbprint = $sourceStore.Certificates.Find("FindByThumbprint", $Thumbprint, $false)
            if ($matchesByThumbprint.Count -ne 1 -or -not $matchesByThumbprint[0].HasPrivateKey) {
                throw "Could not find certificate $Thumbprint with its private key in $Store\$Folder on $env:COMPUTERNAME."
            }

            try {
                $exportedData = $matchesByThumbprint[0].Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx, $Password)
            } catch {
                throw "Could not export certificate $Thumbprint on $env:COMPUTERNAME. Check that the private key is accessible and exportable. $PSItem"
            }
        } finally {
            $sourceStore.Close()
        }

        # Built the same way in Import-ComputerCertificate. The computer name alone is not unique across domains, and a cloned
        # computer that was not generalized keeps the MachineGuid of its image.
        $machineGuid = $null
        $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey("LocalMachine", "Registry64")
        try {
            $cryptographyKey = $baseKey.OpenSubKey("SOFTWARE\Microsoft\Cryptography")
            if ($cryptographyKey) {
                $machineGuid = $cryptographyKey.GetValue("MachineGuid")
                $cryptographyKey.Close()
            }
        } finally {
            $baseKey.Close()
        }
        $identity = "$env:COMPUTERNAME|$machineGuid"
        if ($Store -eq "CurrentUser") {
            $identity += "|$([System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value)"
        }

        # Keep the byte array together across PowerShell remoting.
        [PSCustomObject]@{
            Data            = $exportedData
            MachineIdentity = $identity
        }
    }

    $sourceComputer = if ($Certificate.SourceComputerName) { $Certificate.SourceComputerName } else { $Certificate.ComputerName }
    $splatExport = @{
        ComputerName = $sourceComputer
        Credential   = $Credential
        ScriptBlock  = $exportKey
        ArgumentList = $Certificate.Store, $Certificate.Folder, $Certificate.Thumbprint, $SecurePassword
        ErrorAction  = "Stop"
        Raw          = $true
    }
    $exported = Invoke-Command2 @splatExport
    if (-not $exported.Data) {
        throw "Could not export certificate $($Certificate.Thumbprint) from $($Certificate.ComputerName)."
    }
    [PSCustomObject]@{
        Data            = $exported.Data
        MachineIdentity = $exported.MachineIdentity
    }
}
