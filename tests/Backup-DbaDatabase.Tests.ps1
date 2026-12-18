#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Backup-DbaDatabase",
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
                "Database",
                "ExcludeDatabase",
                "Path",
                "FilePath",
                "ReplaceInName",
                "NoAppendDbNameInPath",
                "CopyOnly",
                "Type",
                "InputObject",
                "CreateFolder",
                "FileCount",
                "CompressBackup",
                "Checksum",
                "Verify",
                "MaxTransferSize",
                "BlockSize",
                "BufferCount",
                "StorageBaseUrl",
                "StorageCredential",
                "StorageRegion",
                "NoRecovery",
                "BuildPath",
                "WithFormat",
                "Initialize",
                "SkipTapeHeader",
                "TimeStampFormat",
                "IgnoreFileChecks",
                "OutputScriptOnly",
                "EnableException",
                "EncryptionAlgorithm",
                "EncryptionCertificate",
                "IncrementPrefix",
                "Description"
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
        $DestBackupDir = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
        $null = New-Item -Type Container -Path $DestBackupDir

        # Write all files to the same backup destination if not otherwise specified
        $PSDefaultParameterValues['Backup-DbaDatabase:Path'] = $DestBackupDir

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
        $PSDefaultParameterValues.Remove('Backup-DbaDatabase:Path')

        # Remove the backup directory.
        Remove-Item -Path $DestBackupDir -Force -Recurse -ErrorAction SilentlyContinue

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Properly backups all databases" {
        BeforeAll {
            # This backs up every database of the instance, so it also takes a full backup of model.
            # As model is in the full recovery model, that backup starts its log chain, and because no
            # log backup ever follows, the log can never be reused and grows a little on every run of
            # this file. That growth is in the file size, so a restart does not undo it, and once the
            # log passes 32 MB it breaks New-DbaDatabase.Tests.ps1, which asserts the exact log size
            # of a new database on the same instance. So we record the state here and restore it below.
            $queryModelStateBefore = @"
SELECT d.recovery_model_desc AS RecoveryModel, f.size * 8 AS LogSizeKb
FROM sys.databases AS d
JOIN sys.master_files AS f ON f.database_id = d.database_id AND f.type = 1
WHERE d.name = N'model'
"@
            $modelStateBefore = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Database master -Query $queryModelStateBefore

            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Break the log chain that the full backup of model started and give the log its original
            # size back. Switching to the simple recovery model is what makes the log reusable again -
            # without it the shrink cannot release anything, because the log still waits for a log
            # backup, and the file even grows instead.
            if ($modelStateBefore.RecoveryModel -ne "SIMPLE") {
                $modelLogSizeMb = [Math]::Max(1, [Math]::Floor($modelStateBefore.LogSizeKb / 1024))

                $queryBreakLogChain = @"
ALTER DATABASE model SET RECOVERY SIMPLE WITH NO_WAIT;
"@
                # DBCC SHRINKFILE resolves the logical file name in the current database, so this has to run in model.
                $queryShrinkModelLog = @"
CHECKPOINT;
DBCC SHRINKFILE (N'modellog', $modelLogSizeMb) WITH NO_INFOMSGS;
"@
                $queryRestoreRecoveryModel = @"
ALTER DATABASE model SET RECOVERY $($modelStateBefore.RecoveryModel) WITH NO_WAIT;
"@

                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Database master -Query $queryBreakLogChain
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Database model -Query $queryShrinkModelLog
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Database master -Query $queryRestoreRecoveryModel
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should return a database name, specifically master" {
            $results.DatabaseName | Should -Contain "master"
        }

        It "Should return successful restore for all databases" {
            $results | ForEach-Object { $PSItem.BackupComplete | Should -BeTrue }
        }
    }

    Context "Should not backup if database and exclude match" {
        It "Should not return object" {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -Exclude master -WarningAction SilentlyContinue
            $results | Should -BeNullOrEmpty
        }
    }

    Context "No database found to backup should raise warning and null output" {
        BeforeAll {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database AliceDoesntDBHereAnyMore -WarningAction SilentlyContinue
        }

        It "Should not return object" {
            $results | Should -BeNullOrEmpty
        }

        It "Should return a warning" {
            $WarnVar | Should -BeLike "*No databases match the request for backups*"
        }
    }

    Context "Database should backup 1 database" {
        BeforeAll {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master
        }

        It "Database backup object count Should Be 1" {
            $results | Should -HaveCount 1
            $results.BackupComplete | Should -BeTrue
        }

        It "Database ID should be returned" {
            $results.DatabaseID | Should -Be 1
        }
    }

    Context "Database should backup 2 databases" {
        It "Database backup object count Should Be 2" {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master, msdb
            $results | Should -HaveCount 2
            $results.BackupComplete | Should -Be @($true, $true)
        }
    }

    Context "Completes every progress bar it started" {
        BeforeAll {
            # The command runs in a runspace of its own, created by the PowerShell API without a host. There
            # Write-Progress puts every record into Streams.Progress, so a bar that was never completed shows
            # as an Id with records but without a completed one.
            $progressScript = @"
param(`$ModulePath, `$Splat)
Import-Module -Name `$ModulePath -ErrorAction Stop
Backup-DbaDatabase @Splat
"@
            # The runspace imports the manifest, not the psm1 that Get-Module reports as the path of the module.
            # The psm1 adds the type data with the Query method of the server only when the import line itself
            # names a .psm1 file, which a path in a variable does not, so the backup would fail at its first query.
            $progressManifest = Join-Path -Path (Get-Module -Name $ModuleName | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $progressRunspace = [runspacefactory]::CreateRunspace()
            $progressRunspace.Open()

            function Get-BackupProgressRecord ([hashtable]$Splat) {
                if ($TestConfig.SqlCred) {
                    $Splat.SqlCredential = $TestConfig.SqlCred
                }
                $progressShell = [powershell]::Create()
                try {
                    $progressShell.Runspace = $progressRunspace
                    $null = $progressShell.AddScript($progressScript).AddArgument($progressManifest).AddArgument($Splat)
                    $progressOutput = @($progressShell.Invoke())
                    [PSCustomObject]@{
                        Records  = @($progressShell.Streams.Progress)
                        Errors   = @($progressShell.Streams.Error)
                        Warnings = @($progressShell.Streams.Warning)
                        Output   = $progressOutput
                    }
                } finally {
                    $progressShell.Dispose()
                }
            }

            function Get-OpenProgressId ([object[]]$Records) {
                # An Id can be reused after completion, so only its final record determines whether it is closed.
                $lastProgressRecordById = @{}
                foreach ($progressRecord in $Records) {
                    $lastProgressRecordById[$progressRecord.ActivityId] = $progressRecord
                }
                $lastProgressRecordById.Values | Where-Object RecordType -ne "Completed" | Select-Object -ExpandProperty ActivityId
            }
        }

        AfterAll {
            $progressRunspace.Dispose()
        }

        It "Completes the bars with -WhatIf" {
            $splatWhatIf = @{
                SqlInstance     = $TestConfig.InstanceCopy1
                Database        = "master", "msdb"
                Path            = $DestBackupDir
                WhatIf          = $true
                EnableException = $true
            }
            $whatIfResult = Get-BackupProgressRecord -Splat $splatWhatIf
            $whatIfResult.Errors | Should -BeNullOrEmpty
            $whatIfResult.Warnings | Should -BeNullOrEmpty
            $whatIfResult.Output | Should -BeNullOrEmpty
            $whatIfResult.Records | Should -Not -BeNullOrEmpty
            foreach ($progressDatabase in $splatWhatIf.Database) {
                $whatIfResult.Records | Where-Object {
                    $PSItem.RecordType -eq "Processing" -and $PSItem.Activity -like "Backing up database $progressDatabase to *"
                } | Should -Not -BeNullOrEmpty
            }
            Get-OpenProgressId -Records $whatIfResult.Records | Should -BeNullOrEmpty
        }

        It "Completes the bars of a backup" {
            $splatBackup = @{
                SqlInstance     = $TestConfig.InstanceCopy1
                Database        = "master"
                Path            = $DestBackupDir
                EnableException = $true
            }
            $backupResult = Get-BackupProgressRecord -Splat $splatBackup
            $backupResult.Errors | Should -BeNullOrEmpty
            $backupResult.Warnings | Should -BeNullOrEmpty
            $backupResult.Output | Should -HaveCount 1
            $backupResult.Output[0].DatabaseName | Should -Be "master"
            $backupResult.Output[0].BackupComplete | Should -BeTrue
            $backupResult.Records | Where-Object RecordType -eq "Processing" | Should -Not -BeNullOrEmpty
            Get-OpenProgressId -Records $backupResult.Records | Should -BeNullOrEmpty
        }
    }

    Context "Should take path and filename" {
        BeforeAll {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -BackupFileName "PesterTest.bak"
        }

        It "Should report it has backed up to the path with the correct name" {
            $results.FullName | Should -BeLike "$DestBackupDir*PesterTest.bak"
        }

        It "Should have backed up to the path with the correct name" {
            Test-Path "$DestBackupDir\PesterTest.bak" | Should -BeTrue
        }
    }

    Context "Database parameter works when using pipes (fixes #5044)" {
        BeforeAll {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 | Backup-DbaDatabase -Database master -BackupFileName PesterTest.bak -WarningAction SilentlyContinue
        }

        It "Should report it has backed up to the path with the correct name" {
            $results.FullName | Should -BeLike "$DestBackupDir*PesterTest.bak"
        }

        It "Should have backed up to the path with the correct name" {
            Test-Path "$DestBackupDir\PesterTest.bak" | Should -BeTrue
        }
    }

    Context "ExcludeDatabase parameter works when using pipes (fixes #5044)" {
        It "Should report it has backed up to the path with the correct name" {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 | Backup-DbaDatabase -ExcludeDatabase master, tempdb, msdb, model -WarningAction SilentlyContinue
            $results.DatabaseName | Should -Not -Contain master
            $results.DatabaseName | Should -Not -Contain tempdb
            $results.DatabaseName | Should -Not -Contain msdb
            $results.DatabaseName | Should -Not -Contain model
        }
    }

    Context "Handling backup paths that don't exist (1)" {
        BeforeAll {
            $MissingPath = "$DestBackupDir\Missing1\Awol2"
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -Path $MissingPath -WarningAction SilentlyContinue
        }

        It "Should not return object" {
            $results | Should -BeNullOrEmpty
        }

        It "Should warn and fail if path doesn't exist and BuildPath not set" {
            $WarnVar | Should -BeLike "*$MissingPath*"
        }
    }

    Context "Handling backup paths that don't exist (2)" {
        # $MissingPathTrailing has a trailing slash but we normalize the path before doing the actual backup
        It "Should have backed up to $MissingPath" {
            $MissingPathTrailing = "$DestBackupDir\Missing1\Awol2\"
            $MissingPath = "$DestBackupDir\Missing1\Awol2"
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -Path $MissingPathTrailing -BuildPath -WarningAction SilentlyContinue
            $results.BackupFolder | Should -Be "$MissingPath"
            #$results.Path | Should -Not -BeLike "*\\*"
        }
    }

    Context "CreateFolder switch should append the databasename to the backup path" {
        It "Should have appended master to the backup path" {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -CreateFolder
            $results.BackupFolder | Should -Be "$DestBackupDir\master"
        }
    }

    Context "CreateFolder switch should append the databasename to the backup path even when striping" {
        It "Should have appended master to all backup paths" {
            $backupPaths = "$DestBackupDir\stripewithdb1", "$DestBackupDir\stripewithdb2"
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -Path $backupPaths -CreateFolder
            foreach ($path in $results.BackupFolder) {
                ($results.BackupFolder | Sort-Object) | Should -Be ($backupPaths | Sort-Object | ForEach-Object { [IO.Path]::Combine($PSItem, "master") })
            }
        }
    }

    Context "A fully qualified path should override a backupfolder" {
        BeforeAll {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -Path $TestConfig.Temp -BackupFileName "$DestBackupDir\PesterTest2.bak"
        }

        It "Should report backed up to $DestBackupDir" {
            $results.FullName | Should -BeLike "$DestBackupDir\PesterTest2.bak"
            $results.BackupFolder | Should -Not -Be $TestConfig.Temp
        }

        It "Should have backuped up to $DestBackupDir\PesterTest2.bak" {
            Test-Path "$DestBackupDir\PesterTest2.bak" | Should -BeTrue
        }
    }

    Context "FilePath that names a directory, for a login that is not sysadmin (#10835)" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # -FilePath is only taken for a directory when -Path is not bound, so the default of this file has to go here
            $PSDefaultParameterValues.Remove("Backup-DbaDatabase:Path")

            $filePathDbName = "dbatoolsci_backupfilepath_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Name $filePathDbName

            # A login that is only db_backupoperator of the database
            $loginName = "dbatoolsci_backupfilepath_$(Get-Random)"
            $loginPassword = ConvertTo-SecureString -String "dbatools.IO$(Get-Random)" -AsPlainText -Force
            $null = New-DbaLogin -SqlInstance $TestConfig.InstanceCopy1 -Login $loginName -SecurePassword $loginPassword
            $null = New-DbaDbUser -SqlInstance $TestConfig.InstanceCopy1 -Database $filePathDbName -Login $loginName
            $null = Add-DbaDbRoleMember -SqlInstance $TestConfig.InstanceCopy1 -Database $filePathDbName -Role db_backupoperator -Member $loginName
            $loginCredential = New-Object System.Management.Automation.PSCredential($loginName, $loginPassword)

            $filePathDirectory = "$DestBackupDir\filepathdirectory"
            $null = New-Item -Path $filePathDirectory -ItemType Directory

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database $filePathDbName -ErrorAction SilentlyContinue
            # Force, because the backup leaves the session of the login in the connection pool
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceCopy1 -Login $loginName -Force -ErrorAction SilentlyContinue
            $PSDefaultParameterValues["Backup-DbaDatabase:Path"] = $DestBackupDir

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should back up into the directory" {
            # xp_fileexist answered "no directory" for this login, so the directory was taken for the name of the backup file
            $splatFilePathDirectory = @{
                SqlInstance   = $TestConfig.InstanceCopy1
                SqlCredential = $loginCredential
                Database      = $filePathDbName
                FilePath      = $filePathDirectory
            }
            $results = Backup-DbaDatabase @splatFilePathDirectory
            $results.BackupComplete | Should -BeTrue
            $results.BackupFolder | Should -Be $filePathDirectory
            Test-Path -Path $results.FullName | Should -BeTrue
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Should back up into the directory when the database is piped in" {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -SqlCredential $loginCredential -Database $filePathDbName | Backup-DbaDatabase -FilePath $filePathDirectory
            $results.BackupComplete | Should -BeTrue
            $results.BackupFolder | Should -Be $filePathDirectory
        }
    }

    Context "Should stripe if multiple backupfolders specified (1)" {
        BeforeAll {
            $backupPaths = "$DestBackupDir\stripe1", "$DestBackupDir\stripe2", "$DestBackupDir\stripe3"
            $null = New-Item -Path $backupPaths -ItemType Directory
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -Path $backupPaths
        }

        It "Should have created 3 backups" {
            $results.BackupFilesCount | Should -Be 3
        }

        It "Should have written to all 3 folders" {
            $backupPaths | ForEach-Object {
                $PSItem | Should -BeIn ($results.BackupFolder)
            }
        }

        It "Should have written files with extensions" {
            foreach ($path in $results.BackupFile) {
                [IO.Path]::GetExtension($path) | Should -Be ".bak"
            }
        }
    }

    Context "Should stripe if multiple backupfolders specified (2)" {
        # Assure that striping logic favours -Path and not -Filecount
        It "Should have created 3 backups, even when FileCount is different" {
            $backupPaths = "$DestBackupDir\stripe1", "$DestBackupDir\stripe2", "$DestBackupDir\stripe3"
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -Path $backupPaths -FileCount 2
            $results.BackupFilesCount | Should -Be 3
        }
    }

    Context "Should stripe on filecount > 1" {
        BeforeAll {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -FileCount 3
        }

        It "Should have created 3 backups" {
            $results.BackupFilesCount | Should -Be 3
        }

        It "Should have 1 period in file extension" {
            foreach ($path in $results.BackupFile) {
                [IO.Path]::GetExtension($path) | Should -Not -BeLike "*..*"
            }
        }
    }

    Context "Should prefix the filenames when IncrementPrefix set" {
        BeforeAll {
            $fileCount = 3
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -FileCount $fileCount -IncrementPrefix
        }

        It "Should have created 3 backups" {
            $results.BackupFilesCount | Should -Be 3
        }

        It "Should prefix them correctly" {
            for ($i = 1; $i -le $fileCount; $i++) {
                $results.BackupFile[$i - 1] | Should -BeLike "$i-*"
            }
        }
    }

    Context "Should Backup to default path if none specified" {
        BeforeAll {
            $PSDefaultParameterValues.Remove("Backup-DbaDatabase:Path")
            $defaultBackupPath = (Get-DbaDefaultPath -SqlInstance $TestConfig.InstanceCopy1).Backup
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -BackupFileName "PesterTest.bak"
            $targetPath = $results.FullName
            if (-not ([DbaInstanceParameter]($TestConfig.InstanceCopy1)).IsLocalHost -and $defaultBackupPath.Substring(1, 1) -eq ':') {
                $targetPath = $targetPath -replace '^(.):(.*)$', "\\$(([DbaInstanceParameter]($TestConfig.InstanceCopy1)).ComputerName)\`$1`$$`$2"
            }
        }

        AfterAll {
            Get-ChildItem -Path $targetPath | Remove-Item -ErrorAction SilentlyContinue
            $PSDefaultParameterValues["Backup-DbaDatabase:Path"] = $DestBackupDir
        }

        It "Should report it has backed up to the path with the corrrect name" {
            $results.FullName | Should -BeLike "$defaultBackupPath*PesterTest.bak"
        }

        It "Should have backed up to the path with the corrrect name" {
            Test-Path $targetPath | Should -BeTrue
        }
    }

    Context "Test backup verification" {
        BeforeAll {
            # "-RecoveryModel Full" only needed on very old versions
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Name backuptest -RecoveryModel Full
        }

        AfterAll {
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database backuptest
        }

        It "Should perform a full backup and verify it" {
            $b = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database backuptest -Type full -Verify
            $b.BackupComplete | Should -BeTrue
            $b.Verified | Should -BeTrue
            $b.count | Should -Be 1
        }

        It "Should perform a diff backup and verify it" {
            $b = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database backuptest -Type diff -Verify
            $b.BackupComplete | Should -BeTrue
            $b.Verified | Should -BeTrue
        }

        It "Should perform a log backup and verify it" {
            $b = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database backuptest -Type log -Verify
            $b.BackupComplete | Should -BeTrue
            $b.Verified | Should -BeTrue
        }
    }

    Context "Backup can pipe to restore" {
        AfterAll {
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database "dbatoolsci_singlerestore" | Remove-DbaDatabase
            $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy2 -Database $DestDbRandom | Remove-DbaDatabase
        }

        It "Should return successful restore" {
            $random = Get-Random
            $DestDbRandom = "dbatools_ci_backupdbadatabase$random"
            $null = Restore-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -DatabaseName "dbatoolsci_singlerestore"
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database "dbatoolsci_singlerestore" | Restore-DbaDatabase -SqlInstance $TestConfig.InstanceCopy2 -DatabaseName $DestDbRandom -TrustDbBackupHistory -ReplaceDbNameInFile
            $results.RestoreComplete | Should -BeTrue
        }
    }

    Context "Test Backup-DbaDatabase can take pipe input" {
        BeforeAll {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master | Backup-DbaDatabase
        }

        It "Should not warn" {
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Should Complete Successfully" {
            $results.BackupComplete | Should -BeTrue
        }
    }

    Context "Should handle NUL as an input path" {
        BeforeAll {
            $PSDefaultParameterValues.Remove('Backup-DbaDatabase:Path')
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -BackupFileName NUL
        }

        AfterAll {
            $PSDefaultParameterValues["Backup-DbaDatabase:Path"] = $DestBackupDir
        }

        It "Should return succesful backup" {
            $results.BackupComplete | Should -BeTrue
        }

        It "Should have backed up to NUL:" {
            $results.FullName[0] | Should -Be "NUL:"
        }
    }

    Context "Should handle NUL when a backup path is given as well" {
        BeforeAll {
            # A Path used to send NUL: through GetFullPath, which made it \\.\NUL and failed the backup
            $splatNulBackup = @{
                SqlInstance = $TestConfig.InstanceCopy1
                Database    = "master"
                Path        = $DestBackupDir
                FilePath    = "NUL"
            }
            $results = Backup-DbaDatabase @splatNulBackup
        }

        It "Should return a successful backup" {
            $WarnVar | Should -BeNullOrEmpty
            $results.BackupComplete | Should -BeTrue
        }

        It "Should have backed up to NUL:" {
            $results.FullName[0] | Should -Be "NUL:"
        }
    }

    Context "Should only output a T-SQL String if OutputScriptOnly specified" {
        BeforeAll {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -BackupFileName c:\notexists\file.bak -OutputScriptOnly
        }

        It "Should return a string" {
            $results.GetType().ToString() | Should -Be "System.String"
        }

        It "Should return BACKUP DATABASE [master] TO  DISK = N'c:\notexists\file.bak' WITH NOFORMAT, NOINIT, NOSKIP, REWIND, NOUNLOAD,  STATS = 1" {
            $results | Should -Be "BACKUP DATABASE [master] TO  DISK = N'c:\notexists\file.bak' WITH NOFORMAT, NOINIT, NOSKIP, REWIND, NOUNLOAD,  STATS = 1"
        }
    }

    Context "Should handle StorageBaseUrl striping when OutputScriptOnly specified" {
        BeforeAll {
            $storageScriptServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCopy1
            $s3StorageCredential = "dbatools_ci_s3"
            $singleS3StorageBaseUrl = "s3://dbatools-test.s3.us-west-2.amazonaws.com/backups"
            $multipleS3StorageBaseUrls = @(
                "s3://dbatools-test.s3.us-west-2.amazonaws.com/backups-a",
                "s3://dbatools-test.s3.us-west-2.amazonaws.com/backups-b"
            )
        }

        It "Should respect explicit FileCount when a single StorageBaseUrl is used" -Skip:($storageScriptServer.VersionMajor -lt 16) {
            $result = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -StorageBaseUrl $singleS3StorageBaseUrl -StorageCredential $s3StorageCredential -FileCount 3 -OutputScriptOnly

            ([regex]::Matches($result, "URL = N'")).Count | Should -Be 3
            $result | Should -Match "-1-of-3\.bak'"
            $result | Should -Match "-3-of-3\.bak'"
        }

        It "Should let multiple StorageBaseUrl values determine the stripe count" -Skip:($storageScriptServer.VersionMajor -lt 16) {
            $result = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -StorageBaseUrl $multipleS3StorageBaseUrls -StorageCredential $s3StorageCredential -FileCount 4 -OutputScriptOnly

            ([regex]::Matches($result, "URL = N'")).Count | Should -Be 2
            $result | Should -Match "-1-of-2\.bak'"
            $result | Should -Match "-2-of-2\.bak'"
            $result | Should -Not -Match "-1-of-4\.bak'"
        }
    }

    Context "Should handle an encrypted database when compression is specified" {
        BeforeAll {
            $sqlencrypt = @"
IF NOT EXISTS (select * from sys.symmetric_keys where name like '%DatabaseMasterKey%') CREATE MASTER KEY ENCRYPTION BY PASSWORD = '<StrongPassword>'
go
CREATE CERTIFICATE MyServerCert WITH SUBJECT = 'My DEK Certificate';
go
CREATE DATABASE encrypted
go
"@
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Query $sqlencrypt -Database master
            $createdb = @"
CREATE DATABASE ENCRYPTION KEY
WITH ALGORITHM = AES_128
ENCRYPTION BY SERVER CERTIFICATE MyServerCert;
GO
ALTER DATABASE encrypted
SET ENCRYPTION ON;
GO
"@
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Query $createdb -Database encrypted
        }

        AfterAll {
            Remove-DbaDatabase -SqlInstance $TestConfig.InstanceCopy2 -Database encrypted
            $sqldrop = @"
drop certificate MyServerCert
go
"@
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Query $sqldrop -Database master
        }

        It "Should compress an encrypted db" {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy2 -Database encrypted -Compress
            if ($results.FullName -like '\\*') {
                Remove-Item -Path $results.FullName
            } else {
                Invoke-Command2 -ComputerName $TestConfig.InstanceCopy2 -ScriptBlock { Remove-Item -Path $args[0] } -ArgumentList $results.FullName
            }
            $results.script | Should -BeLike "*D, COMPRESSION,*"
        }
    }

    Context "Custom TimeStamp" {
        # Test relies on DateFormat bobob returning bobob as the values aren't interpreted, check here in case .Net rules change
        It "Should apply the corect custom Timestamp" {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -TimeStampFormat bobob
            ($results | Where-Object { $PSItem.BackupPath -like "*bobob*" }).Count | Should -Be $results.Count
        }
    }

    Context "Test Backup templating" {
        It "Should have replaced the markers" {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master, msdb -Path $DestBackupDir\dbname\instancename\backuptype\ -BackupFileName dbname-backuptype.bak -ReplaceInName -BuildPath
            $instanceName = ([DbaInstanceParameter]$TestConfig.InstanceCopy1).InstanceName
            $results[0].BackupPath | Should -BeLike "$DestBackupDir\master\$instanceName\Full\master-Full.bak"
            $results[1].BackupPath | Should -BeLike "$DestBackupDir\msdb\$instanceName\Full\msdb-Full.bak"
        }
    }

    Context "Test Backup templating when db object piped in issue 8100" {
        It "Should have replaced the markers" {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master, msdb | Backup-DbaDatabase -Path $DestBackupDir\db2\dbname\instancename\backuptype\  -BackupFileName dbname-backuptype.bak -ReplaceInName -BuildPath
            $instanceName = ([DbaInstanceParameter]$TestConfig.InstanceCopy1).InstanceName
            $results[0].BackupPath | Should -BeLike "$DestBackupDir\db2\master\$instanceName\Full\master-Full.bak"
            $results[1].BackupPath | Should -BeLike "$DestBackupDir\db2\msdb\$instanceName\Full\msdb-Full.bak"
        }
    }

    Context "Test CreateFolder with ReplaceInName prevents duplicate dbname (issue 9135)" {
        It "Should not duplicate database name when path contains dbname token" {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -Path "$DestBackupDir\servername\instancename\dbname\backuptype" -BackupFileName "servername_dbname_backuptype_timestamp.bak" -ReplaceInName -CreateFolder -BuildPath
            $instanceName = ([DbaInstanceParameter]$TestConfig.InstanceCopy1).InstanceName
            $serverName = ([DbaInstanceParameter]$TestConfig.InstanceCopy1).ComputerName
            $results.BackupPath | Should -BeLike "$DestBackupDir\$serverName\$instanceName\master\Full\*"
            $results.BackupPath | Should -Not -BeLike "*\master\master\*"
        }
    }

    Context "Test CreateFolder with ReplaceInName keeps db folder when only filename contains dbname" {
        It "Should still append the database folder when only the file name contains dbname token" {
            $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master -Path "$DestBackupDir\servername\instancename\backuptype" -BackupFileName "dbname-backuptype-timestamp.bak" -ReplaceInName -CreateFolder -BuildPath
            $instanceName = ([DbaInstanceParameter]$TestConfig.InstanceCopy1).InstanceName
            $serverName = ([DbaInstanceParameter]$TestConfig.InstanceCopy1).ComputerName
            $results.BackupPath | Should -BeLike "$DestBackupDir\$serverName\$instanceName\Full\master\master-Full-*.bak"
        }
    }

    Context "Test Backup Encryption with Certificate" {
        BeforeAll {
            $securePass = ConvertTo-SecureString "MyStrongPassword123!" -AsPlainText -Force
            $cert = New-DbaDbCertificate -SqlInstance $TestConfig.InstanceCopy2 -Database master -Name BackupCertt -Subject BackupCertt
            $encBackupResults = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy2 -Database master -EncryptionAlgorithm AES128 -EncryptionCertificate BackupCertt -BackupFileName "encryptiontest.bak" -Description "Encrypted backup"
            if ($encBackupResults.FullName -like '\\*') {
                Remove-Item -Path $encBackupResults.FullName
            } else {
                Invoke-Command2 -ComputerName $TestConfig.InstanceCopy2 -ScriptBlock { Remove-Item -Path $args[0] } -ArgumentList $encBackupResults.FullName
            }
        }

        AfterAll {
            Remove-DbaDbCertificate -SqlInstance $TestConfig.InstanceCopy2 -Database master -Certificate BackupCertt
        }

        It "Should encrypt the backup" {
            $encBackupResults.EncryptorType | Should -BeLike "CERTIFICATE*"  # 2025 returns: CERTIFICATE_OAEP_256
            $encBackupResults.KeyAlgorithm | Should -Be "aes_128"
        }
    }

    # Context "Test Backup Encryption with Asymmetric Key" {
    #     $key = New-DbaDbAsymmetricKey -SqlInstance $TestConfig.InstanceCopy2 -Database master -Name BackupKey
    #     $encBackupResults = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy2 -Database master -EncryptionAlgorithm AES128 -EncryptionKey BackupKey
    #     It "Should encrypt the backup" {
    #         $encBackupResults.EncryptorType | Should Be "CERTIFICATE"
    #         $encBackupResults.KeyAlgorithm | Should Be "aes_128"
    #     }
    #     remove-DbaDbCertificate -SqlInstance $TestConfig.InstanceCopy2 -Database master -Certificate BackupCertt
    # }

    if ($env:azurepasswd) {
        Context "Azure works" {
            BeforeAll {
                Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy2 -Database "dbatoolsci_azure" | Remove-DbaDatabase
                $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCopy2
                if (Get-DbaCredential -SqlInstance $TestConfig.InstanceCopy2 -Name "[$TestConfig.azureblob]" ) {
                    $sql = "DROP CREDENTIAL [$TestConfig.azureblob]"
                    $server.Query($sql)
                }
                $sql = "CREATE CREDENTIAL [$($TestConfig.azureblob)] WITH IDENTITY = N'SHARED ACCESS SIGNATURE', SECRET = N'$($env:azurepasswd)'"
                $server.Query($sql)
                $server.Query("CREATE DATABASE dbatoolsci_azure")
                if (Get-DbaCredential -SqlInstance $TestConfig.InstanceCopy2 -name dbatools_ci) {
                    $sql = "DROP CREDENTIAL dbatools_ci"
                    $server.Query($sql)
                }
                $sql = "CREATE CREDENTIAL [dbatools_ci] WITH IDENTITY = N'$($TestConfig.azureblobaccount)', SECRET = N'$($env:azurelegacypasswd)'"
                $server.Query($sql)
            }

            AfterAll {
                Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy2 -Database "dbatoolsci_azure" | Remove-DbaDatabase
                $server.Query("DROP CREDENTIAL [$TestConfig.azureblob]")
            }

            It "backs up to Azure properly using SHARED ACCESS SIGNATURE" {
                $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy2 -AzureBaseUrl $TestConfig.azureblob -Database dbatoolsci_azure -BackupFileName dbatoolsci_azure.bak -WithFormat
                $results.Database | Should -Be "dbatoolsci_azure"
                $results.DeviceType | Should -Be "URL"
                $results.BackupFile | Should -Be "dbatoolsci_azure.bak"
            }

            It "backs up to Azure properly using legacy credential" {
                $results = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy2 -AzureBaseUrl $TestConfig.azureblob -Database dbatoolsci_azure -BackupFileName dbatoolsci_azure2.bak -WithFormat -AzureCredential dbatools_ci
                $results.Database | Should -Be "dbatoolsci_azure"
                $results.DeviceType | Should -Be "URL"
                $results.BackupFile | Should -Be "dbatoolsci_azure2.bak"
            }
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

    Context "When a name is given in another case on an instance that is not case sensitive" {
        It "Backs up the database" {
            $splatOtherCase = @{
                SqlInstance = $TestConfig.InstanceCopy1
                Database    = "MASTER"
                FilePath    = "NUL"
            }
            $results = Backup-DbaDatabase @splatOtherCase
            @($results).Count | Should -Be 1
            $results.Database | Should -BeExactly "master"
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Backs up the piped database" {
            # Every piped database that -Database leaves out warns that no database matches, as in the tests of #5044.
            $splatPipedOtherCase = @{
                Database      = "MSDB"
                FilePath      = "NUL"
                WarningAction = "SilentlyContinue"
            }
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database master, msdb | Backup-DbaDatabase @splatPipedOtherCase
            @($results).Count | Should -Be 1
            $results.Database | Should -BeExactly "msdb"
        }

        It "Does not back up tempdb when it was looked up in another case" {
            # SMO keeps the spelling of the lookup, so this is tempdb with the name TEMPDB.
            $tempDbOtherCase = (Connect-DbaInstance -SqlInstance $TestConfig.InstanceCopy1).Databases["TEMPDB"]
            $tempDbOtherCase.Name | Should -BeExactly "TEMPDB"
            $results = $tempDbOtherCase | Backup-DbaDatabase -FilePath NUL -WarningAction SilentlyContinue
            $results | Should -BeNullOrEmpty
            @($WarnVar | Where-Object { "$PSItem" -like "*Backing up tempdb not supported*" }) | Should -HaveCount 1
        }
    }

    Context "When -Database matches no database and -ExcludeDatabase is given as well" {
        It "Warns that no database matches, without an error" {
            # The exclusion gets no database to filter, which must not fail to bind.
            $splatNoMatch = @{
                SqlInstance     = $TestConfig.InstanceCopy1
                Database        = "dbatoolsci_nosuchdatabase"
                ExcludeDatabase = "master"
                FilePath        = "NUL"
                WarningAction   = "SilentlyContinue"
                ErrorVariable   = "noMatchError"
                ErrorAction     = "SilentlyContinue"
            }
            $results = Backup-DbaDatabase @splatNoMatch
            $results | Should -BeNullOrEmpty
            $noMatchError | Should -BeNullOrEmpty
            @($WarnVar | Where-Object { "$PSItem" -like "*No databases match the request for backups*" }) | Should -HaveCount 1
        }
    }

    Context "When databases differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperDb = "dbatoolsci_CaseDb_$csRandom"
            $csLowerDb = $csUpperDb.ToLowerInvariant()
            # A user database can be named TempDB only where names are compared with case.
            $csTempDbTmp = "dbatoolsci_TempDB_$csRandom"

            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive")
            if ($csBehaviour.IsCaseSensitive -ne 1) {
                throw "$csInstance does not compare names with case, so it cannot hold the databases of these tests"
            }

            # The file names follow the database name, and the file system ignores case. So the other databases get a name
            # of their own first and are then renamed.
            $null = New-DbaDatabase -SqlInstance $csServer -Name $csUpperDb
            $null = New-DbaDatabase -SqlInstance $csServer -Name "$($csLowerDb)_tmp"
            $null = $csServer.Query("ALTER DATABASE [$($csLowerDb)_tmp] MODIFY NAME = [$csLowerDb]")
            $null = New-DbaDatabase -SqlInstance $csServer -Name $csTempDbTmp
            # Only the database this test renamed may be dropped as TempDB, not one that was there before or came later.
            $csTempDbGuid = $csServer.Query("SELECT service_broker_guid FROM sys.databases WHERE name = N'$csTempDbTmp'").service_broker_guid
            $null = $csServer.Query("ALTER DATABASE [$csTempDbTmp] MODIFY NAME = [TempDB]")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            foreach ($csDb in $csUpperDb, $csLowerDb, "$($csLowerDb)_tmp", $csTempDbTmp) {
                $null = $csServer.Query("IF DB_ID(N'$csDb') IS NOT NULL DROP DATABASE [$csDb]")
            }
            # Only on an instance that compares names with case does [TempDB] name the user database and not tempdb.
            if ($csTempDbGuid -and $csBehaviour.IsCaseSensitive -eq 1) {
                $null = $csServer.Query("IF EXISTS (SELECT 1 FROM sys.databases WHERE name = N'TempDB' AND service_broker_guid = N'$csTempDbGuid') DROP DATABASE [TempDB]")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Backs up only the database of the name given" {
            $splatUpperDb = @{
                SqlInstance = $csInstance
                Database    = $csUpperDb
                FilePath    = "NUL"
            }
            $results = Backup-DbaDatabase @splatUpperDb
            @($results).Count | Should -Be 1
            $results.Database | Should -BeExactly $csUpperDb
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Excludes only the database of the name given" {
            $splatExcludeLowerDb = @{
                SqlInstance     = $csInstance
                Database        = $csUpperDb, $csLowerDb
                ExcludeDatabase = $csLowerDb
                FilePath        = "NUL"
            }
            $results = Backup-DbaDatabase @splatExcludeLowerDb
            @($results).Count | Should -Be 1
            $results.Database | Should -BeExactly $csUpperDb
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Backs up only the piped database of the name given" {
            # Every piped database that -Database leaves out warns that no database matches, as in the tests of #5044.
            $splatPipedLowerDb = @{
                Database      = $csLowerDb
                FilePath      = "NUL"
                WarningAction = "SilentlyContinue"
            }
            $results = Get-DbaDatabase -SqlInstance $csInstance -Database $csUpperDb, $csLowerDb | Backup-DbaDatabase @splatPipedLowerDb
            @($results).Count | Should -Be 1
            $results.Database | Should -BeExactly $csLowerDb
        }

        It "Backs up a user database named TempDB" {
            $splatUserTempDb = @{
                SqlInstance = $csInstance
                Database    = "TempDB"
                FilePath    = "NUL"
            }
            $results = Backup-DbaDatabase @splatUserTempDb
            @($results).Count | Should -Be 1
            $results.Database | Should -BeExactly "TempDB"
            $WarnVar | Should -BeNullOrEmpty
        }
    }
}