#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Export-DbaCredential",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "SqlInstance",
                "SqlCredential",
                "Credential",
                "Path",
                "FilePath",
                "Identity",
                "ExcludePassword",
                "Append",
                "Passthru",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    Context "Decryption behavior" {
        BeforeAll {
            Mock Test-ExportDirectory { } -ModuleName dbatools
            Mock Test-FunctionInterrupt { $false } -ModuleName dbatools
            Mock Connect-DbaInstance {
                New-Object Microsoft.SqlServer.Management.Smo.Server "sql1"
            } -ModuleName dbatools
            Mock Disconnect-DbaInstance { } -ModuleName dbatools
            Mock Get-ExportFilePath { "C:\temp\credentials.sql" } -ModuleName dbatools
            Mock Get-DecryptedObject {
                [PSCustomObject]@{
                    Name            = "cred1"
                    Quotename       = "[cred1]"
                    Identity        = "cred1identity"
                    Password        = "Password1!"
                    MappedClassType = $null
                    ProviderName    = $null
                }
            } -ModuleName dbatools
        }

        It "Should not force decryption errors to throw by default" {
            $null = Export-DbaCredential -SqlInstance "sql1" -Passthru

            Should -Invoke -CommandName Get-DecryptedObject -Exactly 1 -Scope It -ModuleName dbatools -ParameterFilter {
                -not $EnableException
            }
        }

        It "Should request terminating decryption errors when EnableException is specified" {
            $null = Export-DbaCredential -SqlInstance "sql1" -Passthru -EnableException

            Should -Invoke -CommandName Get-DecryptedObject -Exactly 1 -Scope It -ModuleName dbatools -ParameterFilter {
                $EnableException
            }
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # For all the backups that we want to clean up after the test, we create a directory that we can delete at the end.
        # Other files can be written there as well, maybe we change the name of that variable later. But for now we focus on backups.
        $backupPath = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
        $null = New-Item -Path $backupPath -ItemType Directory

        # Explain what needs to be set up for the test:
        # To test exporting credentials, we need to create test credentials with specific identities and passwords.

        # Set variables. They are available in all the It blocks.
        $plaintext = "ReallyT3rrible!"
        $password = ConvertTo-SecureString $plaintext -AsPlainText -Force
        $captainCredName = "dbatoolsci_CaptainAcred"
        $captainCredIdentity = "dbatoolsci_CaptainAcredId"
        $hulkCredIdentity = "dbatoolsci_Hulk"

        # Create the objects.
        $splatCaptain = @{
            SqlInstance     = $TestConfig.InstanceSingle
            Name            = $captainCredName
            Identity        = $captainCredIdentity
            Password        = $password
            EnableException = $true
        }
        $null = New-DbaCredential @splatCaptain

        $splatHulk = @{
            SqlInstance     = $TestConfig.InstanceSingle
            Identity        = $hulkCredIdentity
            Password        = $password
            EnableException = $true
        }
        $null = New-DbaCredential @splatHulk

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created objects.
        $splatCleanup = @{
            SqlInstance     = $TestConfig.InstanceSingle
            Identity        = $captainCredIdentity, $hulkCredIdentity
            EnableException = $true
            WarningAction   = "SilentlyContinue"
        }
        $credentialsToRemove = Get-DbaCredential @splatCleanup
        if ($credentialsToRemove) {
            $credentialsToRemove.Drop()
        }

        # Remove the backup directory.
        Remove-Item -Path $backupPath -Recurse

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Should export all credentials" {
        BeforeAll {
            $exportFile = Export-DbaCredential -SqlInstance $TestConfig.InstanceSingle -EnableException
            $exportResults = Get-Content -Path $exportFile -Raw
        }

        It "Should have information" {
            $exportResults | Should -Not -BeNullOrEmpty
        }

        It "Should have all users" {
            $exportResults | Should -Match "CaptainACred|Hulk"
        }

        It "Should have the password" {
            $exportResults | Should -Match "ReallyT3rrible!"
        }

        It "Should include IF NOT EXISTS guard" {
            $exportResults | Should -Match "IF NOT EXISTS"
        }
    }

    Context "Should export a specific credential" {
        BeforeAll {
            $specificFilePath = "$env:USERPROFILE\Documents\dbatoolsci_credential.sql"
            $splatExportSpecific = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Identity        = $captainCredIdentity
                FilePath        = $specificFilePath
                EnableException = $true
            }
            $null = Export-DbaCredential @splatExportSpecific
            $specificResults = Get-Content -Path $specificFilePath
        }

        It "Should have information" {
            $specificResults | Should -Not -BeNullOrEmpty
        }

        It "Should only have one credential" {
            $specificResults | Should -Match "CaptainAcred"
        }

        It "Should have the password" {
            $specificResults | Should -Match "ReallyT3rrible!"
        }
    }

    Context "Should export a specific credential and append it to existing export" {
        BeforeAll {
            $appendFilePath = "$env:USERPROFILE\Documents\dbatoolsci_credential.sql"
            $splatExportAppend = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Identity        = $hulkCredIdentity
                FilePath        = $appendFilePath
                Append          = $true
                EnableException = $true
            }
            $null = Export-DbaCredential @splatExportAppend
            $appendResults = Get-Content -Path $appendFilePath
        }

        It "Should have information" {
            $appendResults | Should -Not -BeNullOrEmpty
        }

        It "Should have multiple credentials" {
            $appendResults | Should -Match "Hulk|CaptainA"
        }

        It "Should have the password" {
            $appendResults | Should -Match "ReallyT3rrible!"
        }
    }

    Context "Should export a specific credential excluding the password" {
        BeforeAll {
            $excludePasswordFilePath = "$env:USERPROFILE\Documents\temp-credential.sql"
            $splatExportNoPassword = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Identity        = $captainCredIdentity
                FilePath        = $excludePasswordFilePath
                ExcludePassword = $true
                EnableException = $true
            }
            $null = Export-DbaCredential @splatExportNoPassword
            $excludePasswordResults = Get-Content -Path $excludePasswordFilePath
        }

        It "Should have information" {
            $excludePasswordResults | Should -Not -BeNullOrEmpty
        }

        It "Should contain the correct identity (see #7282)" {
            $excludePasswordResults | Should -Match "IDENTITY = N'dbatoolsci_CaptainAcredId'"
        }

        It "Should not have the password" {
            $excludePasswordResults | Should -Not -Match "ReallyT3rrible!"
        }
    }

    Context "When there is nothing to export" {
        It "Closes the dedicated admin connection" {
            # The command opens a dedicated admin connection for the passwords. The continue for nothing to export skipped
            # the disconnect at the end of the loop, and SQL Server allows only one dedicated admin connection per instance.
            $nothingResult = Export-DbaCredential -SqlInstance $TestConfig.InstanceSingle -Identity "dbatoolsci_nosuchidentity_$(Get-Random)"
            $nothingResult | Should -BeNullOrEmpty
            $WarnVar | Should -BeNullOrEmpty

            $dacSessionQuery = "SELECT COUNT(*) AS DacSessions FROM sys.dm_exec_sessions AS s INNER JOIN sys.endpoints AS e ON e.endpoint_id = s.endpoint_id WHERE e.is_admin_endpoint = 1"
            # The session can take a moment to end on the server after the client closed the connection.
            $dacWatch = [System.Diagnostics.Stopwatch]::StartNew()
            do {
                $dacSessions = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $dacSessionQuery).DacSessions
                if ($dacSessions -gt 0) {
                    Start-Sleep -Milliseconds 200
                }
            } while ($dacSessions -gt 0 -and $dacWatch.Elapsed.TotalSeconds -lt 5)
            $dacSessions | Should -Be 0
        }
    }

    Context "When the dedicated admin connection cannot be opened" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # SQL Server allows only one dedicated admin connection per instance, so the command cannot open its own while
            # the test holds it. A blocked DAC port or remote admin connections switched off fail on the same line.
            $heldDac = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -DedicatedAdminConnection
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = $heldDac | Disconnect-DbaInstance
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Warns that the passwords need the dedicated admin connection" {
            $dacResult = Export-DbaCredential -SqlInstance $TestConfig.InstanceSingle -Passthru -WarningAction SilentlyContinue
            $dacResult | Should -BeNullOrEmpty
            # The warning variable also holds the warning of Connect-DbaInstance, which the command keeps off the console.
            @($WarnVar | Where-Object { "$PSItem" -like "*Could not open a dedicated admin connection (DAC) to $($TestConfig.InstanceSingle), which is needed to decrypt the passwords.*Use -ExcludePassword to skip the passwords, or read them over a DAC on the host*commands.passworddecryption.dac -Value Local*" }) | Should -HaveCount 1
        }
    }

    Context "With the configuration commands.passworddecryption.dac set to Local" {
        BeforeAll {
            $previousDacLocation = Get-DbatoolsConfigValue -FullName "commands.passworddecryption.dac"
            Set-DbatoolsConfig -FullName "commands.passworddecryption.dac" -Value "Local"
        }

        AfterAll {
            Set-DbatoolsConfig -FullName "commands.passworddecryption.dac" -Value $previousDacLocation
        }

        It "Exports the passwords, read over a dedicated admin connection on the host" {
            $splatLocalDacExport = @{
                SqlInstance = $TestConfig.InstanceSingle
                Identity    = $captainCredIdentity, $hulkCredIdentity
                Passthru    = $true
            }
            $localDacResult = Export-DbaCredential @splatLocalDacExport
            $WarnVar | Should -BeNullOrEmpty
            @($localDacResult | Where-Object { $PSItem -like "*SECRET = N'$plaintext'*" }) | Should -HaveCount 2
        }

        Context "While the dedicated admin connection is in use" {
            BeforeAll {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
                $heldDac = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -DedicatedAdminConnection
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            AfterAll {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
                $null = $heldDac | Disconnect-DbaInstance
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            It "Opens no dedicated admin connection of its own" {
                # The passwords are read over a dedicated admin connection on the host, which fails while the test holds the
                # DAC. The warning names that one, and the DAC that the command opens without the configuration is not tried.
                $localDacResult = Export-DbaCredential -SqlInstance $TestConfig.InstanceSingle -Passthru -WarningAction SilentlyContinue
                $localDacResult | Should -BeNullOrEmpty
                @($WarnVar | Where-Object { "$PSItem" -like "*Could not read the passwords over a dedicated admin connection on the host of *Could not open the dedicated admin connection on * over tcp:*" }) | Should -HaveCount 1
                @($WarnVar | Where-Object { "$PSItem" -like "*Could not open a dedicated admin connection (DAC) to*" }) | Should -BeNullOrEmpty
            }
        }
    }
}