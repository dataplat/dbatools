#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Backup-DbaComputerCertificate",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "SecurePassword",
                "InputObject",
                "Path",
                "FilePath",
                "Type",
                "Credential",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    # Historical reason for the old skip, now covered by the round trip below.
    # Skip IntegrationTests on pwsh because we need code changes (X509Certificate is immutable on this platform. Use the equivalent constructor instead.)

    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # For all the backups that we want to clean up after the test, we create a directory that we can delete at the end.
        # Other files can be written there as well, maybe we change the name of that variable later. But for now we focus on backups.
        $backupPath = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
        $null = New-Item -Path $backupPath -ItemType Directory

        # Explain what needs to be set up for the test:
        # To test certificate backup, we need a certificate installed on the computer.

        # Set variables. They are available in all the It blocks.
        $password = Get-RandomPassword

        # Create the objects.
        $splatSource = @{
            Subject           = "CN=dbatoolsci-$(Get-Random)"
            CertStoreLocation = "Cert:\CurrentUser\My"
            KeyExportPolicy   = "Exportable"
        }
        $source = New-SelfSignedCertificate @splatSource
        $certThumbprint = $source.Thumbprint
        $entry = Get-DbaComputerCertificate -Store CurrentUser -Thumbprint $certThumbprint

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created object.
        if ($certThumbprint) {
            foreach ($folder in "AddressBook", "My") {
                $splatRemove = @{
                    LiteralPath = "Cert:\CurrentUser\$folder\$certThumbprint"
                    DeleteKey   = $true
                    ErrorAction = "SilentlyContinue"
                }
                Remove-Item @splatRemove
            }
            # New-SelfSignedCertificate also puts a copy without the key into the intermediate authorities
            Remove-Item -LiteralPath "Cert:\CurrentUser\CA\$certThumbprint" -ErrorAction SilentlyContinue
        }

        # Remove the backup directory.
        if ($backupPath) {
            $splatCleanup = @{
                LiteralPath = $backupPath
                Recurse     = $true
                ErrorAction = "SilentlyContinue"
            }
            Remove-Item @splatCleanup
        }

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Certificate is backed up properly" {
        It "Returns the proper results" {
            $backupResult = $entry | Backup-DbaComputerCertificate -Path $backupPath
            @($backupResult).Count | Should -Be 1
            $backupResult.Name | Should -Be "$($entry.ComputerName)-$certThumbprint.cer"
            $publicCert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 -ArgumentList $backupResult.FullName
            $publicCert.Thumbprint | Should -Be $certThumbprint
            $publicCert.HasPrivateKey | Should -BeFalse
        }

        It "protects the PFX with the supplied password and backs up a usable private key" {
            $splatBackup = @{
                Path           = $backupPath
                Type           = "Pfx"
                SecurePassword = $password
            }
            $result = $entry | Backup-DbaComputerCertificate @splatBackup
            @($result).Count | Should -Be 1
            $result.Name | Should -Be "$($entry.ComputerName)-$certThumbprint.pfx"
            $certType = "System.Security.Cryptography.X509Certificates.X509Certificate2"
            $splatNoPassword = @{
                TypeName     = $certType
                ArgumentList = $result.FullName
                ErrorAction  = "Stop"
            }
            { New-Object @splatNoPassword } | Should -Throw
            $restored = New-Object $certType -ArgumentList $result.FullName, $password
            try {
                $restored.Thumbprint | Should -Be $certThumbprint
                $privateKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($restored)
                $publicKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($source)
                $data = [byte[]](1, 2, 3)
                $hash = [System.Security.Cryptography.HashAlgorithmName]::SHA256
                $padding = [System.Security.Cryptography.RSASignaturePadding]::Pkcs1
                $signature = $privateKey.SignData($data, $hash, $padding)
                $publicKey.VerifyData($data, $signature, $hash, $padding) | Should -BeTrue
            } finally {
                if ($privateKey) { $privateKey.Dispose() }
                if ($publicKey) { $publicKey.Dispose() }
                $restored.Reset()
            }
        }

        It "restores a PKCS12 backup through Add-DbaComputerCertificate with a non-exportable key" {
            $splatBackup = @{
                FilePath       = "$backupPath\restore.p12"
                Type           = "Pkcs12"
                SecurePassword = $password
            }
            $file = $entry | Backup-DbaComputerCertificate @splatBackup
            @($file).Count | Should -Be 1
            $splatRestore = @{
                Path           = $file.FullName
                SecurePassword = $password
                Store          = "CurrentUser"
                Folder         = "AddressBook"
                Flag           = "NonExportable"
            }
            $result = Add-DbaComputerCertificate @splatRestore
            @($result).Count | Should -Be 1
            $result.Thumbprint | Should -Be $certThumbprint
            $installed = Get-Item -LiteralPath "Cert:\CurrentUser\AddressBook\$certThumbprint"
            $key = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($installed)
            try {
                $key.KeySize | Should -BeGreaterThan 0
                { $installed.Export("Pfx", $password) } | Should -Throw
            } finally {
                if ($key) { $key.Dispose() }
            }
        }

        It "refuses an unprotected PKCS12 backup before writing a file" {
            $splatUnprotected = @{
                Type            = "Pkcs12"
                FilePath        = "$backupPath\unprotected.pfx"
                EnableException = $true
            }
            { $entry | Backup-DbaComputerCertificate @splatUnprotected } | Should -Throw "*SecurePassword*"
            Test-Path -LiteralPath $splatUnprotected.FilePath | Should -BeFalse
        }
    }
}
