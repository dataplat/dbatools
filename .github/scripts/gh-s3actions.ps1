Describe "S3 Backup Integration Tests" -Tag "IntegrationTests", "S3" {
    BeforeAll {
        $password = ConvertTo-SecureString "dbatools.IO" -AsPlainText -Force
        $cred = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList "sa", $password

        $PSDefaultParameterValues["*:SqlInstance"] = "localhost"
        $PSDefaultParameterValues["*:SqlCredential"] = $cred
        $PSDefaultParameterValues["*:Confirm"] = $false
        $global:ProgressPreference = "SilentlyContinue"

        # S3 configuration from environment variables
        $script:S3Endpoint = $env:S3_ENDPOINT
        $script:S3Bucket = $env:S3_BUCKET
        $script:S3AccessKey = $env:S3_ACCESS_KEY
        $script:S3SecretKey = $env:S3_SECRET_KEY

        # S3 URL format for SQL Server: s3://endpoint/bucket/path
        # MinIO uses path-style URLs
        $script:S3BaseUrl = "s3://$($script:S3Endpoint)/$($script:S3Bucket)"

        # Credential name for SQL Server
        $script:S3CredentialName = "S3BackupCredential"

        # Load dbatools
        if (-not (Get-Module dbatools)) {
            Import-Module dbatools.library
            try {
                Import-Module dbatools -ErrorAction Stop
            } catch {
                Write-Warning "Importing dbatools from source"
                Import-Module ./dbatools.psd1 -Force
            }
        }
    }

    Context "SQL Server 2022 S3 backup prerequisites" {
        It "Should be connected to SQL Server 2022 or later" {
            $server = Connect-DbaInstance -SqlInstance localhost -SqlCredential $cred
            $server.VersionMajor | Should -BeGreaterOrEqual 16
            Write-Host "Connected to SQL Server version: $($server.Version)"
        }

        It "Should create an S3 credential on the SQL Server" {
            # S3 credential format: IDENTITY = 'S3 Access Key', SECRET = 'AccessKeyID:SecretKeyID'
            $secretString = "$($script:S3AccessKey):$($script:S3SecretKey)"
            $securePassword = ConvertTo-SecureString -String $secretString -AsPlainText -Force

            $splatCredential = @{
                SqlInstance    = "localhost"
                SqlCredential  = $cred
                Name           = $script:S3CredentialName
                Identity       = "S3 Access Key"
                SecurePassword = $securePassword
                Force          = $true
            }
            $newCred = New-DbaCredential @splatCredential

            # Verify credential was created
            $newCred | Should -Not -BeNullOrEmpty
            $newCred.Name | Should -Be $script:S3CredentialName
            $newCred.Identity | Should -Be "S3 Access Key"
        }
    }

    Context "Backup-DbaDatabase to S3" {
        BeforeAll {
            $script:TestDbName = "dbatoolsci_s3backup"

            # Create test database
            $null = New-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Name $script:TestDbName -RecoveryModel Full

            # Insert some test data
            $server = Connect-DbaInstance -SqlInstance localhost -SqlCredential $cred
            $server.Query("CREATE TABLE TestTable (ID INT, Name VARCHAR(100))", $script:TestDbName)
            $server.Query("INSERT INTO TestTable VALUES (1, 'Test Row 1'), (2, 'Test Row 2')", $script:TestDbName)
        }

        AfterAll {
            # Cleanup test database
            $null = Remove-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Database $script:TestDbName -Confirm:$false
        }

        It "Should backup database to S3 using StorageBaseUrl parameter" {
            $backupFile = "$($script:TestDbName)_full.bak"

            $splatBackup = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Database          = $script:TestDbName
                StorageBaseUrl    = $script:S3BaseUrl
                StorageCredential = $script:S3CredentialName
                FilePath          = $backupFile
                Type              = "Full"
            }
            $result = Backup-DbaDatabase @splatBackup

            $result | Should -Not -BeNullOrEmpty
            $result.BackupComplete | Should -BeTrue
            $result.DeviceType | Should -Be "URL"
            $result.BackupPath | Should -BeLike "s3://*"
        }

        It "Should assess the real S3 backup history" {
            $backupHistory = Get-DbaDbBackupHistory -SqlInstance localhost -SqlCredential $cred -Database $script:TestDbName -LastFull
            $backupHistory.Path | Should -BeLike "$($script:S3BaseUrl)/*"

            $result = Test-DbaBackupStorageCompatibility -SqlInstance localhost -SqlCredential $cred -Database $script:TestDbName

            $result.Database | Should -Be $script:TestDbName
            $result.Type | Should -Be "S3"
            $result.BackupFileCount | Should -Be 1
            $result.EffectiveBackupSizeBytes | Should -BeGreaterThan 0
            $result.EstimatedPartsPerFile | Should -BeGreaterThan 0
            $result.IsCompatible | Should -BeTrue
            $result.Status | Should -Be "Compatible"

            $expectedProperties = @(
                "ComputerName",
                "InstanceName",
                "SqlInstance",
                "Database",
                "Type",
                "LastFullBackup",
                "BackupSizeBytes",
                "CompressedBackupSizeBytes",
                "EffectiveBackupSizeBytes",
                "BackupFileCount",
                "MaxTransferSize",
                "EstimatedPartsPerFile",
                "PercentOfLimit",
                "IsCompatible",
                "Status",
                "RecommendedFileCount",
                "RecommendedMaxTransferSizeBytes",
                "Recommendation"
            )
            $result.PSObject.Properties.Name | Should -Be $expectedProperties
        }

        It "Should backup database to S3 using AzureBaseUrl alias for backward compatibility" {
            $backupFile = "$($script:TestDbName)_full_alias.bak"

            $splatBackup = @{
                SqlInstance     = "localhost"
                SqlCredential   = $cred
                Database        = $script:TestDbName
                AzureBaseUrl    = $script:S3BaseUrl
                AzureCredential = $script:S3CredentialName
                FilePath        = $backupFile
                Type            = "Full"
            }
            $result = Backup-DbaDatabase @splatBackup

            $result | Should -Not -BeNullOrEmpty
            $result.BackupComplete | Should -BeTrue
            $result.DeviceType | Should -Be "URL"
        }

        It "Should backup a transaction log to S3" {
            $backupFile = "$($script:TestDbName)_log.trn"

            $splatBackup = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Database          = $script:TestDbName
                StorageBaseUrl    = $script:S3BaseUrl
                StorageCredential = $script:S3CredentialName
                FilePath          = $backupFile
                Type              = "Log"
            }
            $result = Backup-DbaDatabase @splatBackup

            $result | Should -Not -BeNullOrEmpty
            $result.BackupComplete | Should -BeTrue
            $result.Type | Should -Be "Log"
        }

        It "Should backup a differential to S3" {
            $backupFile = "$($script:TestDbName)_diff.bak"

            $splatBackup = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Database          = $script:TestDbName
                StorageBaseUrl    = $script:S3BaseUrl
                StorageCredential = $script:S3CredentialName
                FilePath          = $backupFile
                Type              = "Differential"
            }
            $result = Backup-DbaDatabase @splatBackup

            $result | Should -Not -BeNullOrEmpty
            $result.BackupComplete | Should -BeTrue
            $result.Type | Should -Be "Differential"
        }

        It "Should backup with custom MaxTransferSize for S3" {
            $backupFile = "$($script:TestDbName)_maxtransfer.bak"

            $splatBackup = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Database          = $script:TestDbName
                StorageBaseUrl    = $script:S3BaseUrl
                StorageCredential = $script:S3CredentialName
                FilePath          = $backupFile
                Type              = "Full"
                MaxTransferSize   = 10485760
                CompressBackup    = $true
            }
            $result = Backup-DbaDatabase @splatBackup

            $result | Should -Not -BeNullOrEmpty
            $result.BackupComplete | Should -BeTrue
        }
    }

    Context "Get-DbaBackupInformation from S3" {
        BeforeAll {
            $script:TestDbName2 = "dbatoolsci_s3info"

            # Create and backup test database
            $null = New-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Name $script:TestDbName2 -RecoveryModel Full

            $script:S3BackupFile = "$($script:TestDbName2)_info.bak"
            $splatBackup = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Database          = $script:TestDbName2
                StorageBaseUrl    = $script:S3BaseUrl
                StorageCredential = $script:S3CredentialName
                FilePath          = $script:S3BackupFile
                Type              = "Full"
            }
            $null = Backup-DbaDatabase @splatBackup
        }

        AfterAll {
            $null = Remove-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Database $script:TestDbName2 -Confirm:$false
        }

        It "Should read backup information from S3 URL" {
            $s3Path = "$($script:S3BaseUrl)/$($script:S3BackupFile)"

            $splatInfo = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Path              = $s3Path
                StorageCredential = $script:S3CredentialName
            }
            $result = Get-DbaBackupInformation @splatInfo

            $result | Should -Not -BeNullOrEmpty
            $result.Database | Should -Be $script:TestDbName2
            $result.Type | Should -Be "Full"
        }
    }

    Context "Restore-DbaDatabase from S3" {
        BeforeAll {
            $script:TestDbName3 = "dbatoolsci_s3restore"
            $script:RestoreDbName = "dbatoolsci_s3restored"

            # Create and backup test database
            $null = New-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Name $script:TestDbName3 -RecoveryModel Full

            # Add test data
            $server = Connect-DbaInstance -SqlInstance localhost -SqlCredential $cred
            $server.Query("CREATE TABLE RestoreTest (ID INT, Value VARCHAR(50))", $script:TestDbName3)
            $server.Query("INSERT INTO RestoreTest VALUES (100, 'S3 Restore Test')", $script:TestDbName3)

            # Backup to S3
            $script:S3RestoreBackupFile = "$($script:TestDbName3)_restore.bak"
            $splatBackup = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Database          = $script:TestDbName3
                StorageBaseUrl    = $script:S3BaseUrl
                StorageCredential = $script:S3CredentialName
                FilePath          = $script:S3RestoreBackupFile
                Type              = "Full"
            }
            $null = Backup-DbaDatabase @splatBackup
        }

        AfterAll {
            $null = Remove-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Database $script:TestDbName3 -Confirm:$false
            $null = Remove-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Database $script:RestoreDbName -Confirm:$false
        }

        It "Should restore database from S3 backup" {
            $s3Path = "$($script:S3BaseUrl)/$($script:S3RestoreBackupFile)"

            $splatRestore = @{
                SqlInstance         = "localhost"
                SqlCredential       = $cred
                Path                = $s3Path
                DatabaseName        = $script:RestoreDbName
                StorageCredential   = $script:S3CredentialName
                ReplaceDbNameInFile = $true
            }
            $result = Restore-DbaDatabase @splatRestore

            $result | Should -Not -BeNullOrEmpty
            $result.RestoreComplete | Should -BeTrue
            $result.Database | Should -Be $script:RestoreDbName

            # Verify data was restored
            $server = Connect-DbaInstance -SqlInstance localhost -SqlCredential $cred
            $data = $server.Query("SELECT * FROM RestoreTest", $script:RestoreDbName)
            $data.ID | Should -Be 100
            $data.Value | Should -Be "S3 Restore Test"
        }

        It "Should restore using AzureCredential alias for backward compatibility" {
            $s3Path = "$($script:S3BaseUrl)/$($script:S3RestoreBackupFile)"
            $restoreDbAlias = "$($script:RestoreDbName)_alias"

            # Remove if exists from previous test
            $null = Remove-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Database $restoreDbAlias -Confirm:$false -ErrorAction SilentlyContinue

            $splatRestore = @{
                SqlInstance         = "localhost"
                SqlCredential       = $cred
                Path                = $s3Path
                DatabaseName        = $restoreDbAlias
                AzureCredential     = $script:S3CredentialName
                ReplaceDbNameInFile = $true
            }
            $result = Restore-DbaDatabase @splatRestore

            $result | Should -Not -BeNullOrEmpty
            $result.RestoreComplete | Should -BeTrue

            # Cleanup
            $null = Remove-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Database $restoreDbAlias -Confirm:$false
        }
    }

    Context "S3 directory enumeration limitations" {
        BeforeAll {
            # This context validates that SQL Server cannot enumerate S3 bucket contents using T-SQL
            # (xp_dirtree/sys.dm_os_enumerate_filesystem don't support S3 protocol)
            # Get-DbaBackupInformation should detect S3 URLs and handle them appropriately

            $script:TestDbName5 = "dbatoolsci_s3enum"

            # Create and backup a database to S3 for enumeration testing
            $null = New-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Name $script:TestDbName5 -RecoveryModel Full

            # Create multiple backup files in S3 to test enumeration behavior
            $script:S3EnumFolder = "enumtest"
            $splatBackup1 = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Database          = $script:TestDbName5
                StorageBaseUrl    = "$($script:S3BaseUrl)/$($script:S3EnumFolder)"
                StorageCredential = $script:S3CredentialName
                FilePath          = "$($script:TestDbName5)_full1.bak"
                Type              = "Full"
            }
            $null = Backup-DbaDatabase @splatBackup1

            $splatBackup2 = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Database          = $script:TestDbName5
                StorageBaseUrl    = "$($script:S3BaseUrl)/$($script:S3EnumFolder)"
                StorageCredential = $script:S3CredentialName
                FilePath          = "$($script:TestDbName5)_log1.trn"
                Type              = "Log"
            }
            $null = Backup-DbaDatabase @splatBackup2
        }

        AfterAll {
            $null = Remove-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Database $script:TestDbName5 -Confirm:$false
        }

        It "Should handle S3 folder paths when NoXpDirTree is not specified" {
            # Get-DbaBackupInformation internally uses xp_dirtree/sys.dm_os_enumerate_filesystem
            # When given an S3 folder path, it should detect S3 and skip enumeration
            $s3FolderPath = "$($script:S3BaseUrl)/$($script:S3EnumFolder)/"

            $splatBackupInfo = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Path              = $s3FolderPath
                StorageCredential = $script:S3CredentialName
                WarningAction     = "SilentlyContinue"
            }
            $result = Get-DbaBackupInformation @splatBackupInfo

            # Should return empty because S3 enumeration is not supported via T-SQL
            $result | Should -BeNullOrEmpty
        }

        It "Should write warning message when S3 folder enumeration is attempted" {
            $s3FolderPath = "$($script:S3BaseUrl)/$($script:S3EnumFolder)/"

            # Capture warning messages
            $warningMessages = @()
            $splatBackupInfo = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Path              = $s3FolderPath
                StorageCredential = $script:S3CredentialName
                WarningVariable   = "warningMessages"
                WarningAction     = "SilentlyContinue"
            }
            $null = Get-DbaBackupInformation @splatBackupInfo

            # Should have written a warning about S3 enumeration not being supported
            $warningMessages | Should -Not -BeNullOrEmpty
            $warningMessages -join " " | Should -BeLike "*S3 paths cannot be enumerated using T-SQL*"
        }

        It "Should work with explicit S3 file paths (not folders)" {
            # While folder enumeration doesn't work, explicit file paths should work
            $s3FilePath = "$($script:S3BaseUrl)/$($script:S3EnumFolder)/$($script:TestDbName5)_full1.bak"

            $splatBackupInfo = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Path              = $s3FilePath
                StorageCredential = $script:S3CredentialName
            }
            $result = Get-DbaBackupInformation @splatBackupInfo

            # Should successfully read the specific file
            $result | Should -Not -BeNullOrEmpty
            $result.Database | Should -Be $script:TestDbName5
            $result.Type | Should -Be "Full"
        }

        It "Should successfully enumerate local file system paths (contrast with S3)" {
            # Create a local backup to verify enumeration works for non-S3 paths
            # IMPORTANT: On Linux CI, SQL Server runs in Docker with an isolated filesystem.
            # We must use a path INSIDE the container that SQL Server can access.
            # Using SQL Server's default backup directory ensures accessibility.
            $server = Connect-DbaInstance -SqlInstance localhost -SqlCredential $cred
            $defaultPaths = Get-DbaDefaultPath -SqlInstance $server
            $localBackupPath = Join-Path -Path $defaultPaths.Backup -ChildPath "dbatools_s3test"

            # Create the subdirectory using SQL Server's xp_create_subdir (runs inside the container)
            $server.Query("EXEC master.dbo.xp_create_subdir '$localBackupPath'")

            # Verify the backup path is accessible via SQL Server
            Test-DbaPath -SqlInstance $server -Path $localBackupPath | Should -BeTrue

            $localBackupFile = Join-Path -Path $localBackupPath -ChildPath "local_test.bak"
            $splatLocalBackup = @{
                SqlInstance   = "localhost"
                SqlCredential = $cred
                Database      = $script:TestDbName5
                FilePath      = $localBackupFile
                Type          = "Full"
            }
            $localBackupResult = Backup-DbaDatabase @splatLocalBackup
            $localBackupResult.BackupComplete | Should -BeTrue

            # Verify the backup file exists after the backup
            Test-DbaPath -SqlInstance $server -Path $localBackupFile | Should -BeTrue

            # Restore using folder path - this tests that local folder enumeration works
            # (in contrast to S3 where folder enumeration is not supported)
            # Drop the source database so we can restore with the original name
            $null = Remove-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Database $script:TestDbName5 -Confirm:$false -ErrorAction SilentlyContinue

            $splatRestore = @{
                SqlInstance   = "localhost"
                SqlCredential = $cred
                Path          = $localBackupPath
            }
            $result = Restore-DbaDatabase @splatRestore

            # Should successfully restore - proving local folder enumeration works
            # Database name comes from the backup file itself
            $result | Should -Not -BeNullOrEmpty
            $result.RestoreComplete | Should -BeTrue
            $result.Database | Should -Be $script:TestDbName5

            # Note: Backup files inside the container are cleaned up when container stops
        }

        It "Should require PowerShell-based enumeration for S3 (validation test)" {
            # This test demonstrates the correct approach: using PowerShell to enumerate S3
            # Since we're using MinIO in tests, we need to use AWS PowerShell module
            # This is a validation that the workaround approach is correct

            # Skip if AWS.Tools.S3 not available (CI environments may not have it)
            $hasAwsModule = $null -ne (Get-Module -ListAvailable -Name AWS.Tools.S3)
            if (-not $hasAwsModule) {
                Set-ItResult -Skipped -Because "AWS.Tools.S3 module not available"
                return
            }

            # This demonstrates the recommended approach from the documentation
            # Users should use Get-S3Object to list files, then pass paths to Get-DbaBackupInformation/Restore-DbaDatabase
            Import-Module AWS.Tools.S3 -ErrorAction Stop

            # For MinIO (S3-compatible), use EndpointUrl with ForcePathStyleAddressing
            # Note: $script:S3Endpoint is "minio:9000" which is a Docker network hostname
            # The AWS SDK runs on the host, so we need to use localhost:9000 instead
            $hostEndpoint = $script:S3Endpoint -replace "^minio:", "localhost:"
            $splatListObjects = @{
                BucketName               = $script:S3Bucket
                Prefix                   = "$($script:S3EnumFolder)/"
                EndpointUrl              = "https://$hostEndpoint"
                AccessKey                = $script:S3AccessKey
                SecretKey                = $script:S3SecretKey
                ForcePathStyleAddressing = $true
            }

            # Try to enumerate S3 objects - may fail with SSL errors if certificate not trusted
            try {
                $s3Objects = Get-S3Object @splatListObjects
            } catch {
                if ($_.Exception.Message -like "*SSL*" -or $_.Exception.Message -like "*certificate*") {
                    Set-ItResult -Skipped -Because "SSL certificate validation failed for self-signed MinIO certificate. In production, use a trusted certificate or configure certificate trust."
                    return
                }
                throw
            }

            # PowerShell CAN enumerate S3 - this is the correct approach
            $s3Objects | Should -Not -BeNullOrEmpty
            $s3Objects.Key | Should -Contain "$($script:S3EnumFolder)/$($script:TestDbName5)_full1.bak"
            $s3Objects.Key | Should -Contain "$($script:S3EnumFolder)/$($script:TestDbName5)_log1.trn"

            # Now demonstrate using those paths with Get-DbaBackupInformation
            $backupPaths = $s3Objects | ForEach-Object {
                "$($script:S3BaseUrl)/$($_.Key)"
            }

            $splatBackupInfo = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Path              = $backupPaths
                StorageCredential = $script:S3CredentialName
            }
            $backupInfo = Get-DbaBackupInformation @splatBackupInfo

            # Should successfully read backup information for all files
            $backupInfo | Should -Not -BeNullOrEmpty
            $backupInfo.Count | Should -Be 2
            $backupInfo.Database | Should -Contain $script:TestDbName5
        }
    }

    #Context "Test-DbaBackupInformation with S3" {
    #    BeforeAll {
    #        $script:TestDbName4 = "dbatoolsci_s3test"
    #
    #        # Create and backup test database
    #        $null = New-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Name $script:TestDbName4 -RecoveryModel Full
    #
    #        $script:S3TestBackupFile = "$($script:TestDbName4)_test.bak"
    #        $splatBackup = @{
    #            SqlInstance       = "localhost"
    #            SqlCredential     = $cred
    #            Database          = $script:TestDbName4
    #            StorageBaseUrl    = $script:S3BaseUrl
    #            StorageCredential = $script:S3CredentialName
    #            FilePath          = $script:S3TestBackupFile
    #            Type              = "Full"
    #        }
    #        $null = Backup-DbaDatabase @splatBackup
    #    }
    #
    #    AfterAll {
    #        $null = Remove-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Database $script:TestDbName4 -Confirm:$false
    #    }
    #
    #    It "Should validate S3 backup information" {
    #        $s3Path = "$($script:S3BaseUrl)/$($script:S3TestBackupFile)"
    #
    #        $splatInfo = @{
    #            SqlInstance       = "localhost"
    #            SqlCredential     = $cred
    #            Path              = $s3Path
    #            StorageCredential = $script:S3CredentialName
    #        }
    #        $backupInfo = Get-DbaBackupInformation @splatInfo
    #
    #        $splatTest = @{
    #            BackupHistory = $backupInfo
    #            SqlInstance   = "localhost"
    #            SqlCredential = $cred
    #            VerifyOnly    = $true
    #        }
    #        $result = Test-DbaBackupInformation @splatTest
    #
    #        $result | Should -Not -BeNullOrEmpty
    #        # S3 URLs should pass validation - they are skipped for cloud paths
    #    }
    #}

    Context "Test-DbaBackupStorageCompatibility multipart monitoring" {
        BeforeAll {
            $script:S3RiskDbName = "dbatoolsci_s3risk"
            $script:S3RiskBackupFile = "$($script:S3RiskDbName)_full.bak"

            $null = New-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Name $script:S3RiskDbName -RecoveryModel Simple

            $server = Connect-DbaInstance -SqlInstance localhost -SqlCredential $cred
            $server.Query("
                CREATE TABLE dbo.MultipartRiskData
                (
                    Id INT IDENTITY(1, 1) NOT NULL,
                    Payload BINARY(8000) NOT NULL
                );

                INSERT dbo.MultipartRiskData (Payload)
                SELECT TOP (70000) CRYPT_GEN_RANDOM(8000)
                FROM sys.all_objects AS first_source
                CROSS JOIN sys.all_objects AS second_source;

                CHECKPOINT;
            ", $script:S3RiskDbName)

            $splatBackup = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Database          = $script:S3RiskDbName
                StorageBaseUrl    = $script:S3BaseUrl
                StorageCredential = $script:S3CredentialName
                FilePath          = $script:S3RiskBackupFile
                Type              = "Full"
                CompressBackup    = $false
            }
            $script:S3RiskBackupResult = Backup-DbaDatabase @splatBackup
        }

        AfterAll {
            $null = Remove-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Database $script:S3RiskDbName -Confirm:$false
        }

        It "Should report a real S3 multipart warning in monitor mode" {
            $script:S3RiskBackupResult.BackupComplete | Should -BeTrue

            $backupHistory = Get-DbaDbBackupHistory -SqlInstance localhost -SqlCredential $cred -Database $script:S3RiskDbName -LastFull
            $backupHistory.Path | Should -BeLike "$($script:S3BaseUrl)/*"

            $monitorWarnings = @()
            $splatTest = @{
                SqlInstance     = "localhost"
                SqlCredential   = $cred
                Database        = $script:S3RiskDbName
                MaxTransferSize = 5242880
                Threshold       = 1
                Monitor         = $true
                WarningVariable = "+monitorWarnings"
                WarningAction   = "SilentlyContinue"
            }
            $result = Test-DbaBackupStorageCompatibility @splatTest

            $result.Database | Should -Be $script:S3RiskDbName
            $result.Type | Should -Be "S3"
            $result.EffectiveBackupSizeBytes | Should -BeGreaterOrEqual 524288000
            $result.EstimatedPartsPerFile | Should -BeGreaterOrEqual 100
            $result.PercentOfLimit | Should -BeGreaterOrEqual 1
            $result.IsCompatible | Should -BeTrue
            $result.Status | Should -Be "Warning"
            $monitorWarnings.Message -join "`n" | Should -Match "compatibility risks found for 1 database"
        }
    }

    Context "Test-DbaLastBackup with a backup in S3" {
        BeforeAll {
            # A backup in S3 has no file on the disks of the instance, so the command cannot check it before the restore. It has
            # to restore it anyway and run DBCC CHECKDB on the restored database.
            $script:LastBackupDbName = "dbatoolsci_s3lastbackup"

            $null = New-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Name $script:LastBackupDbName -RecoveryModel Full

            $server = Connect-DbaInstance -SqlInstance localhost -SqlCredential $cred
            $server.Query("CREATE TABLE LastBackupTest (ID INT)", $script:LastBackupDbName)
            $server.Query("INSERT INTO LastBackupTest VALUES (1)", $script:LastBackupDbName)

            $splatBackup = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Database          = $script:LastBackupDbName
                StorageBaseUrl    = $script:S3BaseUrl
                StorageCredential = $script:S3CredentialName
                FilePath          = "$($script:LastBackupDbName)_full.bak"
                Type              = "Full"
            }
            $null = Backup-DbaDatabase @splatBackup
        }

        AfterAll {
            $null = Remove-DbaDatabase -SqlInstance localhost -SqlCredential $cred -Database $script:LastBackupDbName, "dbatools-testrestore-$($script:LastBackupDbName)" -Confirm:$false
        }

        It "Should restore the last backup and check the restored database" {
            $splatTest = @{
                SqlInstance       = "localhost"
                SqlCredential     = $cred
                Database          = $script:LastBackupDbName
                StorageCredential = $script:S3CredentialName
            }
            $result = Test-DbaLastBackup @splatTest

            @($result).Count | Should -Be 1
            $result.BackupFiles | Should -BeLike "$($script:S3BaseUrl)/*"
            $result.FileExists | Should -BeTrue
            $result.RestoreResult | Should -Be "Success"
            $result.DbccResult | Should -Be "Success"
        }

        It "Should restore the last backup on another destination" {
            # Another name of the same instance, which the command treats as another server. The backup of another server has
            # to be at a place both servers reach, and a URL is such a place.
            $splatTest = @{
                SqlInstance              = "localhost"
                SqlCredential            = $cred
                Database                 = $script:LastBackupDbName
                Destination              = "127.0.0.1"
                DestinationSqlCredential = $cred
                StorageCredential        = $script:S3CredentialName
            }
            $result = Test-DbaLastBackup @splatTest

            @($result).Count | Should -Be 1
            "$($result.TestServer)" | Should -Be "127.0.0.1"
            $result.FileExists | Should -BeTrue
            $result.RestoreResult | Should -Be "Success"
            $result.DbccResult | Should -Be "Success"
        }
    }

    Context "Cleanup" {
        It "Should remove the S3 credential" {
            $splatRemoveCred = @{
                SqlInstance   = "localhost"
                SqlCredential = $cred
                Credential    = $script:S3CredentialName
                Confirm       = $false
            }
            $null = Remove-DbaCredential @splatRemoveCred

            $deletedCred = Get-DbaCredential -SqlInstance localhost -SqlCredential $cred -Name $script:S3CredentialName
            $deletedCred | Should -BeNullOrEmpty
        }
    }
}
