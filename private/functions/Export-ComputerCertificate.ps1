function Export-ComputerCertificate {
    # Get-DbaComputerCertificate returns selected properties. RawData alone cannot carry the private key.
    # Export in the source session so the client never has to install the key to forward it.
    [CmdletBinding()]
    [OutputType([byte[]])]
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
        $PSCmdlet.WriteObject($Certificate.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx, $SecurePassword), $false)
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
                # Keep the byte array together across PowerShell remoting.
                [PSCustomObject]@{
                    Data = $matchesByThumbprint[0].Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx, $Password)
                }
            } catch {
                throw "Could not export certificate $Thumbprint on $env:COMPUTERNAME. Check that the private key is accessible and exportable. $PSItem"
            }
        } finally {
            $sourceStore.Close()
        }
    }

    $sourceComputer = if ($Certificate.SourceComputerName) { $Certificate.SourceComputerName } else { $Certificate.ComputerName }
    $sourceFolder = Get-ComputerCertificateSourceStoreName -Certificate $Certificate
    $splatExport = @{
        ComputerName = $sourceComputer
        Credential   = $Credential
        ScriptBlock  = $exportKey
        ArgumentList = $Certificate.Store, $sourceFolder, $Certificate.Thumbprint, $SecurePassword
        ErrorAction  = "Stop"
        Raw          = $true
    }
    $exported = Invoke-Command2 @splatExport
    if (-not $exported.Data) {
        throw "Could not export certificate $($Certificate.Thumbprint) from $($Certificate.ComputerName)."
    }
    $PSCmdlet.WriteObject($exported.Data, $false)
}
