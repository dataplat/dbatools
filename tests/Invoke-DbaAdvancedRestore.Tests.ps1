#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Invoke-DbaAdvancedRestore",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "BackupHistory",
                "SqlInstance",
                "SqlCredential",
                "OutputScriptOnly",
                "VerifyOnly",
                "RestoreTime",
                "StandbyDirectory",
                "NoRecovery",
                "MaxTransferSize",
                "BlockSize",
                "BufferCount",
                "Continue",
                "StorageCredential",
                "WithReplace",
                "KeepReplication",
                "KeepCDC",
                "ErrorBrokerConversations",
                "PageRestore",
                "ExecuteAs",
                "StopBefore",
                "StopMark",
                "StopAfterDate",
                "Checksum",
                "Restart",
                "StopAtLsn",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    InModuleScope dbatools {
        Context "ErrorBrokerConversations behavior" {
            BeforeAll {
                function Add-TeppCacheItem { }
                function New-MockRestore {
                    $restore = [PSCustomObject]@{
                        NoRecovery              = $false
                        StandbyFile             = $null
                        Database                = $null
                        ReplaceDatabase         = $false
                        MaxTransferSize         = $null
                        BufferCount             = $null
                        Blocksize               = $null
                        Checksum                = $false
                        Restart                 = $false
                        KeepReplication         = $false
                        Action                  = $null
                        FileNumber              = $null
                        ToPointInTime           = $null
                        StopBeforeMarkName      = $null
                        StopAtMarkName          = $null
                        StopBeforeMarkAfterDate = $null
                        StopAtMarkAfterDate     = $null
                        RelocateFiles           = (New-Object System.Collections.ArrayList)
                        Devices                 = (New-Object System.Collections.ArrayList)
                    }
                    Add-Member -InputObject $restore -Name Script -MemberType ScriptMethod -Value {
                        param($Server)
                        "RESTORE DATABASE [$($this.Database)] FROM DISK = 'C:\backups\test.bak' WITH REPLACE"
                    } -Force
                    $restore
                }

                $script:mockServer = [PSCustomObject]@{
                    Databases             = @()
                    DatabaseEngineEdition = "SqlServer"
                    ConnectionContext     = [PSCustomObject]@{
                        TrueLogin = "dbatoolsci"
                        exists    = $false
                    }
                }
                Add-Member -InputObject $script:mockServer.ConnectionContext -Name ExecuteNonQuery -MemberType ScriptMethod -Value {
                    param($Query)
                    $null
                } -Force
                Add-Member -InputObject $script:mockServer.ConnectionContext -Name Disconnect -MemberType ScriptMethod -Value { } -Force

                $script:backupHistory = [PSCustomObject]@{
                    Database      = "RestoreAsDb"
                    Type          = "1"
                    FirstLsn      = 1
                    RestoreTime   = (Get-Date).AddMinutes(-5)
                    RecoveryModel = "Full"
                    FileList      = @(
                        [PSCustomObject]@{
                            LogicalName  = "RestoreAsDb"
                            PhysicalName = "C:\restore\RestoreAsDb.mdf"
                        }
                    )
                    FullName      = @("C:\backups\RestoreAsDb.bak")
                    Position      = 1
                }

                function Test-FunctionInterrupt { $false }
                function Write-Message { }
            }

            BeforeEach {
                $script:mockRestores = @()
                Mock Connect-DbaInstance { $script:mockServer }
                Mock New-Object { & (Get-Command -Name 'New-Object' -CommandType Cmdlet) @PesterBoundParameters }
                Mock New-Object {
                    $script:lastRestore = New-MockRestore
                    $script:mockRestores += $script:lastRestore
                    $script:lastRestore
                } -ParameterFilter {
                    $TypeName -eq "Microsoft.SqlServer.Management.Smo.Restore"
                }
                Mock New-Object {
                    [PSCustomObject]@{
                        LogicalFileName  = $null
                        PhysicalFileName = $null
                    }
                } -ParameterFilter {
                    $TypeName -eq "Microsoft.SqlServer.Management.Smo.RelocateFile"
                }
                Mock New-Object {
                    [PSCustomObject]@{
                        Name       = $null
                        devicetype = $null
                    }
                } -ParameterFilter {
                    $TypeName -eq "Microsoft.SqlServer.Management.Smo.BackupDeviceItem"
                }
            }

            It "Should call Stop-Function when ErrorBrokerConversations is combined with NoRecovery" {
                Mock Stop-Function {
                    throw $Message
                }

                { Invoke-DbaAdvancedRestore -BackupHistory $script:backupHistory -SqlInstance "sql1" -NoRecovery -ErrorBrokerConversations } | Should -Throw "*ErrorBrokerConversations cannot be specified with Norecovery or Standby as it needs recovery to work*"
            }

            It "Should prefix OutputScriptOnly with Execute As when ErrorBrokerConversations is specified" {
                Mock Stop-Function { }
                $output = Invoke-DbaAdvancedRestore -BackupHistory $script:backupHistory -SqlInstance "sql1" -OutputScriptOnly -ErrorBrokerConversations -ExecuteAs "RestoreAs"
                $scriptOutput = $output | Select-Object -Last 1

                $scriptOutput | Should -BeLike "EXECUTE AS LOGIN = N'RestoreAs'*ERROR_BROKER_CONVERSATIONS*"
                Should -Invoke Stop-Function -Times 0
            }

            It "Should convert fn_dblog-style StopAtLsn values before scripting the restore" {
                Mock Stop-Function { }
                $null = Invoke-DbaAdvancedRestore -BackupHistory $script:backupHistory -SqlInstance "sql1" -OutputScriptOnly -StopAtLsn "00000014:000000f3:0001"

                $script:lastRestore.StopAtMarkName | Should -Be "lsn:20000000024300001"
                $script:lastRestore.StopBeforeMarkName | Should -BeNullOrEmpty
                Should -Invoke Stop-Function -Times 0
            }

            It "Should respect StopBefore when StopAtLsn already includes the SQL lsn prefix" {
                Mock Stop-Function { }
                $null = Invoke-DbaAdvancedRestore -BackupHistory $script:backupHistory -SqlInstance "sql1" -OutputScriptOnly -StopAtLsn "lsn:20000000024300001" -StopBefore

                $script:lastRestore.StopBeforeMarkName | Should -Be "lsn:20000000024300001"
                $script:lastRestore.StopAtMarkName | Should -BeNullOrEmpty
                Should -Invoke Stop-Function -Times 0
            }

            It "Should refuse a page restore on a managed instance before it stops sessions or drops the database" {
                $script:mockServer.DatabaseEngineEdition = "SqlManagedInstance"
                $script:mockServer.Databases = @([PSCustomObject]@{ Name = "RestoreAsDb" })
                $script:interrupted = $false
                try {
                    # Like the real pair: once Stop-Function ran, Test-FunctionInterrupt tells the later blocks to stop.
                    Mock Stop-Function { $script:interrupted = $true }
                    Mock Test-FunctionInterrupt { $script:interrupted }
                    Mock Stop-DbaProcess { } -RemoveParameterType SqlInstance
                    Mock Remove-DbaDatabase { } -RemoveParameterType SqlInstance
                    $splatManagedPageRestore = @{
                        BackupHistory = $script:backupHistory
                        SqlInstance   = "sql1"
                        PageRestore   = @([PSCustomObject]@{ FileId = 1; PageID = 8 })
                        WithReplace   = $true
                        Confirm       = $false
                    }
                    $null = Invoke-DbaAdvancedRestore @splatManagedPageRestore

                    Should -Invoke Stop-DbaProcess -Times 0 -Exactly
                    Should -Invoke Remove-DbaDatabase -Times 0 -Exactly
                    Should -Invoke Stop-Function -Times 1 -Exactly -ParameterFilter { $Message -like "*page restore is not supported on Azure SQL Managed Instance*" }
                } finally {
                    $script:mockServer.DatabaseEngineEdition = "SqlServer"
                    $script:mockServer.Databases = @()
                }
            }

            It "Should reject invalid StopAtLsn values" {
                Mock Stop-Function {
                    throw $Message
                }

                { Invoke-DbaAdvancedRestore -BackupHistory $script:backupHistory -SqlInstance "sql1" -OutputScriptOnly -StopAtLsn "bad-lsn" } | Should -Throw "*StopAtLsn must be a numeric restore LSN or a colon-delimited value*"
            }

        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # For all the backups that we want to clean up after the test, we create a directory that we can delete at the end.
        $backupPath = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
        $null = New-Item -Path $backupPath -ItemType Directory

        # A full and a log backup, so that the restore runs more than one backup file. The disconnect this is
        # about sat inside the loop over the backup files, so a single file would not show the whole of it.
        $restoreDbName = "dbatoolsci_advrestore_$(Get-Random)"
        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $restoreDbName -RecoveryModel Full
        $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $restoreDbName -BackupDirectory $backupPath -Type Full
        $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $restoreDbName -BackupDirectory $backupPath -Type Log

        # The history is what Restore-DbaDatabase builds before it hands over, so the tests below can call the
        # command the same way it does.
        $backupHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $backupPath |
            Select-DbaBackupInformation |
            Format-DbaBackupInformation |
            Test-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -WithReplace

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $restoreDbName -ErrorAction SilentlyContinue
        Remove-Item -Path $backupPath -Recurse -ErrorAction SilentlyContinue

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "The connection of the caller is left alone (#10554)" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Only a non-pooled connection can show this. SMO silently reopens a pooled connection, so the test
            # would pass even with the disconnect after every backup file.
            $callerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -NonPooledConnection
            $null = $callerServer.ConnectionContext.ExecuteNonQuery("CREATE TABLE #dbatoolsci_marker (id INT)")

            $splatRestore = @{
                SqlInstance = $callerServer
                WithReplace = $true
            }
            $callerResult = $backupHistory | Invoke-DbaAdvancedRestore @splatRestore

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $callerServer | Disconnect-DbaInstance

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "restores every backup file" {
            $callerResult.Count | Should -BeGreaterThan 1
            $callerResult.RestoreComplete | Should -Not -Contain $false
        }

        It "leaves the connection open" {
            $callerServer.ConnectionContext.IsOpen | Should -BeTrue
        }

        It "leaves the connection open, so the session survives" {
            { $callerServer.ConnectionContext.ExecuteScalar("SELECT COUNT(*) FROM #dbatoolsci_marker") } | Should -Not -Throw
        }

        It "leaves the connection in the database it was on" {
            $callerServer.ConnectionContext.ExecuteScalar("SELECT DB_NAME()") | Should -Be "master"
        }
    }

    Context "The connection of the caller of Restore-DbaDatabase is left alone (#10554)" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Restore-DbaDatabase connects once and hands that server object down, so this is the connection that
            # gets closed in practice.
            $restoreCallerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -NonPooledConnection
            $null = $restoreCallerServer.ConnectionContext.ExecuteNonQuery("CREATE TABLE #dbatoolsci_marker (id INT)")

            $splatRestoreDatabase = @{
                SqlInstance = $restoreCallerServer
                Path        = $backupPath
                WithReplace = $true
            }
            $restoreCallerResult = Restore-DbaDatabase @splatRestoreDatabase

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $restoreCallerServer | Disconnect-DbaInstance

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "restores every backup file" {
            $restoreCallerResult.RestoreComplete | Should -Not -Contain $false
        }

        It "leaves the connection open, so the session survives" {
            { $restoreCallerServer.ConnectionContext.ExecuteScalar("SELECT COUNT(*) FROM #dbatoolsci_marker") } | Should -Not -Throw
        }
    }

    Context "The command still closes the connection it opens itself" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Passing the name instead of a server object is the other side of the guard: the command opens the
            # connection here, so it is the one that has to close it again.
            $splatRestoreByName = @{
                SqlInstance = $TestConfig.InstanceSingle
                WithReplace = $true
            }
            $ownResult = $backupHistory | Invoke-DbaAdvancedRestore @splatRestoreByName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "restores every backup file" {
            $ownResult.RestoreComplete | Should -Not -Contain $false
        }

        It "does not warn" {
            $WarnVar | Should -BeNullOrEmpty
        }
    }

    Context "When -VerifyOnly verifies more than one backup file" {
        BeforeAll {
            # The result of the first backup file was returned with a return, which left the whole end block, so the
            # log backup was never verified.
            $verifyResult = $backupHistory | Invoke-DbaAdvancedRestore -SqlInstance $TestConfig.InstanceSingle -VerifyOnly
            $verifyWarning = $WarnVar
        }

        It "Verifies every backup file" {
            $verifyWarning | Should -BeNullOrEmpty
            @($verifyResult | Where-Object { $PSItem -is [string] }) | Should -Be @("Verify successful", "Verify successful")
        }
    }

    Context "When -VerifyOnly with -KeepCDC verifies two full backups" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Two full backups of the same database in a folder of their own. The instance creates the folder, so it sees it
            # right away.
            $twoFullPath = "$($TestConfig.Temp)\$CommandName-twofull-$(Get-Random)"
            $null = New-DbaDirectory -SqlInstance $TestConfig.InstanceSingle -Path $twoFullPath
            foreach ($twoFullFile in "first.bak", "second.bak") {
                $splatTwoFull = @{
                    SqlInstance     = $TestConfig.InstanceSingle
                    Database        = $restoreDbName
                    BackupDirectory = $twoFullPath
                    FilePath        = $twoFullFile
                    Type            = "Full"
                }
                $null = Backup-DbaDatabase @splatTwoFull
            }

            # The history Restore-DbaDatabase hands over for -VerifyOnly, which skips the selection of a restore: both full
            # backups are verified, and the second is the last backup file, the one that recovers. The database and its
            # files get a new name, so a restore shows as a database that was created.
            $verifyDbName = "dbatoolsci_advrestoreverify_$(Get-Random)"
            $twoFullHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $twoFullPath |
                Format-DbaBackupInformation -ReplaceDatabaseName $verifyDbName -ReplaceDbNameInFile

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # The branch for -KeepCDC came before the one for -VerifyOnly and restored the backup file that recovers.
            $keepCdcResult = $twoFullHistory | Invoke-DbaAdvancedRestore -SqlInstance $TestConfig.InstanceSingle -VerifyOnly -KeepCDC
            $keepCdcWarning = $WarnVar
            $verifyDb = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $verifyDbName
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $verifyDbName -ErrorAction SilentlyContinue
            Remove-Item -Path $twoFullPath -Recurse -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Verifies both backup files" {
            $keepCdcWarning | Should -BeNullOrEmpty
            @($keepCdcResult | Where-Object { $PSItem -is [string] }) | Should -Be @("Verify successful", "Verify successful")
        }

        It "Restores no database" {
            $verifyDb | Should -BeNullOrEmpty
        }
    }

    Context "When the restore of a backup file fails" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            # A directory below a file cannot exist, so the restore of the full backup fails. The data file of master
            # is a file on every instance.
            $masterFile = Get-DbaDbFile -SqlInstance $TestConfig.InstanceSingle -Database master | Where-Object TypeDescription -eq "ROWS" | Select-Object -First 1
            $noDirectory = "$($masterFile.PhysicalName)\dbatoolsci_nodirectory"
            $failDbName = "dbatoolsci_advrestorefail_$(Get-Random)"
            $splatFailFormat = @{
                ReplaceDatabaseName = $failDbName
                DataFileDirectory   = $noDirectory
                LogFileDirectory    = $noDirectory
            }
            $failHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $backupPath | Select-DbaBackupInformation | Format-DbaBackupInformation @splatFailFormat
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # The Stop-Function -Continue after the failure continued with the log backup of the database, so the break
            # that was meant to stop the database was never reached.
            $failResult = $failHistory | Invoke-DbaAdvancedRestore -SqlInstance $TestConfig.InstanceSingle -WarningAction SilentlyContinue
            $failWarning = $WarnVar
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $failDbName -ErrorAction SilentlyContinue
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Warns once about the failed restore" {
            @($failWarning | Where-Object { $PSItem -like "*Failed to restore db $failDbName, stopping*" }).Count | Should -Be 1
        }

        It "Stops with the backup file that failed" {
            @($failResult).Count | Should -Be 1
            $failResult.RestoreComplete | Should -BeFalse
        }
    }

    Context "When the pipeline ends at the first backup file" {
        BeforeAll {
            # The command runs in a runspace of its own, created by the PowerShell API without a host. There
            # Write-Progress puts every record into Streams.Progress, so a bar that was never completed shows
            # as an Id whose last record is not a completed one. Select-Object -First 1 stops the command at
            # the result of the full backup, before the log backup, which leaves the database restoring; the
            # AfterAll of this file removes it. The runspace imports the manifest: an import of the psm1 without
            # a command line skips the type data. It has none of the default parameter values of the tests, so
            # Confirm is passed here.
            $splatFirstFile = @{
                SqlInstance = $TestConfig.InstanceSingle
                WithReplace = $true
                Confirm     = $false
            }
            if ($TestConfig.SqlCred) {
                $splatFirstFile.SqlCredential = $TestConfig.SqlCred
            }
            $restoreRunspace = [runspacefactory]::CreateRunspace()
            $restoreRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $restoreRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $restoreShell = [powershell]::Create()
            $restoreShell.Runspace = $restoreRunspace
            $null = $restoreShell.AddCommand("Invoke-DbaAdvancedRestore").AddParameters($splatFirstFile).AddCommand("Select-Object").AddParameter("First", 1)
            $firstFileResult = $restoreShell.Invoke($backupHistory)
            $restoreRecords = @($restoreShell.Streams.Progress)
            $restoreShell.Dispose()
            $restoreRunspace.Dispose()
        }

        It "Returns the result of the full backup only" {
            @($firstFileResult).Count | Should -Be 1
            $firstFileResult.NoRecovery | Should -BeTrue
        }

        It "Completes the bar of the database and the bar of the backup file" {
            # An Id stays on screen when its last record is not a completed one. Windows PowerShell completes its
            # own bar for loading modules with Id 0 as well, so a completed record somewhere is not enough.
            $openIds = $restoreRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $restoreRecords | Where-Object Activity -like "Restoring $restoreDbName*" | Should -Not -BeNullOrEmpty
            $openIds | Should -BeNullOrEmpty
        }
    }

    Context "A page restore leaves the database as it is (#10898)" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # An online page restore needs the Enterprise features, which Developer and Evaluation editions have as well.
            # Everything else cannot do one, so the test is skipped there. The edition is read here, while the tests run,
            # so a failing connection fails the test instead of skipping it.
            $pageRestoreServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            $canRestorePageOnline = $pageRestoreServer.EngineEdition -eq "EnterpriseOrDeveloper"
            if ($canRestorePageOnline) {
                $pageDbName = "dbatoolsci_advpage_$(Get-Random)"
                $pageBackupPath = "$backupPath\page"
                $null = New-Item -Path $pageBackupPath -ItemType Directory
                $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $pageDbName -RecoveryModel Full
                $splatCreateTable = @{
                    SqlInstance = $TestConfig.InstanceSingle
                    Database    = $pageDbName
                    Query       = "CREATE TABLE dbo.testpage (filler char(8000)); INSERT dbo.testpage VALUES (REPLICATE('a', 8000)); INSERT dbo.testpage VALUES (REPLICATE('b', 8000))"
                }
                $null = Invoke-DbaQuery @splatCreateTable
                $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -BackupDirectory $pageBackupPath -Type Full
                $splatFindPage = @{
                    SqlInstance = $TestConfig.InstanceSingle
                    Database    = $pageDbName
                    Query       = "SELECT TOP 1 allocated_page_file_id AS FileId, allocated_page_page_id AS PageId FROM sys.dm_db_database_page_allocations(DB_ID(), OBJECT_ID('dbo.testpage'), 0, NULL, 'DETAILED') WHERE page_type = 1"
                }
                $testPage = Invoke-DbaQuery @splatFindPage
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Query "INSERT dbo.testpage VALUES (REPLICATE('c', 8000))"
                $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -BackupDirectory $pageBackupPath -Type Log

                $pageHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $pageBackupPath |
                    Select-DbaBackupInformation |
                    Format-DbaBackupInformation |
                    Test-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -WithReplace

                $splatPageRestore = @{
                    SqlInstance = $TestConfig.InstanceSingle
                    PageRestore = @([PSCustomObject]@{ FileId = $testPage.FileId; PageID = $testPage.PageId })
                }
                $null = $pageHistory | Invoke-DbaAdvancedRestore @splatPageRestore
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            if ($pageDbName) {
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -ErrorAction SilentlyContinue
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "does not leave the database in RESTRICTED_USER" {
            if (-not $canRestorePageOnline) {
                Set-ItResult -Skipped -Because "an online page restore needs Enterprise or Developer edition, $($pageRestoreServer.EngineEdition) cannot do one"
                return
            }
            $splatAccess = @{
                SqlInstance = $TestConfig.InstanceSingle
                Query       = "SELECT user_access_desc, state_desc FROM sys.databases WHERE name = N'$pageDbName'"
            }
            $databaseState = Invoke-DbaQuery @splatAccess
            $databaseState.user_access_desc | Should -Be "MULTI_USER"
            $databaseState.state_desc | Should -Be "ONLINE"
        }
    }

    Context "A restore over an existing database with a name that needs quoting" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $quotedDbName = "dbatoolsci adv]quote $(Get-Random)"
            $quotedBackupPath = "$backupPath\quoted"
            $null = New-Item -Path $quotedBackupPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $quotedDbName
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $quotedDbName -BackupDirectory $quotedBackupPath -Type Full
            $quotedHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $quotedBackupPath |
                Select-DbaBackupInformation |
                Format-DbaBackupInformation |
                Test-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -WithReplace

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $quotedDbName -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "takes the sessions off the database without a failing ALTER DATABASE" {
            $splatQuotedRestore = @{
                SqlInstance     = $TestConfig.InstanceSingle
                WithReplace     = $true
                EnableException = $true
            }
            $restoreOutput = $quotedHistory | Invoke-DbaAdvancedRestore @splatQuotedRestore -Verbose 4>&1
            $restoreOutput | Where-Object { $PSItem -is [System.Management.Automation.VerboseRecord] -and $PSItem.Message -like "*No processes to kill*" } | Should -BeNullOrEmpty
            (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "SELECT user_access_desc FROM sys.databases WHERE name = N'$($quotedDbName.Replace("'", "''"))'").user_access_desc | Should -Be "MULTI_USER"
        }
    }

    Context "A delegated restore by a limited caller with <Media> media" -ForEach @(
        @{ Media = "missing"; Available = $false }
        @{ Media = "valid"; Available = $true }
    ) {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $suffix = Get-Random
            $target = "dbatoolsci Sales Archive $suffix"
            $owner = "dbatoolsci_owner_$suffix"
            $caller = "dbatoolsci_caller_$suffix"
            $folder = Join-Path $backupPath "delegated$suffix"
            $null = New-Item -Path $folder -ItemType Directory
            $instance = $TestConfig.InstanceSingle
            $null = New-DbaDatabase -SqlInstance $instance -Name $target
            $null = Invoke-DbaQuery -SqlInstance $instance -Query "CREATE TABLE [$target].dbo.kept (id int); INSERT [$target].dbo.kept VALUES (1)"
            $splatBackup = @{
                SqlInstance     = $instance
                Database        = $target
                BackupDirectory = $folder
                Type            = "Full"
            }
            $null = Backup-DbaDatabase @splatBackup
            $history = Get-DbaBackupInformation -SqlInstance $instance -Path $folder |
                Select-DbaBackupInformation |
                Format-DbaBackupInformation |
                Test-DbaBackupInformation -SqlInstance $instance -WithReplace

            foreach ($login in $owner, $caller) {
                $splatLogin = @{
                    SqlInstance    = $instance
                    Login          = $login
                    SecurePassword = ConvertTo-SecureString ([guid]::NewGuid().ToString() + "aB!") -AsPlainText -Force
                }
                $null = New-DbaLogin @splatLogin
            }
            $setup = @"
INSERT [$target].dbo.kept VALUES (2);
ALTER AUTHORIZATION ON DATABASE::[$target] TO [$owner];
GRANT VIEW SERVER STATE TO [$caller];
GRANT ALTER ANY CONNECTION TO [$caller];
GRANT IMPERSONATE ON LOGIN::[$owner] TO [$caller];
USE [$target];
CREATE USER [$caller] FOR LOGIN [$caller];
GRANT ALTER TO [$caller];
"@
            $null = Invoke-DbaQuery -SqlInstance $instance -Query $setup
            $splatConnect = @{
                SqlInstance         = $instance
                SqlCredential       = New-Object System.Management.Automation.PSCredential($caller, $splatLogin.SecurePassword)
                NonPooledConnection = $true
            }
            $limited = Connect-DbaInstance @splatConnect
            $serverAlter = $limited.ConnectionContext.ExecuteScalar("SELECT HAS_PERMS_BY_NAME(NULL, NULL, 'ALTER ANY DATABASE')")
            $databaseAlter = $limited.ConnectionContext.ExecuteScalar("SELECT HAS_PERMS_BY_NAME(N'$target', 'DATABASE', 'ALTER')")
            if (-not $Available) {
                Remove-Item -LiteralPath $folder -Recurse
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            $splatRestore = @{
                SqlInstance   = $limited
                ExecuteAs     = $owner
                WithReplace   = $true
                WarningAction = "SilentlyContinue"
            }
            $result = $history | Invoke-DbaAdvancedRestore @splatRestore
            $state = Invoke-DbaQuery -SqlInstance $instance -Query "SELECT state_desc, user_access_desc FROM sys.databases WHERE name = N'$target'"
            if ($state.state_desc -eq "ONLINE") {
                $rows = (Invoke-DbaQuery -SqlInstance $instance -Query "SELECT COUNT(*) AS n FROM [$target].dbo.kept").n
            }
        }

        AfterAll {
            if ($limited) {
                $null = $limited | Disconnect-DbaInstance
            }
            $null = Remove-DbaDatabase -SqlInstance $instance -Database $target -ErrorAction SilentlyContinue
            $null = Remove-DbaLogin -SqlInstance $instance -Login $caller, $owner -ErrorAction SilentlyContinue
        }

        It "leaves the database accessible and replaces data only with valid media" {
            Write-Host "SQLCASE $Media serverAlter=$serverAlter databaseAlter=$databaseAlter state=$($state.state_desc) access=$($state.user_access_desc) restored=$($result.RestoreComplete) rows=$rows"
            $serverAlter | Should -Be 0
            $databaseAlter | Should -Be 1
            $state.state_desc | Should -Be "ONLINE"
            $state.user_access_desc | Should -Be "MULTI_USER"
            $result.RestoreComplete | Should -Be $Available
            if ($Available) {
                $rows | Should -Be 1
            } else {
                $rows | Should -Be 2
            }
        }
    }

    Context "A restore that fails before it replaces the database gives the database its access mode back" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A name that needs quoting, so the preparation that puts the database in RESTRICTED_USER succeeds.
            $unavailableDbName = "dbatoolsci adv]unavailable $(Get-Random)"
            $unavailableBackupPath = "$backupPath\unavailable"
            $null = New-Item -Path $unavailableBackupPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $unavailableDbName
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $unavailableDbName -Query "CREATE TABLE dbo.kept (id int); INSERT dbo.kept VALUES (1)"
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $unavailableDbName -BackupDirectory $unavailableBackupPath -Type Full
            $unavailableHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $unavailableBackupPath |
                Select-DbaBackupInformation |
                Format-DbaBackupInformation |
                Test-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -WithReplace

            # The backup file goes away after the backup information was read, so SQL Server refuses the restore before
            # it replaces anything.
            Remove-Item -Path $unavailableBackupPath -Recurse

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $unavailableResult = $unavailableHistory | Invoke-DbaAdvancedRestore -SqlInstance $TestConfig.InstanceSingle -WithReplace -WarningAction SilentlyContinue
            $unavailableWarning = $WarnVar
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $unavailableDbName -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "reports the failed restore" {
            $unavailableResult.RestoreComplete | Should -BeFalse
            @($unavailableWarning | Where-Object { $PSItem -like "*Failed to restore db $unavailableDbName, stopping*" }).Count | Should -Be 1
        }

        It "leaves the original database online, with its data and in MULTI_USER" {
            $splatUnavailableState = @{
                SqlInstance = $TestConfig.InstanceSingle
                Query       = "SELECT state_desc, user_access_desc FROM sys.databases WHERE name = N'$($unavailableDbName.Replace("'", "''"))'"
            }
            $unavailableState = Invoke-DbaQuery @splatUnavailableState
            $unavailableState.state_desc | Should -Be "ONLINE"
            $unavailableState.user_access_desc | Should -Be "MULTI_USER"
            (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $unavailableDbName -Query "SELECT COUNT(*) AS Kept FROM dbo.kept").Kept | Should -Be 1
        }
    }

    Context "A restore with -ExecuteAs that fails gives the database its access mode back" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A login that may restore (dbcreator) but not change the access mode of a database it doesn't own. Its
            # restore fails before it replaces the database, because the backup file is gone. The EXECUTE AS LOGIN stays
            # in force after the failed restore, and as that login the finally could not give the database its access
            # mode back.
            $executeAsLoginName = "dbatoolsci_advexecas_$(Get-Random)"
            $splatExecuteAsLogin = @{
                SqlInstance    = $TestConfig.InstanceSingle
                Login          = $executeAsLoginName
                SecurePassword = (ConvertTo-SecureString -String "dbatools.IO$(Get-Random)!" -AsPlainText -Force)
            }
            $null = New-DbaLogin @splatExecuteAsLogin
            $null = Add-DbaServerRoleMember -SqlInstance $TestConfig.InstanceSingle -ServerRole dbcreator -Login $executeAsLoginName

            $executeAsDbName = "dbatoolsci_advexecas_$(Get-Random)"
            $executeAsBackupPath = "$backupPath\executeas"
            $null = New-Item -Path $executeAsBackupPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $executeAsDbName
            $splatExecuteAsData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $executeAsDbName
                Query       = "CREATE TABLE dbo.kept (id int); INSERT dbo.kept VALUES (1)"
            }
            $null = Invoke-DbaQuery @splatExecuteAsData
            $splatExecuteAsBackup = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $executeAsDbName
                BackupDirectory = $executeAsBackupPath
                Type            = "Full"
            }
            $null = Backup-DbaDatabase @splatExecuteAsBackup
            $executeAsHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $executeAsBackupPath |
                Select-DbaBackupInformation |
                Format-DbaBackupInformation |
                Test-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -WithReplace
            Remove-Item -Path $executeAsBackupPath -Recurse

            # The connection of the caller, which the command keeps open (#10554), so it shows whether the impersonation
            # was undone.
            $executeAsServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -NonPooledConnection
            # The login before the restore, not ORIGINAL_LOGIN(): on the Windows CI runner SUSER_SNAME() returned
            # NT AUTHORITY\SYSTEM where ORIGINAL_LOGIN() returned the machine account (WORKGROUP\HOST$), for the same login.
            $executeAsLoginBefore = $executeAsServer.ConnectionContext.ExecuteScalar("SELECT SUSER_SNAME()")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatExecuteAsRestore = @{
                SqlInstance   = $executeAsServer
                WithReplace   = $true
                ExecuteAs     = $executeAsLoginName
                WarningAction = "SilentlyContinue"
            }
            $executeAsResult = $executeAsHistory | Invoke-DbaAdvancedRestore @splatExecuteAsRestore
            $executeAsWarning = $WarnVar

            # SQL Server takes the login with a trailing space as well, but SUSER_SNAME() returns it without one.
            $splatExecuteAsRestore.ExecuteAs = "$executeAsLoginName "
            $executeAsSpaceResult = $executeAsHistory | Invoke-DbaAdvancedRestore @splatExecuteAsRestore
            $executeAsSpaceWarning = $WarnVar
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $executeAsServer.ConnectionContext.Disconnect()
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $executeAsDbName -ErrorAction SilentlyContinue
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $executeAsLoginName -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "reports the failed restore" {
            $executeAsResult.RestoreComplete | Should -BeFalse
            @($executeAsWarning | Where-Object { $PSItem -like "*Failed to restore db $executeAsDbName, stopping*" }).Count | Should -Be 1
        }

        It "leaves the original database online, with its data and in MULTI_USER" {
            $executeAsState = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "SELECT state_desc, user_access_desc FROM sys.databases WHERE name = N'$executeAsDbName'"
            $executeAsState.state_desc | Should -Be "ONLINE"
            $executeAsState.user_access_desc | Should -Be "MULTI_USER"
            $splatExecuteAsKept = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $executeAsDbName
                Query       = "SELECT COUNT(*) AS Kept FROM dbo.kept"
            }
            (Invoke-DbaQuery @splatExecuteAsKept).Kept | Should -Be 1
        }

        It "does not warn that the database stays in RESTRICTED_USER" {
            @($executeAsWarning | Where-Object { $PSItem -like "*stays in RESTRICTED_USER*" }).Count | Should -Be 0
        }

        It "undoes the impersonation of a login that is named with a trailing space as well" {
            $executeAsSpaceResult.RestoreComplete | Should -BeFalse
            @($executeAsSpaceWarning | Where-Object { $PSItem -like "*Failed to restore db $executeAsDbName, stopping*" }).Count | Should -Be 1
            @($executeAsSpaceWarning | Where-Object { $PSItem -like "*stays in RESTRICTED_USER*" }).Count | Should -Be 0
        }

        It "leaves the connection of the caller as its own login" {
            $executeAsServer.ConnectionContext.ExecuteScalar("SELECT SUSER_SNAME()") | Should -Be $executeAsLoginBefore
        }
    }

    Context "A restore with -ExecuteAs a login that may not restore is refused before anything changes" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A login without any right to restore. The command used to find that out only when the restore failed, after
            # it had ended the sessions in the database and taken it offline.
            $noRestoreLoginName = "dbatoolsci_advnorestore_$(Get-Random)"
            $splatNoRestoreLogin = @{
                SqlInstance    = $TestConfig.InstanceSingle
                Login          = $noRestoreLoginName
                SecurePassword = (ConvertTo-SecureString -String "dbatools.IO$(Get-Random)!" -AsPlainText -Force)
            }
            $null = New-DbaLogin @splatNoRestoreLogin

            $noRestoreDbName = "dbatoolsci_advnorestore_$(Get-Random)"
            $noRestoreBackupPath = "$backupPath\norestore"
            $null = New-Item -Path $noRestoreBackupPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $noRestoreDbName
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $noRestoreDbName -BackupDirectory $noRestoreBackupPath -Type Full
            $noRestoreHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $noRestoreBackupPath |
                Select-DbaBackupInformation |
                Format-DbaBackupInformation |
                Test-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -WithReplace

            # A session that works in the database: the preparation for a restore would end it.
            $splatSessionConnection = @{
                SqlInstance         = $TestConfig.InstanceSingle
                Database            = $noRestoreDbName
                NonPooledConnection = $true
            }
            $sessionBuilder = New-Object Microsoft.Data.SqlClient.SqlConnectionStringBuilder (New-DbaConnectionString @splatSessionConnection)
            # Without this, the connection would silently come back after it was ended.
            $sessionBuilder["Connect Retry Count"] = 0
            $sessionConnection = New-Object Microsoft.Data.SqlClient.SqlConnection $sessionBuilder.ConnectionString
            $sessionConnection.Open()
            $sessionCommand = $sessionConnection.CreateCommand()
            $sessionCommand.CommandText = "SELECT DB_NAME()"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatNoRestore = @{
                SqlInstance     = $TestConfig.InstanceSingle
                WithReplace     = $true
                ExecuteAs       = $noRestoreLoginName
                WarningAction   = "SilentlyContinue"
                WarningVariable = "noRestoreWarning"
            }
            $noRestoreResult = $noRestoreHistory | Invoke-DbaAdvancedRestore @splatNoRestore

            # A page restore runs no EXECUTE AS and no preparation, so the login is not checked. This one fails for
            # another reason (the database is in SIMPLE recovery), but not with the refusal.
            $splatNoRestorePage = @{
                SqlInstance     = $TestConfig.InstanceSingle
                PageRestore     = @([PSCustomObject]@{ FileId = 1; PageID = 1 })
                ExecuteAs       = $noRestoreLoginName
                WarningAction   = "SilentlyContinue"
                WarningVariable = "noRestorePageWarning"
            }
            $null = $noRestoreHistory | Invoke-DbaAdvancedRestore @splatNoRestorePage

            # A login that holds only CREATE DATABASE in master may restore a new database.
            $createDbLoginName = "dbatoolsci_advcreatedb_$(Get-Random)"
            $splatCreateDbLogin = @{
                SqlInstance    = $TestConfig.InstanceSingle
                Login          = $createDbLoginName
                SecurePassword = (ConvertTo-SecureString -String "dbatools.IO$(Get-Random)!" -AsPlainText -Force)
            }
            $null = New-DbaLogin @splatCreateDbLogin
            $splatCreateDbGrant = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "master"
                Query       = "CREATE USER [$createDbLoginName] FOR LOGIN [$createDbLoginName]; GRANT CREATE DATABASE TO [$createDbLoginName]"
            }
            $null = Invoke-DbaQuery @splatCreateDbGrant
            $createDbName = "dbatoolsci_advcreatedb_$(Get-Random)"
            $createDbHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $noRestoreBackupPath |
                Select-DbaBackupInformation |
                Format-DbaBackupInformation -ReplaceDatabaseName $createDbName -ReplaceDbNameInFile |
                Test-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle
            $createDbResult = $createDbHistory | Invoke-DbaAdvancedRestore -SqlInstance $TestConfig.InstanceSingle -ExecuteAs $createDbLoginName
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $sessionConnection.Dispose()
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $noRestoreDbName, $createDbName -ErrorAction SilentlyContinue
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database master -Query "IF USER_ID(N'$createDbLoginName') IS NOT NULL DROP USER [$createDbLoginName]" -ErrorAction SilentlyContinue
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $noRestoreLoginName, $createDbLoginName -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "warns that the login may not restore the database" {
            $noRestoreResult | Should -BeNullOrEmpty
            @($noRestoreWarning | Where-Object { $PSItem -like "*The login $noRestoreLoginName may not restore $noRestoreDbName*" }).Count | Should -Be 1
        }

        It "leaves the session in the database alone" {
            $sessionCommand.ExecuteScalar() | Should -Be $noRestoreDbName
        }

        It "leaves the database online and in MULTI_USER" {
            $noRestoreState = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "SELECT state_desc, user_access_desc FROM sys.databases WHERE name = N'$noRestoreDbName'"
            $noRestoreState.state_desc | Should -Be "ONLINE"
            $noRestoreState.user_access_desc | Should -Be "MULTI_USER"
        }

        It "does not check the login for a page restore" {
            @($noRestorePageWarning | Where-Object { $PSItem -like "*may not restore*" }).Count | Should -Be 0
        }

        It "lets a login with CREATE DATABASE in master restore a new database" {
            $createDbResult.RestoreComplete | Should -BeTrue
        }
    }

    Context "A failed restore leaves an impersonation the caller started in place" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The caller passes in a connection that already runs as a login of its own, a sysadmin so the command can do
            # its work as that login. A failed restore must give the connection back as that login: only an
            # impersonation the command started itself is undone.
            $callerLoginName = "dbatoolsci_advcaller_$(Get-Random)"
            $restrictedLoginName = "dbatoolsci_advrestorer_$(Get-Random)"
            foreach ($loginName in $callerLoginName, $restrictedLoginName) {
                $splatImpersonationLogin = @{
                    SqlInstance    = $TestConfig.InstanceSingle
                    Login          = $loginName
                    SecurePassword = (ConvertTo-SecureString -String "dbatools.IO$(Get-Random)!" -AsPlainText -Force)
                }
                $null = New-DbaLogin @splatImpersonationLogin
            }
            $null = Add-DbaServerRoleMember -SqlInstance $TestConfig.InstanceSingle -ServerRole sysadmin -Login $callerLoginName
            # A login that may restore, so the command sends its own EXECUTE AS LOGIN before the restore fails.
            $null = Add-DbaServerRoleMember -SqlInstance $TestConfig.InstanceSingle -ServerRole dbcreator -Login $restrictedLoginName

            $impersonationDbName = "dbatoolsci_advcaller_$(Get-Random)"
            $impersonationBackupPath = "$backupPath\caller"
            $null = New-Item -Path $impersonationBackupPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $impersonationDbName -RecoveryModel Full
            $splatImpersonationData = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $impersonationDbName
                Query       = "CREATE TABLE dbo.kept (id int); INSERT dbo.kept VALUES (1)"
            }
            $null = Invoke-DbaQuery @splatImpersonationData
            $splatImpersonationBackup = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $impersonationDbName
                BackupDirectory = $impersonationBackupPath
                Type            = "Full"
            }
            $null = Backup-DbaDatabase @splatImpersonationBackup
            $impersonationHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $impersonationBackupPath |
                Select-DbaBackupInformation |
                Format-DbaBackupInformation |
                Test-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -WithReplace

            $callerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -NonPooledConnection
            $null = $callerServer.ConnectionContext.ExecuteNonQuery("EXECUTE AS LOGIN = N'$callerLoginName'")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # With the backup file gone, a restore run as another login fails after the command's own EXECUTE AS LOGIN,
            # and the command undoes that one only.
            Remove-Item -Path $impersonationBackupPath -Recurse
            $splatStackedRestore = @{
                SqlInstance     = $callerServer
                WithReplace     = $true
                ExecuteAs       = $restrictedLoginName
                WarningAction   = "SilentlyContinue"
                WarningVariable = "stackedWarning"
            }
            $stackedResult = $impersonationHistory | Invoke-DbaAdvancedRestore @splatStackedRestore
            $loginAfterStacked = $callerServer.ConnectionContext.ExecuteScalar("SELECT SUSER_SNAME()")

            # A page restore sends no EXECUTE AS LOGIN of its own. With -ExecuteAs naming the login the caller already
            # runs as and the backup file gone, it fails, and nothing is to be undone.
            $splatPageRestoreGone = @{
                SqlInstance     = $callerServer
                PageRestore     = @([PSCustomObject]@{ FileId = 1; PageID = 1 })
                ExecuteAs       = $callerLoginName
                WarningAction   = "SilentlyContinue"
                WarningVariable = "pageGoneWarning"
            }
            $pageGoneResult = $impersonationHistory | Invoke-DbaAdvancedRestore @splatPageRestoreGone
            $loginAfterPage = $callerServer.ConnectionContext.ExecuteScalar("SELECT SUSER_SNAME()")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $callerServer.ConnectionContext.Disconnect()
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $impersonationDbName -ErrorAction SilentlyContinue
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $callerLoginName, $restrictedLoginName -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "reports the failed restore as the other login" {
            $stackedResult.RestoreComplete | Should -BeFalse
            @($stackedWarning | Where-Object { $PSItem -like "*Failed to restore db $impersonationDbName, stopping*" }).Count | Should -Be 1
        }

        It "undoes only its own impersonation after that restore fails" {
            $loginAfterStacked | Should -Be $callerLoginName
        }

        It "reports the failed page restore" {
            $pageGoneResult.RestoreComplete | Should -BeFalse
            @($pageGoneWarning | Where-Object { $PSItem -like "*Failed to restore db $impersonationDbName, stopping*" }).Count | Should -Be 1
        }

        It "leaves the login of the caller in place after a failed page restore" {
            $loginAfterPage | Should -Be $callerLoginName
        }

        It "leaves the database online, with its data" {
            $splatImpersonationKept = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $impersonationDbName
                Query       = "SELECT COUNT(*) AS Kept FROM dbo.kept"
            }
            (Invoke-DbaQuery @splatImpersonationKept).Kept | Should -Be 1
        }
    }

    Context "A restore on a pooled connection runs as the -ExecuteAs login" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A pooled connection is reset between statements, so an EXECUTE AS LOGIN sent on its own would be gone before
            # the restore statement. The new database's owner shows which login really restored it.
            $pooledLoginName = "dbatoolsci_advpooled_$(Get-Random)"
            $splatPooledLogin = @{
                SqlInstance    = $TestConfig.InstanceSingle
                Login          = $pooledLoginName
                SecurePassword = (ConvertTo-SecureString -String "dbatools.IO$(Get-Random)!" -AsPlainText -Force)
            }
            $null = New-DbaLogin @splatPooledLogin
            $null = Add-DbaServerRoleMember -SqlInstance $TestConfig.InstanceSingle -ServerRole sysadmin -Login $pooledLoginName

            $pooledSourceDbName = "dbatoolsci_advpooledsrc_$(Get-Random)"
            $pooledDbName = "dbatoolsci_advpooled_$(Get-Random)"
            $pooledBackupPath = "$backupPath\pooled"
            $null = New-Item -Path $pooledBackupPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $pooledSourceDbName
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pooledSourceDbName -BackupDirectory $pooledBackupPath -Type Full
            $pooledHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $pooledBackupPath |
                Select-DbaBackupInformation |
                Format-DbaBackupInformation -ReplaceDatabaseName $pooledDbName -ReplaceDbNameInFile |
                Test-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $pooledResult = $pooledHistory | Invoke-DbaAdvancedRestore -SqlInstance $TestConfig.InstanceSingle -ExecuteAs $pooledLoginName
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pooledDbName, $pooledSourceDbName -ErrorAction SilentlyContinue
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $pooledLoginName -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "restores the database" {
            $pooledResult.RestoreComplete | Should -BeTrue
        }

        It "makes the -ExecuteAs login the owner of the restored database" {
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pooledDbName).Owner | Should -Be $pooledLoginName
        }

        It "shows the EXECUTE AS LOGIN in the script it reports" {
            $pooledResult.Script | Should -BeLike "EXECUTE AS LOGIN = N'$pooledLoginName'*"
        }
    }

    Context "A restore with -Continue does not try to prepare the restoring database" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $continueDbName = "dbatoolsci_advcontinue_$(Get-Random)"
            $continueBackupPath = "$backupPath\continue"
            $null = New-Item -Path $continueBackupPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $continueDbName -RecoveryModel Full
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $continueDbName -BackupDirectory $continueBackupPath -Type Full
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $continueDbName -BackupDirectory $continueBackupPath -Type Log
            $continueHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $continueBackupPath |
                Select-DbaBackupInformation |
                Format-DbaBackupInformation |
                Test-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -WithReplace
            $continueFull = $continueHistory | Where-Object Type -eq "Database"
            $continueLog = $continueHistory | Where-Object Type -eq "Transaction Log"
            $null = $continueFull | Invoke-DbaAdvancedRestore -SqlInstance $TestConfig.InstanceSingle -WithReplace -NoRecovery

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # The ALTER DATABASE statements of the preparation fail on a restoring database. The command caught that error,
            # so the restore went on, but the error stayed in $Error. $Error is cleared first, because it keeps only the last
            # 256 errors and a full one would not show a new error by its count.
            $Error.Clear()
            $continueResult = $continueLog | Invoke-DbaAdvancedRestore -SqlInstance $TestConfig.InstanceSingle -Continue
            $continueErrors = @($Error | Where-Object { "$PSItem" -match "ALTER DATABASE" })
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $continueDbName -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "recovers the database" {
            $continueResult.RestoreComplete | Should -BeTrue
            (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "SELECT state_desc FROM sys.databases WHERE name = N'$continueDbName'").state_desc | Should -Be "ONLINE"
        }

        It "does not fail an ALTER DATABASE on the way" {
            $continueErrors | Should -BeNullOrEmpty
        }
    }

    Context "A restore with -Continue on a closed connection of the caller releases the session it opens" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $closedDbName = "dbatoolsci_advclosed_$(Get-Random)"
            $closedBackupPath = "$backupPath\closed"
            $null = New-Item -Path $closedBackupPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $closedDbName -RecoveryModel Full
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $closedDbName -BackupDirectory $closedBackupPath -Type Full
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $closedDbName -BackupDirectory $closedBackupPath -Type Log
            $closedHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $closedBackupPath |
                Select-DbaBackupInformation |
                Format-DbaBackupInformation |
                Test-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -WithReplace
            $closedFull = $closedHistory | Where-Object Type -eq "Database"
            $closedLog = $closedHistory | Where-Object Type -eq "Transaction Log"
            $null = $closedFull | Invoke-DbaAdvancedRestore -SqlInstance $TestConfig.InstanceSingle -WithReplace -NoRecovery

            # A pooled server object of the caller that is closed when it is passed in. The preparation opens it with
            # Connect(), which holds a pooled session until it is disconnected.
            $closedServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            $closedServer.ConnectionContext.Disconnect()
            $closedOpenBefore = $closedServer.ConnectionContext.IsOpen

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $closedResult = $closedLog | Invoke-DbaAdvancedRestore -SqlInstance $closedServer -Continue
            $closedOpenAfterSuccess = $closedServer.ConnectionContext.IsOpen

            # The database is online now, so the same log restore with -Continue fails, and with -EnableException that
            # error ends the command.
            $closedFailure = $null
            try {
                $null = $closedLog | Invoke-DbaAdvancedRestore -SqlInstance $closedServer -Continue -EnableException
            } catch {
                $closedFailure = $PSItem
            }
            $closedOpenAfterFailure = $closedServer.ConnectionContext.IsOpen
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $closedDbName -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "gets a closed connection" {
            $closedOpenBefore | Should -BeFalse
        }

        It "recovers the database" {
            $closedResult.RestoreComplete | Should -BeTrue
        }

        It "leaves the connection closed after the restore" {
            $closedOpenAfterSuccess | Should -BeFalse
        }

        It "stops with the failed restore" {
            $closedFailure | Should -Not -BeNullOrEmpty
        }

        It "leaves the connection closed after a restore that stops with an error" {
            $closedOpenAfterFailure | Should -BeFalse
        }
    }

    Context "A restore with -ExecuteAs a login named outside the code page of the server" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Two CJK characters, written as code points so the test file stays ASCII. Without the N prefix SQL Server
            # converts them to question marks on a server with a Latin1 collation and looks up another login.
            $unicodeLoginName = "dbatoolsci_" + [char]0x78BA + [char]0x8A8D + "_$(Get-Random)"
            $splatUnicodeLogin = @{
                SqlInstance    = $TestConfig.InstanceSingle
                Login          = $unicodeLoginName
                SecurePassword = (ConvertTo-SecureString -String "dbatools.IO$(Get-Random)!" -AsPlainText -Force)
            }
            $null = New-DbaLogin @splatUnicodeLogin

            # The login owns the database and is in no server role, so only the owner rule lets it restore over it.
            $unicodeDbName = "dbatoolsci_advunicode_$(Get-Random)"
            $unicodeBackupPath = "$backupPath\unicode"
            $null = New-Item -Path $unicodeBackupPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $unicodeDbName
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $unicodeDbName -BackupDirectory $unicodeBackupPath -Type Full
            $null = Set-DbaDbOwner -SqlInstance $TestConfig.InstanceSingle -Database $unicodeDbName -TargetLogin $unicodeLoginName
            $unicodeHistory = Get-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -Path $unicodeBackupPath |
                Select-DbaBackupInformation |
                Format-DbaBackupInformation |
                Test-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -WithReplace

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # A pooled connection sends the EXECUTE AS LOGIN in the same batch as the restore, an open connection of the
            # caller on its own before it, and -OutputScriptOnly puts it in the script.
            $unicodePooledResult = $unicodeHistory | Invoke-DbaAdvancedRestore -SqlInstance $TestConfig.InstanceSingle -WithReplace -ExecuteAs $unicodeLoginName -WarningVariable unicodePooledWarn
            $unicodeOpenServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -NonPooledConnection
            $unicodeOpenServer.ConnectionContext.Connect()
            $unicodeOpenResult = $unicodeHistory | Invoke-DbaAdvancedRestore -SqlInstance $unicodeOpenServer -WithReplace -ExecuteAs $unicodeLoginName -WarningVariable unicodeOpenWarn
            $unicodeOpenServer.ConnectionContext.Disconnect()
            $unicodeScript = $unicodeHistory | Invoke-DbaAdvancedRestore -SqlInstance $TestConfig.InstanceSingle -WithReplace -ExecuteAs $unicodeLoginName -OutputScriptOnly
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $unicodeDbName -ErrorAction SilentlyContinue
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $unicodeLoginName -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "restores the database on a pooled connection" {
            $unicodePooledWarn | Should -BeNullOrEmpty
            $unicodePooledResult.RestoreComplete | Should -BeTrue
        }

        It "restores the database on an open connection of the caller" {
            $unicodeOpenWarn | Should -BeNullOrEmpty
            $unicodeOpenResult.RestoreComplete | Should -BeTrue
        }

        It "keeps the login as the owner of the restored database" {
            (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "SELECT SUSER_SNAME(owner_sid) AS owner FROM sys.databases WHERE name = N'$unicodeDbName'").owner | Should -Be $unicodeLoginName
        }

        It "puts the login in the script as a Unicode literal" {
            $unicodeScript | Should -BeLike "*EXECUTE AS LOGIN = N'$unicodeLoginName'*"
        }
    }
}