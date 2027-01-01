#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Invoke-DbaDbLogShipping",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "SourceSqlInstance",
                "DestinationSqlInstance",
                "SourceSqlCredential",
                "SourceCredential",
                "DestinationSqlCredential",
                "DestinationCredential",
                "Database",
                "SharedPath",
                "LocalPath",
                "BackupJob",
                "BackupRetention",
                "BackupSchedule",
                "BackupScheduleDisabled",
                "BackupScheduleFrequencyType",
                "BackupScheduleFrequencyInterval",
                "BackupScheduleFrequencySubdayType",
                "BackupScheduleFrequencySubdayInterval",
                "BackupScheduleFrequencyRelativeInterval",
                "BackupScheduleFrequencyRecurrenceFactor",
                "BackupScheduleStartDate",
                "BackupScheduleEndDate",
                "BackupScheduleStartTime",
                "BackupScheduleEndTime",
                "BackupThreshold",
                "CompressBackup",
                "CopyDestinationFolder",
                "CopyJob",
                "CopyRetention",
                "CopySchedule",
                "CopyScheduleDisabled",
                "CopyScheduleFrequencyType",
                "CopyScheduleFrequencyInterval",
                "CopyScheduleFrequencySubdayType",
                "CopyScheduleFrequencySubdayInterval",
                "CopyScheduleFrequencyRelativeInterval",
                "CopyScheduleFrequencyRecurrenceFactor",
                "CopyScheduleStartDate",
                "CopyScheduleEndDate",
                "CopyScheduleStartTime",
                "CopyScheduleEndTime",
                "DisconnectUsers",
                "FullBackupPath",
                "GenerateFullBackup",
                "HistoryRetention",
                "NoRecovery",
                "NoInitialization",
                "PrimaryMonitorServer",
                "PrimaryMonitorCredential",
                "PrimaryMonitorServerSecurityMode",
                "PrimaryThresholdAlertEnabled",
                "RestoreDataFolder",
                "RestoreLogFolder",
                "RestoreDelay",
                "RestoreAlertThreshold",
                "RestoreJob",
                "RestoreRetention",
                "RestoreSchedule",
                "RestoreScheduleDisabled",
                "RestoreScheduleFrequencyType",
                "RestoreScheduleFrequencyInterval",
                "RestoreScheduleFrequencySubdayType",
                "RestoreScheduleFrequencySubdayInterval",
                "RestoreScheduleFrequencyRelativeInterval",
                "RestoreScheduleFrequencyRecurrenceFactor",
                "RestoreScheduleStartDate",
                "RestoreScheduleEndDate",
                "RestoreScheduleStartTime",
                "RestoreScheduleEndTime",
                "RestoreThreshold",
                "SecondaryDatabasePrefix",
                "SecondaryDatabaseSuffix",
                "SecondaryMonitorServer",
                "SecondaryMonitorCredential",
                "SecondaryMonitorServerSecurityMode",
                "SecondaryThresholdAlertEnabled",
                "Standby",
                "StandbyDirectory",
                "UseExistingFullBackup",
                "UseBackupFolder",
                "IgnoreFileChecks",
                "AzureBaseUrl",
                "AzureCredential",
                "AddSecondary",
                "Force",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "When no database name is supplied" {
        It "Warns without eating an iteration of the caller's loop" {
            # The empty-database guard used to run Stop-Function -Continue without an enclosing loop -
            # the continue escaped the command and consumed an iteration of this very loop, so the
            # counter fell short. The log shipping helper functions carried the same defect and their
            # escapes bypassed this command's own catch blocks (#10638).
            $loopCount = 0
            foreach ($i in 1..3) {
                # The share is never touched: it only has to look like a UNC path so that the guards
                # before the database check pass, and IgnoreFileChecks skips the reachability test.
                # On CI $TestConfig.Temp is a local path and would trip the UNC form check instead.
                $splatEmptyDatabase = @{
                    SourceSqlInstance      = $TestConfig.InstanceHadr
                    DestinationSqlInstance = $TestConfig.InstanceHadr
                    Database               = ""
                    SharedPath             = "\\dbatoolsci\notashare"
                    IgnoreFileChecks       = $true
                    WarningAction          = "SilentlyContinue"
                }
                $null = Invoke-DbaDbLogShipping @splatEmptyDatabase
                $loopCount++
            }
            $loopCount | Should -Be 3
            $WarnVar | Should -BeLike "*Please supply a database*"
        }
    }

    Context "When a helper fails after the setup phases" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $primaryDatabase = "dbatoolsci_lsfail_$(Get-Random)"
            $secondaryDatabase = "$($primaryDatabase)_ls"
            $sharedPath = Join-Path -Path $TestConfig.Temp -ChildPath "dbatoolsci_lsfail_$(Get-Random)"
            $null = New-Item -Path $sharedPath -ItemType Directory
            # The copy destination has to exist and be passed explicitly: for a missing default
            # folder the command falls into a raw PromptForChoice, which a non-interactive session
            # cannot answer.
            $copyDestinationFolder = Join-Path -Path $sharedPath -ChildPath "copy"
            $null = New-Item -Path $copyDestinationFolder -ItemType Directory
            # The command accepts the shared path only in the form \\server\share. In the lab
            # $TestConfig.Temp is a share already. On CI it is a local folder on the runner, which
            # also hosts the instance, so the administrative share of the drive names the same
            # folder. The instance never has to read through that share: IgnoreFileChecks skips the
            # reachability test of the share, the full backup below is taken to the local path, and
            # the per-database subfolder is created by this session when the instance cannot see it.
            $sharedPathUnc = $sharedPath -replace "^(.):", "\\$env:COMPUTERNAME\`$1`$"

            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceHadr -Name $primaryDatabase -RecoveryModel Full
            # The full backup is taken here and passed via UseExistingFullBackup: letting the
            # command generate its own backup fails on this lab, because SQL Server cannot verify
            # the freshly created per-database subfolder below the share.
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceHadr -Database $primaryDatabase -Path $sharedPath -Type Full

            # The helper is the first call inside the primary region try block, so failing it
            # exercises the catch without creating log shipping metadata or agent jobs. Everything
            # before the helper - backup generation, restore of the secondary - runs for real.
            Mock -CommandName New-DbaLogShippingPrimaryDatabase -ModuleName dbatools -MockWith {
                throw "Simulated helper failure"
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceHadr -Database $primaryDatabase, $secondaryDatabase
            Remove-Item -Path $sharedPath -Recurse -Force -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Emits the failed status object instead of skipping it" {
            # Before the fix the catch around the primary helpers ran Stop-Function -Continue,
            # which advanced the per-database loop past the status object at the end of the
            # iteration: a helper failure returned nothing at all.
            $splatLogShipping = @{
                SourceSqlInstance       = $TestConfig.InstanceHadr
                DestinationSqlInstance  = $TestConfig.InstanceHadr
                Database                = $primaryDatabase
                SharedPath              = $sharedPathUnc
                IgnoreFileChecks        = $true
                CopyDestinationFolder   = $copyDestinationFolder
                UseExistingFullBackup   = $true
                SecondaryDatabaseSuffix = "_ls"
                WarningAction           = "SilentlyContinue"
            }
            $results = Invoke-DbaDbLogShipping @splatLogShipping

            $results | Should -Not -BeNullOrEmpty
            $results.Result | Should -Be "Failed"
            $results.Comment | Should -Be "Something went wrong setting up log shipping for primary instance"
            $results.PrimaryDatabase | Should -Be $primaryDatabase
            $WarnVar | Should -BeLike "*primary instance*"
            Should -Invoke -CommandName New-DbaLogShippingPrimaryDatabase -ModuleName dbatools -Times 1 -Exactly
        }
    }

    Context "When log shipping is set up" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The same setup as in the context above, without the failing helper: every helper runs for real
            $setupDatabase = "dbatoolsci_lssetup_$(Get-Random)"
            $setupSecondary = "$($setupDatabase)_ls"
            $setupPath = Join-Path -Path $TestConfig.Temp -ChildPath "dbatoolsci_lssetup_$(Get-Random)"
            $null = New-Item -Path $setupPath -ItemType Directory
            $setupCopyFolder = Join-Path -Path $setupPath -ChildPath "copy"
            $null = New-Item -Path $setupCopyFolder -ItemType Directory
            $setupPathUnc = $setupPath -replace "^(.):", "\\$env:COMPUTERNAME\`$1`$"

            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceHadr -Name $setupDatabase -RecoveryModel Full
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceHadr -Database $setupDatabase -Path $setupPath -Type Full

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatSetup = @{
                SourceSqlInstance       = $TestConfig.InstanceHadr
                DestinationSqlInstance  = $TestConfig.InstanceHadr
                Database                = $setupDatabase
                SharedPath              = $setupPathUnc
                IgnoreFileChecks        = $true
                CopyDestinationFolder   = $setupCopyFolder
                UseExistingFullBackup   = $true
                SecondaryDatabaseSuffix = "_ls"
            }
            $setupResults = Invoke-DbaDbLogShipping @splatSetup
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $splatRemoveLogShipping = @{
                PrimarySqlInstance      = $TestConfig.InstanceHadr
                SecondarySqlInstance    = $TestConfig.InstanceHadr
                Database                = $setupDatabase
                RemoveSecondaryDatabase = $true
            }
            $null = Remove-DbaDbLogShipping @splatRemoveLogShipping
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceHadr -Database $setupDatabase, $setupSecondary
            Remove-Item -Path $setupPath -Recurse -Force -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Returns one successful result" {
            # Counts the output itself, $setupResults.Result would skip a $null written by the helpers
            @($setupResults).Count | Should -Be 1
            $setupResults.Result | Should -Be "Success"
            $setupResults.PrimaryDatabase | Should -Be $setupDatabase
        }
    }

    Context "When the monitor server is accessed with a SQL Server login" {
        BeforeDiscovery {
            $monitorSides = @(
                @{ MonitorSide = "Primary" }
                @{ MonitorSide = "Secondary" }
            )
        }

        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $monitorDatabase = "dbatoolsci_lsmonitor_$(Get-Random)"
            $monitorLogin = "dbatoolsci_o'monitor$(Get-Random)"
            $passwordMarker = "secret$(Get-Random)"
            $monitorPath = Join-Path -Path $TestConfig.Temp -ChildPath "dbatoolsci_lsmonitor_$(Get-Random)"
            $monitorCopyFolder = Join-Path -Path $monitorPath -ChildPath "copy"
            # The folders of the database are created here and not by the command, because SQL Server does
            # not see a new folder on a share for some seconds when the command looked for it before.
            $null = New-Item -Path "$monitorPath\$monitorDatabase", "$monitorCopyFolder\$monitorDatabase" -ItemType Directory

            $splatMonitorDatabase = @{
                SqlInstance   = $TestConfig.InstanceHadr
                Name          = $monitorDatabase
                RecoveryModel = "Full"
            }
            $null = New-DbaDatabase @splatMonitorDatabase
            $splatMonitorBackup = @{
                SqlInstance = $TestConfig.InstanceHadr
                Database    = $monitorDatabase
                Path        = $monitorPath
                Type        = "Full"
            }
            $null = Backup-DbaDatabase @splatMonitorBackup

            # SQL Server takes itself for a remote monitor server when the name is not its own one. Then it
            # creates a linked server and has to log in. Since SQL Server 2025 this connection is encrypted
            # and needs a trusted certificate, so there the instance is its own monitor server.
            $monitorServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceHadr
            $loginLiteral = "N'" + $monitorLogin.Replace("'", "''") + "'"
            $linkQuery = @"
SELECT s.name
FROM sys.servers AS s INNER JOIN sys.linked_logins AS l ON l.server_id = s.server_id
WHERE s.name LIKE N'LOGSHIPLINK%' AND l.remote_name = $loginLiteral
"@
            $monitorNames = $monitorServer.Query("SELECT @@SERVERNAME AS ServerName, @@SERVICENAME AS ServiceName")
            $remoteMonitorName = "localhost\$($monitorNames.ServiceName)" -replace "\\MSSQLSERVER$"
            $usesRemoteMonitor = $monitorServer.VersionMajor -lt 17
            $monitorName = if ($usesRemoteMonitor) { $remoteMonitorName } else { $monitorNames.ServerName }

            $securePassword = ConvertTo-SecureString -String "o'$passwordMarker" -AsPlainText -Force
            $wrongPassword = ConvertTo-SecureString -String "wrong'$passwordMarker" -AsPlainText -Force
            $monitorCredential = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList $monitorLogin, $securePassword
            $wrongCredential = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList $monitorLogin, $wrongPassword
            # The login has no user in master, which the command does not need
            $splatMonitorLogin = @{
                SqlInstance    = $TestConfig.InstanceHadr
                Login          = $monitorLogin
                SecurePassword = $securePassword
            }
            $null = New-DbaLogin @splatMonitorLogin
            $splatMonitorRole = @{
                SqlInstance = $TestConfig.InstanceHadr
                ServerRole  = "sysadmin"
                Login       = $monitorLogin
            }
            $null = Add-DbaServerRoleMember @splatMonitorRole

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatMonitor = @{
                SourceSqlInstance                  = $TestConfig.InstanceHadr
                DestinationSqlInstance             = $TestConfig.InstanceHadr
                Database                           = $monitorDatabase
                SharedPath                         = $monitorPath -replace "^(.):", "\\$env:COMPUTERNAME\`$1`$"
                IgnoreFileChecks                   = $true
                CopyDestinationFolder              = $monitorCopyFolder
                UseExistingFullBackup              = $true
                BackupJob                          = "dbatoolsci_o'backup_"
                CopyJob                            = "dbatoolsci_o'copy_"
                RestoreJob                         = "dbatoolsci_o'restore_"
                SecondaryDatabaseSuffix            = "_missing"
                PrimaryMonitorServer               = $monitorName
                PrimaryMonitorServerSecurityMode   = 0
                PrimaryMonitorCredential           = $wrongCredential
                SecondaryMonitorServer             = $monitorName
                SecondaryMonitorServerSecurityMode = 0
                SecondaryMonitorCredential         = $wrongCredential
                WarningAction                      = "SilentlyContinue"
            }

            $missingResults = @{ }
            $missingWarnings = @{ }
            foreach ($side in "Primary", "Secondary") {
                $splatMissing = $splatMonitor.Clone()
                $splatMissing.Remove("$($side)MonitorCredential")
                $missingResults[$side] = Invoke-DbaDbLogShipping @splatMissing
                $missingWarnings[$side] = $WarnVar
            }

            $splatMonitor.SecondaryDatabaseSuffix = "_failed"
            $splatMonitor.PrimaryMonitorServer = $remoteMonitorName
            $failedResult = Invoke-DbaDbLogShipping @splatMonitor
            $failedWarning = $WarnVar

            $splatMonitor.SecondaryDatabaseSuffix = "_ls"
            $splatMonitor.PrimaryMonitorServer = $monitorName
            $splatMonitor.PrimaryMonitorCredential = $monitorCredential
            $splatMonitor.SecondaryMonitorCredential = $monitorCredential
            $monitorResult = Invoke-DbaDbLogShipping @splatMonitor
            $monitorWarning = $WarnVar
            $logMessages = Get-DbatoolsLog
            $monitorLinks = $monitorServer.Query($linkQuery).name
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            try {
                # Also after a setup that failed halfway: the primary part is configured first
                $configuredQuery = "SELECT primary_database FROM msdb.dbo.log_shipping_primary_databases WHERE primary_database = N'$monitorDatabase'"
                if ($monitorServer.Query($configuredQuery)) {
                    $splatRemoveMonitor = @{
                        PrimarySqlInstance      = $TestConfig.InstanceHadr
                        SecondarySqlInstance    = $TestConfig.InstanceHadr
                        Database                = $monitorDatabase
                        RemoveSecondaryDatabase = $true
                    }
                    $null = Remove-DbaDbLogShipping @splatRemoveMonitor
                }
                $monitorDatabases = $monitorDatabase, "$($monitorDatabase)_missing", "$($monitorDatabase)_failed", "$($monitorDatabase)_ls"
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceHadr -Database $monitorDatabases
            } finally {
                # The login is a sysadmin, so it is removed in any case. SQL Server keeps the linked server to
                # the monitor server, with an open connection of the login.
                try {
                    foreach ($monitorLink in $monitorServer.Query($linkQuery).name) {
                        $splatRemoveLink = @{
                            SqlInstance  = $TestConfig.InstanceHadr
                            LinkedServer = $monitorLink
                            Force        = $true
                        }
                        $null = Remove-DbaLinkedServer @splatRemoveLink
                    }
                } finally {
                    # Also when a linked server could not be found or removed, which throws here.
                    Remove-Item -Path $monitorPath -Recurse -Force -ErrorAction SilentlyContinue
                    $splatRemoveLogin = @{
                        SqlInstance = $TestConfig.InstanceHadr
                        Login       = $monitorLogin
                        Force       = $true
                    }
                    $null = Remove-DbaLogin @splatRemoveLogin
                }
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Fails before the restore when the credential for the <MonitorSide> monitor server is missing" -ForEach $monitorSides {
            @($missingResults[$MonitorSide]).Count | Should -Be 1
            $missingResults[$MonitorSide].Result | Should -Be "Failed"
            $missingResults[$MonitorSide].Comment | Should -Be "The $($MonitorSide)MonitorCredential cannot be empty"
            $missingWarnings[$MonitorSide] | Should -BeLike "*The $($MonitorSide)MonitorCredential cannot be empty*"
            Get-DbaDatabase -SqlInstance $TestConfig.InstanceHadr -Database "$($monitorDatabase)_missing" | Should -BeNullOrEmpty
        }

        It "Sets up log shipping when the login, the password and the job names contain an apostrophe" {
            $monitorWarning | Should -BeNullOrEmpty
            @($monitorResult).Count | Should -Be 1
            $monitorResult.Result | Should -Be "Success"
        }

        It "Uses SQL Server authentication for the security mode 0" {
            $securityModeQuery = @"
SELECT monitor_server_security_mode FROM msdb.dbo.log_shipping_primary_databases WHERE primary_database = N'$monitorDatabase'
UNION ALL
SELECT monitor_server_security_mode FROM msdb.dbo.log_shipping_secondary WHERE primary_database = N'$monitorDatabase'
"@
            $securityModes = $monitorServer.Query($securityModeQuery).monitor_server_security_mode
            $securityModes | Should -Be $false, $false
        }

        It "Connects to the monitor server with the login" {
            if (-not $usesRemoteMonitor) {
                Set-ItResult -Skipped -Because "the command cannot pass the connection options that SQL Server 2025 needs without a trusted certificate"
            }
            @($monitorLinks).Count | Should -Be 1
            $monitorLinks | Should -BeLike "LOGSHIPLINK_LOCALHOST*"
        }

        It "Does not write the password to the log" {
            foreach ($helperName in "New-DbaLogShippingPrimaryDatabase", "New-DbaLogShippingSecondaryPrimary") {
                $helperMessages = ($logMessages | Where-Object FunctionName -eq $helperName).Message
                $helperMessages | Where-Object { $PSItem -like "*@monitor_server_password = N'[*][*]*" } | Should -Not -BeNullOrEmpty -Because "$helperName logs its query"
            }
            @($logMessages | Where-Object { "$($PSItem.Message)" -like "*$passwordMarker*" }).Count | Should -Be 0
        }

        It "Does not show the password in the warning when the setup fails" {
            $failedResult.Result | Should -Be "Failed"
            @($failedWarning | Where-Object { $PSItem -like "*@monitor_server_password = N'[*][*]*" }).Count | Should -Be 1
            @($failedWarning | Where-Object { $PSItem -like "*$passwordMarker*" }).Count | Should -Be 0
        }
    }
}
