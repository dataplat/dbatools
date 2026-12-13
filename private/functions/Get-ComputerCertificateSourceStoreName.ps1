function Get-ComputerCertificateSourceStoreName {
    [CmdletBinding()]
    [OutputType([string])]
    param (
        [Parameter(Mandatory)]
        [object]$Certificate
    )

    if ($Certificate.PSObject.Properties["SourceStoreName"] -and $Certificate.SourceStoreName) {
        return $Certificate.SourceStoreName
    }

    # Older Get-DbaComputerCertificate results carry the requested folder instead of the name of the opened store.
    if ($Certificate.Folder -eq "CertificateAuthority") {
        return "CA"
    }
    $Certificate.Folder
}
