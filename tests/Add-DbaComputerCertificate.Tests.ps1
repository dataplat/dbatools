#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Add-DbaComputerCertificate",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "ComputerName",
                "Credential",
                "SecurePassword",
                "Certificate",
                "Path",
                "Store",
                "Folder",
                "Flag",
                "SourceCredential",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    Context "Flag handling" {
        It "Should not remote import when UserProtected is combined with NonExportable" {
            if (-not (Get-Command New-SelfSignedCertificate -ErrorAction SilentlyContinue)) {
                Set-ItResult -Skipped -Because "New-SelfSignedCertificate cmdlet not available on this system"
                return
            }

            if (-not (Get-Command Export-PfxCertificate -ErrorAction SilentlyContinue)) {
                Set-ItResult -Skipped -Because "Export-PfxCertificate cmdlet not available on this system"
                return
            }

            $tempPath = "$($TestConfig.Temp)\$CommandName-Unit-$(Get-Random)"
            $null = New-Item -Path $tempPath -ItemType Directory -Force
            $pfxPath = "$tempPath\testcert.pfx"
            $pfxPassword = ConvertTo-SecureString -String "Test123!@#" -AsPlainText -Force
            $certSubject = "CN=DbaToolsTest-$(Get-Random)"
            $selfSignedCert = $null

            try {
                $splatNewCert = @{
                    Subject           = $certSubject
                    CertStoreLocation = "Cert:\CurrentUser\My"
                    KeyExportPolicy   = "Exportable"
                    KeySpec           = "Signature"
                    KeyLength         = 2048
                    KeyAlgorithm      = "RSA"
                    HashAlgorithm     = "SHA256"
                    NotAfter          = (Get-Date).AddDays(1)
                }
                $selfSignedCert = New-SelfSignedCertificate @splatNewCert
                $null = Export-PfxCertificate -Cert $selfSignedCert -FilePath $pfxPath -Password $pfxPassword

                Mock Invoke-Command2 {
                    throw "Invoke-Command2 should not be called when UserProtected is used for a remote computer."
                } -ModuleName dbatools

                $splatAddCertificate = @{
                    ComputerName   = "dbatools-remote"
                    Path           = $pfxPath
                    SecurePassword = $pfxPassword
                    Flag           = @("UserProtected", "NonExportable")
                    Confirm        = $false
                    WarningAction  = "SilentlyContinue"
                    ErrorAction    = "SilentlyContinue"
                }
                $null = Add-DbaComputerCertificate @splatAddCertificate

                Should -Not -Invoke Invoke-Command2 -ModuleName dbatools
            } finally {
                if ($selfSignedCert) {
                    Remove-Item -Path "Cert:\CurrentUser\My\$($selfSignedCert.Thumbprint)" -DeleteKey -ErrorAction SilentlyContinue
                }

                if ($tempPath) {
                    Remove-Item -Path $tempPath -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    # PowerShell Core (6+) support added via version-specific handling in Add-DbaComputerCertificate

    BeforeAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $certPath = "$($TestConfig.AppveyorLabRepo)\certificates\localhost.crt"
        $certThumbprint = "29C469578D6C6211076A09CEE5C5797EEA0C2713"
    }

    AfterAll {
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Certificate is added properly" {
        BeforeAll {
            $results = Add-DbaComputerCertificate -Path $certPath
        }

        AfterAll {
            Remove-DbaComputerCertificate -Thumbprint $certThumbprint -ErrorAction SilentlyContinue
        }

        It "Should show the proper thumbprint has been added" {
            $results.Thumbprint | Should -Be $certThumbprint
        }

        It "Should be in LocalMachine\My Cert Store" {
            $results.PSParentPath | Should -Be "Microsoft.PowerShell.Security\Certificate::LocalMachine\My"
        }
    }

    # The skip on this context recorded no reason at all. Unskipped on 2026-08-06 to find out
    # whether one still applies: AppVeyor is gone, but tests\gha.shim.ps1 still sets
    # $env:APPVEYOR, so the gate kept it skipped on the Azure fleet.
    Context "PFX certificate with chain is imported properly" {
        BeforeAll {
            # Generate unique temp path for this test run
            $script:tempPath = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
            $null = New-Item -Path $script:tempPath -ItemType Directory -Force
            $script:pfxPath = "$script:tempPath\testcert.pfx"

            # Create a secure password for the PFX
            $pfxPassword = ConvertTo-SecureString -String "Test123!@#" -AsPlainText -Force

            # Generate a unique subject name to avoid conflicts
            $script:certSubject = "CN=DbaToolsTest-$(Get-Random)"

            # Create a self-signed certificate using makecert.exe or New-SelfSignedCertificate
            # For PowerShell v3 compatibility, we use New-SelfSignedCertificate if available (Windows 8+)
            # or fall back to creating a cert using X509Certificate2 constructor
            if (Get-Command New-SelfSignedCertificate -ErrorAction SilentlyContinue) {
                # Windows 8+ / Server 2012+ approach
                $splatNewCert = @{
                    Subject           = $script:certSubject
                    CertStoreLocation = "Cert:\CurrentUser\My"
                    KeyExportPolicy   = "Exportable"
                    KeySpec           = "Signature"
                    KeyLength         = 2048
                    KeyAlgorithm      = "RSA"
                    HashAlgorithm     = "SHA256"
                    NotAfter          = (Get-Date).AddDays(1)
                }
                $selfSignedCert = New-SelfSignedCertificate @splatNewCert

                # Export to PFX
                $null = Export-PfxCertificate -Cert $selfSignedCert -FilePath $script:pfxPath -Password $pfxPassword

                # Remove from CurrentUser\My store
                Remove-Item -Path "Cert:\CurrentUser\My\$($selfSignedCert.Thumbprint)" -DeleteKey -ErrorAction SilentlyContinue

                $script:testThumbprint = $selfSignedCert.Thumbprint
            } else {
                # For older systems without New-SelfSignedCertificate, skip this test
                Set-ItResult -Skipped -Because "New-SelfSignedCertificate cmdlet not available on this system"
                return
            }

            # Import the PFX using Add-DbaComputerCertificate
            $splatImport = @{
                Path           = $script:pfxPath
                SecurePassword = $pfxPassword
                Confirm        = $false
            }
            $script:importResults = Add-DbaComputerCertificate @splatImport
        }

        AfterAll {
            # Clean up test certificate
            if ($script:testThumbprint) {
                # DeleteKey, because the import created a private key as well.
                Remove-DbaComputerCertificate -Thumbprint $script:testThumbprint -DeleteKey -ErrorAction SilentlyContinue
            }

            # Clean up temp files
            if ($script:tempPath) {
                Remove-Item -Path $script:tempPath -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "Should successfully import the PFX certificate" {
            $script:importResults | Should -Not -BeNullOrEmpty
        }

        It "Should have the correct thumbprint" {
            $script:importResults.Thumbprint | Should -Contain $script:testThumbprint
        }

        It "Should be in LocalMachine\My Cert Store" {
            $script:importResults.PSParentPath | Should -Be "Microsoft.PowerShell.Security\Certificate::LocalMachine\My"
        }

        It "Should be able to retrieve the certificate from the store" {
            $retrievedCert = Get-DbaComputerCertificate -Thumbprint $script:testThumbprint
            $retrievedCert | Should -Not -BeNullOrEmpty
            $retrievedCert.Subject | Should -Be $script:certSubject
        }
    }

    Context "Certificate with a private key on the computer of the instance" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # For another computer the command imports the certificate in a WinRM session there, and the serializer rebuilds
            # the certificate it returns on this side from its raw data. What belongs to the store entry was lost: HasPrivateKey
            # arrived as False and FriendlyName empty. On CI the instance is local, so the session only happens against a lab
            # whose instance runs on another computer.
            $keyComputerName = ([DbaInstanceParameter]$TestConfig.InstanceSingle).ComputerName
            $keyFriendlyName = "dbatoolsci_add_key_$(Get-Random)"
            $keyTempPath = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
            $null = New-Item -Path $keyTempPath -ItemType Directory -Force
            $keyPfxPath = "$keyTempPath\keycert.pfx"
            $keyPfxPassword = ConvertTo-SecureString -String "Test123!@#" -AsPlainText -Force

            # The PFX is made from a certificate of this computer, which is removed together with its key right away.
            $sourceCert = New-DbaComputerCertificate -SelfSigned -FriendlyName $keyFriendlyName
            $keyThumbprint = $sourceCert.Thumbprint
            $pfxBytes = (Get-Item -Path "Cert:\LocalMachine\My\$keyThumbprint").Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx, $keyPfxPassword)
            [System.IO.File]::WriteAllBytes($keyPfxPath, $pfxBytes)
            $null = Remove-DbaComputerCertificate -Thumbprint $keyThumbprint -DeleteKey

            $splatAddKeyCertificate = @{
                ComputerName   = $keyComputerName
                Path           = $keyPfxPath
                SecurePassword = $keyPfxPassword
            }
            $beforeAdd = Get-Date
            $keyResults = Add-DbaComputerCertificate @splatAddKeyCertificate
            $afterAdd = Get-Date

            # The key files that were written on this computer during the import and that no certificate uses. Only the window
            # of the import is looked at, so that a test running beside this one does not count. LastWriteTime, because a PFX
            # carries the name of its key container: the import recreates the file that was deleted with the source certificate
            # a moment ago, and NTFS gives the new file the creation time of the deleted one.
            $keyFolders = @(
                "$env:ProgramData\Microsoft\Crypto\RSA\MachineKeys",
                "$env:ProgramData\Microsoft\Crypto\Keys",
                "$env:APPDATA\Microsoft\Crypto\RSA",
                "$env:APPDATA\Microsoft\Crypto\Keys"
            )
            $newKeyFiles = @(Get-ChildItem -Path $keyFolders -File -Force -Recurse -ErrorAction SilentlyContinue | Where-Object { $PSItem.LastWriteTime -ge $beforeAdd -and $PSItem.LastWriteTime -le $afterAdd })

            # The key of every certificate is opened without any user interface, the same way GetRSAPrivateKey opens it, only
            # silent. A key that would ask the user for something, such as for the PIN of a smart card that Remote Desktop
            # forwards into the session, gives no name instead of waiting for an answer that never comes in an unattended run.
            # Such a key never lives in the folders above, and neither does a key that cannot be opened at all.
            if (-not ("AddDbaComputerCertificateTest.SilentKey" -as [type])) {
                Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace AddDbaComputerCertificateTest {
    public static class SilentKey {
        [DllImport("crypt32.dll", SetLastError = true)]
        private static extern bool CryptAcquireCertificatePrivateKey(IntPtr pCert, uint dwFlags, IntPtr pvParameters, out IntPtr phCryptProvOrNCryptKey, out uint pdwKeySpec, out bool pfCallerFreeProvOrNCryptKey);

        [DllImport("ncrypt.dll", CharSet = CharSet.Unicode)]
        private static extern int NCryptGetProperty(IntPtr hObject, string pszProperty, byte[] pbOutput, int cbOutput, out int pcbResult, int dwFlags);

        [DllImport("ncrypt.dll")]
        private static extern int NCryptFreeObject(IntPtr hObject);

        private const uint CRYPT_ACQUIRE_SILENT_FLAG = 0x40;
        private const uint CRYPT_ACQUIRE_ONLY_NCRYPT_KEY_FLAG = 0x40000;
        private const int NCRYPT_SILENT_FLAG = 0x40;

        public static string GetUniqueName(IntPtr certificateContext) {
            IntPtr key;
            uint keySpec;
            bool callerFree;
            if (!CryptAcquireCertificatePrivateKey(certificateContext, CRYPT_ACQUIRE_SILENT_FLAG | CRYPT_ACQUIRE_ONLY_NCRYPT_KEY_FLAG, IntPtr.Zero, out key, out keySpec, out callerFree)) {
                return null;
            }
            try {
                int size;
                if (NCryptGetProperty(key, "Unique Name", null, 0, out size, NCRYPT_SILENT_FLAG) != 0) {
                    return null;
                }
                byte[] buffer = new byte[size];
                if (NCryptGetProperty(key, "Unique Name", buffer, size, out size, NCRYPT_SILENT_FLAG) != 0) {
                    return null;
                }
                return System.Text.Encoding.Unicode.GetString(buffer, 0, size).TrimEnd(new char[] { (char)0 });
            } finally {
                if (callerFree) {
                    NCryptFreeObject(key);
                }
            }
        }
    }
}
"@
            }
            $usedKeyNames = foreach ($storeCert in (Get-ChildItem -Path Cert:\LocalMachine, Cert:\CurrentUser -Recurse -ErrorAction SilentlyContinue | Where-Object { $PSItem -is [System.Security.Cryptography.X509Certificates.X509Certificate2] -and $PSItem.HasPrivateKey })) {
                [AddDbaComputerCertificateTest.SilentKey]::GetUniqueName($storeCert.Handle)
            }
            $leftKeyFiles = @($newKeyFiles | Where-Object Name -notin $usedKeyNames)

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Remove-DbaComputerCertificate -DeleteKey keeps the key on a remote computer, because the WinRM session cannot
            # open CurrentUser\UserDS (#10823). So the certificate and its key file are removed here.
            $removeCertificateAndKey = {
                param ($Thumbprint)
                $storeCert = Get-Item -Path "Cert:\LocalMachine\My\$Thumbprint" -ErrorAction SilentlyContinue
                if ($storeCert) {
                    $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($storeCert)
                    Remove-Item -Path "Cert:\LocalMachine\My\$Thumbprint"
                    if ($rsa) {
                        $keyName = $rsa.Key.UniqueName
                        foreach ($keyFile in "$env:ProgramData\Microsoft\Crypto\RSA\MachineKeys\$keyName", "$env:ProgramData\Microsoft\Crypto\Keys\$keyName") {
                            if (Test-Path -Path $keyFile -PathType Leaf) {
                                [System.IO.File]::Delete($keyFile)
                            }
                        }
                    }
                }
            }
            if ($keyThumbprint) {
                $null = Invoke-Command2 -ComputerName $keyComputerName -ScriptBlock $removeCertificateAndKey -ArgumentList $keyThumbprint
            }
            Remove-Item -Path $keyTempPath -Recurse -Force -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should report the private key and the friendly name of the certificate" {
            @($keyResults).Count | Should -Be 1
            $keyResults.Thumbprint | Should -Be $keyThumbprint
            $keyResults.HasPrivateKey | Should -Be $true
            $keyResults.FriendlyName | Should -Be $keyFriendlyName
            $keyResults.PSObject.Properties.Name | Should -Not -Contain "HasKey"
            $keyResults.PSObject.Properties.Name | Should -Not -Contain "FriendlyNameValue"
        }

        It "Should leave no copy of the private key on this computer" {
            # The command imports the PFX on this computer first, to send the whole chain to the target computer. That import
            # used PersistKeySet, which left the private key in a key store here on every call.
            $leftKeyFiles.FullName | Should -BeNullOrEmpty
        }

        It "Should keep the key of the source when the computer is also given under another name" {
            # Read by the short name and given back by the full name, the names do not match. Before, the PFX went back into
            # its own source store, and -Flag NonExportable replaced the key of the original entry with one that cannot be
            # exported. Now both computers are asked who they are, on CI the local one and in a lab the computer of the instance.
            $resolvedComputer = Resolve-DbaNetworkName -ComputerName $keyComputerName -EnableException
            $splatSourceEntry = @{
                ComputerName    = $resolvedComputer.ComputerName
                Thumbprint      = $keyThumbprint
                EnableException = $true
            }
            $sourceEntry = Get-DbaComputerCertificate @splatSourceEntry
            $splatSameComputer = @{
                ComputerName    = $resolvedComputer.FullComputerName
                SecurePassword  = $keyPfxPassword
                Flag            = "NonExportable"
                EnableException = $true
            }
            $sameComputerResult = $sourceEntry | Add-DbaComputerCertificate @splatSameComputer
            $sameComputerResult | Should -BeNullOrEmpty

            $splatKeyBackup = @{
                Path            = $keyTempPath
                Type            = "Pfx"
                SecurePassword  = $keyPfxPassword
                EnableException = $true
            }
            $keyBackup = $sourceEntry | Backup-DbaComputerCertificate @splatKeyBackup
            @($keyBackup).Count | Should -Be 1
            $keyBackup.Length | Should -BeGreaterThan 0
        }
    }
}
Describe "$CommandName from a Windows certificate store" -Tag IntegrationTests {
    BeforeAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
        $splatSource = @{
            Subject           = "CN=dbatoolsci-$(Get-Random)"
            CertStoreLocation = "Cert:\CurrentUser\My"
            KeyExportPolicy   = "Exportable"
        }
        $source = New-SelfSignedCertificate @splatSource
        $persisted = New-SelfSignedCertificate @splatSource
        $aliased = New-SelfSignedCertificate @splatSource
        $caStore = New-Object System.Security.Cryptography.X509Certificates.X509Store -ArgumentList "CA", "CurrentUser"
        try {
            $caStore.Open("ReadWrite, OpenExistingOnly")
            $caStore.Add($aliased)
        } finally {
            $caStore.Close()
        }
        $splatSource.KeyExportPolicy = "NonExportable"
        $locked = New-SelfSignedCertificate @splatSource
        $splatCopy = @{
            ComputerName   = "localhost"
            SecurePassword = Get-RandomPassword
            Store          = "CurrentUser"
            Folder         = "AddressBook"
        }
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
        foreach ($cert in $source, $persisted, $aliased, $locked) {
            if ($cert) {
                foreach ($folder in "AddressBook", "My") {
                    $splatRemove = @{
                        LiteralPath = "Cert:\CurrentUser\$folder\$($cert.Thumbprint)"
                        DeleteKey   = $true
                        ErrorAction = "SilentlyContinue"
                    }
                    Remove-Item @splatRemove
                }
                # New-SelfSignedCertificate also puts a copy without the key into the intermediate authorities
                Remove-Item -LiteralPath "Cert:\CurrentUser\CA\$($cert.Thumbprint)" -ErrorAction SilentlyContinue
            }
        }
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    It "copies the selected certificate and key to another store and keeps the original" {
        $result = Get-DbaComputerCertificate -Store CurrentUser -Thumbprint $source.Thumbprint | Add-DbaComputerCertificate @splatCopy
        @($result).Count | Should -Be 1
        $result.Thumbprint | Should -Be $source.Thumbprint
        $result.HasPrivateKey | Should -BeTrue
        foreach ($folder in "AddressBook", "My") {
            $stored = Get-Item -LiteralPath "Cert:\CurrentUser\$folder\$($source.Thumbprint)"
            $key = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($stored)
            try {
                $key.KeySize | Should -BeGreaterThan 0
            } finally {
                if ($key) { $key.Dispose() }
            }
        }
    }

    It "persists the key of a copy made with -Flag Exportable alone" {
        $entry = Get-DbaComputerCertificate -Store CurrentUser -Thumbprint $persisted.Thumbprint
        $result = $entry | Add-DbaComputerCertificate @splatCopy -Flag Exportable -EnableException
        $result.HasPrivateKey | Should -BeTrue
        # Without PersistKeySet the copy got no key of its own. On this computer it was linked to the key container of the
        # source, on another one Windows PowerShell put the key in a temporary container that the import deleted when it reset
        # its certificates. So remove the source together with its key and use the key of the copy from a new process.
        Remove-Item -LiteralPath "Cert:\CurrentUser\My\$($persisted.Thumbprint)" -DeleteKey
        $signInNewProcess = {
            param ($Thumbprint)
            $stored = Get-Item -LiteralPath "Cert:\CurrentUser\AddressBook\$Thumbprint"
            $key = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($stored)
            $data = [byte[]](1..32)
            $key.SignData($data, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1).Length
        }
        $powershellPath = (Get-Process -Id $PID).Path
        $signatureLength = & $powershellPath -NoProfile -NonInteractive -Command $signInNewProcess -args $persisted.Thumbprint
        $signatureLength | Should -BeGreaterThan 0
    }

    It "leaves the store of a certificate from the Cert: drive alone and keeps its key" {
        # A certificate read from the Cert: drive carries its store only in its provider path. It was exported and imported
        # back into its own store, and -Flag NonExportable replaced its key with one that cannot be exported.
        $driveEntry = Get-Item -LiteralPath "Cert:\CurrentUser\My\$($aliased.Thumbprint)"
        $splatOwnStore = @{
            SecurePassword  = Get-RandomPassword
            Store           = "CurrentUser"
            Folder          = "My"
            Flag            = "NonExportable"
            EnableException = $true
        }
        $result = $driveEntry | Add-DbaComputerCertificate @splatOwnStore
        $result | Should -BeNullOrEmpty
        $stored = Get-Item -LiteralPath "Cert:\CurrentUser\My\$($aliased.Thumbprint)"
        $stored.HasPrivateKey | Should -BeTrue
        $pfx = $stored.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx, "dbatoolsci")
        $pfx.Length | Should -BeGreaterThan 0
    }

    It "copies a private key selected through CertificateAuthority and skips the source CA store" {
        $splatFindCa = @{
            Store           = "CurrentUser"
            Folder          = "CertificateAuthority"
            Thumbprint      = $aliased.Thumbprint
            EnableException = $true
        }
        $entry = Get-DbaComputerCertificate @splatFindCa
        $entry.HasPrivateKey | Should -BeTrue
        $splatSkipCa = @{
            Store           = "CurrentUser"
            Folder          = "CA"
            SecurePassword  = $splatCopy.SecurePassword
            Flag            = "NonExportable"
            EnableException = $true
        }
        $entry | Add-DbaComputerCertificate @splatSkipCa | Should -BeNullOrEmpty

        # A previously selected certificate can carry only the caller's folder spelling.
        $olderEntry = $entry | Select-Object -Property * -ExcludeProperty SourceStoreName
        $olderEntry | Add-DbaComputerCertificate @splatSkipCa | Should -BeNullOrEmpty
        $copy = $olderEntry | Add-DbaComputerCertificate @splatCopy -EnableException
        $copy.Thumbprint | Should -Be $aliased.Thumbprint
        $copy.HasPrivateKey | Should -BeTrue
        $entry.SourceStoreName | Should -Be "CA"
        $entry.Folder | Should -Be "CertificateAuthority"
        $splatCaBackup = @{
            FilePath        = "$TestDrive\ca.pfx"
            Type            = "Pfx"
            SecurePassword  = $splatCopy.SecurePassword
            EnableException = $true
        }
        $backup = $entry | Backup-DbaComputerCertificate @splatCaBackup
        $pfx = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 -ArgumentList $backup.FullName, $splatCopy.SecurePassword
        try {
            $pfx.Thumbprint | Should -Be $aliased.Thumbprint
            $pfx.HasPrivateKey | Should -BeTrue
        } finally {
            $pfx.Reset()
        }
    }

    It "leaves the source alone when it also appears as a destination" {
        $entry = Get-DbaComputerCertificate -Store CurrentUser -Thumbprint $locked.Thumbprint
        $result = $entry | Add-DbaComputerCertificate -Store CurrentUser -EnableException
        $result | Should -BeNullOrEmpty
        (Get-Item -LiteralPath "Cert:\CurrentUser\My\$($locked.Thumbprint)").HasPrivateKey | Should -BeTrue
    }

    It "does not try to export a non-exportable key under WhatIf" {
        $entry = Get-DbaComputerCertificate -Store CurrentUser -Thumbprint $locked.Thumbprint
        $result = $entry | Add-DbaComputerCertificate @splatCopy -WhatIf -EnableException
        $result | Should -BeNullOrEmpty
        Test-Path -LiteralPath "Cert:\CurrentUser\AddressBook\$($locked.Thumbprint)" | Should -BeFalse
    }

    It "reports a non-exportable key without installing a public-only copy" {
        $entry = Get-DbaComputerCertificate -Store CurrentUser -Thumbprint $locked.Thumbprint
        { $entry | Add-DbaComputerCertificate @splatCopy -EnableException } | Should -Throw "*Export*"
        Test-Path -LiteralPath "Cert:\CurrentUser\AddressBook\$($locked.Thumbprint)" | Should -BeFalse
    }
}
Describe "$CommandName with a certificate of another computer" -Tag IntegrationTests {
    BeforeDiscovery {
        # These tests need WinRM sessions to a second computer: the computer of InstanceSingle in a lab whose instance runs on a
        # computer of its own. On CI the instance is local, every name of the computer counts as local and no session is
        # opened, so the credentials and the copy between computers cannot be tested there. Approved by the maintainer for this
        # boundary, like the Windows failover clusters: the lab runs these tests, CI skips them.
        $instanceComputerIsRemote = [bool]$TestConfig.InstanceSingle -and -not ([DbaInstanceParameter]$TestConfig.InstanceSingle).IsLocalHost
    }

    Context "Copying and backing up a certificate of the computer of the instance" -Skip:(-not $instanceComputerIsRemote) {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $remoteComputer = Resolve-DbaNetworkName -ComputerName ([DbaInstanceParameter]$TestConfig.InstanceSingle).ComputerName
            $remoteShortName = $remoteComputer.ComputerName
            $remoteFullName = $remoteComputer.FullComputerName
            $remotePassword = Get-RandomPassword
            # An account that does not exist, so that the failed logons cannot lock out a real one
            $wrongCredential = New-Object System.Management.Automation.PSCredential ("$env:USERDOMAIN\dbatoolsci_nobody_$(Get-Random)", (Get-RandomPassword))
            $remoteBackupPath = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
            $null = New-Item -Path $remoteBackupPath -ItemType Directory

            $newRemoteCertificate = {
                param ($Subject, $Folder = "My")
                $splatRemoteCertificate = @{
                    Subject           = $Subject
                    CertStoreLocation = "Cert:\LocalMachine\My"
                    KeyExportPolicy   = "Exportable"
                }
                $remoteCert = New-SelfSignedCertificate @splatRemoteCertificate
                if ($Folder -eq "CA") {
                    $remoteCaStore = New-Object System.Security.Cryptography.X509Certificates.X509Store -ArgumentList "CA", "LocalMachine"
                    try {
                        $remoteCaStore.Open("ReadWrite, OpenExistingOnly")
                        $remoteCaStore.Add($remoteCert)
                        Remove-Item -LiteralPath "Cert:\LocalMachine\My\$($remoteCert.Thumbprint)"
                    } finally {
                        $remoteCaStore.Close()
                    }
                }
                $remoteCert.Thumbprint
            }
            $splatNewRemote = @{
                ComputerName = $remoteShortName
                ScriptBlock  = $newRemoteCertificate
                ArgumentList = "CN=dbatoolsci-$(Get-Random)"
                Raw          = $true
            }
            $remoteThumbprint = Invoke-Command2 @splatNewRemote
            $splatNewRemote.ArgumentList = "CN=dbatoolsci-$(Get-Random)", "CA"
            $remoteCaThumbprint = Invoke-Command2 @splatNewRemote

            # Remove-Item -DeleteKey cannot remove a key in a WinRM session (#10823), so the key file is deleted by name.
            $removeEntryAndKey = {
                param ($Thumbprint, $Folders)
                foreach ($folder in $Folders) {
                    $storeCert = Get-Item -Path "Cert:\LocalMachine\$folder\$Thumbprint" -ErrorAction SilentlyContinue
                    if ($storeCert) {
                        $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($storeCert)
                        Remove-Item -Path "Cert:\LocalMachine\$folder\$Thumbprint"
                        if ($rsa) {
                            # A key imported from a PFX can be a CryptoAPI key, which has its name somewhere else
                            if ($rsa -is [System.Security.Cryptography.RSACryptoServiceProvider]) {
                                $keyName = $rsa.CspKeyContainerInfo.UniqueKeyContainerName
                            } else {
                                $keyName = $rsa.Key.UniqueName
                            }
                            foreach ($keyFile in "$env:ProgramData\Microsoft\Crypto\RSA\MachineKeys\$keyName", "$env:ProgramData\Microsoft\Crypto\Keys\$keyName") {
                                if (Test-Path -Path $keyFile -PathType Leaf) {
                                    [System.IO.File]::Delete($keyFile)
                                }
                            }
                        }
                    }
                }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            if ($remoteCaThumbprint) {
                $splatRemoveRemoteCa = @{
                    ComputerName = $remoteShortName
                    ScriptBlock  = $removeEntryAndKey
                    ArgumentList = $remoteCaThumbprint, @("CA")
                }
                $null = Invoke-Command2 @splatRemoveRemoteCa
            }
            if ($remoteThumbprint) {
                $splatRemoveRemote = @{
                    ComputerName = $remoteShortName
                    ScriptBlock  = $removeEntryAndKey
                    ArgumentList = $remoteThumbprint, @("My", "AddressBook", "TrustedPeople")
                }
                $null = Invoke-Command2 @splatRemoveRemote
                # New-SelfSignedCertificate also put a copy without the key into the intermediate authorities of the account there
                $splatRemoveRemoteCopy = @{
                    ComputerName = $remoteShortName
                    ScriptBlock  = {
                        param ($Thumbprints)
                        foreach ($thumbprint in $Thumbprints) {
                            if ($thumbprint) {
                                Remove-Item -LiteralPath "Cert:\CurrentUser\CA\$thumbprint" -ErrorAction SilentlyContinue
                            }
                        }
                    }
                    ArgumentList = , @($remoteThumbprint, $remoteCaThumbprint)
                }
                $null = Invoke-Command2 @splatRemoveRemoteCopy
                $splatRemoveLocalCopy = @{
                    LiteralPath = "Cert:\CurrentUser\AddressBook\$remoteThumbprint"
                    DeleteKey   = $true
                    ErrorAction = "SilentlyContinue"
                }
                Remove-Item @splatRemoveLocalCopy
            }
            $splatRemoveBackupPath = @{
                Path        = $remoteBackupPath
                Recurse     = $true
                Force       = $true
                ErrorAction = "SilentlyContinue"
            }
            Remove-Item @splatRemoveBackupPath

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should export with the source credential, not in the open session of the current account" {
            # Reading the certificate opens a session of the current account to the source, which the export used to reuse
            # whatever SourceCredential said.
            $entry = Get-DbaComputerCertificate -ComputerName $remoteShortName -Thumbprint $remoteThumbprint
            $splatWrongSource = @{
                ComputerName     = "localhost"
                SecurePassword   = $remotePassword
                Store            = "CurrentUser"
                Folder           = "AddressBook"
                SourceCredential = $wrongCredential
                EnableException  = $true
            }
            { $entry | Add-DbaComputerCertificate @splatWrongSource } | Should -Throw
            Test-Path -LiteralPath "Cert:\CurrentUser\AddressBook\$remoteThumbprint" | Should -BeFalse
        }

        It "Should import with the destination credential, not in the open session of the current account" {
            $entry = Get-DbaComputerCertificate -ComputerName $remoteShortName -Thumbprint $remoteThumbprint
            $splatWrongDestination = @{
                ComputerName    = $remoteShortName
                SecurePassword  = $remotePassword
                Folder          = "TrustedPeople"
                Credential      = $wrongCredential
                EnableException = $true
            }
            { $entry | Add-DbaComputerCertificate @splatWrongDestination } | Should -Throw
            $splatTestRemote = @{
                ComputerName = $remoteShortName
                ScriptBlock  = { param ($Thumbprint) Test-Path -Path "Cert:\LocalMachine\TrustedPeople\$Thumbprint" }
                ArgumentList = $remoteThumbprint
                Raw          = $true
            }
            Invoke-Command2 @splatTestRemote | Should -BeFalse
        }

        It "Should back up with the credential of Backup-DbaComputerCertificate" {
            $entry = Get-DbaComputerCertificate -ComputerName $remoteShortName -Thumbprint $remoteThumbprint
            $splatWrongBackup = @{
                Path            = $remoteBackupPath
                Type            = "Pfx"
                SecurePassword  = $remotePassword
                Credential      = $wrongCredential
                EnableException = $true
            }
            { $entry | Backup-DbaComputerCertificate @splatWrongBackup } | Should -Throw
            Get-ChildItem -Path $remoteBackupPath | Should -BeNullOrEmpty
        }

        It "Should leave the source alone when it is given by its full name" {
            $entry = Get-DbaComputerCertificate -ComputerName $remoteShortName -Thumbprint $remoteThumbprint
            $splatFullName = @{
                ComputerName    = $remoteFullName
                SecurePassword  = $remotePassword
                Flag            = "NonExportable"
                EnableException = $true
            }
            $entry | Add-DbaComputerCertificate @splatFullName | Should -BeNullOrEmpty
            $splatRemoteBackup = @{
                Path            = $remoteBackupPath
                Type            = "Pfx"
                SecurePassword  = $remotePassword
                EnableException = $true
            }
            $remoteBackup = $entry | Backup-DbaComputerCertificate @splatRemoteBackup
            @($remoteBackup).Count | Should -Be 1
            $remoteBackup.Length | Should -BeGreaterThan 0
        }

        It "Should reopen the remote CA store and preserve its key when the source is also a destination" {
            $splatFindRemoteCa = @{
                ComputerName    = $remoteShortName
                Folder          = "CertificateAuthority"
                Thumbprint      = $remoteCaThumbprint
                EnableException = $true
            }
            $entry = Get-DbaComputerCertificate @splatFindRemoteCa
            $entry.HasPrivateKey | Should -BeTrue
            $entry.SourceStoreName | Should -Be "CA"
            $splatSameCa = @{
                ComputerName    = $remoteFullName
                Folder          = "CA"
                SecurePassword  = $remotePassword
                Flag            = "NonExportable"
                EnableException = $true
            }
            $entry | Add-DbaComputerCertificate @splatSameCa | Should -BeNullOrEmpty

            $splatBackupCa = @{
                Path            = $remoteBackupPath
                Type            = "Pfx"
                SecurePassword  = $remotePassword
                EnableException = $true
            }
            $backup = $entry | Backup-DbaComputerCertificate @splatBackupCa
            @($backup).Count | Should -Be 1
            $pfx = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 -ArgumentList $backup.FullName, $remotePassword
            try {
                $pfx.Thumbprint | Should -Be $remoteCaThumbprint
                $pfx.HasPrivateKey | Should -BeTrue
            } finally {
                $pfx.Reset()
            }
        }

        It "Should give a copy on that computer a key of its own" {
            $entry = Get-DbaComputerCertificate -ComputerName $remoteShortName -Thumbprint $remoteThumbprint
            $splatRemoteCopy = @{
                ComputerName    = $remoteFullName
                SecurePassword  = $remotePassword
                Folder          = "AddressBook"
                Flag            = "Exportable"
                EnableException = $true
            }
            $copy = $entry | Add-DbaComputerCertificate @splatRemoteCopy
            $copy.HasPrivateKey | Should -BeTrue
            # Without PersistKeySet the key of the copy was gone once the import had ended, or it was the key of the source.
            # So remove the source with its key and sign with the copy, in a session of its own.
            $removeSourceAndSign = {
                param ($Thumbprint, $RemoveEntryAndKey)
                & ([scriptblock]::Create($RemoveEntryAndKey)) $Thumbprint @("My")
                $stored = Get-Item -Path "Cert:\LocalMachine\AddressBook\$Thumbprint"
                $key = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($stored)
                $key.SignData([byte[]](1..32), [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1).Length
            }
            $splatSign = @{
                ComputerName = $remoteShortName
                ScriptBlock  = $removeSourceAndSign
                ArgumentList = $remoteThumbprint, $removeEntryAndKey.ToString()
            }
            $signatureLength = Invoke-Command @splatSign
            $signatureLength | Should -BeGreaterThan 0
        }
    }
}
