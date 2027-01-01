#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Start-DbaDbEncryption",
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
                "EncryptorName",
                "EncryptorType",
                "Database",
                "ExcludeDatabase",
                "BackupPath",
                "MasterKeySecurePassword",
                "CertificateSubject",
                "CertificateStartDate",
                "CertificateExpirationDate",
                "CertificateActiveForServiceBrokerDialog",
                "BackupSecurePassword",
                "InputObject",
                "AllUserDatabases",
                "Force",
                "Parallel",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    Context "Parallel cleanup" {
        It "disconnects thread-local connections even during WhatIf execution" {
            $commandAst = (Get-Command $CommandName).ScriptBlock.Ast
            $disconnectCommands = $commandAst.FindAll( {
                    param($Ast)

                    $Ast -is [System.Management.Automation.Language.CommandAst] -and
                    $Ast.GetCommandName() -eq "Disconnect-DbaInstance"
                }, $true)

            $disconnectCommands.Count | Should -Be 1

            $expectedArgument = "-WhatIf:" + [char]36 + "false"
            $disconnectCommands[0].Extent.Text | Should -Match ([regex]::Escape($expectedArgument))
        }
    }

    Context "Parallel exclusions" {
        It "uses the filtered database list when pre-creating encryption keys" {
            $commandText = (Get-Command $CommandName).ScriptBlock.Ast.Extent.Text
            $parallelBlockStart = $commandText.IndexOf("# Step 3: Create a database encryption key in the target database if needed")
            $parallelBlockLength = [Math]::Min(500, $commandText.Length - $parallelBlockStart)
            $parallelBlockText = $commandText.Substring($parallelBlockStart, $parallelBlockLength)
            $expectedText = "foreach (" + [char]36 + "db in " + [char]36 + "confirmedDatabases)"

            $parallelBlockText | Should -Match ([regex]::Escape($expectedText))

            # The confirmed databases are taken from the filtered list
            $expectedSource = [char]36 + "confirmedDatabases = foreach (" + [char]36 + "db in " + [char]36 + "databases)"
            $commandText | Should -Match ([regex]::Escape($expectedSource))
        }
    }
}


Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # Certificates whose names differ only in case exist on a case sensitive instance only. No CI environment has such an
        # instance, so InstanceCaseSensitive comes from a lab configuration. The value decides a Skip, so it has to exist at
        # discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # For all the backups that we want to clean up after the test, we create a directory that we can delete at the end.
        # Other files can be written there as well, maybe we change the name of that variable later. But for now we focus on backups.
        $backupPath = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
        $null = New-Item -Path $backupPath -ItemType Directory

        # Explain what needs to be set up for the test:
        # To test database encryption, we need multiple test databases.

        # Set variables. They are available in all the It blocks.
        $testDatabases = @()
        1..5 | ForEach-Object {
            $testDatabases += New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle
        }

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created objects.
        if ($testDatabases) {
            $testDatabases | Remove-DbaDatabase
        }

        # Remove the backup directory.
        Remove-Item -Path $backupPath -Recurse

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Command actually works" {
        It "should mass enable encryption" {
            $passwd = ConvertTo-SecureString "dbatools.IO" -AsPlainText -Force
            $splatEncryption = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $testDatabases.Name
                MasterKeySecurePassword = $passwd
                BackupSecurePassword    = $passwd
                BackupPath              = $backupPath
            }
            $results = Start-DbaDbEncryption @splatEncryption
            $WarnVar | Should -BeNullOrEmpty
            $results.Count | Should -Be 5
            $results | Select-Object -First 1 -ExpandProperty EncryptionEnabled | Should -Be $true
            $results | Select-Object -First 1 -ExpandProperty DatabaseName | Should -Match "random"
        }
    }

    Context "Parallel processing" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $parallelBackupPath = "$($TestConfig.Temp)\$CommandName-Parallel-$(Get-Random)"
            $null = New-Item -Path $parallelBackupPath -ItemType Directory

            $parallelTestDatabases = @()
            1..3 | ForEach-Object {
                $parallelTestDatabases += New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle
            }

            $passwd = ConvertTo-SecureString "dbatools.IO" -AsPlainText -Force
            $splatParallelEncryption = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $parallelTestDatabases.Name
                MasterKeySecurePassword = $passwd
                BackupSecurePassword    = $passwd
                BackupPath              = $parallelBackupPath
                Parallel                = $true
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            if ($parallelTestDatabases) {
                $parallelTestDatabases | Remove-DbaDatabase
            }

            Remove-Item -Path $parallelBackupPath -Recurse

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "should warn and change nothing with -Parallel and an EncryptorName that does not exist" {
            $splatMasterCertificate = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "master"
                Query       = "SELECT name FROM sys.certificates ORDER BY name"
            }
            $certificatesBefore = (Invoke-DbaQuery @splatMasterCertificate).name
            $missingName = "dbatoolsci_missing_$(Get-Random)"
            $missingResults = Start-DbaDbEncryption @splatParallelEncryption -EncryptorName $missingName -WarningAction SilentlyContinue
            $WarnVar | Should -HaveCount 1
            $WarnVar | Should -BeLike "*EncryptorName specified but no matching certificate found*"
            $missingResults | Should -BeNullOrEmpty
            (Invoke-DbaQuery @splatMasterCertificate).name | Should -Be $certificatesBefore
            Get-ChildItem -Path $parallelBackupPath | Should -BeNullOrEmpty
            Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $parallelTestDatabases.Name | Where-Object EncryptionEnabled | Should -BeNullOrEmpty
        }

        It "should find the certificate of -EncryptorName in another case with -Parallel" {
            $otherCaseName = "dbatoolsci_TdeCert_$(Get-Random)"
            $otherCaseServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            $null = $otherCaseServer.Query("CREATE CERTIFICATE [$otherCaseName] ENCRYPTION BY PASSWORD = 'dbatools.IO1!' WITH SUBJECT = 'dbatoolsci'", "master")
            try {
                $otherCaseResults = Start-DbaDbEncryption @splatParallelEncryption -EncryptorName $otherCaseName.ToLower() -WhatIf
                $WarnVar | Should -BeNullOrEmpty
                $otherCaseResults | Should -BeNullOrEmpty
            } finally {
                $null = $otherCaseServer.Query("DROP CERTIFICATE [$otherCaseName]", "master")
            }
        }

        It "should change nothing with -Parallel and -WhatIf" {
            $whatIfResults = Start-DbaDbEncryption @splatParallelEncryption -WhatIf
            $WarnVar | Should -BeNullOrEmpty
            $whatIfResults | Should -BeNullOrEmpty
            # A database that is encrypted has a key as well, so this covers both
            $splatEncryptionKeys = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "master"
                Query       = "SELECT DB_NAME(database_id) AS DatabaseName FROM sys.dm_database_encryption_keys"
            }
            $databasesWithKey = (Invoke-DbaQuery @splatEncryptionKeys).DatabaseName
            $databasesWithKey | Where-Object { $PSItem -in $parallelTestDatabases.Name } | Should -BeNullOrEmpty
            Get-ChildItem -Path $parallelBackupPath | Should -BeNullOrEmpty
        }

        It "should ask for confirmation with -Parallel before it enables the encryption" {
            # The command runs in a runspace of its own, created by the PowerShell API without a host. It has none of the
            # default parameter values of the tests, so the command asks, and without a host the question is an error.
            $askRunspace = [runspacefactory]::CreateRunspace()
            $askRunspace.Open()
            try {
                $importShell = [powershell]::Create()
                $importShell.Runspace = $askRunspace
                $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Where-Object ModuleType -eq "Script" | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
                $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
                $importShell.Dispose()

                $splatAsk = $splatParallelEncryption.Clone()
                if ($TestConfig.SqlCred) {
                    $splatAsk.SqlCredential = $TestConfig.SqlCred
                }
                $askShell = [powershell]::Create()
                $askShell.Runspace = $askRunspace
                $null = $askShell.AddCommand("Start-DbaDbEncryption").AddParameters($splatAsk)
                $null = $askShell.Invoke()
                $askErrors = @($askShell.Streams.Error | ForEach-Object { "$PSItem" })
                $askShell.Dispose()
            } finally {
                $askRunspace.Dispose()
            }
            # A database that is encrypted has a key as well, so this covers both
            $splatKeysAfterQuestion = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "master"
                Query       = "SELECT DB_NAME(database_id) AS DatabaseName FROM sys.dm_database_encryption_keys"
            }
            $namesWithKey = (Invoke-DbaQuery @splatKeysAfterQuestion).DatabaseName
            foreach ($parallelDb in $parallelTestDatabases) {
                @($askErrors | Where-Object { $PSItem -like "*Enabling encryption on $($parallelDb.Name)*" }) | Should -HaveCount 1
                $namesWithKey | Should -Not -Contain $parallelDb.Name
            }
            Get-ChildItem -Path $parallelBackupPath | Should -BeNullOrEmpty
        }

        It "should enable encryption with -Parallel switch" {
            # Warnings during parallel execution are not catched in $WarnVar as they are in different runspaces
            $results = Start-DbaDbEncryption @splatParallelEncryption
            $WarnVar | Should -BeNullOrEmpty
            $results.Count | Should -Be 3
            foreach ($result in $results) {
                $result.EncryptionEnabled | Should -Be $true
            }
            $results.DatabaseName | Should -Contain $parallelTestDatabases[0].Name
        }
    }

    Context "When the certificate differs only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeDiscovery {
            $encryptionModes = @(
                @{
                    ModeName    = "without -Parallel"
                    UseParallel = $false
                },
                @{
                    ModeName    = "with -Parallel"
                    UseParallel = $true
                }
            )
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $caseServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCaseSensitive
            $caseCertName = "dbatoolsci_TdeCert_$(Get-Random)"
            $null = $caseServer.Query("CREATE CERTIFICATE [$caseCertName] ENCRYPTION BY PASSWORD = 'dbatools.IO1!' WITH SUBJECT = 'dbatoolsci'", "master")
            $caseMasterKeyQuery = "SELECT COUNT(*) AS KeyCount FROM sys.symmetric_keys WHERE name = '##MS_DatabaseMasterKey##'"
            $caseMasterKeyBefore = $caseServer.Query($caseMasterKeyQuery, "master").KeyCount
            $caseDatabase = New-DbaDatabase -SqlInstance $caseServer
            $caseBackupPath = "$($TestConfig.Temp)\$CommandName-Case-$(Get-Random)"
            $null = New-Item -Path $caseBackupPath -ItemType Directory

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $caseDatabase | Remove-DbaDatabase
            $null = $caseServer.Query("DROP CERTIFICATE [$caseCertName]", "master")
            # The command only gets to the master key when it takes the wrong certificate
            if ($caseMasterKeyBefore -eq 0 -and $caseServer.Query($caseMasterKeyQuery, "master").KeyCount -gt 0) {
                $null = $caseServer.Query("DROP MASTER KEY", "master")
            }
            Remove-Item -Path $caseBackupPath -Recurse

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "should warn and change nothing <ModeName>" -ForEach $encryptionModes {
            $casePassword = ConvertTo-SecureString "dbatools.IO" -AsPlainText -Force
            $splatCaseEncryption = @{
                SqlInstance             = $TestConfig.InstanceCaseSensitive
                Database                = $caseDatabase.Name
                EncryptorName           = $caseCertName.ToLower()
                MasterKeySecurePassword = $casePassword
                BackupSecurePassword    = $casePassword
                BackupPath              = $caseBackupPath
                Parallel                = $UseParallel
                WarningAction           = "SilentlyContinue"
            }
            $caseResults = Start-DbaDbEncryption @splatCaseEncryption
            $WarnVar | Should -HaveCount 1
            $WarnVar | Should -BeLike "*EncryptorName specified but no matching certificate found*"
            $caseResults | Should -BeNullOrEmpty
            Get-ChildItem -Path $caseBackupPath | Should -BeNullOrEmpty
            $caseServer.Query($caseMasterKeyQuery, "master").KeyCount | Should -Be $caseMasterKeyBefore
            $caseServer.Query("SELECT COUNT(*) AS KeyCount FROM sys.dm_database_encryption_keys WHERE database_id = DB_ID(N'$($caseDatabase.Name)')").KeyCount | Should -Be 0
        }
    }

    Context "When two certificates differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeDiscovery {
            $pairModes = @(
                @{
                    ModeName    = "without -Parallel"
                    UseParallel = $false
                },
                @{
                    ModeName    = "with -Parallel"
                    UseParallel = $true
                }
            )
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $pairServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCaseSensitive
            $pairMasterKeyQuery = "SELECT COUNT(*) AS KeyCount FROM sys.symmetric_keys WHERE name = '##MS_DatabaseMasterKey##'"
            $pairMasterKeyCreated = $false
            if ($pairServer.Query($pairMasterKeyQuery, "master").KeyCount -eq 0) {
                $null = $pairServer.Query("CREATE MASTER KEY ENCRYPTION BY PASSWORD = 'dbatools.IO1!'", "master")
                $pairMasterKeyCreated = $true
            }
            $pairUpperName = "dbatoolsci_PairCert_$(Get-Random)"
            $pairLowerName = $pairUpperName.ToLower()
            $pairBackupPath = "$($TestConfig.Temp)\$CommandName-Pair-$(Get-Random)"
            $null = New-Item -Path $pairBackupPath -ItemType Directory
            # Both have a backup, without which New-DbaDbEncryptionKey stops
            foreach ($pairName in $pairUpperName, $pairLowerName) {
                $null = $pairServer.Query("CREATE CERTIFICATE [$pairName] WITH SUBJECT = 'dbatoolsci'", "master")
                $pairFile = "$pairBackupPath\first_$(Get-Random)"
                $null = $pairServer.Query("BACKUP CERTIFICATE [$pairName] TO FILE = '$pairFile.bak' WITH PRIVATE KEY (FILE = '$pairFile.key', ENCRYPTION BY PASSWORD = 'dbatools.IO1!')", "master")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            foreach ($pairName in $pairUpperName, $pairLowerName) {
                $null = $pairServer.Query("DROP CERTIFICATE [$pairName]", "master")
            }
            if ($pairMasterKeyCreated) {
                $null = $pairServer.Query("DROP MASTER KEY", "master")
            }
            Remove-Item -Path $pairBackupPath -Recurse

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "should back up and use only the certificate of the exact name <ModeName>" -ForEach $pairModes {
            $pairModePath = "$pairBackupPath\$(Get-Random)"
            $null = New-Item -Path $pairModePath -ItemType Directory
            $pairDatabase = New-DbaDatabase -SqlInstance $pairServer
            try {
                $pairPassword = ConvertTo-SecureString "dbatools.IO" -AsPlainText -Force
                $splatPairEncryption = @{
                    SqlInstance             = $TestConfig.InstanceCaseSensitive
                    Database                = $pairDatabase.Name
                    EncryptorName           = $pairLowerName
                    MasterKeySecurePassword = $pairPassword
                    BackupSecurePassword    = $pairPassword
                    BackupPath              = $pairModePath
                    Parallel                = $UseParallel
                }
                $pairResults = Start-DbaDbEncryption @splatPairEncryption
                $WarnVar | Should -BeNullOrEmpty
                $pairResults.EncryptionEnabled | Should -BeTrue
                $pairBackups = @(Get-ChildItem -Path $pairModePath -Filter "*PairCert*.cer")
                $pairBackups | Should -HaveCount 1
                $pairBackups.Name | Should -BeLikeExactly "*$pairLowerName*"
                $pairUsed = $pairServer.Query("SELECT c.name FROM sys.dm_database_encryption_keys k JOIN master.sys.certificates c ON c.thumbprint = k.encryptor_thumbprint WHERE k.database_id = DB_ID(N'$($pairDatabase.Name)')").name
                $pairUsed | Should -BeExactly $pairLowerName
            } finally {
                $null = Remove-DbaDatabase -SqlInstance $pairServer -Database $pairDatabase.Name
            }
        }
    }

    Context "When the pipeline ends early" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $firstOnlyDatabases = @()
            1..2 | ForEach-Object {
                $firstOnlyDatabases += New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # The command runs in a runspace of its own, created by the PowerShell API without a host. There
            # Write-Progress puts every record into Streams.Progress, so a bar that was never completed shows
            # as an Id whose last record is not a completed one. The runspace imports the manifest: an import
            # of the psm1 without a command line skips the type data.
            # The bar of -Parallel cannot be checked this way: the command runs its threads in a runspace pool
            # on $Host, and once a thread has run there, the progress records of the calling pipeline no longer
            # reach Streams.Progress.
            # Since the pool has no host any more, the last context checks the bar of -Parallel the same way.
            $earlyPassword = ConvertTo-SecureString "dbatools.IO" -AsPlainText -Force
            $earlyRunspace = [runspacefactory]::CreateRunspace()
            $earlyRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $earlyRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            # Select-Object -First 1 stops the command as soon as the first database is encrypted. The runspace
            # has none of the default parameter values of the tests, so Confirm is passed here.
            $splatFirstOnly = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $firstOnlyDatabases.Name
                MasterKeySecurePassword = $earlyPassword
                BackupSecurePassword    = $earlyPassword
                BackupPath              = $backupPath
                Confirm                 = $false
            }
            if ($TestConfig.SqlCred) {
                $splatFirstOnly.SqlCredential = $TestConfig.SqlCred
            }
            $firstOnlyShell = [powershell]::Create()
            $firstOnlyShell.Runspace = $earlyRunspace
            $firstOnlyResult = $firstOnlyShell.AddCommand("Start-DbaDbEncryption").AddParameters($splatFirstOnly).AddCommand("Select-Object").AddParameter("First", 1).Invoke()
            $firstOnlyRecords = @($firstOnlyShell.Streams.Progress)
            $firstOnlyShell.Dispose()
            $earlyRunspace.Dispose()
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $firstOnlyDatabases.Name
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Stops after the first database" {
            $firstOnlyResult.Count | Should -Be 1
            $encryptedDatabases = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $firstOnlyDatabases.Name | Where-Object EncryptionEnabled
            @($encryptedDatabases).Count | Should -Be 1
        }

        It "Completes its progress bar when the pipeline ends early" {
            # An Id stays on screen when its last record is not a completed one. Windows PowerShell completes its
            # own bar for loading modules with Id 0 as well, so a completed record somewhere is not enough.
            $openIds = $firstOnlyRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $firstOnlyRecords | Where-Object Activity -eq "Executing Start-DbaDbEncryption" | Should -Not -BeNullOrEmpty
            $openIds | Should -BeNullOrEmpty
        }
    }

    Context "When -Parallel runs in a host created by the PowerShell API and the pipeline ends early" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $apiDatabases = @()
            1..2 | ForEach-Object {
                $apiDatabases += New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # The threads of -Parallel used to run in a runspace pool on $Host. Once a thread had run there, the
            # warnings and progress records of the calling pipeline no longer reached the streams of a host created
            # through the PowerShell API, as automation and SDK hosts do. And the pool was closed only after the
            # loop that receives the threads, so Select-Object -First 1 left its runspaces open.
            $apiPassword = ConvertTo-SecureString "dbatools.IO" -AsPlainText -Force
            $apiRunspace = [runspacefactory]::CreateRunspace()
            $apiRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $apiRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $splatApiParallel = @{
                SqlInstance             = $TestConfig.InstanceSingle
                Database                = $apiDatabases.Name
                MasterKeySecurePassword = $apiPassword
                BackupSecurePassword    = $apiPassword
                BackupPath              = $backupPath
                Parallel                = $true
                Confirm                 = $false
            }
            if ($TestConfig.SqlCred) {
                $splatApiParallel.SqlCredential = $TestConfig.SqlCred
            }
            # Other runspaces of the process can close while the command runs, so only the runspaces it opened count.
            $runspaceIdsBefore = @(Get-Runspace | Select-Object -ExpandProperty Id)
            $apiShell = [powershell]::Create()
            $apiShell.Runspace = $apiRunspace
            $apiResult = $apiShell.AddCommand("Start-DbaDbEncryption").AddParameters($splatApiParallel).AddCommand("Select-Object").AddParameter("First", 1).Invoke()
            $runspacesLeftOpen = @(Get-Runspace | Where-Object { $PSItem.Id -notin $runspaceIdsBefore -and $PSItem.RunspaceStateInfo.State -eq "Opened" })
            $apiWarnings = @($apiShell.Streams.Warning)
            $apiRecords = @($apiShell.Streams.Progress)
            $apiShell.Dispose()
            $apiRunspace.Dispose()
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $apiDatabases.Name
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Returns the first encrypted database" {
            $apiResult.Count | Should -Be 1
            $apiResult.EncryptionEnabled | Should -BeTrue
            $apiWarnings | Should -BeNullOrEmpty
        }

        It "Writes the completion of its progress bar to the streams of the host" {
            # An Id stays on screen when its last record is not a completed one. Windows PowerShell completes its
            # own bar for loading modules with Id 0 as well, so the completed record of Id 1 is asserted by itself.
            $openIds = $apiRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $apiRecords | Where-Object { $PSItem.ActivityId -eq 1 -and $PSItem.RecordType -eq "Completed" } | Should -Not -BeNullOrEmpty
            $openIds | Should -BeNullOrEmpty
        }

        It "Closes its runspace pool" {
            $runspacesLeftOpen | Should -BeNullOrEmpty
        }
    }
}