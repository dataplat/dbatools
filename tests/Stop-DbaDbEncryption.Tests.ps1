#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Stop-DbaDbEncryption",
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
}


Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $passwd = ConvertTo-SecureString "dbatools.IO" -AsPlainText -Force
        $mastercert = Get-DbaDbCertificate -SqlInstance $TestConfig.InstanceSingle -Database master | Where-Object Name -notmatch "##" | Select-Object -First 1
        if (-not $mastercert) {
            $delmastercert = $true
            $mastercert = New-DbaDbCertificate -SqlInstance $TestConfig.InstanceSingle
        }

        $db = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle
        $db | New-DbaDbMasterKey -SecurePassword $passwd
        $db | New-DbaDbCertificate
        $db | New-DbaDbEncryptionKey -Force
        $db | Enable-DbaDbEncryption -EncryptorName $mastercert.Name -Force

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        if ($db) {
            $db | Remove-DbaDatabase
        }
        if ($delmastercert) {
            $mastercert | Remove-DbaDbCertificate
        }

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Command actually works" {
        It "should disable encryption on a database with piping" {
            # Wait for encryption to complete before trying to disable
            $timeout = 120
            $elapsed = 0
            $encrypted = $false
            do {
                Start-Sleep -Seconds 2
                $elapsed += 2
                $db.Refresh()
                $dbState = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database master -Query "SELECT encryption_state FROM sys.dm_database_encryption_keys WHERE database_id = DB_ID('$($db.Name)')"
                $encrypted = ($dbState.encryption_state -eq 3)
            } while (-not $encrypted -and $elapsed -lt $timeout)

            $results = Stop-DbaDbEncryption -SqlInstance $TestConfig.InstanceSingle -WarningVariable warn
            $warn | Should -BeNullOrEmpty
            foreach ($result in $results) {
                $result.EncryptionEnabled | Should -Be $false
            }
        }
    }

    Context "Parallel processing" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $passwd = ConvertTo-SecureString "dbatools.IO" -AsPlainText -Force
            $parallelMastercert = Get-DbaDbCertificate -SqlInstance $TestConfig.InstanceSingle -Database master | Where-Object Name -notmatch "##" | Select-Object -First 1
            if (-not $parallelMastercert) {
                $parallelDelmastercert = $true
                $parallelMastercert = New-DbaDbCertificate -SqlInstance $TestConfig.InstanceSingle
            }

            $parallelDatabases = @()
            1..3 | ForEach-Object {
                $parallelDb = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle
                $parallelDb | New-DbaDbMasterKey -SecurePassword $passwd
                $parallelDb | New-DbaDbCertificate
                $parallelDb | New-DbaDbEncryptionKey -Force
                $parallelDb | Enable-DbaDbEncryption -EncryptorName $parallelMastercert.Name -Force
                $parallelDatabases += $parallelDb
            }

            # Wait for encryption to complete on all databases before trying to disable
            $timeout = 120
            $elapsed = 0
            $allEncrypted = $false
            do {
                Start-Sleep -Seconds 2
                $elapsed += 2
                $encryptedCount = 0
                foreach ($parallelDb in $parallelDatabases) {
                    $parallelDb.Refresh()
                    $dbState = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database master -Query "SELECT encryption_state FROM sys.dm_database_encryption_keys WHERE database_id = DB_ID('$($parallelDb.Name)')"
                    if ($dbState.encryption_state -eq 3) {
                        $encryptedCount++
                    }
                }
                $allEncrypted = ($encryptedCount -eq $parallelDatabases.Count)
            } while (-not $allEncrypted -and $elapsed -lt $timeout)

            # The state on the server: a database that is still encrypted has its key and state 3
            $splatParallelState = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "master"
                Query       = "SELECT DB_NAME(database_id) AS DatabaseName FROM sys.dm_database_encryption_keys WHERE encryption_state = 3"
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            if ($parallelDatabases) {
                $parallelDatabases | Remove-DbaDatabase
            }
            if ($parallelDelmastercert) {
                $parallelMastercert | Remove-DbaDbCertificate
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "should leave the databases encrypted with -Parallel and -WhatIf" {
            $whatIfResults = Stop-DbaDbEncryption -SqlInstance $TestConfig.InstanceSingle -Parallel -WhatIf
            $WarnVar | Should -BeNullOrEmpty
            $whatIfResults | Where-Object DatabaseName -in $parallelDatabases.Name | Should -BeNullOrEmpty
            $stillEncrypted = (Invoke-DbaQuery @splatParallelState).DatabaseName
            foreach ($parallelDb in $parallelDatabases) {
                $stillEncrypted | Should -Contain $parallelDb.Name
            }
        }

        It "should ask for confirmation with -Parallel before it disables the encryption" {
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

                $splatAsk = @{
                    SqlInstance = $TestConfig.InstanceSingle
                    Parallel    = $true
                }
                if ($TestConfig.SqlCred) {
                    $splatAsk.SqlCredential = $TestConfig.SqlCred
                }
                $askShell = [powershell]::Create()
                $askShell.Runspace = $askRunspace
                $null = $askShell.AddCommand("Stop-DbaDbEncryption").AddParameters($splatAsk)
                $null = $askShell.Invoke()
                $askErrors = @($askShell.Streams.Error | ForEach-Object { "$PSItem" })
                $askShell.Dispose()
            } finally {
                $askRunspace.Dispose()
            }
            $stillEncrypted = (Invoke-DbaQuery @splatParallelState).DatabaseName
            foreach ($parallelDb in $parallelDatabases) {
                @($askErrors | Where-Object { $PSItem -like "*Disabling encryption on $($parallelDb.Name)*" }) | Should -HaveCount 1
                $stillEncrypted | Should -Contain $parallelDb.Name
            }
        }

        It "should not decrypt a database with -Parallel that was encrypted after its state was read" {
            # The command gets the old state from the mock, its thread reads the current one from the server
            $lateDatabase = [PSCustomObject]@{
                Name              = $parallelDatabases[0].Name
                EncryptionEnabled = $false
                Parent            = [PSCustomObject]@{ Name = $parallelDatabases[0].Parent.Name }
            }
            Mock -CommandName Get-DbaDatabase -ModuleName $ModuleName -MockWith { $lateDatabase }
            $lateResults = Stop-DbaDbEncryption -SqlInstance $TestConfig.InstanceSingle -Parallel -WhatIf -WarningAction SilentlyContinue
            $WarnVar | Should -HaveCount 1
            $WarnVar | Should -BeLike "*Failed to disable encryption for $($lateDatabase.Name)*not confirmed*"
            $lateResults | Should -BeNullOrEmpty
            (Invoke-DbaQuery @splatParallelState).DatabaseName | Should -Contain $lateDatabase.Name
        }

        It "should disable encryption with -Parallel switch" {
            $results = Stop-DbaDbEncryption -SqlInstance $TestConfig.InstanceSingle -Parallel -WarningVariable warn
            $warn | Should -BeNullOrEmpty
            $results.Count | Should -BeGreaterOrEqual 3
            foreach ($result in $results) {
                $result.EncryptionEnabled | Should -Be $false
            }
        }
    }

    Context "When the pipeline ends at the first database" {
        BeforeAll {
            # The command runs in a runspace of its own, created by the PowerShell API without a host. There
            # Write-Progress puts every record into Streams.Progress, so a bar that was never completed shows
            # as an Id whose last record is not a completed one. The contexts above decrypted every database,
            # so the command returns the first one as not encrypted, and Select-Object -First 1 stops it there.
            # The runspace imports the manifest: an import of the psm1 without a command line skips the type
            # data. It has none of the default parameter values of the tests, so Confirm is passed here.
            # The bar of -Parallel cannot be checked this way: the command runs its threads in a runspace pool
            # on $Host, and once a thread has run there, the progress records of the calling pipeline no longer
            # reach Streams.Progress.
            # Since the pool has no host any more, the last context checks the bar of -Parallel the same way.
            $splatFirstDatabase = @{
                SqlInstance = $TestConfig.InstanceSingle
                Confirm     = $false
            }
            if ($TestConfig.SqlCred) {
                $splatFirstDatabase.SqlCredential = $TestConfig.SqlCred
            }
            $stopRunspace = [runspacefactory]::CreateRunspace()
            $stopRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $stopRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $stopShell = [powershell]::Create()
            $stopShell.Runspace = $stopRunspace
            $firstDatabase = $stopShell.AddCommand("Stop-DbaDbEncryption").AddParameters($splatFirstDatabase).AddCommand("Select-Object").AddParameter("First", 1).Invoke()
            $stopRecords = @($stopShell.Streams.Progress)
            $stopShell.Dispose()
            $stopRunspace.Dispose()
        }

        It "Returns a database that is not encrypted" {
            $firstDatabase.EncryptionEnabled | Should -BeFalse
        }

        It "Completes its progress bar" {
            # An Id stays on screen when its last record is not a completed one. Windows PowerShell completes its
            # own bar for loading modules with Id 0 as well, so a completed record somewhere is not enough.
            $openIds = $stopRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $stopRecords | Where-Object Activity -eq "Executing Stop-DbaDbEncryption" | Should -Not -BeNullOrEmpty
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
            # loop that receives the threads, so Select-Object -First 1 left its runspaces open. No database of the
            # instance is encrypted any more, so every thread returns its database as not encrypted.
            $apiRunspace = [runspacefactory]::CreateRunspace()
            $apiRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $apiRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $splatApiParallel = @{
                SqlInstance = $TestConfig.InstanceSingle
                Parallel    = $true
                Confirm     = $false
            }
            if ($TestConfig.SqlCred) {
                $splatApiParallel.SqlCredential = $TestConfig.SqlCred
            }
            $openBefore = @(Get-Runspace | Where-Object { $PSItem.RunspaceStateInfo.State -eq "Opened" }).Count
            $apiShell = [powershell]::Create()
            $apiShell.Runspace = $apiRunspace
            $apiResult = $apiShell.AddCommand("Stop-DbaDbEncryption").AddParameters($splatApiParallel).AddCommand("Select-Object").AddParameter("First", 1).Invoke()
            $openAfter = @(Get-Runspace | Where-Object { $PSItem.RunspaceStateInfo.State -eq "Opened" }).Count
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

        It "Returns a database that is not encrypted" {
            $apiResult.Count | Should -Be 1
            $apiResult.EncryptionEnabled | Should -BeFalse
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
            $openAfter | Should -Be $openBefore
        }
    }

    Context "When Disable-DbaDbEncryption runs under the bar of the command" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $nestedPassword = ConvertTo-SecureString "dbatools.IO" -AsPlainText -Force
            $nestedDb = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle
            $nestedDb | New-DbaDbMasterKey -SecurePassword $nestedPassword
            $nestedDb | New-DbaDbCertificate
            $nestedDb | New-DbaDbEncryptionKey -Force
            $nestedDb | Enable-DbaDbEncryption -EncryptorName $mastercert.Name -Force

            # Stop-DbaDbEncryption hands only an encrypted database to Disable-DbaDbEncryption, and SQL Server refuses
            # to decrypt a database while it is still being encrypted.
            $splatEncryptionState = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "master"
                Query       = "SELECT encryption_state FROM sys.dm_database_encryption_keys WHERE database_id = DB_ID('$($nestedDb.Name)')"
            }
            $waitedSeconds = 0
            while ((Invoke-DbaQuery @splatEncryptionState).encryption_state -ne 3 -and $waitedSeconds -lt 120) {
                Start-Sleep -Seconds 2
                $waitedSeconds += 2
            }
            if ((Invoke-DbaQuery @splatEncryptionState).encryption_state -ne 3) {
                throw "The encryption of $($nestedDb.Name) did not finish within 120 seconds"
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # Both commands draw their bar with Write-ProgressHelper. Without separate Ids the completion of
            # Disable-DbaDbEncryption ended the bar of Stop-DbaDbEncryption, and its bar replaced the one of the caller.
            # The command runs in a runspace of its own, created by the PowerShell API without a host, where
            # Write-Progress puts every record into Streams.Progress.
            $splatNestedStop = @{
                SqlInstance = $TestConfig.InstanceSingle
                Confirm     = $false
            }
            if ($TestConfig.SqlCred) {
                $splatNestedStop.SqlCredential = $TestConfig.SqlCred
            }
            $nestedRunspace = [runspacefactory]::CreateRunspace()
            $nestedRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $nestedRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Where-Object ModuleType -eq "Script" | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $nestedShell = [powershell]::Create()
            $nestedShell.Runspace = $nestedRunspace
            $nestedResult = $nestedShell.AddCommand("Stop-DbaDbEncryption").AddParameters($splatNestedStop).Invoke()
            $nestedRecords = @($nestedShell.Streams.Progress)
            $nestedWarnings = @($nestedShell.Streams.Warning)
            $nestedShell.Dispose()
            $nestedRunspace.Dispose()
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            if ($nestedDb) {
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $nestedDb.Name
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Decrypts the database" {
            $nestedWarnings | Should -BeNullOrEmpty
            ($nestedResult | Where-Object DatabaseName -eq $nestedDb.Name).EncryptionEnabled | Should -BeFalse
        }

        It "Shows the bar of Disable-DbaDbEncryption under its own bar and keeps its own bar until the end" {
            $stopIds = @($nestedRecords | Where-Object Activity -eq "Executing Stop-DbaDbEncryption" | Select-Object -ExpandProperty ActivityId -Unique)
            $disableRecords = @($nestedRecords | Where-Object Activity -eq "Executing Disable-DbaDbEncryption")
            $stopIds | Should -HaveCount 1
            $disableRecords | Should -Not -BeNullOrEmpty
            $disableRecords.ActivityId | Should -Not -Contain $stopIds[0]
            $disableRecords | Where-Object RecordType -eq "Processing" | Should -Not -BeNullOrEmpty
            $disableRecords | Where-Object { $PSItem.RecordType -eq "Processing" -and $PSItem.ParentActivityId -ne $stopIds[0] } | Should -BeNullOrEmpty
            # Only the last record of the bar of the command completes it, and that comes after every record of the child
            $stopRecords = @($nestedRecords | Where-Object ActivityId -eq $stopIds[0])
            @($stopRecords | Where-Object RecordType -eq "Completed") | Should -HaveCount 1
            $stopRecords[-1].RecordType | Should -Be "Completed"
            $recordPositions = 0..($nestedRecords.Count - 1)
            $lastDisablePosition = ($recordPositions | Where-Object { $nestedRecords[$PSItem].Activity -eq "Executing Disable-DbaDbEncryption" } | Measure-Object -Maximum).Maximum
            $stopCompletedPosition = ($recordPositions | Where-Object { $nestedRecords[$PSItem].ActivityId -eq $stopIds[0] -and $nestedRecords[$PSItem].RecordType -eq "Completed" } | Measure-Object -Maximum).Maximum
            $lastDisablePosition | Should -BeLessThan $stopCompletedPosition
        }

        It "Leaves no bar behind" {
            # An Id stays on screen when its last record is not a completed one
            $openIds = $nestedRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $openIds | Should -BeNullOrEmpty
        }
    }
}