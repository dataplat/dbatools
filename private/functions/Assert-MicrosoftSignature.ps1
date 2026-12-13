function Assert-MicrosoftSignature {
    # Throws unless the file carries a valid Authenticode signature of Microsoft Corporation.
    # Used before running an installer that was downloaded from a Microsoft link.
    # Also used for a package given with -Path, because it is installed elevated.
    param (
        [Parameter(Mandatory)]
        [string]$Path
    )

    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne "Valid") {
        throw "The signature of $Path is not valid ($($signature.Status)). The file was not run."
    }
    # Compare the whole organization (O=) attribute of the signer, not a substring of the subject.
    $nameFlags = [System.Security.Cryptography.X509Certificates.X500DistinguishedNameFlags]::UseNewLines
    $subjectParts = $signature.SignerCertificate.SubjectName.Decode($nameFlags) -split "\r?\n"
    # The value is compared exactly as decoded: no trimming, ordinal comparison.
    $organizations = @($subjectParts | Where-Object { $PSItem.StartsWith("O=", [System.StringComparison]::Ordinal) } | ForEach-Object { $PSItem.Substring(2) })
    if ($organizations.Count -ne 1 -or -not [string]::Equals($organizations[0], "Microsoft Corporation", [System.StringComparison]::Ordinal)) {
        throw "$Path is signed by $($signature.SignerCertificate.Subject), not by Microsoft Corporation. The file was not run."
    }
}
