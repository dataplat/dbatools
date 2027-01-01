#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Install-DbaMaintenanceSolution",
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
                "BackupLocation",
                "CleanupTime",
                "OutputFileDirectory",
                "ReplaceExisting",
                "LogToTable",
                "Solution",
                "InstallJobs",
                "LocalFile",
                "InstallParallel",
                "AutoScheduleJobs",
                "StartTime",
                "Force",
                "ChangeBackupType",
                "Compress",
                "CopyOnly",
                "Verify",
                "CheckSum",
                "ModificationLevel",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    InModuleScope dbatools {
        Context "BackupLocation validation" {
            BeforeEach {
                Mock Stop-Function { throw $Message }
                Mock Connect-DbaInstance { throw "connect failed" }
                Mock Get-DbatoolsConfigValue { "C:\temp" }
                Mock Join-DbaPath { "C:\temp" }
                Mock Test-Path { $true }
                Mock Save-DbaCommunitySoftware { throw "should not download" }
            }

            It "Allows NUL backup locations when jobs are not being installed" {
                {
                    Install-DbaMaintenanceSolution -SqlInstance "sql1" -BackupLocation "NUL"
                } | Should -Throw "*Error occurred while establishing connection to sql1*"

                Should -Invoke Connect-DbaInstance -Times 1 -Exactly
                Should -Invoke Save-DbaCommunitySoftware -Times 0 -Exactly
                Should -Invoke Stop-Function -Times 0 -Exactly -ParameterFilter {
                    $Message -like "Verify is not supported when backing up to NUL*"
                }
            }

            It "Blocks NUL backup locations when default job verification would still be enabled" {
                {
                    Install-DbaMaintenanceSolution -SqlInstance "sql1" -BackupLocation "NUL" -InstallJobs
                } | Should -Throw "*Verify is not supported when backing up to NUL*"

                Should -Invoke Connect-DbaInstance -Times 0 -Exactly
                Should -Invoke Save-DbaCommunitySoftware -Times 0 -Exactly
                Should -Invoke Stop-Function -Times 1 -Exactly -ParameterFilter {
                    $Message -like "Verify is not supported when backing up to NUL*"
                }
            }
        }

        Context "AutoScheduleJobs validation" {
            BeforeEach {
                Mock Stop-Function { throw $Message }
                Mock Connect-DbaInstance { throw "connect failed" }
                Mock Get-DbatoolsConfigValue { "C:\temp" }
                Mock Join-DbaPath { "C:\temp" }
                Mock Test-Path { $true }
                Mock Save-DbaCommunitySoftware { throw "should not download" }
            }

            It "Requires InstallJobs when AutoScheduleJobs is specified" {
                {
                    Install-DbaMaintenanceSolution -SqlInstance "sql1" -AutoScheduleJobs "WeeklyFull"
                } | Should -Throw "*AutoScheduleJobs is only useful when installing jobs*"

                Should -Invoke Connect-DbaInstance -Times 0 -Exactly
                Should -Invoke Save-DbaCommunitySoftware -Times 0 -Exactly
                Should -Invoke Stop-Function -Times 1 -Exactly -ParameterFilter {
                    $Message -like "AutoScheduleJobs is only useful when installing jobs*"
                }
            }

            It "Requires exactly one full backup schedule option" {
                {
                    Install-DbaMaintenanceSolution -SqlInstance "sql1" -InstallJobs -AutoScheduleJobs "HourlyLog"
                } | Should -Throw "*AutoScheduleJobs requires exactly one full backup schedule*"

                Should -Invoke Connect-DbaInstance -Times 0 -Exactly
                Should -Invoke Save-DbaCommunitySoftware -Times 0 -Exactly
                Should -Invoke Stop-Function -Times 1 -Exactly -ParameterFilter {
                    $Message -like "AutoScheduleJobs requires exactly one full backup schedule*"
                }
            }

            It "Does not allow conflicting full backup schedule options" {
                {
                    Install-DbaMaintenanceSolution -SqlInstance "sql1" -InstallJobs -AutoScheduleJobs "WeeklyFull", "DailyFull"
                } | Should -Throw "*AutoScheduleJobs requires exactly one full backup schedule*"

                Should -Invoke Connect-DbaInstance -Times 0 -Exactly
                Should -Invoke Save-DbaCommunitySoftware -Times 0 -Exactly
                Should -Invoke Stop-Function -Times 1 -Exactly -ParameterFilter {
                    $Message -like "AutoScheduleJobs requires exactly one full backup schedule*"
                }
            }
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "Limited testing of Maintenance Solution installer" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Clean up any existing maintenance solution objects in tempdb from previous runs on BOTH instances
            $cleanupQuery = "
                IF OBJECT_ID('dbo.CommandExecute', 'P') IS NOT NULL DROP PROCEDURE dbo.CommandExecute;
                IF OBJECT_ID('dbo.DatabaseBackup', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseBackup;
                IF OBJECT_ID('dbo.DatabaseIntegrityCheck', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseIntegrityCheck;
                IF OBJECT_ID('dbo.IndexOptimize', 'P') IS NOT NULL DROP PROCEDURE dbo.IndexOptimize;
                IF OBJECT_ID('dbo.CommandLog', 'U') IS NOT NULL DROP TABLE dbo.CommandLog;
                IF OBJECT_ID('dbo.Queue', 'U') IS NOT NULL DROP TABLE dbo.Queue;
                IF OBJECT_ID('dbo.QueueDatabase', 'U') IS NOT NULL DROP TABLE dbo.QueueDatabase;
            "
            # Clean both InstanceSingle and instance3 to handle leftovers from failed test runs
            $splatCleanup = @{
                SqlInstance = $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2
                Database    = "tempdb"
                Query       = $cleanupQuery
            }
            Invoke-DbaQuery @splatCleanup

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Clean up maintenance solution procedures and tables on BOTH instances
            $cleanupQuery = "
                IF OBJECT_ID('dbo.CommandExecute', 'P') IS NOT NULL DROP PROCEDURE dbo.CommandExecute;
                IF OBJECT_ID('dbo.DatabaseBackup', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseBackup;
                IF OBJECT_ID('dbo.DatabaseIntegrityCheck', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseIntegrityCheck;
                IF OBJECT_ID('dbo.IndexOptimize', 'P') IS NOT NULL DROP PROCEDURE dbo.IndexOptimize;
                IF OBJECT_ID('dbo.CommandLog', 'U') IS NOT NULL DROP TABLE dbo.CommandLog;
                IF OBJECT_ID('dbo.Queue', 'U') IS NOT NULL DROP TABLE dbo.Queue;
                IF OBJECT_ID('dbo.QueueDatabase', 'U') IS NOT NULL DROP TABLE dbo.QueueDatabase;
            "
            # Clean both InstanceSingle and instance3
            $splatCleanup = @{
                SqlInstance = $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2
                Database    = "tempdb"
                Query       = $cleanupQuery
            }
            Invoke-DbaQuery @splatCleanup

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "does not overwrite existing" {
            # First installation should succeed
            $results = Install-DbaMaintenanceSolution -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb
            $results | Should -Not -BeNullOrEmpty

            # Second installation should warn about already existing
            $results = Install-DbaMaintenanceSolution -SqlInstance $TestConfig.InstanceMulti1 -Database tempdb -WarningVariable warnVar -WarningAction SilentlyContinue
            $warnVar | Should -Match "already exists"
        }

        It "Continues the installation on other servers" {
            $results = Install-DbaMaintenanceSolution -SqlInstance $TestConfig.InstanceMulti1, $TestConfig.InstanceMulti2 -Database tempdb -WarningAction SilentlyContinue
            $sproc = Get-DbaModule -SqlInstance $TestConfig.InstanceMulti2 -Database tempdb | Where-Object { $_.Name -eq "CommandExecute" }
            $sproc | Should -Not -BeNullOrEmpty
        }
    }

    Context "Does not take -ReplaceExisting:`$false for -ReplaceExisting" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $splatReplace = @{
                SqlInstance     = $TestConfig.InstanceMulti1
                Database        = "tempdb"
                ReplaceExisting = $true
            }
            $null = Install-DbaMaintenanceSolution @splatReplace

            # A changed procedure shows whether the command installed its own version over it.
            $splatMarker = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Database    = "tempdb"
                Query       = "ALTER PROCEDURE dbo.CommandExecute AS SELECT 'dbatoolsci_marker' AS marker"
            }
            $null = Invoke-DbaQuery @splatMarker

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatReplace.ReplaceExisting = $false
            $replaceResult = Install-DbaMaintenanceSolution @splatReplace -WarningAction SilentlyContinue
            $replaceWarning = $WarnVar

            $splatMarker.Query = "SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.CommandExecute')) AS Definition"
            $replaceDefinition = (Invoke-DbaQuery @splatMarker).Definition
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $splatDrop = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Database    = "tempdb"
                Query       = "DROP PROCEDURE IF EXISTS dbo.CommandExecute, dbo.DatabaseBackup, dbo.DatabaseIntegrityCheck, dbo.IndexOptimize"
            }
            $null = Invoke-DbaQuery @splatDrop

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Warns that the solution already exists" {
            $replaceWarning | Should -Match "already exists"
            $replaceResult | Should -BeNullOrEmpty
        }

        It "Leaves the existing procedure as it is" {
            # Not with -Match, which prints the whole procedure on a failure.
            $replaceDefinition -like "*dbatoolsci_marker*" | Should -BeTrue
        }
    }

    Context "The connection of the caller is left alone (#10554)" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $callerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1 -NonPooledConnection
            $null = $callerServer.ConnectionContext.ExecuteNonQuery("CREATE TABLE #dbatoolsci_marker (id INT)")

            # ReplaceExisting takes the code path that drops the existing objects, jobs are left out so that no
            # SQL Agent command touches the connection - those are separate commands, see #10555.
            $splatInstall = @{
                SqlInstance     = $callerServer
                Database        = "tempdb"
                BackupLocation  = "NUL"
                ReplaceExisting = $true
            }
            $null = Install-DbaMaintenanceSolution @splatInstall

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $callerServer | Disconnect-DbaInstance

            $splatDropCaller = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Database    = "tempdb"
                Query       = "DROP PROCEDURE IF EXISTS dbo.CommandExecute, dbo.DatabaseBackup, dbo.DatabaseIntegrityCheck, dbo.IndexOptimize"
            }
            $null = Invoke-DbaQuery @splatDropCaller

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "leaves the connection open, so the session survives" {
            { $callerServer.ConnectionContext.ExecuteScalar("SELECT COUNT(*) FROM #dbatoolsci_marker") } | Should -Not -Throw
        }

        It "leaves the connection in the database it was on" {
            $callerServer.ConnectionContext.ExecuteScalar("SELECT DB_NAME()") | Should -Be "master"
        }
    }

    Context "Connections it opens are closed when it skips an instance (#10659)" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The command opens a non-pooled connection per instance and used to close it only at the end of
            # the loop body: skipping the instance because the database does not exist left the session behind,
            # both when the skip was a warning and when it was thrown. Count the sessions through a server
            # object opened once, and only the sessions of this process.
            $countServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1 -NonPooledConnection
            # Only the sessions that logged in after the start of a round are counted. A count of all sessions, or of
            # the sleeping ones, also moved when the pool closed idle sessions of earlier tests or a reset session
            # turned dormant (4 -> 3, 13 -> 1 and 8 -> 9 in full runs, 1 -> 0 on PowerShell 7). A session the command
            # closed can take a moment to go away on the server, so the count is retried for up to ten seconds; a
            # session it left behind stays.
            $getNewSessionCount = {
                param($Since)
                $newSessionQuery = @"
SELECT COUNT(*)
FROM sys.dm_exec_sessions
WHERE host_process_id = $PID
  AND session_id <> @@spid
  AND login_time > CONVERT(datetime2, '$Since', 121)
"@
                $waitUntil = (Get-Date).AddSeconds(10)
                do {
                    $newSessionCount = $countServer.ConnectionContext.ExecuteScalar($newSessionQuery)
                    if ($newSessionCount -eq 0) {
                        break
                    }
                    Start-Sleep -Milliseconds 500
                } while ((Get-Date) -lt $waitUntil)
                $newSessionCount
            }
            $serverTimeQuery = "SELECT CONVERT(varchar(27), SYSDATETIME(), 121)"
            $missingDbName = "dbatoolsci_missing_$(Get-Random)"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # One warm-up call so the background connections of the tab expansion exist before the baseline.
            $null = Install-DbaMaintenanceSolution -SqlInstance $TestConfig.InstanceMulti1 -Database $missingDbName -WarningAction SilentlyContinue
            # And one of the thrown skip, so that a connection either form opens on first use is older than the rounds.
            try {
                $null = Install-DbaMaintenanceSolution -SqlInstance $TestConfig.InstanceMulti1 -Database $missingDbName -EnableException
            } catch {
                $null = $PSItem
            }

            $roundStart = $countServer.ConnectionContext.ExecuteScalar($serverTimeQuery)
            foreach ($i in 1..3) {
                $null = Install-DbaMaintenanceSolution -SqlInstance $TestConfig.InstanceMulti1 -Database $missingDbName -WarningAction SilentlyContinue
            }
            $warningsAfterWarn = $WarnVar
            $newSessionsAfterWarn = & $getNewSessionCount $roundStart

            $roundStart = $countServer.ConnectionContext.ExecuteScalar($serverTimeQuery)
            foreach ($i in 1..3) {
                try {
                    $null = Install-DbaMaintenanceSolution -SqlInstance $TestConfig.InstanceMulti1 -Database $missingDbName -EnableException
                } catch {
                    $null = $PSItem
                }
            }
            $newSessionsAfterThrow = & $getNewSessionCount $roundStart
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $countServer | Disconnect-DbaInstance

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "warns that the database was not found" {
            @($warningsAfterWarn) -join " " | Should -BeLike "*$missingDbName not found*"
        }

        It "leaves no session behind when the skip is a warning" {
            $newSessionsAfterWarn | Should -Be 0
        }

        It "leaves no session behind when the skip is thrown" {
            $newSessionsAfterThrow | Should -Be 0
        }
    }

    Context "Additional backup parameters all enabled" {
        AfterEach {
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti2 -Query $jobStep.Command -NoExec -EnableException
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Clean up any leftover test databases from previous runs
            $oldTestDbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Name -like "dbatoolsci_maintenancesolution_*"
            if ($oldTestDbs) {
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $oldTestDbs.Name
            }

            # Clean up any leftover Hallengren jobs
            $oldJobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($oldJobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $oldJobs.Name
            }

            # Clean up any leftover Hallengren procedures in tempdb from the first Context
            $cleanupTempdb = "
                IF OBJECT_ID('dbo.CommandExecute', 'P') IS NOT NULL DROP PROCEDURE dbo.CommandExecute;
                IF OBJECT_ID('dbo.DatabaseBackup', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseBackup;
                IF OBJECT_ID('dbo.DatabaseIntegrityCheck', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseIntegrityCheck;
                IF OBJECT_ID('dbo.IndexOptimize', 'P') IS NOT NULL DROP PROCEDURE dbo.IndexOptimize;
                IF OBJECT_ID('dbo.CommandLog', 'U') IS NOT NULL DROP TABLE dbo.CommandLog;
                IF OBJECT_ID('dbo.Queue', 'U') IS NOT NULL DROP TABLE dbo.Queue;
                IF OBJECT_ID('dbo.QueueDatabase', 'U') IS NOT NULL DROP TABLE dbo.QueueDatabase;
            "
            $splatCleanupTempdb = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Database    = "tempdb"
                Query       = $cleanupTempdb
            }
            Invoke-DbaQuery @splatCleanupTempdb

            $testDbName = "dbatoolsci_maintenancesolution_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Name $testDbName

            $splatInstall = @{
                SqlInstance       = $TestConfig.InstanceMulti2
                Database          = $testDbName
                InstallJobs       = $true
                ReplaceExisting   = $true
                CleanupTime       = 168
                ChangeBackupType  = $true
                Compress          = "ForceOn"
                CopyOnly          = $true
                Verify            = "ForceOn"
                CheckSum          = "ForceOn"
                ModificationLevel = 12
            }
            $installResult = Install-DbaMaintenanceSolution @splatInstall

            # Verify installation succeeded before running tests
            # Skip tests if installation failed (eg. due to event log limitations on AppVeyor or SQL Agent not running)
            $script:installationSucceeded = $false
            if ($installResult) {
                $splatJobCheck = @{
                    SqlInstance = $TestConfig.InstanceMulti2
                }
                $fullBackupJob = Get-DbaAgentJob @splatJobCheck | Where-Object Name -eq "DatabaseBackup - USER_DATABASES - FULL"
                if ($fullBackupJob) {
                    $script:installationSucceeded = $true
                }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $testDbName
            $jobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($jobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $jobs.Name
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should add ChangeBackupType parameter to DIFF backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - DIFF"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@ChangeBackupType = 'Y'"
        }

        It "Should add ChangeBackupType parameter to LOG backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - LOG"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@ChangeBackupType = 'Y'"
        }

        It "Should NOT add ChangeBackupType parameter to FULL backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@ChangeBackupType = 'Y'"
        }

        It "Should add ModificationLevel parameter to DIFF backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - DIFF"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@ModificationLevel = 12"
        }

        It "Should NOT add ModificationLevel parameter to LOG backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - LOG"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@ModificationLevel"
        }

        It "Should NOT add ModificationLevel parameter to FULL backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@ModificationLevel"
        }

        It "Should have Compress parameter set to Y in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@Compress = 'Y'"
        }

        It "Should have CopyOnly parameter set to Y in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@CopyOnly = 'Y'"
        }

        # Not a bug!
        # We probably should defend against this, but it is harmless.
        # From the docs: "If DIFFERENTIAL and COPY_ONLY are used together,
        # COPY_ONLY is ignored, and a differential backup is created."
        It "Should have CopyOnly parameter set to Y in DIFF backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - DIFF"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@CopyOnly = 'Y'"
        }

        It "Should have Verify parameter set to Y in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@Verify = 'Y'"
        }

        It "Should have CheckSum parameter set to Y in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@CheckSum = 'Y'"
        }
    }

    Context "Additional backup parameters all disabled" {
        AfterEach {
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti2 -Query $jobStep.Command -NoExec -EnableException
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Clean up any leftover test databases from previous runs
            $oldTestDbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Name -like "dbatoolsci_maintenancesolution_*"
            if ($oldTestDbs) {
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $oldTestDbs.Name
            }

            # Clean up any leftover Hallengren jobs
            $oldJobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($oldJobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $oldJobs.Name
            }

            # Clean up any leftover Hallengren procedures in tempdb from the first Context
            $cleanupTempdb = "
                IF OBJECT_ID('dbo.CommandExecute', 'P') IS NOT NULL DROP PROCEDURE dbo.CommandExecute;
                IF OBJECT_ID('dbo.DatabaseBackup', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseBackup;
                IF OBJECT_ID('dbo.DatabaseIntegrityCheck', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseIntegrityCheck;
                IF OBJECT_ID('dbo.IndexOptimize', 'P') IS NOT NULL DROP PROCEDURE dbo.IndexOptimize;
                IF OBJECT_ID('dbo.CommandLog', 'U') IS NOT NULL DROP TABLE dbo.CommandLog;
                IF OBJECT_ID('dbo.Queue', 'U') IS NOT NULL DROP TABLE dbo.Queue;
                IF OBJECT_ID('dbo.QueueDatabase', 'U') IS NOT NULL DROP TABLE dbo.QueueDatabase;
            "
            $splatCleanupTempdb = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Database    = "tempdb"
                Query       = $cleanupTempdb
            }
            Invoke-DbaQuery @splatCleanupTempdb

            $testDbName = "dbatoolsci_maintenancesolution_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Name $testDbName

            $splatInstall = @{
                SqlInstance      = $TestConfig.InstanceMulti2
                Database         = $testDbName
                InstallJobs      = $true
                ReplaceExisting  = $true
                CleanupTime      = 168
                ChangeBackupType = $false
                Compress         = "ForceOff"
                CopyOnly         = $false
                Verify           = "ForceOff"
                CheckSum         = "ForceOff"
            }
            $installResult = Install-DbaMaintenanceSolution @splatInstall

            # Verify installation succeeded before running tests
            # Skip tests if installation failed (eg. due to event log limitations on AppVeyor or SQL Agent not running)
            $script:installationSucceeded = $false
            if ($installResult) {
                $splatJobCheck = @{
                    SqlInstance = $TestConfig.InstanceMulti2
                }
                $fullBackupJob = Get-DbaAgentJob @splatJobCheck | Where-Object Name -eq "DatabaseBackup - USER_DATABASES - FULL"
                if ($fullBackupJob) {
                    $script:installationSucceeded = $true
                }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $testDbName
            $jobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($jobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $jobs.Name
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should NOT add ChangeBackupType parameter to DIFF backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - DIFF"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@ChangeBackupType = 'Y'"
        }

        It "Should NOT add ChangeBackupType parameter to LOG backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - LOG"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@ChangeBackupType = 'Y'"
        }

        It "Should NOT add ChangeBackupType parameter to FULL backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@ChangeBackupType = 'Y'"
        }

        It "Should NOT add ModificationLevel parameter to DIFF backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - DIFF"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "ModificationLevel"
        }

        It "Should NOT add ModificationLevel parameter to LOG backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - LOG"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@ModificationLevel"
        }

        It "Should NOT add ModificationLevel parameter to FULL backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@ModificationLevel"
        }

        It "Should NOT add CopyOnly parameter to backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@CopyOnly"
        }

        It "Should NOT add CopyOnly parameter to DIFF backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - DIFF"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@CopyOnly"
        }

        It "Should have Compress parameter set to N in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@Compress = 'N'"
        }

        It "Should have Verify parameter set to N in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@Verify = 'N'"
        }

        It "Should have CheckSum parameter set to N in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@CheckSum = 'N'"
        }
    }

    Context "Additional backup parameters all but Verify disabled" {
        AfterEach {
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti2 -Query $jobStep.Command -NoExec -EnableException
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Clean up any leftover test databases from previous runs
            $oldTestDbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Name -like "dbatoolsci_maintenancesolution_*"
            if ($oldTestDbs) {
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $oldTestDbs.Name
            }

            # Clean up any leftover Hallengren jobs
            $oldJobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($oldJobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $oldJobs.Name
            }

            # Clean up any leftover Hallengren procedures in tempdb from the first Context
            $cleanupTempdb = "
                IF OBJECT_ID('dbo.CommandExecute', 'P') IS NOT NULL DROP PROCEDURE dbo.CommandExecute;
                IF OBJECT_ID('dbo.DatabaseBackup', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseBackup;
                IF OBJECT_ID('dbo.DatabaseIntegrityCheck', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseIntegrityCheck;
                IF OBJECT_ID('dbo.IndexOptimize', 'P') IS NOT NULL DROP PROCEDURE dbo.IndexOptimize;
                IF OBJECT_ID('dbo.CommandLog', 'U') IS NOT NULL DROP TABLE dbo.CommandLog;
                IF OBJECT_ID('dbo.Queue', 'U') IS NOT NULL DROP TABLE dbo.Queue;
                IF OBJECT_ID('dbo.QueueDatabase', 'U') IS NOT NULL DROP TABLE dbo.QueueDatabase;
            "
            $splatCleanupTempdb = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Database    = "tempdb"
                Query       = $cleanupTempdb
            }
            Invoke-DbaQuery @splatCleanupTempdb

            $testDbName = "dbatoolsci_maintenancesolution_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Name $testDbName

            $splatInstall = @{
                SqlInstance      = $TestConfig.InstanceMulti2
                Database         = $testDbName
                InstallJobs      = $true
                ReplaceExisting  = $true
                CleanupTime      = 168
                ChangeBackupType = $false
                Compress         = "ForceOff"
                CopyOnly         = $false
                Verify           = "ForceOn"
                CheckSum         = "ForceOff"
            }
            $installResult = Install-DbaMaintenanceSolution @splatInstall

            # Verify installation succeeded before running tests
            # Skip tests if installation failed (eg. due to event log limitations on AppVeyor or SQL Agent not running)
            $script:installationSucceeded = $false
            if ($installResult) {
                $splatJobCheck = @{
                    SqlInstance = $TestConfig.InstanceMulti2
                }
                $fullBackupJob = Get-DbaAgentJob @splatJobCheck | Where-Object Name -eq "DatabaseBackup - USER_DATABASES - FULL"
                if ($fullBackupJob) {
                    $script:installationSucceeded = $true
                }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $testDbName
            $jobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($jobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $jobs.Name
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should NOT add ChangeBackupType parameter to DIFF backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - DIFF"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@ChangeBackupType = 'Y'"
        }

        It "Should NOT add ChangeBackupType parameter to LOG backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - LOG"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@ChangeBackupType = 'Y'"
        }

        It "Should NOT add ChangeBackupType parameter to FULL backup job" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@ChangeBackupType = 'Y'"
        }

        It "Should have Compress parameter set to N in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@Compress = 'N'"
        }

        It "Should have Verify parameter set to Y in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@Verify = 'Y'"
        }

        It "Should have CheckSum parameter set to N in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@CheckSum = 'N'"
        }
    }

    Context "Additional backup parameters with Default values" {
        AfterEach {
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti2 -Query $jobStep.Command -NoExec -EnableException
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Clean up any leftover test databases from previous runs
            $oldTestDbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Name -like "dbatoolsci_maintenancesolution_*"
            if ($oldTestDbs) {
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $oldTestDbs.Name
            }

            # Clean up any leftover Hallengren jobs
            $oldJobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($oldJobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $oldJobs.Name
            }

            # Clean up any leftover Hallengren procedures in tempdb from the first Context
            $cleanupTempdb = "
                IF OBJECT_ID('dbo.CommandExecute', 'P') IS NOT NULL DROP PROCEDURE dbo.CommandExecute;
                IF OBJECT_ID('dbo.DatabaseBackup', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseBackup;
                IF OBJECT_ID('dbo.DatabaseIntegrityCheck', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseIntegrityCheck;
                IF OBJECT_ID('dbo.IndexOptimize', 'P') IS NOT NULL DROP PROCEDURE dbo.IndexOptimize;
                IF OBJECT_ID('dbo.CommandLog', 'U') IS NOT NULL DROP TABLE dbo.CommandLog;
                IF OBJECT_ID('dbo.Queue', 'U') IS NOT NULL DROP TABLE dbo.Queue;
                IF OBJECT_ID('dbo.QueueDatabase', 'U') IS NOT NULL DROP TABLE dbo.QueueDatabase;
            "
            $splatCleanupTempdb = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Database    = "tempdb"
                Query       = $cleanupTempdb
            }
            Invoke-DbaQuery @splatCleanupTempdb

            $testDbName = "dbatoolsci_maintenancesolution_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Name $testDbName

            # Do not pass Compress, Verify, or CheckSum - let them all default to 'Default'
            $splatInstall = @{
                SqlInstance     = $TestConfig.InstanceMulti2
                Database        = $testDbName
                InstallJobs     = $true
                ReplaceExisting = $true
                CleanupTime     = 168
            }
            $installResult = Install-DbaMaintenanceSolution @splatInstall

            # Verify installation succeeded before running tests
            # Skip tests if installation failed (eg. due to event log limitations on AppVeyor or SQL Agent not running)
            $script:installationSucceeded = $false
            if ($installResult) {
                $splatJobCheck = @{
                    SqlInstance = $TestConfig.InstanceMulti2
                }
                $fullBackupJob = Get-DbaAgentJob @splatJobCheck | Where-Object Name -eq "DatabaseBackup - USER_DATABASES - FULL"
                if ($fullBackupJob) {
                    $script:installationSucceeded = $true
                }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $testDbName
            $jobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($jobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $jobs.Name
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should NOT add Compress parameter to backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@Compress"
        }

        It "Should have Verify parameter set to Y in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@Verify = 'Y'"
        }

        It "Should have CheckSum parameter set to Y in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@CheckSum = 'Y'"
        }
    }

    Context "Additional backup parameters all removed" {
        AfterEach {
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti2 -Query $jobStep.Command -NoExec -EnableException
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Clean up any leftover test databases from previous runs
            $oldTestDbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Name -like "dbatoolsci_maintenancesolution_*"
            if ($oldTestDbs) {
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $oldTestDbs.Name
            }

            # Clean up any leftover Hallengren jobs
            $oldJobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($oldJobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $oldJobs.Name
            }

            # Clean up any leftover Hallengren procedures in tempdb from the first Context
            $cleanupTempdb = "
                IF OBJECT_ID('dbo.CommandExecute', 'P') IS NOT NULL DROP PROCEDURE dbo.CommandExecute;
                IF OBJECT_ID('dbo.DatabaseBackup', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseBackup;
                IF OBJECT_ID('dbo.DatabaseIntegrityCheck', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseIntegrityCheck;
                IF OBJECT_ID('dbo.IndexOptimize', 'P') IS NOT NULL DROP PROCEDURE dbo.IndexOptimize;
                IF OBJECT_ID('dbo.CommandLog', 'U') IS NOT NULL DROP TABLE dbo.CommandLog;
                IF OBJECT_ID('dbo.Queue', 'U') IS NOT NULL DROP TABLE dbo.Queue;
                IF OBJECT_ID('dbo.QueueDatabase', 'U') IS NOT NULL DROP TABLE dbo.QueueDatabase;
            "
            $splatCleanupTempdb = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Database    = "tempdb"
                Query       = $cleanupTempdb
            }
            Invoke-DbaQuery @splatCleanupTempdb

            $testDbName = "dbatoolsci_maintenancesolution_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Name $testDbName

            $splatInstall = @{
                SqlInstance     = $TestConfig.InstanceMulti2
                Database        = $testDbName
                InstallJobs     = $true
                ReplaceExisting = $true
                CleanupTime     = 168
                Compress        = "Remove"
                Verify          = "Remove"
                CheckSum        = "Remove"
            }
            $installResult = Install-DbaMaintenanceSolution @splatInstall

            # Verify installation succeeded before running tests
            # Skip tests if installation failed (eg. due to event log limitations on AppVeyor or SQL Agent not running)
            $script:installationSucceeded = $false
            if ($installResult) {
                $splatJobCheck = @{
                    SqlInstance = $TestConfig.InstanceMulti2
                }
                $fullBackupJob = Get-DbaAgentJob @splatJobCheck | Where-Object Name -eq "DatabaseBackup - USER_DATABASES - FULL"
                if ($fullBackupJob) {
                    $script:installationSucceeded = $true
                }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $testDbName
            $jobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($jobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $jobs.Name
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should NOT have Compress parameter in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@Compress"
        }

        It "Should NOT have Verify parameter in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@Verify"
        }

        It "Should NOT have CheckSum parameter in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@CheckSum"
        }
    }

    # This case is special. We try to make the install fail.
    Context "Backup to Nul with Verify on" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Clean up any leftover test databases from previous runs
            $oldTestDbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Name -like "dbatoolsci_maintenancesolution_*"
            if ($oldTestDbs) {
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $oldTestDbs.Name
            }

            # Clean up any leftover Hallengren jobs
            $oldJobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($oldJobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $oldJobs.Name
            }

            # Clean up any leftover Hallengren procedures in tempdb from the first Context
            $cleanupTempdb = "
                IF OBJECT_ID('dbo.CommandExecute', 'P') IS NOT NULL DROP PROCEDURE dbo.CommandExecute;
                IF OBJECT_ID('dbo.DatabaseBackup', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseBackup;
                IF OBJECT_ID('dbo.DatabaseIntegrityCheck', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseIntegrityCheck;
                IF OBJECT_ID('dbo.IndexOptimize', 'P') IS NOT NULL DROP PROCEDURE dbo.IndexOptimize;
                IF OBJECT_ID('dbo.CommandLog', 'U') IS NOT NULL DROP TABLE dbo.CommandLog;
                IF OBJECT_ID('dbo.Queue', 'U') IS NOT NULL DROP TABLE dbo.Queue;
                IF OBJECT_ID('dbo.QueueDatabase', 'U') IS NOT NULL DROP TABLE dbo.QueueDatabase;
            "
            $splatCleanupTempdb = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Database    = "tempdb"
                Query       = $cleanupTempdb
            }
            Invoke-DbaQuery @splatCleanupTempdb

            $testDbName = "dbatoolsci_maintenancesolution_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Name $testDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $testDbName
            $jobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($jobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $jobs.Name
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should error out and tell us our mistake" {
            $splatInstall = @{
                SqlInstance     = $TestConfig.InstanceMulti2
                Database        = $testDbName
                InstallJobs     = $true
                ReplaceExisting = $true
                Verify          = "ForceOn"
                BackupLocation  = "NUL"
                EnableException = $true
            }
            $installResult = { Install-DbaMaintenanceSolution @splatInstall } | Should -Throw -ExpectedMessage '*NUL*'
        }
    }

    # Ola checks sys.configurations in dbo.DatabaseBackup.
    # This should not impact the Agent Jobs, but it will not hurt to check.
    Context "Checksum tests when instance defaults to checksum on" {
        AfterEach {
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti2 -Query $jobStep.Command -NoExec -EnableException
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $checksumSettingInitial = (Get-DbaSpConfigure -SqlInstance $TestConfig.InstanceMulti2 -ConfigName BackupChecksumDefault).ConfiguredValue

            $splatConfigure = @{
                SqlInstance     = $TestConfig.InstanceMulti2
                ConfigName      = 'BackupChecksumDefault'
                Value           = 1
                WarningAction   = 'SilentlyContinue'
                EnableException = $false
            }
            Set-DbaSpConfigure @splatConfigure

            # Clean up any leftover test databases from previous runs
            $oldTestDbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Name -like "dbatoolsci_maintenancesolution_*"
            if ($oldTestDbs) {
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $oldTestDbs.Name
            }

            # Clean up any leftover Hallengren jobs
            $oldJobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($oldJobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $oldJobs.Name
            }

            # Clean up any leftover Hallengren procedures in tempdb from the first Context
            $cleanupTempdb = "
                IF OBJECT_ID('dbo.CommandExecute', 'P') IS NOT NULL DROP PROCEDURE dbo.CommandExecute;
                IF OBJECT_ID('dbo.DatabaseBackup', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseBackup;
                IF OBJECT_ID('dbo.DatabaseIntegrityCheck', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseIntegrityCheck;
                IF OBJECT_ID('dbo.IndexOptimize', 'P') IS NOT NULL DROP PROCEDURE dbo.IndexOptimize;
                IF OBJECT_ID('dbo.CommandLog', 'U') IS NOT NULL DROP TABLE dbo.CommandLog;
                IF OBJECT_ID('dbo.Queue', 'U') IS NOT NULL DROP TABLE dbo.Queue;
                IF OBJECT_ID('dbo.QueueDatabase', 'U') IS NOT NULL DROP TABLE dbo.QueueDatabase;
            "
            $splatCleanupTempdb = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Database    = "tempdb"
                Query       = $cleanupTempdb
            }
            Invoke-DbaQuery @splatCleanupTempdb

            $testDbName = "dbatoolsci_maintenancesolution_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Name $testDbName

            $splatInstall = @{
                SqlInstance      = $TestConfig.InstanceMulti2
                Database         = $testDbName
                InstallJobs      = $true
                ReplaceExisting  = $true
                CleanupTime      = 168
                ChangeBackupType = $false
                Compress         = "ForceOff"
                CopyOnly         = $false
                Verify           = "ForceOff"
                CheckSum         = "ForceOff"
            }
            $installResult = Install-DbaMaintenanceSolution @splatInstall

            # Verify installation succeeded before running tests
            # Skip tests if installation failed (eg. due to event log limitations on AppVeyor or SQL Agent not running)
            $script:installationSucceeded = $false
            if ($installResult) {
                $splatJobCheck = @{
                    SqlInstance = $TestConfig.InstanceMulti2
                }
                $fullBackupJob = Get-DbaAgentJob @splatJobCheck | Where-Object Name -eq "DatabaseBackup - USER_DATABASES - FULL"
                if ($fullBackupJob) {
                    $script:installationSucceeded = $true
                }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $testDbName
            $jobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($jobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $jobs.Name
            }

            # Throws if we already have the setting as we want it to be, so SilentlyContinue instead.
            $splatConfigure = @{
                SqlInstance     = $TestConfig.InstanceMulti2
                ConfigName      = 'BackupChecksumDefault'
                Value           = $checksumSettingInitial
                WarningAction   = 'SilentlyContinue'
                EnableException = $false
            }
            Set-DbaSpConfigure @splatConfigure

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should have CheckSum parameter set to N in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@CheckSum = 'N'"
        }
    }

    Context "Checksum tests when instance defaults to checksum off" {
        AfterEach {
            Invoke-DbaQuery -SqlInstance $TestConfig.InstanceMulti2 -Query $jobStep.Command -NoExec -EnableException
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $checksumSettingInitial = (Get-DbaSpConfigure -SqlInstance $TestConfig.InstanceMulti2 -ConfigName BackupChecksumDefault).ConfiguredValue
            # Throws if we already have the setting as we want it to be, so SilentlyContinue instead.
            $splatConfigure = @{
                SqlInstance     = $TestConfig.InstanceMulti2
                ConfigName      = 'BackupChecksumDefault'
                Value           = 0
                WarningAction   = 'SilentlyContinue'
                EnableException = $false
            }
            Set-DbaSpConfigure @splatConfigure

            # Clean up any leftover test databases from previous runs
            $oldTestDbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Name -like "dbatoolsci_maintenancesolution_*"
            if ($oldTestDbs) {
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $oldTestDbs.Name
            }

            # Clean up any leftover Hallengren jobs
            $oldJobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($oldJobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $oldJobs.Name
            }

            # Clean up any leftover Hallengren procedures in tempdb from the first Context
            $cleanupTempdb = "
                IF OBJECT_ID('dbo.CommandExecute', 'P') IS NOT NULL DROP PROCEDURE dbo.CommandExecute;
                IF OBJECT_ID('dbo.DatabaseBackup', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseBackup;
                IF OBJECT_ID('dbo.DatabaseIntegrityCheck', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseIntegrityCheck;
                IF OBJECT_ID('dbo.IndexOptimize', 'P') IS NOT NULL DROP PROCEDURE dbo.IndexOptimize;
                IF OBJECT_ID('dbo.CommandLog', 'U') IS NOT NULL DROP TABLE dbo.CommandLog;
                IF OBJECT_ID('dbo.Queue', 'U') IS NOT NULL DROP TABLE dbo.Queue;
                IF OBJECT_ID('dbo.QueueDatabase', 'U') IS NOT NULL DROP TABLE dbo.QueueDatabase;
            "
            $splatCleanupTempdb = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Database    = "tempdb"
                Query       = $cleanupTempdb
            }
            Invoke-DbaQuery @splatCleanupTempdb

            $testDbName = "dbatoolsci_maintenancesolution_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Name $testDbName

            $splatInstall = @{
                SqlInstance      = $TestConfig.InstanceMulti2
                Database         = $testDbName
                InstallJobs      = $true
                ReplaceExisting  = $true
                CleanupTime      = 168
                ChangeBackupType = $false
                Compress         = "ForceOff"
                CopyOnly         = $false
                Verify           = "ForceOff"
                CheckSum         = "ForceOn"
            }
            $installResult = Install-DbaMaintenanceSolution @splatInstall

            # Verify installation succeeded before running tests
            # Skip tests if installation failed (eg. due to event log limitations on AppVeyor or SQL Agent not running)
            $script:installationSucceeded = $false
            if ($installResult) {
                $splatJobCheck = @{
                    SqlInstance = $TestConfig.InstanceMulti2
                }
                $fullBackupJob = Get-DbaAgentJob @splatJobCheck | Where-Object Name -eq "DatabaseBackup - USER_DATABASES - FULL"
                if ($fullBackupJob) {
                    $script:installationSucceeded = $true
                }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $testDbName
            $jobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($jobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $jobs.Name
            }

            $splatConfigure = @{
                SqlInstance     = $TestConfig.InstanceMulti2
                ConfigName      = 'BackupChecksumDefault'
                Value           = $checksumSettingInitial
                WarningAction   = 'SilentlyContinue'
                EnableException = $false
            }
            Set-DbaSpConfigure @splatConfigure

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should have CheckSum parameter set to Y in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@CheckSum = 'Y'"
        }
    }

    Context "Defaults for unspecified parameters are as documentation says" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Clean up any leftover test databases from previous runs
            $oldTestDbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Name -like "dbatoolsci_maintenancesolution_*"
            if ($oldTestDbs) {
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $oldTestDbs.Name
            }

            # Clean up any leftover Hallengren jobs
            $oldJobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($oldJobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $oldJobs.Name
            }

            # Clean up any leftover Hallengren procedures in tempdb from the first Context
            $cleanupTempdb = "
                IF OBJECT_ID('dbo.CommandExecute', 'P') IS NOT NULL DROP PROCEDURE dbo.CommandExecute;
                IF OBJECT_ID('dbo.DatabaseBackup', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseBackup;
                IF OBJECT_ID('dbo.DatabaseIntegrityCheck', 'P') IS NOT NULL DROP PROCEDURE dbo.DatabaseIntegrityCheck;
                IF OBJECT_ID('dbo.IndexOptimize', 'P') IS NOT NULL DROP PROCEDURE dbo.IndexOptimize;
                IF OBJECT_ID('dbo.CommandLog', 'U') IS NOT NULL DROP TABLE dbo.CommandLog;
                IF OBJECT_ID('dbo.Queue', 'U') IS NOT NULL DROP TABLE dbo.Queue;
                IF OBJECT_ID('dbo.QueueDatabase', 'U') IS NOT NULL DROP TABLE dbo.QueueDatabase;
            "
            $splatCleanupTempdb = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Database    = "tempdb"
                Query       = $cleanupTempdb
            }
            Invoke-DbaQuery @splatCleanupTempdb

            $testDbName = "dbatoolsci_maintenancesolution_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Name $testDbName

            $splatInstall = @{
                SqlInstance      = $TestConfig.InstanceMulti2
                # We could test that the default database is master,
                # but that is currently enforced at the PowerShell level
                # so it could just be a unit test.
                Database         = $testDbName
                InstallJobs      = $true
                ReplaceExisting  = $true
                AutoScheduleJobs = "WeeklyFull"
            }
            $installResult = Install-DbaMaintenanceSolution @splatInstall

            # Verify installation succeeded before running tests
            # Skip tests if installation failed (eg. due to event log limitations on AppVeyor or SQL Agent not running)
            $script:installationSucceeded = $false
            if ($installResult) {
                $splatJobCheck = @{
                    SqlInstance = $TestConfig.InstanceMulti2
                }
                $fullBackupJob = Get-DbaAgentJob @splatJobCheck | Where-Object Name -eq "DatabaseBackup - USER_DATABASES - FULL"
                if ($fullBackupJob) {
                    $script:installationSucceeded = $true
                }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti2 -Database $testDbName
            $jobs = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 | Where-Object Description -match "hallengren"
            if ($jobs) {
                $null = Remove-DbaAgentJob -SqlInstance $TestConfig.InstanceMulti2 -Job $jobs.Name
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should NOT have Compress parameter in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Not -Match "@Compress"
        }

        It "Should have Verify parameter set to Y in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@Verify = 'Y'"
        }

        It "Should have CheckSum parameter set to Y in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $jobStep.Command | Should -Match "@CheckSum = 'Y'"
        }

        It "Should have StartTime set to 011500 in backup schedule" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $schedule = Get-DbaAgentSchedule -SqlInstance $TestConfig.InstanceMulti2
            # We do not make any promises about job names,
            # so checking for times is all we can do.
            $schedule.ActiveStartTimeOfDay |
                Where-Object { $_.Hours -eq 1 -and $_.Minutes -eq 15 } |
                Should -Not -BeNullOrEmpty
        }

        It "Should have BackupLocation parameter set to instance default in backup jobs" {
            if (-not $script:installationSucceeded) {
                Set-ItResult -Skipped -Because "Installation failed"
                return
            }
            $splatJobStep = @{
                SqlInstance = $TestConfig.InstanceMulti2
                Job         = "DatabaseBackup - USER_DATABASES - FULL"
            }
            $jobStep = Get-DbaAgentJobStep @splatJobStep
            $backupLocationSetting = (Get-DbaDefaultPath -SqlInstance $TestConfig.InstanceMulti2).Backup
            $jobStep.Command | Should -BeLike "*@Directory = *$backupLocationSetting*"
        }
    }

    Context "When the pipeline ends at the result" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $firstOnlyDbName = "dbatoolsci_maintfirst_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceMulti1 -Name $firstOnlyDbName
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # The command runs in a runspace of its own, created by the PowerShell API without a host. There
            # Write-Progress puts every record into Streams.Progress, so a bar that was never completed shows
            # as an Id whose last record is not a completed one. Select-Object -First 1 stops the command at
            # the result of the first instance. The runspace imports the manifest: an import of the psm1
            # without a command line skips the type data.
            $splatFirstOnlyInstall = @{
                SqlInstance = $TestConfig.InstanceMulti1
                Database    = $firstOnlyDbName
            }
            if ($TestConfig.SqlCred) {
                $splatFirstOnlyInstall.SqlCredential = $TestConfig.SqlCred
            }
            $firstOnlyRunspace = [runspacefactory]::CreateRunspace()
            $firstOnlyRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $firstOnlyRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $firstOnlyShell = [powershell]::Create()
            $firstOnlyShell.Runspace = $firstOnlyRunspace
            $firstOnlyResult = $firstOnlyShell.AddCommand("Install-DbaMaintenanceSolution").AddParameters($splatFirstOnlyInstall).AddCommand("Select-Object").AddParameter("First", 1).Invoke()
            $firstOnlyRecords = @($firstOnlyShell.Streams.Progress)
            $firstOnlyShell.Dispose()
            $firstOnlyRunspace.Dispose()
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceMulti1 -Database $firstOnlyDbName
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Installs the solution" {
            $firstOnlyResult.Results | Should -Be "Success"
        }

        It "Completes its progress bar" {
            # An Id stays on screen when its last record is not a completed one. Windows PowerShell completes its
            # own bar for loading modules with Id 0 as well, so a completed record somewhere is not enough.
            $openIds = $firstOnlyRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $firstOnlyRecords | Where-Object Activity -eq "Executing Install-DbaMaintenanceSolution" | Should -Not -BeNullOrEmpty
            $openIds | Should -BeNullOrEmpty
        }
    }

    Context "When the pipeline brings no instance" {
        BeforeAll {
            # An empty pipeline runs begin and end, but never process. The bar for -ReplaceExisting must not be
            # drawn where only process can complete it. -WhatIf keeps begin from downloading the solution. The
            # runspace without a host is the one of the context above.
            $emptyRunspace = [runspacefactory]::CreateRunspace()
            $emptyRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $emptyRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Where-Object ModuleType -eq "Script" | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $emptyShell = [powershell]::Create()
            $emptyShell.Runspace = $emptyRunspace
            $null = $emptyShell.AddScript("@() | Install-DbaMaintenanceSolution -Database master -ReplaceExisting -WhatIf").Invoke()
            $emptyRecords = @($emptyShell.Streams.Progress)
            $emptyErrors = @($emptyShell.Streams.Error)
            $emptyShell.Dispose()
            $emptyRunspace.Dispose()
        }

        It "Leaves no progress bar behind" {
            $emptyErrors | Should -BeNullOrEmpty
            $openIds = $emptyRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $openIds | Should -BeNullOrEmpty
        }
    }
}
