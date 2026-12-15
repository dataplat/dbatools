#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Restore-DbaDatabase",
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
                "Path",
                "DatabaseName",
                "DestinationDataDirectory",
                "DestinationLogDirectory",
                "DestinationFileStreamDirectory",
                "RestoreTime",
                "NoRecovery",
                "WithReplace",
                "XpDirTree",
                "OutputScriptOnly",
                "VerifyOnly",
                "MaintenanceSolutionBackup",
                "FileMapping",
                "IgnoreLogBackup",
                "IgnoreDiffBackup",
                "UseDestinationDefaultDirectories",
                "ReuseSourceFolderStructure",
                "DestinationFilePrefix",
                "RestoredDatabaseNamePrefix",
                "TrustDbBackupHistory",
                "MaxTransferSize",
                "BlockSize",
                "BufferCount",
                "DirectoryRecurse",
                "EnableException",
                "StandbyDirectory",
                "Continue",
                "StorageCredential",
                "ReplaceDbNameInFile",
                "DestinationFileSuffix",
                "Recover",
                "KeepCDC",
                "ErrorBrokerConversations",
                "GetBackupInformation",
                "StopAfterGetBackupInformation",
                "SelectBackupInformation",
                "StopAfterSelectBackupInformation",
                "FormatBackupInformation",
                "StopAfterFormatBackupInformation",
                "TestBackupInformation",
                "StopAfterTestBackupInformation",
                "PageRestore",
                "PageRestoreTailFolder",
                "StatementTimeout",
                "KeepReplication",
                "StopBefore",
                "StopMark",
                "StopAfterDate",
                "ExecuteAs",
                "Checksum",
                "Restart",
                "NoXpDirRecurse",
                "StopAtLsn"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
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

        # Setup variable for multiple contexts
        $dataFolder = "$backupPath\datafiles"
        $logFolder = "$backupPath\logfiles"
        $null = New-Item -ItemType Directory $dataFolder
        $null = New-Item -ItemType Directory $logFolder

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Clean up any remaining databases
        $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem | Remove-DbaDatabase

        # Remove the backup directory.
        Remove-Item -Path $backupPath -Recurse

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }


    Context "Properly restores a database" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Properly restores a database on the local drive using Path" {
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak"
            $results.RestoreComplete | Should -BeTrue
            $results.BackupFile | Should -Be "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak"
        }

        It "Ensuring warning is thrown if database already exists" {
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -WarningAction SilentlyContinue
            $WarnVar[0] | Should -BeLike "*Database singlerestore exists, so WithReplace must be specified*"
            $results | Should -BeNullOrEmpty
        }

        It "Database is properly removed again after withreplace test" {
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -WithReplace
            $results.RestoreComplete | Should -BeTrue
            $results.WithReplace | Should -BeTrue
            $results.BackupFile | Should -Be "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak"
        }
    }


    Context "Properly restores a database on the local drive using piped Get-ChildItem results" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Should return correct results" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -WithReplace
            $results.RestoreComplete | Should -BeTrue
            $results.BackupFile | Should -Be "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak"
        }

        It "Test VerifyOnly works with db in existence" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -VerifyOnly
            $results[0] | Should -Be "Verify successful"
        }
    }


    Context "Allows continues with Differential Backups" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Should restore the root full cleanly" {
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\DoubleDiffing\difftest-full.bak" -NoRecovery
            $results.RestoreComplete | Should -BeTrue
        }

        It "Should restore the first diff cleanly" {
            $results1 = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\DoubleDiffing\difftest-diff1.bak" -NoRecovery -Continue
            $results1.RestoreComplete | Should -BeTrue
        }

        It "Should restore the second diff cleanly" {
            $results2 = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\DoubleDiffing\difftest-diff2.bak" -Continue
            $results2.RestoreComplete | Should -BeTrue
        }
    }


    Context "Honors EnableException when no full backup anchors the chain #10621" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Build a full/diff/log chain with one file per backup, so the diff and log never share a
            # file with the full (the default backup file name has minute resolution and would hide
            # the missing full by accident).
            $chainDbName = "dbatoolsci_chaintest_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $chainDbName
            $splatChainBackup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $chainDbName
                Path        = $backupPath
            }
            $null = Backup-DbaDatabase @splatChainBackup -Type Full -FilePath "chaintest_full.bak"
            $chainDiff = Backup-DbaDatabase @splatChainBackup -Type Diff -FilePath "chaintest_diff.bak"
            $chainLog = Backup-DbaDatabase @splatChainBackup -Type Log -FilePath "chaintest_log.trn"

            # An existing directory without any backup files, to hit the "No backups passed through" path.
            $emptyBackupDir = "$backupPath\emptydir"
            $null = New-Item -Path $emptyBackupDir -ItemType Directory

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $chainDbName | Remove-DbaDatabase

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Throws when only diff and log are passed with EnableException" {
            $splatRestore = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Path            = $chainDiff.BackupPath, $chainLog.BackupPath
                DatabaseName    = $chainDbName
                WithReplace     = $true
                EnableException = $true
            }
            { Restore-DbaDatabase @splatRestore } | Should -Throw "*Fullname property not found*"
        }

        It "Still warns and returns nothing without EnableException" {
            $splatRestore = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Path          = $chainDiff.BackupPath, $chainLog.BackupPath
                DatabaseName  = $chainDbName
                WithReplace   = $true
                WarningAction = "SilentlyContinue"
            }
            $results = Restore-DbaDatabase @splatRestore
            $results | Should -BeNullOrEmpty
            # Two warnings: the selection names what is missing, and the command says that nothing was
            # restored because of it (#10657). Before, the second one did not exist and the empty result
            # looked like a successful restore.
            $warnings = @($WarnVar) -join " "
            $warnings | Should -BeLike "*Fullname property not found*"
            $warnings | Should -BeLike "*Nothing to restore*"
            $warnings | Should -BeLike "*$chainDbName*"
        }

        It "Throws when the path holds no backups at all with EnableException" {
            $splatRestore = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Path            = $emptyBackupDir
                DatabaseName    = $chainDbName
                WithReplace     = $true
                EnableException = $true
            }
            { Restore-DbaDatabase @splatRestore } | Should -Throw "*No backups passed through*"
        }

        It "Warns that no backups passed through and returns nothing without EnableException" {
            $splatRestore = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Path          = $emptyBackupDir
                DatabaseName  = $chainDbName
                WithReplace   = $true
                WarningAction = "SilentlyContinue"
            }
            $results = Restore-DbaDatabase @splatRestore
            $results | Should -BeNullOrEmpty
            @($WarnVar) -join " " | Should -BeLike "*No backups passed through*"
        }
    }


    Context "Database is restored with correct renamings" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Should return successful restore with prefix" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DestinationFilePrefix prefix -WithReplace
            $results.RestoreComplete | Should -BeTrue
            (($results.RestoredFile -split ",").substring(0, 6) -eq "prefix").count | Should -Be 2
        }

        It "Should return successful restore with suffix" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DestinationFileSuffix suffix -WithReplace
            $results.RestoreComplete | Should -BeTrue
            (($results.RestoredFile -split ",") -match "suffix\.").count | Should -Be 2
        }

        It "Should return successful restore with suffix and prefix" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DestinationFileSuffix suffix -DestinationFilePrefix prefix -WithReplace
            $results.RestoreComplete | Should -BeTrue
            (($results.RestoredFile -split ",") -match "^prefix.*suffix\.").count | Should -Be 2
        }
    }


    Context "Replace databasename in Restored File" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Should return the 2 files swapping singlerestore for pestering (output)" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DatabaseName Pestering -replaceDbNameInFile -WithReplace
            (($results.RestoredFile -split ",") -like "*pestering*").count | Should -Be 2
        }
    }


    Context "Replace databasename in Restored File, but don't change backup history #5036" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Should not change the PhysicalName in the FileList of the backup history" {
            $bh = Get-DbaBackupInformation -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -SqlInstance $TestConfig.InstanceSingle
            $firstPhysicalName = $bh.FileList.PhysicalName[0]

            $null = $bh | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DatabaseName Pestering -replaceDbNameInFile -WithReplace -OutputScriptOnly
            $bh.FileList.PhysicalName[0] | Should -Be $firstPhysicalName
        }
    }


    Context "ReplaceDbNameInFile regression test for #9656" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Should replace database name in file basename only, not in directory path" {
            $scriptOutput = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -DatabaseName "NewDatabaseName" -ReplaceDbNameInFile -WithReplace -OutputScriptOnly
            $scriptOutput | Should -BeLike "*NewDatabaseName*"
            $scriptOutput | Should -Not -BeLike "*singlerestore\NewDatabaseName\*"
        }

        It "Should generate valid MOVE statements with replaced database name" {
            $scriptOutput = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -DatabaseName "ReplacedDbName" -ReplaceDbNameInFile -WithReplace -OutputScriptOnly
            $scriptOutput | Should -Match "MOVE.*ReplacedDbName"
        }
    }


    Context "Test restoring as other login #6992" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException

            $restoreAsUser = "RestoreAs"
            $restoreAsUserInvalid = "RestoreAsInvalid"
            $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $restoreAsUser -SecurePassword (ConvertTo-SecureString 'P@ssw0rdl!ng' -AsPlainText -Force) -EnableException
            $null = Add-DbaServerRoleMember -SqlInstance $TestConfig.InstanceSingle -ServerRole sysadmin -Login $restoreAsUser -EnableException
        }

        AfterAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $restoreAsUser -EnableException
        }

        It "Should throw a warning if login doesn't exist" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DatabaseName Pestering -replaceDbNameInFile -WithReplace -ExecuteAs $restoreAsUserInvalid -WarningAction SilentlyContinue
            $WarnVar | Should -BeLike "*You specified a Login to execute the restore, but the login '$restoreAsUserInvalid' does not exist"
        }

        It "Should be owned by correct user" {
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database Pestering
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DatabaseName Pestering -replaceDbNameInFile -ExecuteAs $restoreAsUser
            $db = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database Pestering
            $db.Owner | Should -Be $restoreAsUser
        }

        It "Should prefix the script with the Execute As statement" {
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database Pestering
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DatabaseName Pestering -replaceDbNameInFile -ExecuteAs $restoreAsUser -OutputScriptOnly
            $results | Should -BeLike "EXECUTE AS LOGIN='$restoreAsUser'*"
        }
    }


    Context "Folder restore options" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Should return successful restore with DestinationDataDirectory" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -WithReplace -DestinationDataDirectory $dataFolder
            $results.RestoreComplete | Should -Be $true
        }

        It "Should have moved all files to $dataFolder" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -WithReplace -DestinationDataDirectory $dataFolder
            (($results.RestoredFileFull -split ",") -like "$dataFolder*").count | Should -Be 2
        }

        It "Should exist on Filesystem" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -WithReplace -DestinationDataDirectory $dataFolder
            ForEach ($file in ($results.RestoredFileFull -split ",")) {
                $file | Should -Exist
            }
        }

        It "Should have moved data file to $dataFolder" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -WithReplace -DestinationDataDirectory $dataFolder -DestinationLogDirectory $logFolder
            (($results.RestoredFileFull -split ",") -like "$dataFolder*").count | Should -Be 1
        }

        It "Should have moved Log file to $logFolder" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -WithReplace -DestinationDataDirectory $dataFolder -DestinationLogDirectory $logFolder
            (($results.RestoredFileFull -split ",") -like "$logFolder*").count | Should -Be 1
        }
    }


    Context "Putting all restore file modification options together" {
        BeforeEach {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Should return successful restore with all file mod options" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DestinationDataDirectory $dataFolder -DestinationLogDirectory $logFolder -DestinationFileSuffix Suffix -DestinationFilePrefix prefix
            $results.RestoreComplete | Should -Be $true
        }

        It "Should have moved data file to dataFolder (output)" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DestinationDataDirectory $dataFolder -DestinationLogDirectory $logFolder -DestinationFileSuffix Suffix -DestinationFilePrefix prefix
            (($results.RestoredFileFull -split ",") -like "$dataFolder*").count | Should -Be 1
        }

        It "Should have moved Log file to logFolder (output)" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DestinationDataDirectory $dataFolder -DestinationLogDirectory $logFolder -DestinationFileSuffix Suffix -DestinationFilePrefix prefix
            (($results.RestoredFileFull -split ",") -like "$logFolder*").count | Should -Be 1
        }

        It "Should return the 2 prefixed and suffixed files" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DestinationDataDirectory $dataFolder -DestinationLogDirectory $logFolder -DestinationFileSuffix Suffix -DestinationFilePrefix prefix
            (($results.RestoredFile -split ",") -match "^prefix.*suffix\.").count | Should -Be 2
        }

        It "Should exist on Filesystem with all modifications" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DestinationDataDirectory $dataFolder -DestinationLogDirectory $logFolder -DestinationFileSuffix Suffix -DestinationFilePrefix prefix
            ForEach ($file in ($results.RestoredFileFull -split ",")) {
                $file | Should -Exist
            }
        }
    }


    Context "Properly restores an instance using ola-style backups via pipe" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Properly restores an instance using ola-style backups via pipe" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\sql2008-backups" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle
            $results.DatabaseName.Count | Should -Be 33
            ($results.RestoreComplete -contains $false) | Should -Be $false
        }
    }


    Context "Properly restores an instance using ola-style backups via string" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Properly restores an instance using ola-style backups via string" {
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\sql2008-backups"
            $results.DatabaseName.Count | Should -Be 33
            ($results.RestoreComplete -contains $false) | Should -Be $false
        }
    }


    Context "Should proceed if backups from multiple dbs passed in and databasename specified" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Should proceed if backups from multiple dbs passed in and databasename specified" {
            $results = Get-ChildItem "$($TestConfig.appveyorlabrepo)\sql2008-backups" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DatabaseName test -WarningAction SilentlyContinue
            $WarnVar | Should -BeLike "*Multiple Databases' backups passed in, but only 1 name to restore them under. Stopping as cannot work out how to proceed*"
            $results | Should -BeNullOrEmpty
        }
    }


    Context "RestoreTime setup checks" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException

            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -path "$($TestConfig.appveyorlabrepo)\RestoreTimeClean2016"
        }

        It "Should restore cleanly" {
            $sqlResults = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "select convert(datetime,convert(varchar(20),max(dt),120)) as maxdt, convert(datetime,convert(varchar(20),min(dt),120)) as mindt from RestoreTimeClean.dbo.steps"
            ($results.RestoreComplete -contains $false) | Should -Be $false
            ($results.count -gt 0) | Should -Be $true
        }

        It "Should have restored 5 files" {
            $results.count | Should -Be 5
        }

        It "Should have restored from 2019-05-02 21:00:55" {
            $sqlResults = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "select convert(datetime,convert(varchar(20),max(dt),120)) as maxdt, convert(datetime,convert(varchar(20),min(dt),120)) as mindt from RestoreTimeClean.dbo.steps"
            $sqlResults.mindt | Should -Be (Get-Date "2019-05-02 21:00:55")
        }

        It "Should have restored to 2019-05-02 13:28:43" {
            $sqlResults = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "select convert(datetime,convert(varchar(20),max(dt),120)) as maxdt, convert(datetime,convert(varchar(20),min(dt),120)) as mindt from RestoreTimeClean.dbo.steps"
            $sqlResults.maxdt | Should -Be (Get-Date "2019-05-02 21:30:26")
        }
    }


    Context "RestoreTime point in time" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException

            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -path "$($TestConfig.appveyorlabrepo)\RestoreTimeClean2016" -RestoreTime (Get-Date "2019-05-02 21:12:27")
        }

        It "Should have restored 4 files" {
            $sqlResults = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "select convert(datetime,convert(varchar(20),max(dt),120)) as maxdt, convert(datetime,convert(varchar(20),min(dt),120)) as mindt from RestoreTimeClean.dbo.steps"
            $results.count | Should -Be 4
        }

        It "Should have restored from 2019-05-02 21:00:55" {
            $sqlResults = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "select convert(datetime,convert(varchar(20),max(dt),120)) as maxdt, convert(datetime,convert(varchar(20),min(dt),120)) as mindt from RestoreTimeClean.dbo.steps"
            $sqlResults.mindt | Should -Be (Get-Date "2019-05-02 21:00:55")
        }

        It "Should have restored to 2019-05-02 21:12:26" {
            $sqlResults = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "select convert(datetime,convert(varchar(20),max(dt),120)) as maxdt, convert(datetime,convert(varchar(20),min(dt),120)) as mindt from RestoreTimeClean.dbo.steps"
            $sqlResults.maxdt | Should -Be (Get-Date "2019-05-02 21:12:26")
        }

        It "Should put STOPAT on only the final log restore" {
            $logScripts = @($results.Script | Where-Object { $PSItem -match "RESTORE LOG" })
            $stopAtScripts = @($logScripts | Where-Object { $PSItem -match "STOPAT" })

            $stopAtScripts | Should -HaveCount 1
            $logScripts[-1] | Should -Match "STOPAT.*2019-05-02T21:12:27"
        }
    }


    Context "RestoreTime point in time with Simple Model" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException

            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -path "$($TestConfig.appveyorlabrepo)\sql2008-backups\SimpleRecovery\" -RestoreTime (Get-Date "2018-04-06 10:37:44")
        }

        It "Should have restored 2 files" {
            $sqlResults = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "select convert(datetime,convert(varchar(20),max(dt),120)) as maxdt, convert(datetime,convert(varchar(20),min(dt),120)) as mindt from SimpleBackTest.dbo.steps"
            $results.count | Should -Be 2
        }

        It "Should have restored from 2018-04-06 10:30:32" {
            $sqlResults = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "select convert(datetime,convert(varchar(20),max(dt),120)) as maxdt, convert(datetime,convert(varchar(20),min(dt),120)) as mindt from SimpleBackTest.dbo.steps"
            $sqlResults.mindt | Should -Be (Get-Date "2018-04-06 10:30:32")
        }

        It "Should have restored to 2018-04-06 10:35:02" {
            $sqlResults = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "select convert(datetime,convert(varchar(20),max(dt),120)) as maxdt, convert(datetime,convert(varchar(20),min(dt),120)) as mindt from SimpleBackTest.dbo.steps"
            $sqlResults.maxdt | Should -Be (Get-Date "2018-04-06 10:35:02")
        }
    }


    Context "Continue Restore with Differentials" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Should Have restored the database cleanly in a norecovery state" {
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\sql2008-backups\ft1\FULL\" -NoRecovery
            ($results.RestoreComplete -contains $false) | Should -Be $false
            (($results | Measure-Object).count -gt 0) | Should -Be $true
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database ft1).Status | Should -Be "Restoring"
        }

        It "Should Have restored the database cleanly on continue" {
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\sql2008-backups\ft1\" -Continue
            ($results.RestoreComplete -contains $false) | Should -Be $false
            (($results | Measure-Object).count -gt 0) | Should -Be $true
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database ft1).Status | Should -Be "Normal"
        }
    }


    Context "Continue Restore with Differentials and rename " {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Should Have restored the database cleanly in a norecovery state" {
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DatabaseName contest -Path "$($TestConfig.appveyorlabrepo)\sql2008-backups\ft1\FULL\" -NoRecovery
            ($results.RestoreComplete -contains $false) | Should -Be $false
            (($results | Measure-Object).count -gt 0) | Should -Be $true
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database contest).Status | Should -Be "Restoring"
        }

        It "Should Have restored the database cleanly on continue" {
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DatabaseName contest -Path "$($TestConfig.appveyorlabrepo)\sql2008-backups\ft1\" -Continue
            ($results.RestoreComplete -contains $false) | Should -Be $false
            (($results | Measure-Object).count -gt 0) | Should -Be $true
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database contest).Status | Should -Be "Normal"
        }
    }


    Context "Continue Restore with multiple databases" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException
        }

        It "Should Have restored the database cleanly in a norecovery state" {
            $files = @()
            $files += Get-ChildItem "$($TestConfig.appveyorlabrepo)\sql2008-backups\db1\FULL\"
            $files += Get-ChildItem "$($TestConfig.appveyorlabrepo)\sql2008-backups\dbareports\FULL"
            $results = $files | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -NoRecovery
            ($results.RestoreComplete -contains $false) | Should -Be $false
            (($results | Measure-Object).count -gt 0) | Should -Be $true
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle | Where-Object Status -eq "Recovering").count | Should -Be 0
        }

        It "Should Have restored the database cleanly on continue" {
            $files = @()
            $files += Get-ChildItem "$($TestConfig.appveyorlabrepo)\sql2008-backups\db1\" -Recurse
            $files += Get-ChildItem "$($TestConfig.appveyorlabrepo)\sql2008-backups\dbareports\" -Recurse
            $results2 = $files | Where-Object PsIsContainer -eq $false | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Continue
            ($results2.RestoreComplete -contains $false) | Should -Be $false
            (($results2 | Measure-Object).count -gt 0) | Should -Be $true
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle | Where-Object Status -eq "Recovering").count | Should -Be 0
        }
    }


    Context "Check Get-DbaDbBackupHistory pipes into Restore-DbaDatabase" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem -EnableException | Remove-DbaDatabase -EnableException

            $null = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -path "$($TestConfig.appveyorlabrepo)\RestoreTimeClean2016\restoretimeclean.bak" -WarningAction SilentlyContinue
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database RestoreTimeClean -BackupDirectory $backupPath
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database RestoreTimeClean
        }

        It "Should have restored everything successfully" {
            $history = Get-DbaDbBackupHistory -SqlInstance $TestConfig.InstanceSingle -Database RestoreTimeClean -Last -WarningAction SilentlyContinue
            $results = $history | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -WithReplace -TrustDbBackupHistory -WarningAction SilentlyContinue
            ($results.RestoreComplete -contains $false) | Should -Be $false
            (($results | Measure-Object).count -gt 0) | Should -Be $true
        }
    }


    Context "Restores a db with log and file files missing extensions" {
        It "Should Restore successfully" {
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -path "$($TestConfig.appveyorlabrepo)\sql2008-backups\Noextension.bak"
            ($results.RestoreComplete -contains $false) | Should -Be $false
            (($results | Measure-Object).count -gt 0) | Should -Be $true
        }
    }


    Context "Setup for Recovery Tests" {
        It "Should have restored everything successfully" {
            $databaseName = "rectest"

            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -NoRecovery -DatabaseName $databaseName -DestinationFilePrefix $databaseName -WithReplace
            ($results.RestoreComplete -contains $false) | Should -Be $false
            (($results | Measure-Object).count -gt 0) | Should -Be $true

            $check = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName
            $check.count | Should -Be 1

            $check = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName
            $check.status | Should -Be "Restoring"
        }
    }


    Context "Test recovery via parameter" {
        It "Only returns the statement with -OutputScriptOnly" {
            $databaseName = "rectest"

            $scriptResult = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Recover -DatabaseName $databaseName -OutputScriptOnly

            $scriptResult | Should -Be "RESTORE DATABASE [$databaseName] WITH RECOVERY"
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName).Status | Should -Be "Restoring"
        }

        It "Should have restored everything successfully" {
            $databaseName = "rectest"

            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Recover -DatabaseName $databaseName

            ($results.RestoreComplete -contains $false) | Should -Be $false
            (($results | Measure-Object).count -gt 0) | Should -Be $true
            # One result per recovered database, a $null written by the command would be counted here
            @($results).Count | Should -Be 1

            $check = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName
            $check.count | Should -Be 1

            $check = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName
            "Normal" -in $check.status | Should -Be $true
        }
    }


    Context "Setup for Recovery Tests" {
        It "Should have restored everything successfully" {
            $databaseName = "rectest"

            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -NoRecovery -DatabaseName $databaseName -DestinationFilePrefix $databaseName -WithReplace
            ($results.RestoreComplete -contains $false) | Should -Be $false
            (($results | Measure-Object).count -gt 0) | Should -Be $true

            $check = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName
            $check.count | Should -Be 1

            $check = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName
            $check.status | Should -Be "Restoring"
        }
    }


    Context "Test recovery via pipeline" {
        It "Should have restored everything successfully" {
            $databaseName = "rectest"

            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Recover

            ($results.RestoreComplete -contains $false) | Should -Be $false
            (($results | Measure-Object).count -gt 0) | Should -Be $true

            $check = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName
            $check.count | Should -Be 1

            $check = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName
            "Normal" -in $check.status | Should -Be $true
        }
    }

    Context "Test recovery of a database with a closing bracket in its name" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $bracketDbName = "dbatoolsci_rec]$(Get-Random)"
            $splatBracketRestore = @{
                SqlInstance           = $TestConfig.InstanceSingle
                Path                  = "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak"
                DatabaseName          = $bracketDbName
                DestinationFilePrefix = "dbatoolsci_recbracket"
                NoRecovery            = $true
                WithReplace           = $true
            }
            $null = Restore-DbaDatabase @splatBracketRestore

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $bracketDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Doubles the closing bracket in the statement of -OutputScriptOnly" {
            $bracketScript = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Recover -DatabaseName $bracketDbName -OutputScriptOnly

            $bracketScript | Should -Be "RESTORE DATABASE [$($bracketDbName.Replace("]", "]]"))] WITH RECOVERY"
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $bracketDbName).Status | Should -Be "Restoring"
        }

        It "Recovers the database" {
            $bracketResults = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Recover -DatabaseName $bracketDbName

            $WarnVar | Should -BeNullOrEmpty
            $bracketResults.RestoreComplete | Should -BeTrue
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $bracketDbName).Status | Should -Be "Normal"
        }
    }


    Context "Checking we cope with a port number (#244)" {
        It "Should have restored everything successfully" {
            $databaseName = "rectest"

            $computerName = ([DbaInstanceParameter]$TestConfig.InstanceSingle).ComputerName
            $instanceName = ([DbaInstanceParameter]$TestConfig.InstanceSingle).InstanceName
            $port = (Get-DbaTcpPort -SqlInstance $TestConfig.InstanceSingle).Port
            $sqlInstanceWithPort = "$computerName,$port\$instanceName"

            $results = Restore-DbaDatabase -SqlInstance $sqlInstanceWithPort -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -DatabaseName $databaseName -DestinationFilePrefix $databaseName -WithReplace
            ($results.RestoreComplete -contains $false) | Should -Be $false
            (($results | Measure-Object).count -gt 0) | Should -Be $true
        }
    }


    Context "Checking OutputScriptOnly only outputs script" {
        It "Should only output a script" {
            $databaseName = "rectestSO"

            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -DatabaseName $databaseName -OutputScriptOnly
            $db = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName
            $results -match "RESTORE DATABASE" | Should -Be $true
            ($null -eq $db) | Should -Be $true
        }
    }


    Context "Checking OutputScriptOnly only outputs script without changing state for existing dbs (#2940)" {
        It "Checking OutputScriptOnly only outputs script without changing state for existing dbs (#2940)" {
            $databaseName = "dbatoolsci_rectestSO"

            Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName | Remove-DbaDatabase

            $server = Connect-DbaInstance $TestConfig.InstanceSingle
            $server.Query("CREATE DATABASE $databaseName")
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -DatabaseName $databaseName -OutputScriptOnly -WithReplace

            $db = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName
            $results -match "RESTORE DATABASE" | Should -Be $true
            $db.UserAccess | Should -Be "Multiple"
        }
    }


    Context "Checking Output vs input" {
        BeforeAll {
            $databaseName = "rectestSO"

            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -DatabaseName $databaseName -BufferCount 24 -MaxTransferSize 128kb -BlockSize 64kb
        }

        It "Should return the destination instance" {
            $results.SqlInstance = $TestConfig.InstanceSingle
        }

        It "Should have a BlockSize of 65536" {
            $results.Script | Should -Match "BLOCKSIZE = 65536"
        }

        It "Should have a BufferCount of 24" {
            $results.Script | Should -Match "BUFFERCOUNT = 24"
        }

        It "Should have a MaxTransferSize of 131072" {
            $results.Script | Should -Match "MAXTRANSFERSIZE = 131072"
        }
    }


    Context "Checking CDC parameter " {
        BeforeAll {
            Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $databaseName | Remove-DbaDatabase

            $databaseName = "testCDC"
        }

        It "Should have KEEP_CDC in the SQL" {
            $output = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -DatabaseName $databaseName -OutputScriptOnly -KeepCDC -WithReplace
            $output | Should -BeLike '*KEEP_CDC*'
        }

        It "Should not output, and warn if Norecovery and KeepCDC specified" {
            $output = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -DatabaseName $databaseName -OutputScriptOnly -KeepCDC -WithReplace -NoRecovery -WarningAction SilentlyContinue
            $WarnVar | Should -BeLike "*KeepCDC cannot be specified with Norecovery or Standby as it needs recovery to work"
            $output | Should -Be $null
        }

        It "Should not output, and warn if StandbyDirectory and KeepCDC specified" {
            $output = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -DatabaseName $databaseName -OutputScriptOnly -KeepCDC -WithReplace -StandbyDirectory $backupPath -WarningAction SilentlyContinue
            $WarnVar | Should -BeLike "*KeepCDC cannot be specified with Norecovery or Standby as it needs recovery to work"
            $output | Should -Be $null
        }
    }


    Context "Page level restores" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem | Remove-DbaDatabase
            $null = Remove-DbaDbBackupRestoreHistory -SqlInstance $TestConfig.InstanceSingle -KeepDays -1

            $null = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -DatabaseName PageRestore -DestinationFilePrefix PageRestore
            $sql = @"
alter database PageRestore set Recovery Full
Create table testpage(
    Filler char(8000)
)

insert into testpage values (REPLICATE('a','8000'))
insert into testpage values (REPLICATE('b','8000'))
insert into testpage values (REPLICATE('c','8000'))
insert into testpage values (REPLICATE('d','8000'))

Backup database PageRestore to disk='$backupPath\pagerestore.bak'
Create table #TmpIndex(
PageFiD int,
PagePid int,
IAMFID int,
IAMPid int,
ObjectID int,
IndexID int,
PartitionNumber bigint,
ParitionId bigint,
iam_chain_type varchar(50),
PageType int,
IndexLevel int,
NextPageFID int,
NextPagePID int,
prevPageFid int,
PrevPagePID int
)

insert #TmpIndex exec ('dbcc ind(PageRestore,testpage,-1)')
dbcc ind(PageRestore,testpage,-1)

declare @pageid int
select top 1 @pageid=PagePid from #TmpIndex where IAMFID is not null and IAMPid is not null

--select * from #TmpIndex
--pageid = 256
alter database PageRestore set single_user with rollback immediate

dbcc writepage(PageRestore,1,@pageid,0,1,0x41,1)
dbcc writepage(PageRestore,1,@pageid,1,1,0x41,1)
dbcc writepage(PageRestore,1,@pageid,2,1,0x41,1)

alter database PageRestore set multi_user

insert into testpage values (REPLICATE('e','8000'))

Backup log PageRestore to disk='$backupPath\PageRestore.trn'

insert into testpage values (REPLICATE('f','8000'))
use master
"@
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $sql -Database PageRestore
        }

        It "Should have warned about corruption" {
            $sqlResults2 = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database master -Query "select * from PageRestore.dbo.testpage where filler like 'a%'" -WarningAction SilentlyContinue
            $WarnVar | Should -Match ([regex]::Escape("SQL Server detected a logical consistency-based I/O error: incorrect checksum (expected"))
            $sqlResults2 | Should -BeNullOrEmpty
        }

        It "Should work after page restore" {
            $null = Get-DbaDbBackupHistory -SqlInstance $TestConfig.InstanceSingle -Database PageRestore -last | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -PageRestore (Get-DbaSuspectPage -SqlInstance $TestConfig.InstanceSingle -Database PageRestore) -TrustDbBackupHistory -DatabaseName PageRestore -PageRestoreTailFolder $backupPath
            $sqlResults3 = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "select * from PageRestore.dbo.testpage where filler like 'f%'"
            ($null -eq $sqlResults3) | Should -Be $false
        }
    }

    Context "Page level restores from the backup history in the pipeline" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $pageDbName = "dbatoolsci_pagerestore_$(Get-Random)"
            $pageBackupPath = "$backupPath\$pageDbName"
            $null = New-Item -Path $pageBackupPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $pageDbName -RecoveryModel Full
            $setupQuery = @"
CREATE TABLE dbo.Customers (Id int IDENTITY PRIMARY KEY, Name nvarchar(100) NOT NULL);
INSERT dbo.Customers (Name) SELECT TOP (1000) REPLICATE(N'x', 100) FROM sys.all_objects AS a CROSS JOIN sys.all_objects AS b;
"@
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Query $setupQuery
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Type Full -Path $pageBackupPath -FilePath "full.bak"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Query "INSERT dbo.Customers (Name) VALUES (N'after the full backup');"
            $firstLogBackup = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Type Log -Path $pageBackupPath -FilePath "first.trn"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Query "INSERT dbo.Customers (Name) VALUES (N'after the first log backup');"
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Type Log -Path $pageBackupPath -FilePath "second.trn"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Query "INSERT dbo.Customers (Name) VALUES (N'after the second log backup');"
            # A third log backup, so that two log backups follow the gap the test below makes: with only one, Test-DbaLsnChain
            # does not check the chain on Windows PowerShell 5.1.
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Type Log -Path $pageBackupPath -FilePath "third.trn"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Query "INSERT dbo.Customers (Name) VALUES (N'after the third log backup');"

            # Invoke-DbaDbCorruption is private. It gets a connected server, which keeps $TestConfig out of the module scope.
            $corruptionServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            InModuleScope dbatools -Parameters @{ Server = $corruptionServer; DatabaseName = $pageDbName } {
                $null = Invoke-DbaDbCorruption -SqlInstance $Server -Database $DatabaseName -Table "Customers" -Confirm:$false -EnableException
            }
            try {
                # The read fails on the bad checksum, which records the page in msdb.dbo.suspect_pages.
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Query "SELECT COUNT(*) FROM dbo.Customers"
            } catch {
                $null = 1
            }
            $suspectPage = Get-DbaSuspectPage -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName

            # A second database with backups of its own, built like the first one, so that its pages have the same numbers.
            $otherDbName = "dbatoolsci_pagerestore_other_$(Get-Random)"
            $otherBackupPath = "$backupPath\$otherDbName"
            $null = New-Item -Path $otherBackupPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $otherDbName -RecoveryModel Full
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $otherDbName -Query $setupQuery
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $otherDbName -Type Full -Path $otherBackupPath -FilePath "full.bak"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database msdb -Query "DELETE FROM dbo.suspect_pages WHERE database_id = DB_ID(N'$pageDbName')"
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName, $otherDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Has a suspect page to restore" {
            @($suspectPage) | Should -HaveCount 1
        }

        It "Stops before the tail-log backup when the backups cannot be verified" {
            # Without the first log backup the log chain has a gap, so the verification fails. The tail-log backup
            # WITH NORECOVERY, its restore and the recovery have to stay undone. -DatabaseName keeps the name of the
            # database right also where the piped history would bind to it, so only the stop is tested here.
            $filesBefore = @((Get-ChildItem -Path $pageBackupPath -File).Name)
            $historyWithGap = Get-DbaDbBackupHistory -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Last | Where-Object { $PSItem.Path -notcontains $firstLogBackup.BackupPath }
            $splatPageRestoreWithGap = @{
                SqlInstance           = $TestConfig.InstanceSingle
                DatabaseName          = $pageDbName
                PageRestore           = $suspectPage
                PageRestoreTailFolder = $pageBackupPath
                TrustDbBackupHistory  = $true
                WarningAction         = "SilentlyContinue"
            }
            $restoreResult = $historyWithGap | Restore-DbaDatabase @splatPageRestoreWithGap

            $restoreResult | Should -BeNullOrEmpty
            @($WarnVar | Where-Object { "$PSItem" -like "*$pageDbName unable to be restored*" }) | Should -HaveCount 1
            @(Get-ChildItem -Path $pageBackupPath -File | Where-Object Name -notin $filesBefore) | Should -BeNullOrEmpty
        }

        It "Refuses -OutputScriptOnly before it takes a tail-log backup" {
            # The tail-log backup WITH NORECOVERY and the recovery used to run for real, also in a dry run.
            $filesBefore = @((Get-ChildItem -Path $pageBackupPath -File).Name)
            $splatScriptOnly = @{
                SqlInstance           = $TestConfig.InstanceSingle
                PageRestore           = $suspectPage
                PageRestoreTailFolder = $pageBackupPath
                TrustDbBackupHistory  = $true
                OutputScriptOnly      = $true
                WarningAction         = "SilentlyContinue"
            }
            $scriptResult = Get-DbaDbBackupHistory -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Last | Restore-DbaDatabase @splatScriptOnly

            $scriptResult | Should -BeNullOrEmpty
            @($WarnVar | Where-Object { "$PSItem" -like "*cannot be scripted with -OutputScriptOnly*" }) | Should -HaveCount 1
            @(Get-ChildItem -Path $pageBackupPath -File | Where-Object Name -notin $filesBefore) | Should -BeNullOrEmpty
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName).Status | Should -Be "Normal"
        }

        It "Refuses the pages of another database before it takes a tail-log backup" {
            # The restore takes only the file and page numbers, so the backups of the other database used to replace its
            # pages of the same numbers.
            $filesBefore = @((Get-ChildItem -Path $otherBackupPath -File).Name)
            $splatForeignPages = @{
                SqlInstance           = $TestConfig.InstanceSingle
                PageRestore           = $suspectPage
                PageRestoreTailFolder = $otherBackupPath
                TrustDbBackupHistory  = $true
                WarningAction         = "SilentlyContinue"
            }
            $foreignResult = Get-DbaDbBackupHistory -SqlInstance $TestConfig.InstanceSingle -Database $otherDbName -Last | Restore-DbaDatabase @splatForeignPages

            $foreignResult | Should -BeNullOrEmpty
            @($WarnVar | Where-Object { "$PSItem" -like "*belong to $pageDbName, but the backups are of $otherDbName*" }) | Should -HaveCount 1
            @(Get-ChildItem -Path $otherBackupPath -File | Where-Object Name -notin $filesBefore) | Should -BeNullOrEmpty
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $otherDbName).Status | Should -Be "Normal"
        }

        It "Refuses the pages of a database of the same name on another instance before it takes a tail-log backup" {
            # The suspect pages of a database of the same name on a staging instance, piped with the backups of this one.
            # The database name matches, only the instance does not.
            $stagingPages = @($suspectPage | Select-Object -Property *)
            foreach ($stagingPage in $stagingPages) {
                $stagingPage.SqlInstance = "dbatoolsci-staging\STAGING"
            }
            $filesBefore = @((Get-ChildItem -Path $pageBackupPath -File).Name)
            $splatStagingPages = @{
                SqlInstance           = $TestConfig.InstanceSingle
                PageRestore           = $stagingPages
                PageRestoreTailFolder = $pageBackupPath
                TrustDbBackupHistory  = $true
                WarningAction         = "SilentlyContinue"
            }
            $stagingResult = Get-DbaDbBackupHistory -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Last | Restore-DbaDatabase @splatStagingPages

            $stagingResult | Should -BeNullOrEmpty
            @($WarnVar | Where-Object { "$PSItem" -like "*were listed on dbatoolsci-staging\STAGING, but the restore goes to*" }) | Should -HaveCount 1
            @(Get-ChildItem -Path $pageBackupPath -File | Where-Object Name -notin $filesBefore) | Should -BeNullOrEmpty
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName).Status | Should -Be "Normal"
        }

        It "Refuses the pages of a dropped database before it takes a tail-log backup" {
            # Get-DbaSuspectPage names no database for the pages of a dropped database: DB_NAME gives NULL, which comes as
            # DBNull. Such a page is not one of this database.
            $droppedPages = @($suspectPage | Select-Object -Property *)
            foreach ($droppedPage in $droppedPages) {
                $droppedPage.Database = [System.DBNull]::Value
            }
            $filesBefore = @((Get-ChildItem -Path $pageBackupPath -File).Name)
            $splatDroppedPages = @{
                SqlInstance           = $TestConfig.InstanceSingle
                PageRestore           = $droppedPages
                PageRestoreTailFolder = $pageBackupPath
                TrustDbBackupHistory  = $true
                WarningAction         = "SilentlyContinue"
            }
            $splatPageHistory = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $pageDbName
                Last        = $true
            }
            $droppedResult = Get-DbaDbBackupHistory @splatPageHistory | Restore-DbaDatabase @splatDroppedPages

            $droppedResult | Should -BeNullOrEmpty
            @($WarnVar | Where-Object { "$PSItem" -like "*The pages to restore belong to*, but the backups are of $pageDbName*" }) | Should -HaveCount 1
            @(Get-ChildItem -Path $pageBackupPath -File | Where-Object Name -notin $filesBefore) | Should -BeNullOrEmpty
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName).Status | Should -Be "Normal"
        }

        Context "Backup history that an earlier test verified, with a backup file gone since" {
            BeforeAll {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

                $verifiedHistory = Get-DbaDbBackupHistory -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Last | Test-DbaBackupInformation -SqlInstance $TestConfig.InstanceSingle -WithReplace
                $lastLogFile = "$pageBackupPath\third.trn"
                $movedLogFile = "$pageBackupPath\third.trn.moved"
                Rename-Item -Path $lastLogFile -NewName "third.trn.moved"
                # The instance can still see a file of the share for a few seconds after it is gone.
                $waitCount = 0
                while ((Test-DbaPath -SqlInstance $TestConfig.InstanceSingle -Path $lastLogFile) -and $waitCount -lt 30) {
                    Start-Sleep -Seconds 1
                    $waitCount++
                }

                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            AfterAll {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

                Rename-Item -Path $movedLogFile -NewName "third.trn"
                $waitCount = 0
                while (-not (Test-DbaPath -SqlInstance $TestConfig.InstanceSingle -Path $lastLogFile) -and $waitCount -lt 30) {
                    Start-Sleep -Seconds 1
                    $waitCount++
                }

                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            It "Has verified history whose last log backup the instance cannot read" {
                @($verifiedHistory | Where-Object IsVerified -eq $true) | Should -HaveCount @($verifiedHistory).Count
                Test-DbaPath -SqlInstance $TestConfig.InstanceSingle -Path $lastLogFile | Should -BeFalse
            }

            It "Stops before the tail-log backup, because the verification of this restore fails" {
                $filesBefore = @((Get-ChildItem -Path $pageBackupPath -File).Name)
                $splatStaleHistory = @{
                    SqlInstance           = $TestConfig.InstanceSingle
                    PageRestore           = $suspectPage
                    PageRestoreTailFolder = $pageBackupPath
                    TrustDbBackupHistory  = $true
                    WarningAction         = "SilentlyContinue"
                }
                $staleResult = $verifiedHistory | Restore-DbaDatabase @splatStaleHistory

                $staleResult | Should -BeNullOrEmpty
                @($WarnVar | Where-Object { "$PSItem" -like "*$pageDbName unable to be restored*" }) | Should -HaveCount 1
                @(Get-ChildItem -Path $pageBackupPath -File | Where-Object Name -notin $filesBefore) | Should -BeNullOrEmpty
                (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName).Status | Should -Be "Normal"
            }
        }

        Context "Backup history of a single full backup whose file is gone" {
            BeforeAll {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

                # A history of one backup: Windows PowerShell 5.1 has no Count of a single object.
                $fullOnlyHistory = Get-DbaDbBackupHistory -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -LastFull
                $fullFile = "$pageBackupPath\full.bak"
                $movedFullFile = "$pageBackupPath\full.bak.moved"
                Rename-Item -Path $fullFile -NewName "full.bak.moved"
                # The instance can still see a file of the share for a few seconds after it is gone.
                $waitCount = 0
                while ((Test-DbaPath -SqlInstance $TestConfig.InstanceSingle -Path $fullFile) -and $waitCount -lt 30) {
                    Start-Sleep -Seconds 1
                    $waitCount++
                }

                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            AfterAll {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

                Rename-Item -Path $movedFullFile -NewName "full.bak"
                $waitCount = 0
                while (-not (Test-DbaPath -SqlInstance $TestConfig.InstanceSingle -Path $fullFile) -and $waitCount -lt 30) {
                    Start-Sleep -Seconds 1
                    $waitCount++
                }

                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            It "Has the history of one backup whose file the instance cannot read" {
                @($fullOnlyHistory) | Should -HaveCount 1
                Test-DbaPath -SqlInstance $TestConfig.InstanceSingle -Path $fullFile | Should -BeFalse
            }

            It "Stops before the tail-log backup, because the verification of the one backup fails" {
                $filesBefore = @((Get-ChildItem -Path $pageBackupPath -File).Name)
                $splatFullOnly = @{
                    SqlInstance           = $TestConfig.InstanceSingle
                    PageRestore           = $suspectPage
                    PageRestoreTailFolder = $pageBackupPath
                    TrustDbBackupHistory  = $true
                    WarningAction         = "SilentlyContinue"
                }
                $fullOnlyResult = $fullOnlyHistory | Restore-DbaDatabase @splatFullOnly

                $fullOnlyResult | Should -BeNullOrEmpty
                @($WarnVar | Where-Object { "$PSItem" -like "*$pageDbName unable to be restored*" }) | Should -HaveCount 1
                @(Get-ChildItem -Path $pageBackupPath -File | Where-Object Name -notin $filesBefore) | Should -BeNullOrEmpty
                (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName).Status | Should -Be "Normal"
            }
        }

        It "Restores the pages from the backup history in the pipeline, as the example of the help does" {
            # Without -DatabaseName: the piped backup history binds to -DatabaseName as well.
            $splatPageRestore = @{
                SqlInstance           = $TestConfig.InstanceSingle
                PageRestore           = $suspectPage
                PageRestoreTailFolder = $pageBackupPath
                TrustDbBackupHistory  = $true
            }
            $null = Get-DbaDbBackupHistory -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Last | Restore-DbaDatabase @splatPageRestore

            $WarnVar | Should -BeNullOrEmpty
            (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Query "SELECT COUNT(*) AS RowsLeft FROM dbo.Customers").RowsLeft | Should -Be 1004
            @(Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $pageDbName -Query "DBCC CHECKDB WITH NO_INFOMSGS, TABLERESULTS") | Should -HaveCount 0
        }
    }

    Context "Page level restores from a backup folder passed as a parameter" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $folderDbName = "dbatoolsci_pagerestore_folder_$(Get-Random)"
            $folderBackupPath = "$backupPath\$folderDbName"
            $folderTailPath = "$backupPath\$folderDbName-tail"
            $null = New-Item -Path $folderBackupPath, $folderTailPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $folderDbName -RecoveryModel Full
            $folderSetupQuery = @"
CREATE TABLE dbo.Customers (Id int IDENTITY PRIMARY KEY, Name nvarchar(100) NOT NULL);
INSERT dbo.Customers (Name) SELECT TOP (1000) REPLICATE(N'x', 100) FROM sys.all_objects AS a CROSS JOIN sys.all_objects AS b;
"@
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $folderDbName -Query $folderSetupQuery
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $folderDbName -Type Full -Path $folderBackupPath -FilePath "full.bak"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $folderDbName -Query "INSERT dbo.Customers (Name) VALUES (N'after the full backup');"
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $folderDbName -Type Log -Path $folderBackupPath -FilePath "first.trn"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $folderDbName -Query "INSERT dbo.Customers (Name) VALUES (N'after the log backup');"

            # A database that the restore must not touch, with a log chain of its own. Without -DatabaseName the tail-log
            # backup WITH NORECOVERY used to be taken of every database that can take one.
            $bystanderDbName = "dbatoolsci_pagerestore_bystander_$(Get-Random)"
            $bystanderBackupPath = "$backupPath\$bystanderDbName"
            $null = New-Item -Path $bystanderBackupPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $bystanderDbName -RecoveryModel Full
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $bystanderDbName -Type Full -Path $bystanderBackupPath -FilePath "full.bak"

            # Invoke-DbaDbCorruption is private. It gets a connected server, which keeps $TestConfig out of the module scope.
            $folderCorruptionServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            InModuleScope dbatools -Parameters @{ Server = $folderCorruptionServer; DatabaseName = $folderDbName } {
                $null = Invoke-DbaDbCorruption -SqlInstance $Server -Database $DatabaseName -Table "Customers" -Confirm:$false -EnableException
            }
            try {
                # The read fails on the bad checksum, which records the page in msdb.dbo.suspect_pages.
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $folderDbName -Query "SELECT COUNT(*) FROM dbo.Customers"
            } catch {
                $null = 1
            }
            $folderSuspectPage = Get-DbaSuspectPage -SqlInstance $TestConfig.InstanceSingle -Database $folderDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database msdb -Query "DELETE FROM dbo.suspect_pages WHERE database_id = DB_ID(N'$folderDbName')"
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $folderDbName, $bystanderDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Has a suspect page to restore" {
            @($folderSuspectPage) | Should -HaveCount 1
        }

        It "Restores the pages of the database in the folder and leaves the other databases online" {
            $splatFolderRestore = @{
                SqlInstance           = $TestConfig.InstanceSingle
                Path                  = $folderBackupPath
                PageRestore           = $folderSuspectPage
                PageRestoreTailFolder = $folderTailPath
            }
            $null = Restore-DbaDatabase @splatFolderRestore

            $WarnVar | Should -BeNullOrEmpty
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $bystanderDbName).Status | Should -Be "Normal"
            @(Get-ChildItem -Path $folderTailPath -File | Where-Object Name -notlike "$folderDbName*") | Should -BeNullOrEmpty
            (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $folderDbName -Query "SELECT COUNT(*) AS RowsLeft FROM dbo.Customers").RowsLeft | Should -Be 1002
            @(Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $folderDbName -Query "DBCC CHECKDB WITH NO_INFOMSGS, TABLERESULTS") | Should -HaveCount 0
        }
    }


    Context "Testing Backup to Restore piping" {
        It "Should backup and restore cleanly" {
            Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem | Remove-DbaDatabase
            $null = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -DatabaseName PipeTest -DestinationFilePrefix PipeTest
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database PipeTest -BackupDirectory $backupPath -CopyOnly | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DatabaseName restored -ReplaceDbNameInFile
            $results.RestoreComplete | Should -Be $true
        }
    }


    Context "Check we restore striped database" {
        It "Should backup and restore cleanly" {
            Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeSystem | Remove-DbaDatabase
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\sql2008-backups\RestoreTimeStripe" -DatabaseName StripeTest -DestinationFilePrefix StripeTest
            ($results | Where-Object RestoreComplete -eq $true).count | Should -Be $results.count
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database StripeTest
        }
    }


    Context "Don't try to create/test folders with OutputScriptOnly (Issue 4046)" {
        It "Should not raise a warning" {
            $null = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\RestoreTimeClean2016\RestoreTimeClean.bak" -DestinationDataDirectory g:\DoesNtExist -OutputScriptOnly -WarningVariable warnvar
            ("" -eq $warnvar) | Should -Be $true
        }
    }


    Context "Checking that WITH KEEP_REPLICATION gets properly added" {
        BeforeAll {
            $databaseName = "reptestSO"
        }

        It "Should output a script with keep replication clause" {
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -DatabaseName $databaseName -OutputScriptOnly -KeepReplication
            $results -match "RESTORE DATABASE.*WITH.*KEEP_REPLICATION" | Should -Be $true
        }
    }


    Context "Test restoring a Backup encrypted with Certificate" {
        BeforeAll {
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name EncRestTest
            $securePass = ConvertTo-SecureString "estBackupDir\master\script:InstanceSingle).split('\')[1])\Full\master-Full.bak" -AsPlainText -Force
            $cert = New-DbaDbCertificate -SqlInstance $TestConfig.InstanceSingle -Database master -Name RestoreTestCert -Subject RestoreTestCert

            $encBackupResults = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database EncRestTest -EncryptionAlgorithm AES128 -EncryptionCertificate RestoreTestCert -FilePath "$backupPath\EncRestTest.bak"
        }

        AfterAll {
            $null = Remove-DbaDbCertificate -SqlInstance $TestConfig.InstanceSingle -Database master -Certificate RestoreTestCert
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database EncRestTest, certEncRestTest
        }

        It "Should encrypt the backup" {
            $encBackupResults.EncryptorType | Should -BeLike "CERTIFICATE*"  # 2025 returns: CERTIFICATE_OAEP_256
            $encBackupResults.KeyAlgorithm | Should -Be "aes_128"
        }

        It "Should have restored the backup" {
            $results = $encBackupResults | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -TrustDbBackupHistory -RestoredDatabaseNamePrefix cert -DestinationFilePrefix cert
            $results.RestoreComplete | Should -Be $true
        }
    }


    Context "Test restoring with StopMark, StopBefore, StopAfterDate and StopAtLsn" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The old static fixture in sql2008-backups\StopAt was broken from its first commit
            # (StopAt_22.trn never made it into the repo), so these tests were skipped for years.
            # The chain is generated here instead: two transactions carry the same mark name, with
            # a timestamp captured between them so StopAfterDate can select the second one. The
            # steps table records how far a restore came: 1 before the first mark, 2 inside it,
            # 3 after it, 4 inside the second mark, 5 after that.
            $stopMarkDbName = "dbatoolsci_stopmark_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $stopMarkDbName
            $splatStopMarkQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $stopMarkDbName
            }
            Invoke-DbaQuery @splatStopMarkQuery -Query "CREATE TABLE steps (step int NOT NULL)"
            # Change data capture on the database and the table, so the chain carries CDC metadata: a restore under
            # another name drops it unless KEEP_CDC reaches the statement that recovers.
            Invoke-DbaQuery @splatStopMarkQuery -Query "EXEC sys.sp_cdc_enable_db"
            Invoke-DbaQuery @splatStopMarkQuery -Query "EXEC sys.sp_cdc_enable_table @source_schema = N'dbo', @source_name = N'steps', @role_name = NULL, @supports_net_changes = 0"
            $stopMarkCopyName = "$($stopMarkDbName)_copy"
            $stopMarkBracketName = "$($stopMarkDbName)]copy"
            $splatStopMarkBackup = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $stopMarkDbName
                Path        = $backupPath
            }
            # STOPATMARK references the transaction NAME - the string after WITH MARK is only a
            # description - so the transactions themselves have to be named dbatoolstest.
            $firstMarkQuery = @"
BEGIN TRAN dbatoolstest WITH MARK 'first dbatools test mark';
INSERT INTO steps VALUES (2);
COMMIT TRAN dbatoolstest
"@
            $secondMarkQuery = @"
BEGIN TRAN dbatoolstest WITH MARK 'second dbatools test mark';
INSERT INTO steps VALUES (4);
COMMIT TRAN dbatoolstest
"@
            $stopMarkFull = Backup-DbaDatabase @splatStopMarkBackup -Type Full -FilePath "stopmark_full.bak"
            Invoke-DbaQuery @splatStopMarkQuery -Query "INSERT INTO steps VALUES (1)"
            Invoke-DbaQuery @splatStopMarkQuery -Query $firstMarkQuery
            Invoke-DbaQuery @splatStopMarkQuery -Query "INSERT INTO steps VALUES (3)"
            $stopMarkLog1 = Backup-DbaDatabase @splatStopMarkBackup -Type Log -FilePath "stopmark_log1.trn"
            # STOPATMARK ... AFTER selects the first mark after the given time, so the time has to
            # sit strictly between the commits of the two marked transactions.
            Start-Sleep -Seconds 2
            $betweenMarksTime = Get-Date
            Start-Sleep -Seconds 2
            Invoke-DbaQuery @splatStopMarkQuery -Query $secondMarkQuery
            Invoke-DbaQuery @splatStopMarkQuery -Query "INSERT INTO steps VALUES (5)"
            $stopMarkLog2 = Backup-DbaDatabase @splatStopMarkBackup -Type Log -FilePath "stopmark_log2.trn"
            $stopMarkBackupFiles = $stopMarkFull.BackupPath, $stopMarkLog1.BackupPath, $stopMarkLog2.BackupPath

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Disabling CDC first removes the capture and cleanup jobs that dropping the database would leave behind.
            foreach ($cdcDbName in $stopMarkDbName, $stopMarkCopyName, $stopMarkBracketName) {
                $cdcDb = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $cdcDbName
                if ($cdcDb) {
                    # The copy restored without KeepCDC came up without CDC, and sp_cdc_disable_db fails on such a database.
                    $cdcEnabled = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database master -Query "SELECT is_cdc_enabled FROM sys.databases WHERE name = N'$cdcDbName'" -As SingleValue
                    if ($cdcDb.Status -eq "Normal" -and $cdcEnabled) {
                        Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $cdcDbName -Query "EXEC sys.sp_cdc_disable_db"
                    }
                    $null = $cdcDb | Remove-DbaDatabase
                }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should have stopped at the first mark" {
            $splatRestore = @{
                SqlInstance  = $TestConfig.InstanceSingle
                Path         = $stopMarkBackupFiles
                DatabaseName = $stopMarkDbName
                WithReplace  = $true
                StopMark     = "dbatoolstest"
            }
            $results = @(Restore-DbaDatabase @splatRestore)
            # The mark sits in the first of two log files. The command used to apply the second one anyway, which
            # SQL Server refuses after a reached stop point, and left the database restoring behind a warning
            # (#10656). Now the second log is skipped, no warning is written, and the database is recovered by
            # the command itself, so no -Recover is needed here.
            $WarnVar | Should -BeNullOrEmpty
            $results.Count | Should -Be 2
            $results[-1].BackupFile | Should -BeLike "*stopmark_log1.trn"
            $results[-1].NoRecovery | Should -BeFalse
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $stopMarkDbName).Status | Should -Be "Normal"
            $maxStep = Invoke-DbaQuery @splatStopMarkQuery -Query "select max(step) as ms from steps" -As SingleValue
            # The marked transaction itself is included, everything after it is not.
            $maxStep | Should -Be 2
        }

        It "Should have stopped before the first mark" {
            $splatRestore = @{
                SqlInstance  = $TestConfig.InstanceSingle
                Path         = $stopMarkBackupFiles
                DatabaseName = $stopMarkDbName
                WithReplace  = $true
                StopMark     = "dbatoolstest"
                StopBefore   = $true
            }
            $results = @(Restore-DbaDatabase @splatRestore)
            $WarnVar | Should -BeNullOrEmpty
            $results.Count | Should -Be 2
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $stopMarkDbName).Status | Should -Be "Normal"
            $maxStep = Invoke-DbaQuery @splatStopMarkQuery -Query "select max(step) as ms from steps" -As SingleValue
            # The marked transaction itself is excluded this time.
            $maxStep | Should -Be 1
        }

        It "Does not throw under EnableException when the stop point is not in the last log file" {
            # This was the visible half of #10656: a successful stop-at-mark restore threw on the log after the mark.
            $splatRestore = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Path            = $stopMarkBackupFiles
                DatabaseName    = $stopMarkDbName
                WithReplace     = $true
                StopMark        = "dbatoolstest"
                EnableException = $true
            }
            { $script:stopMarkThrowResults = @(Restore-DbaDatabase @splatRestore) } | Should -Not -Throw
            $script:stopMarkThrowResults.Count | Should -Be 2
            $maxStep = Invoke-DbaQuery @splatStopMarkQuery -Query "select max(step) as ms from steps" -As SingleValue
            $maxStep | Should -Be 2
        }

        It "Carries KeepCDC and ErrorBrokerConversations into the recovery after an early stop mark" {
            # The recovery after a reached mark is a statement of its own, and it dropped the recovery-only options
            # the last backup would have carried: a restore under another name lost the CDC metadata and came up
            # with the broker disabled despite the switches.
            $splatRestore = @{
                SqlInstance              = $TestConfig.InstanceSingle
                Path                     = $stopMarkBackupFiles
                DatabaseName             = $stopMarkCopyName
                DestinationFilePrefix    = $stopMarkCopyName
                StopMark                 = "dbatoolstest"
                KeepCDC                  = $true
                ErrorBrokerConversations = $true
            }
            $results = @(Restore-DbaDatabase @splatRestore)
            $WarnVar | Should -BeNullOrEmpty
            $results.Count | Should -Be 2
            $copyState = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database master -Query "SELECT is_cdc_enabled, is_broker_enabled FROM sys.databases WHERE name = N'$stopMarkCopyName'"
            $copyState.is_cdc_enabled | Should -BeTrue
            $copyState.is_broker_enabled | Should -BeTrue
            $splatCopyQuery = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $stopMarkCopyName
            }
            Invoke-DbaQuery @splatCopyQuery -Query "SELECT COUNT(*) FROM cdc.change_tables" -As SingleValue | Should -Be 1
            $maxStep = Invoke-DbaQuery @splatCopyQuery -Query "select max(step) as ms from steps" -As SingleValue
            $maxStep | Should -Be 2
        }

        It "Recovers after an early stop mark when the database name contains a closing bracket" {
            # The recovery after a reached mark is a statement the command builds itself, not one scripted by SMO, and it
            # put the name between brackets as it was. A closing bracket in the name broke that statement, so the command
            # warned and left the database restoring, the very failure this fix is about.
            $splatRestore = @{
                SqlInstance           = $TestConfig.InstanceSingle
                Path                  = $stopMarkBackupFiles
                DatabaseName          = $stopMarkBracketName
                DestinationFilePrefix = $stopMarkBracketName
                StopMark              = "dbatoolstest"
            }
            $results = @(Restore-DbaDatabase @splatRestore)
            $WarnVar | Should -BeNullOrEmpty
            $results.Count | Should -Be 2
            $results[-1].NoRecovery | Should -BeFalse
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $stopMarkBracketName).Status | Should -Be "Normal"
            $maxStep = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $stopMarkBracketName -Query "select max(step) as ms from steps" -As SingleValue
            $maxStep | Should -Be 2
        }

        It "Leaves the database restoring after the stop point with NoRecovery and still skips the rest" {
            $splatRestore = @{
                SqlInstance  = $TestConfig.InstanceSingle
                Path         = $stopMarkBackupFiles
                DatabaseName = $stopMarkDbName
                WithReplace  = $true
                StopMark     = "dbatoolstest"
                NoRecovery   = $true
            }
            $results = @(Restore-DbaDatabase @splatRestore)
            $WarnVar | Should -BeNullOrEmpty
            $results.Count | Should -Be 2
            $results[-1].NoRecovery | Should -BeTrue
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $stopMarkDbName).Status | Should -Be "Restoring"
            # The caller asked for it, so the recovery is the caller's, as before.
            $null = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DatabaseName $stopMarkDbName -Recover
            $maxStep = Invoke-DbaQuery @splatStopMarkQuery -Query "select max(step) as ms from steps" -As SingleValue
            $maxStep | Should -Be 2
        }

        It "Should have stopped at the second mark with StopAfterDate" {
            $splatRestore = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Path          = $stopMarkBackupFiles
                DatabaseName  = $stopMarkDbName
                WithReplace   = $true
                StopMark      = "dbatoolstest"
                StopAfterDate = $betweenMarksTime
                WarningAction = "SilentlyContinue"
            }
            $null = Restore-DbaDatabase @splatRestore
            # No -Recover here: the second mark sits in the last log file, so the restore stops at the
            # mark and recovers the database in the same statement.
            $maxStep = Invoke-DbaQuery @splatStopMarkQuery -Query "select max(step) as ms from steps" -As SingleValue
            # The first mark before the timestamp is skipped, the second marked transaction is included.
            $maxStep | Should -Be 4
        }

        It "Should have stoped at lsn" {
            $dbName = "TestStopAtLsn_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbName
            $fullBackup = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName -Path $backupPath
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $dbName -Query "CREATE TABLE Test (id int IDENTITY)"
            1..5 | ForEach-Object -Process { Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $dbName -Query "INSERT INTO Test DEFAULT VALUES" }
            $lsn = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $dbName -Query "SELECT MAX([Current LSN]) FROM sys.fn_dblog(NULL, NULL)" -As SingleValue
            1..5 | ForEach-Object -Process { Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $dbName -Query "INSERT INTO Test DEFAULT VALUES" }
            $logBackup = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName -Path $backupPath -Type Log
            $null = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path $fullBackup.Path, $logBackup.Path -DatabaseName $dbName -StopAtLsn "0x$lsn" -WithReplace
            $id = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $dbName -Query "SELECT MAX(id) FROM Test" -As SingleValue
            $id | Should -Be 5
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName
        }
    }


    Context "A gap in the log chain after the full backup" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $gapSourceName = "dbatoolsci_lsngap_$(Get-Random)"
            $gapTargetName = "$($gapSourceName)_copy"
            $gapBackupPath = "$backupPath\$gapSourceName"
            $null = New-Item -Path $gapBackupPath -ItemType Directory
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $gapSourceName -RecoveryModel Full
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $gapSourceName -Query "CREATE TABLE dbo.Rows (Id int IDENTITY PRIMARY KEY);"
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $gapSourceName -Type Full -Path $gapBackupPath -FilePath "full.bak"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $gapSourceName -Query "INSERT dbo.Rows DEFAULT VALUES;"
            $gapFirstLog = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $gapSourceName -Type Log -Path $gapBackupPath -FilePath "first.trn"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $gapSourceName -Query "INSERT dbo.Rows DEFAULT VALUES;"
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $gapSourceName -Type Log -Path $gapBackupPath -FilePath "second.trn"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $gapSourceName, $gapTargetName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Refuses a full backup and the only log backup after a gap, and creates no database" {
            # The LSN check has to look at the chain also when a single log backup follows the full backup, on Windows
            # PowerShell 5.1 as well. Otherwise the full backup is restored, the log backup fails and the database is left restoring.
            # Piped backup history, because Restore-DbaDatabase turns it into PSCustomObjects, which have no Count on 5.1;
            # the BackupHistory objects of -Path have one.
            $historyWithGap = Get-DbaDbBackupHistory -SqlInstance $TestConfig.InstanceSingle -Database $gapSourceName -Last | Where-Object { $PSItem.Path -notcontains $gapFirstLog.BackupPath }
            $splatRestoreWithGap = @{
                SqlInstance          = $TestConfig.InstanceSingle
                DatabaseName         = $gapTargetName
                ReplaceDbNameInFile  = $true
                TrustDbBackupHistory = $true
                WarningAction        = "SilentlyContinue"
            }
            $restoreResult = $historyWithGap | Restore-DbaDatabase @splatRestoreWithGap

            $restoreResult | Should -BeNullOrEmpty
            @($WarnVar | Where-Object { "$PSItem" -like "*Break in LSN Chain*" }) | Should -HaveCount 1
            Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $gapTargetName | Should -BeNullOrEmpty
        }
    }

    Context "Warn if OutputScriptOnly and VerifyOnly specified together #6987" {
        It "Should return a warning" {
            $restoreOutput = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name StopAt2 -Path "$($TestConfig.appveyorlabrepo)\sql2008-backups\StopAt" -OutputScriptOnly -VerifyOnly -WarningAction SilentlyContinue
            $WarnVar | Should -BeLike "*The switches OutputScriptOnly and VerifyOnly cannot both be specified at the same time, stopping"
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database StopAt2
        }
    }


    Context -Skip:(-not $env:azurepasswd) "Restores From Azure using SAS" {
        BeforeAll {
            $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            if (Get-DbaCredential -SqlInstance $TestConfig.InstanceSingle -Name "[$TestConfig.azureblob]" ) {
                $sql = "DROP CREDENTIAL [$TestConfig.azureblob]"
                $server.Query($sql)
            }
            $sql = "CREATE CREDENTIAL [$TestConfig.azureblob] WITH IDENTITY = N'SHARED ACCESS SIGNATURE', SECRET = N'$env:azurepasswd'"
            $server.Query($sql)
            $server.Query("CREATE DATABASE dbatoolsci_azure")
        }

        AfterAll {
            $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            $server.Query("DROP CREDENTIAL [$TestConfig.azureblob]")
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database "dbatoolsci_azure" | Remove-DbaDatabase
        }

        It "Should restore cleanly" {
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -WithReplace -DatabaseName dbatoolsci_azure -Path $TestConfig.azureblob/dbatoolsci_azure.bak
            $results.BackupFile | Should -Be "$TestConfig.azureblob/dbatoolsci_azure.bak"
            $results.RestoreComplete | Should -Be $true
        }
    }


    Context -Skip:(-not $env:azurepasswd -or $env:appveyor) "Restores Striped backup From Azure using SAS" {
        BeforeAll {
            $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            if (Get-DbaCredential -SqlInstance $TestConfig.InstanceSingle -name "[$TestConfig.azureblob]" ) {
                $sql = "DROP CREDENTIAL [$TestConfig.azureblob]"
                $server.Query($sql)
            }
            $sql = "CREATE CREDENTIAL [$TestConfig.azureblob] WITH IDENTITY = N'SHARED ACCESS SIGNATURE', SECRET = N'$env:azurepasswd'"
            $server.Query($sql)
            $server.Query("CREATE DATABASE dbatoolsci_azure")
        }

        AfterAll {
            $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            $server.Query("DROP CREDENTIAL [$TestConfig.azureblob]")
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database "dbatoolsci_azure" | Remove-DbaDatabase
        }

        It "Should restore cleanly" {
            $results = @("$TestConfig.azureblob/az-1.bak", "$TestConfig.azureblob/az-2.bak", "$TestConfig.azureblob/az-3.bak") | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -DatabaseName azstripetest  -WithReplace -ReplaceDbNameInFile
            $results.RestoreComplete | Should -Be $true
        }
    }


    Context -Skip:(-not $env:azurelegacypasswd) "Restores from Azure using Access Key" {
        BeforeAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database "dbatoolsci_azure" | Remove-DbaDatabase
            $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            if (Get-DbaCredential -SqlInstance $TestConfig.InstanceSingle -name dbatools_ci) {
                $sql = "DROP CREDENTIAL dbatools_ci"
                $server.Query($sql)
            }
            $sql = "CREATE CREDENTIAL [dbatools_ci] WITH IDENTITY = N'$TestConfig.azureblobaccount', SECRET = N'$env:azurelegacypasswd'"
            $server.Query($sql)
            $server.Query("CREATE DATABASE dbatoolsci_azure")
        }

        AfterAll {
            $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            $server.Query("DROP CREDENTIAL dbatools_ci")
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database "dbatoolsci_azure" | Remove-DbaDatabase
        }

        It "supports legacy credential setups" -Skip {
            $results = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -WithReplace -DatabaseName dbatoolsci_azure -Path https://dbatools.blob.core.windows.net/legacy/dbatoolsci_azure.bak -AzureCredential dbatools_ci
            $results.BackupFile | Should -Be "https://dbatools.blob.core.windows.net/legacy/dbatoolsci_azure.bak"
            $results.Script -match "CREDENTIAL" | Should -Be $true
            $results.RestoreComplete | Should -Be $true
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # Databases whose names differ only in case exist on a case sensitive instance only. No CI environment has such an
        # instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Copy-DbaLogin, and these
        # tests skip themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    Context "Page level restores of databases whose names differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperDb = "dbatoolsci_CasePage_$csRandom"
            $csLowerDb = $csUpperDb.ToLowerInvariant()
            $csBackupPath = "$($TestConfig.Temp)\$CommandName-cs-$csRandom"
            $null = New-Item -Path $csBackupPath -ItemType Directory

            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive")

            # The file names follow the database name, and the file system ignores case. So the second database gets a name
            # of its own first and is then renamed.
            foreach ($csNewDb in $csUpperDb, "$($csLowerDb)_tmp") {
                $splatCsDatabase = @{
                    SqlInstance   = $csServer
                    Name          = $csNewDb
                    RecoveryModel = "Full"
                }
                $null = New-DbaDatabase @splatCsDatabase
            }
            $null = $csServer.Query("ALTER DATABASE [$($csLowerDb)_tmp] MODIFY NAME = [$csLowerDb]")
            # A new connection, because the databases that $csServer has loaded do not know the rename.
            foreach ($csBackupDb in $csUpperDb, $csLowerDb) {
                $splatCsFullBackup = @{
                    SqlInstance = $csInstance
                    Database    = $csBackupDb
                    Type        = "Full"
                    Path        = $csBackupPath
                    FilePath    = "$csBackupDb.bak"
                }
                $null = Backup-DbaDatabase @splatCsFullBackup
            }

            # One suspect page for each of the two databases, as SQL Server writes them for a page with a bad checksum.
            $csInsert = "INSERT msdb.dbo.suspect_pages (database_id, file_id, page_id, event_type, error_count, last_update_date) VALUES (DB_ID(N'$csUpperDb'), 1, 100, 2, 1, GETDATE()), (DB_ID(N'$csLowerDb'), 1, 200, 2, 1, GETDATE())"
            $null = $csServer.Query($csInsert)
            $csUpperPages = Get-DbaSuspectPage -SqlInstance $csInstance -Database $csUpperDb
            $csLowerPages = Get-DbaSuspectPage -SqlInstance $csInstance -Database $csLowerDb

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $csServer.Query("DELETE msdb.dbo.suspect_pages WHERE database_id IN (DB_ID(N'$csUpperDb'), DB_ID(N'$csLowerDb'))")
            foreach ($csDb in $csUpperDb, $csLowerDb, "$($csLowerDb)_tmp") {
                $null = $csServer.Query("IF DB_ID(N'$csDb') IS NOT NULL DROP DATABASE [$csDb]")
            }
            $splatRemoveCsBackups = @{
                Path        = $csBackupPath
                Recurse     = $true
                ErrorAction = "SilentlyContinue"
            }
            Remove-Item @splatRemoveCsBackups

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Runs on an instance that compares names with case" {
            # On any other instance the tests below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
            @($csUpperPages).Count | Should -Be 1
            @($csLowerPages).Count | Should -Be 1
        }

        It "Refuses the pages of the other database before it takes a tail-log backup" {
            # The tail-log backup WITH NORECOVERY took both databases, and the pages of the other one were restored in this one.
            $filesBefore = @((Get-ChildItem -Path $csBackupPath -File).Name)
            $splatForeignCasePages = @{
                SqlInstance           = $csInstance
                PageRestore           = $csLowerPages
                PageRestoreTailFolder = $csBackupPath
                TrustDbBackupHistory  = $true
                WarningAction         = "SilentlyContinue"
            }
            $splatUpperHistory = @{
                SqlInstance = $csInstance
                Database    = $csUpperDb
                Last        = $true
            }
            $result = Get-DbaDbBackupHistory @splatUpperHistory | Restore-DbaDatabase @splatForeignCasePages

            $result | Should -BeNullOrEmpty
            @($WarnVar | Where-Object { "$PSItem" -clike "*belong to $csLowerDb, but the backups are of $csUpperDb*" }) | Should -HaveCount 1
            @(Get-ChildItem -Path $csBackupPath -File | Where-Object Name -notin $filesBefore) | Should -BeNullOrEmpty
            @($csServer.Query("SELECT name FROM sys.databases WHERE state_desc = N'ONLINE'").name) -ccontains $csUpperDb | Should -BeTrue
            @($csServer.Query("SELECT name FROM sys.databases WHERE state_desc = N'ONLINE'").name) -ccontains $csLowerDb | Should -BeTrue
        }

        It "Refuses the backups of both databases before it takes a tail-log backup" {
            $filesBefore = @((Get-ChildItem -Path $csBackupPath -File).Name)
            $splatBothCaseDatabases = @{
                SqlInstance           = $csInstance
                PageRestore           = $csUpperPages
                PageRestoreTailFolder = $csBackupPath
                TrustDbBackupHistory  = $true
                WarningAction         = "SilentlyContinue"
            }
            # Select-DbaBackupInformation takes the two for one database, so the backups are checked as they were passed in.
            $splatBothHistories = @{
                SqlInstance = $csInstance
                Database    = $csUpperDb, $csLowerDb
                Last        = $true
            }
            $result = Get-DbaDbBackupHistory @splatBothHistories | Restore-DbaDatabase @splatBothCaseDatabases

            $result | Should -BeNullOrEmpty
            @($WarnVar | Where-Object { "$PSItem" -like "*Must only 1 database passed in for Page Restore*" }) | Should -HaveCount 1
            @(Get-ChildItem -Path $csBackupPath -File | Where-Object Name -notin $filesBefore) | Should -BeNullOrEmpty
            @($csServer.Query("SELECT name FROM sys.databases WHERE state_desc = N'ONLINE'").name) -ccontains $csUpperDb | Should -BeTrue
            @($csServer.Query("SELECT name FROM sys.databases WHERE state_desc = N'ONLINE'").name) -ccontains $csLowerDb | Should -BeTrue
        }
    }
}
