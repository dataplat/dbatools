#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Start-DbaMigration",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "Source",
                "Destination",
                "Credential",
                "DetachAttach",
                "Reattach",
                "BackupRestore",
                "SharedPath",
                "WithReplace",
                "NoRecovery",
                "SetSourceReadOnly",
                "SetSourceOffline",
                "ReuseSourceFolderStructure",
                "IncludeSupportDbs",
                "SourceSqlCredential",
                "DestinationSqlCredential",
                "Exclude",
                "DisableJobsOnDestination",
                "DisableJobsOnSource",
                "ExcludeSaRename",
                "UseLastBackup",
                "KeepCDC",
                "KeepReplication",
                "Continue",
                "ExcludePassword",
                "Force",
                "AzureCredential",
                "MasterKeyPassword",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    Context "Dedicated admin connection handling" {
        It "Stops before copying credentials when the dedicated admin connection cannot be opened" {
            InModuleScope dbatools {
                $functionNames = @(
                    "Connect-DbaInstance",
                    "Copy-DbaCredential",
                    "Disconnect-DbaInstance",
                    "Stop-Function",
                    "Test-FunctionInterrupt",
                    "Write-Message",
                    "Write-ProgressHelper"
                )
                $originalFunctions = @{ }
                foreach ($functionName in $functionNames) {
                    if (Test-Path "Function:\$functionName") {
                        $originalFunctions[$functionName] = (Get-Item -Path "Function:\$functionName").ScriptBlock
                    }
                }

                try {
                    function Test-FunctionInterrupt { $false }
                    function Write-Message { }
                    function Write-ProgressHelper { }
                    function Disconnect-DbaInstance { }
                    function Stop-Function {
                        param(
                            $Message
                        )
                        $script:stopMessages += $Message
                    }
                    function Copy-DbaCredential { $script:credentialCopied = $true }
                    function Connect-DbaInstance {
                        param(
                            $SqlInstance,
                            $SqlCredential,
                            [switch]$DedicatedAdminConnection
                        )

                        if ($DedicatedAdminConnection) {
                            $script:connectCalls += "Dac"
                            return $null
                        }

                        $script:connectCalls += "Normal"
                        [PSCustomObject]@{
                            DomainInstanceName = "sql1"
                        }
                    }

                    $script:connectCalls = @()
                    $script:stopMessages = @()
                    $script:credentialCopied = $false
                    $excludeForCredentialOnly = @(
                        "Databases",
                        "Logins",
                        "AgentServer",
                        "LinkedServers",
                        "SpConfigure",
                        "CentralManagementServer",
                        "DatabaseMail",
                        "SysDbUserObjects",
                        "SystemTriggers",
                        "BackupDevices",
                        "Audits",
                        "Endpoints",
                        "ExtendedEvents",
                        "PolicyManagement",
                        "ResourceGovernor",
                        "ServerAuditSpecifications",
                        "CustomErrors",
                        "ServerRoles",
                        "DataCollector",
                        "StartupProcedures",
                        "ExtendedStoredProcedures",
                        "AgentServerProperties",
                        "MasterCertificates",
                        "SsisCatalog"
                    )

                    $null = Start-DbaMigration -Source "sql1" -Destination "sql2" -Exclude $excludeForCredentialOnly
                    ($script:stopMessages -join ",") | Should -BeLike "Could not open a dedicated admin connection (DAC) to sql1, which is needed to decrypt the passwords.*Use -ExcludePassword to skip the passwords, or read them over a DAC on the host*commands.passworddecryption.dac -Value Local"
                    ($script:connectCalls -join ",") | Should -Be "Dac"
                    $script:credentialCopied | Should -BeFalse
                } finally {
                    foreach ($functionName in $functionNames) {
                        if ($originalFunctions.ContainsKey($functionName)) {
                            Set-Item -Path "Function:\$functionName" -Value $originalFunctions[$functionName]
                        } else {
                            Remove-Item -Path "Function:\$functionName" -ErrorAction Ignore
                        }
                    }
                }
            }
        }

        It "Stops before copying credentials when the normal source connection cannot be opened" {
            InModuleScope dbatools {
                $functionNames = @(
                    "Connect-DbaInstance",
                    "Copy-DbaCredential",
                    "Disconnect-DbaInstance",
                    "Stop-Function",
                    "Test-FunctionInterrupt",
                    "Write-Message",
                    "Write-ProgressHelper"
                )
                $originalFunctions = @{ }
                foreach ($functionName in $functionNames) {
                    if (Test-Path "Function:\$functionName") {
                        $originalFunctions[$functionName] = (Get-Item -Path "Function:\$functionName").ScriptBlock
                    }
                }

                try {
                    function Test-FunctionInterrupt { $false }
                    function Write-Message { }
                    function Write-ProgressHelper { }
                    function Disconnect-DbaInstance { }
                    function Stop-Function {
                        param(
                            $Message
                        )
                        $script:stopMessages += $Message
                    }
                    function Copy-DbaCredential { $script:credentialCopied = $true }
                    function Connect-DbaInstance {
                        param(
                            $SqlInstance,
                            $SqlCredential,
                            [switch]$DedicatedAdminConnection
                        )

                        if ($DedicatedAdminConnection) {
                            $script:connectCalls += "Dac"
                        } else {
                            $script:connectCalls += "Normal"
                        }

                        return $null
                    }

                    $script:connectCalls = @()
                    $script:stopMessages = @()
                    $script:credentialCopied = $false
                    $excludeForCredentialOnly = @(
                        "Databases",
                        "Logins",
                        "AgentServer",
                        "LinkedServers",
                        "SpConfigure",
                        "CentralManagementServer",
                        "DatabaseMail",
                        "SysDbUserObjects",
                        "SystemTriggers",
                        "BackupDevices",
                        "Audits",
                        "Endpoints",
                        "ExtendedEvents",
                        "PolicyManagement",
                        "ResourceGovernor",
                        "ServerAuditSpecifications",
                        "CustomErrors",
                        "ServerRoles",
                        "DataCollector",
                        "StartupProcedures",
                        "ExtendedStoredProcedures",
                        "AgentServerProperties",
                        "MasterCertificates",
                        "SsisCatalog"
                    )

                    $null = Start-DbaMigration -Source "sql1" -Destination "sql2" -Exclude $excludeForCredentialOnly -ExcludePassword
                    ($script:stopMessages -join ",") | Should -Be "Could not connect to source instance sql1."
                    ($script:connectCalls -join ",") | Should -Be "Normal"
                    $script:credentialCopied | Should -BeFalse
                } finally {
                    foreach ($functionName in $functionNames) {
                        if ($originalFunctions.ContainsKey($functionName)) {
                            Set-Item -Path "Function:\$functionName" -Value $originalFunctions[$functionName]
                        } else {
                            Remove-Item -Path "Function:\$functionName" -ErrorAction Ignore
                        }
                    }
                }
            }
        }
    }

    Context "SSIS catalog integration" {
        It "Skips SSIS catalog migration when the source instance has no SSISDB catalog" {
            InModuleScope dbatools {
                $functionNames = @(
                    "Connect-DbaInstance",
                    "Copy-DbaSsisCatalog",
                    "Stop-Function",
                    "Test-FunctionInterrupt",
                    "Write-Message",
                    "Write-ProgressHelper"
                )
                $originalFunctions = @{ }
                foreach ($functionName in $functionNames) {
                    if (Test-Path "Function:\$functionName") {
                        $originalFunctions[$functionName] = (Get-Item -Path "Function:\$functionName").ScriptBlock
                    }
                }

                try {
                    function Test-FunctionInterrupt { $false }
                    function Write-ProgressHelper { }
                    function Stop-Function {
                        param(
                            $Message
                        )
                        $script:stopMessages += $Message
                    }
                    function Write-Message {
                        param(
                            $Level,
                            $Message
                        )
                        $script:messages += "${Level}:$Message"
                    }
                    function Copy-DbaSsisCatalog { $script:ssisCopied = $true }
                    function Connect-DbaInstance {
                        param(
                            $SqlInstance,
                            $SqlCredential,
                            [switch]$DedicatedAdminConnection
                        )

                        if ($DedicatedAdminConnection) {
                            throw "Dedicated admin connection should not be requested."
                        }

                        [PSCustomObject]@{
                            DomainInstanceName = "sql1"
                            VersionMajor       = 10
                            Databases          = @{ }
                        }
                    }

                    $script:messages = @()
                    $script:ssisCopied = $false
                    $script:stopMessages = @()
                    $excludeForSsisOnly = @(
                        "Databases",
                        "Logins",
                        "AgentServer",
                        "Credentials",
                        "LinkedServers",
                        "SpConfigure",
                        "CentralManagementServer",
                        "DatabaseMail",
                        "SysDbUserObjects",
                        "SystemTriggers",
                        "BackupDevices",
                        "Audits",
                        "Endpoints",
                        "ExtendedEvents",
                        "PolicyManagement",
                        "ResourceGovernor",
                        "ServerAuditSpecifications",
                        "CustomErrors",
                        "ServerRoles",
                        "DataCollector",
                        "StartupProcedures",
                        "ExtendedStoredProcedures",
                        "AgentServerProperties",
                        "MasterCertificates"
                    )

                    $null = Start-DbaMigration -Source "sql1" -Destination "sql2" -Exclude $excludeForSsisOnly
                    $script:ssisCopied | Should -BeFalse
                    $script:stopMessages | Should -BeNullOrEmpty
                    @($script:messages | Where-Object { $PSItem -like "*Skipping SSIS catalog migration*" }).Count | Should -Be 1
                } finally {
                    foreach ($functionName in $functionNames) {
                        if ($originalFunctions.ContainsKey($functionName)) {
                            Set-Item -Path "Function:\$functionName" -Value $originalFunctions[$functionName]
                        } else {
                            Remove-Item -Path "Function:\$functionName" -ErrorAction Ignore
                        }
                    }
                }
            }
        }

        It "Calls Copy-DbaSsisCatalog when the source instance has an SSISDB catalog" {
            InModuleScope dbatools {
                $functionNames = @(
                    "Connect-DbaInstance",
                    "Copy-DbaSsisCatalog",
                    "Stop-Function",
                    "Test-FunctionInterrupt",
                    "Write-Message",
                    "Write-ProgressHelper"
                )
                $originalFunctions = @{ }
                foreach ($functionName in $functionNames) {
                    if (Test-Path "Function:\$functionName") {
                        $originalFunctions[$functionName] = (Get-Item -Path "Function:\$functionName").ScriptBlock
                    }
                }

                try {
                    function Test-FunctionInterrupt { $false }
                    function Write-ProgressHelper { }
                    function Stop-Function {
                        param(
                            $Message
                        )
                        $script:stopMessages += $Message
                    }
                    function Write-Message {
                        param(
                            $Level,
                            $Message
                        )
                        $script:messages += "${Level}:$Message"
                    }
                    function Copy-DbaSsisCatalog {
                        param(
                            $Source,
                            $Destination,
                            $DestinationSqlCredential,
                            [switch]$Force
                        )

                        $script:ssisCalls += [PSCustomObject]@{
                            Source                   = $Source
                            Destination              = $Destination
                            DestinationSqlCredential = $DestinationSqlCredential
                            Force                    = $Force.IsPresent
                        }
                    }
                    function Connect-DbaInstance {
                        param(
                            $SqlInstance,
                            $SqlCredential,
                            [switch]$DedicatedAdminConnection
                        )

                        if ($DedicatedAdminConnection) {
                            throw "Dedicated admin connection should not be requested."
                        }

                        [PSCustomObject]@{
                            DomainInstanceName = "sql1"
                            VersionMajor       = 15
                            Databases          = @{
                                SSISDB = [PSCustomObject]@{
                                    Name = "SSISDB"
                                }
                            }
                        }
                    }

                    $script:messages = @()
                    $script:ssisCalls = @()
                    $script:stopMessages = @()
                    $excludeForSsisOnly = @(
                        "Databases",
                        "Logins",
                        "AgentServer",
                        "Credentials",
                        "LinkedServers",
                        "SpConfigure",
                        "CentralManagementServer",
                        "DatabaseMail",
                        "SysDbUserObjects",
                        "SystemTriggers",
                        "BackupDevices",
                        "Audits",
                        "Endpoints",
                        "ExtendedEvents",
                        "PolicyManagement",
                        "ResourceGovernor",
                        "ServerAuditSpecifications",
                        "CustomErrors",
                        "ServerRoles",
                        "DataCollector",
                        "StartupProcedures",
                        "ExtendedStoredProcedures",
                        "AgentServerProperties",
                        "MasterCertificates"
                    )

                    $null = Start-DbaMigration -Source "sql1" -Destination "sql2" -Exclude $excludeForSsisOnly
                    $script:stopMessages | Should -BeNullOrEmpty
                    @($script:ssisCalls).Count | Should -Be 1
                    $script:ssisCalls[0].Source.VersionMajor | Should -Be 15
                    $script:ssisCalls[0].Destination | Should -Be "sql2"
                    @($script:messages | Where-Object { $PSItem -like "*Migrating SSIS catalog" }).Count | Should -Be 1
                } finally {
                    foreach ($functionName in $functionNames) {
                        if ($originalFunctions.ContainsKey($functionName)) {
                            Set-Item -Path "Function:\$functionName" -Value $originalFunctions[$functionName]
                        } else {
                            Remove-Item -Path "Function:\$functionName" -ErrorAction Ignore
                        }
                    }
                }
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
        # To test migration functionality, we need databases on the source instance that can be migrated to the destination.
        # We'll create test databases with unique names to avoid conflicts.

        # Set variables. They are available in all the It blocks.
        $random = Get-Random
        $startmigrationrestoredb = "dbatoolsci_startmigrationrestore$random"
        $startmigrationrestoredb2 = "dbatoolsci_startmigrationrestoreother$random"
        $detachattachdb = "dbatoolsci_detachattach$random"

        # Clean up any existing databases with these names first
        Remove-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Database $startmigrationrestoredb, $detachattachdb, $startmigrationrestoredb2 -ErrorAction SilentlyContinue

        # Create the test databases on InstanceCopy2 first
        $splatInstanceCopy2 = @{
            SqlInstance = $TestConfig.InstanceCopy2
            Query       = "CREATE DATABASE $startmigrationrestoredb2; ALTER DATABASE $startmigrationrestoredb2 SET AUTO_CLOSE OFF WITH ROLLBACK IMMEDIATE"
        }
        Invoke-DbaQuery @splatInstanceCopy2

        # Create the test databases on InstanceCopy1
        $splatInstanceCopy1Db1 = @{
            SqlInstance = $TestConfig.InstanceCopy1
            Query       = "CREATE DATABASE $startmigrationrestoredb; ALTER DATABASE $startmigrationrestoredb SET AUTO_CLOSE OFF WITH ROLLBACK IMMEDIATE"
        }
        Invoke-DbaQuery @splatInstanceCopy1Db1

        $splatInstanceCopy1Db2 = @{
            SqlInstance = $TestConfig.InstanceCopy1
            Query       = "CREATE DATABASE $detachattachdb; ALTER DATABASE $detachattachdb SET AUTO_CLOSE OFF WITH ROLLBACK IMMEDIATE"
        }
        Invoke-DbaQuery @splatInstanceCopy1Db2

        $splatInstanceCopy1Db3 = @{
            SqlInstance = $TestConfig.InstanceCopy1
            Query       = "CREATE DATABASE $startmigrationrestoredb2; ALTER DATABASE $startmigrationrestoredb2 SET AUTO_CLOSE OFF WITH ROLLBACK IMMEDIATE"
        }
        Invoke-DbaQuery @splatInstanceCopy1Db3

        # Set database owners
        $splatDbOwner = @{
            SqlInstance = $TestConfig.InstanceCopy1
            Database    = $startmigrationrestoredb, $detachattachdb
            TargetLogin = "sa"
        }
        $null = Set-DbaDbOwner @splatDbOwner

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created objects.
        Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -ExcludeSystem | Remove-DbaDatabase

        # Remove the backup directory.
        Remove-Item -Path $backupPath -Recurse

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context  "When using backup restore method" {
        BeforeAll {
            $splatMigration = @{
                Force         = $true
                Source        = $TestConfig.InstanceCopy1
                Destination   = $TestConfig.InstanceCopy2
                BackupRestore = $true
                SharedPath    = $backupPath
                Exclude       = "Logins", "SpConfigure", "SysDbUserObjects", "AgentServer", "CentralManagementServer", "ExtendedEvents", "PolicyManagement", "ResourceGovernor", "Endpoints", "ServerAuditSpecifications", "Audits", "LinkedServers", "SystemTriggers", "DataCollector", "DatabaseMail", "BackupDevices", "Credentials"
            }
            $migrationResults = Start-DbaMigration @splatMigration
        }

        It "Should return at least one result" {
            $migrationResults | Should -Not -BeNullOrEmpty
        }

        It "Should copy databases successfully" {
            $databaseResults = $migrationResults | Where-Object Type -eq "Database"
            $databaseResults | Should -Not -BeNullOrEmpty
            $successfulResults = $databaseResults | Where-Object Status -eq "Successful"
            $successfulResults | Should -Not -BeNullOrEmpty
        }

        It "Should retain database properties after migration" {
            $sourceDbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database $startmigrationrestoredb2
            $destDbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy2 -Database $startmigrationrestoredb2

            $sourceDbs.Name | Should -Not -BeNullOrEmpty
            $destDbs.Name | Should -Not -BeNullOrEmpty
            # Compare database properties
            $sourceDbs.Name | Should -Be $destDbs.Name
            $sourceDbs.RecoveryModel | Should -Be $destDbs.RecoveryModel
            $sourceDbs.Status | Should -Be $destDbs.Status
            $sourceDbs.Owner | Should -Be $destDbs.Owner
        }
    }

    Context "When using last backup method" {
        BeforeAll {
            # Create backups first
            $backupResults = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -ExcludeSystem | Backup-DbaDatabase -BackupDirectory $backupPath

            $splatLastBackup = @{
                Force         = $true
                Source        = $TestConfig.InstanceCopy1
                Destination   = $TestConfig.InstanceCopy2
                UseLastBackup = $true
                # Excluding MasterCertificates to avoid this warning: [Copy-DbaDbCertificate] The SQL Server service account (NT Service\MSSQL$SQLInstanceCopy1) for CLIENT\SQLInstanceCopy1 does not have access to
                Exclude       = "Logins", "SpConfigure", "SysDbUserObjects", "AgentServer", "CentralManagementServer", "ExtendedEvents", "PolicyManagement", "ResourceGovernor", "Endpoints", "ServerAuditSpecifications", "Audits", "LinkedServers", "SystemTriggers", "DataCollector", "DatabaseMail", "BackupDevices", "Credentials", "StartupProcedures", "MasterCertificates"
            }
            $lastBackupResults = Start-DbaMigration @splatLastBackup
        }

        It "Should return at least one result" {
            $lastBackupResults | Should -Not -BeNullOrEmpty
        }

        It "Should copy databases successfully" {
            $databaseResults = $lastBackupResults | Where-Object Type -eq "Database"
            $databaseResults | Should -Not -BeNullOrEmpty
            $successfulResults = $databaseResults | Where-Object Status -eq "Successful"
            $successfulResults | Should -Not -BeNullOrEmpty
        }

        It "Should retain database properties after migration" {
            $sourceDbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database $startmigrationrestoredb2
            $destDbs = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy2 -Database $startmigrationrestoredb2

            $sourceDbs.Name | Should -Not -BeNullOrEmpty
            $destDbs.Name | Should -Not -BeNullOrEmpty
            # Compare database properties
            $sourceDbs.Name | Should -Be $destDbs.Name
            $sourceDbs.RecoveryModel | Should -Be $destDbs.RecoveryModel
            $sourceDbs.Status | Should -Be $destDbs.Status
            $sourceDbs.Owner | Should -Be $destDbs.Owner
        }
    }

    # Before the next context, which leaves databases of the source offline
    Context "When the owner of a TRUSTWORTHY database gets its login after the databases" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $trustDb = "dbatoolsci_migrationtrust$random"
            $trustOwner = "dbatoolsci_migrationowner$random"
            $splatTrustLogin = @{
                SqlInstance    = $TestConfig.InstanceCopy1
                Login          = $trustOwner
                SecurePassword = ConvertTo-SecureString "P@ssw0rd$random!" -AsPlainText -Force
            }
            $null = New-DbaLogin @splatTrustLogin
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query "CREATE DATABASE $trustDb"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query "ALTER AUTHORIZATION ON DATABASE::$trustDb TO $trustOwner; ALTER DATABASE $trustDb SET TRUSTWORTHY ON"

            # The migration copies every login of the source. Here only the owner of the database is copied.
            $global:dbatoolsciTrustLogin = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy2
                Login       = $trustOwner
            }
            $realCopyLogin = Get-Command -Name Copy-DbaLogin -Module dbatools
            $global:dbatoolsciCopyLogin = $realCopyLogin.ScriptBlock
            Mock -CommandName Copy-DbaLogin -ModuleName dbatools -MockWith {
                $splatOwnerOnly = $global:dbatoolsciTrustLogin
                & $global:dbatoolsciCopyLogin @splatOwnerOnly
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatTrustMigration = @{
                Force         = $true
                Source        = $TestConfig.InstanceCopy1
                Destination   = $TestConfig.InstanceCopy2
                BackupRestore = $true
                SharedPath    = $backupPath
                Exclude       = "SpConfigure", "SysDbUserObjects", "AgentServer", "CentralManagementServer", "ExtendedEvents", "PolicyManagement", "ResourceGovernor", "Endpoints", "ServerAuditSpecifications", "Audits", "LinkedServers", "SystemTriggers", "DataCollector", "DatabaseMail", "BackupDevices", "Credentials", "StartupProcedures", "MasterCertificates", "CustomErrors", "ServerRoles", "ExtendedStoredProcedures", "SsisCatalog"
                WarningAction = "SilentlyContinue"
            }
            $trustResults = Start-DbaMigration @splatTrustMigration
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Database $trustDb
            $null = Get-DbaLogin -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Login $trustOwner | Remove-DbaLogin
            Remove-Variable -Name dbatoolsciTrustLogin, dbatoolsciCopyLogin -Scope Global

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Ends with the owner and TRUSTWORTHY of the source" {
            ($trustResults | Where-Object Name -eq $trustDb | Where-Object Type -like "Database*").Status | Should -Be "Successful"
            $trustState = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Query "SELECT SUSER_SNAME(owner_sid) AS OwnerName, is_trustworthy_on AS Trustworthy FROM sys.databases WHERE name = '$trustDb'"
            $trustState.OwnerName | Should -Be $trustOwner
            $trustState.Trustworthy | Should -BeTrue
        }
    }

    Context "When two databases differ only in case and only one of them is TRUSTWORTHY" {
        BeforeDiscovery {
            # Databases whose names differ only in case exist on a case sensitive instance only. No CI environment has such
            # an instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Copy-DbaLogin, and
            # this test skips itself everywhere else.
            $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
        }

        It "Sets TRUSTWORTHY only for the one that had it" -Skip:(-not $hasCaseSensitive) {
            $global:dbatoolsciCaseServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCaseSensitive
            $global:dbatoolsciCaseDb = "dbatoolsci_TrustCase$random"
            $lowerCaseDb = $global:dbatoolsciCaseDb.ToLowerInvariant()
            $dataPath = $global:dbatoolsciCaseServer.DefaultFile.TrimEnd("\")
            try {
                # The file names differ, because the file system ignores case
                $null = $global:dbatoolsciCaseServer.Query("CREATE DATABASE [$($global:dbatoolsciCaseDb)] ON (NAME = data1, FILENAME = '$dataPath\trustcase1_$random.mdf') LOG ON (NAME = log1, FILENAME = '$dataPath\trustcase1_$random.ldf')")
                $null = $global:dbatoolsciCaseServer.Query("CREATE DATABASE [$lowerCaseDb] ON (NAME = data2, FILENAME = '$dataPath\trustcase2_$random.mdf') LOG ON (NAME = log2, FILENAME = '$dataPath\trustcase2_$random.ldf')")
                $null = $global:dbatoolsciCaseServer.Query("ALTER DATABASE [$($global:dbatoolsciCaseDb)] SET TRUSTWORTHY ON")

                # There is only one such instance, so it is the source and the destination. What the copy does is what it
                # does when the owner has no login yet: both databases are there, without TRUSTWORTHY.
                Mock -CommandName Copy-DbaLogin -ModuleName dbatools -MockWith { }
                Mock -CommandName Copy-DbaDatabase -ModuleName dbatools -MockWith {
                    $null = $global:dbatoolsciCaseServer.Query("ALTER DATABASE [$($global:dbatoolsciCaseDb)] SET TRUSTWORTHY OFF")
                    foreach ($copiedName in $global:dbatoolsciCaseDb, $global:dbatoolsciCaseDb.ToLowerInvariant()) {
                        [PSCustomObject]@{
                            Name                = $copiedName
                            DestinationServer   = $global:dbatoolsciCaseServer.Name
                            DestinationDatabase = $copiedName
                            Status              = "Successful"
                        }
                    }
                }
                $splatCaseMigration = @{
                    Source        = $TestConfig.InstanceCaseSensitive
                    Destination   = $TestConfig.InstanceCaseSensitive
                    BackupRestore = $true
                    SharedPath    = $backupPath
                    Exclude       = "SpConfigure", "SysDbUserObjects", "AgentServer", "CentralManagementServer", "ExtendedEvents", "PolicyManagement", "ResourceGovernor", "Endpoints", "ServerAuditSpecifications", "Audits", "LinkedServers", "SystemTriggers", "DataCollector", "DatabaseMail", "BackupDevices", "Credentials", "StartupProcedures", "MasterCertificates", "CustomErrors", "ServerRoles", "ExtendedStoredProcedures", "SsisCatalog"
                }
                $null = Start-DbaMigration @splatCaseMigration

                $caseStates = @($global:dbatoolsciCaseServer.Query("SELECT name, is_trustworthy_on FROM sys.databases WHERE name IN (N'$($global:dbatoolsciCaseDb)', N'$lowerCaseDb')"))
                $caseStates.Count | Should -Be 2
                ($caseStates | Where-Object name -ceq $global:dbatoolsciCaseDb).is_trustworthy_on | Should -BeTrue
                ($caseStates | Where-Object name -ceq $lowerCaseDb).is_trustworthy_on | Should -BeFalse
            } finally {
                $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceCaseSensitive -Database $global:dbatoolsciCaseDb, $lowerCaseDb -EnableException
                Remove-Variable -Name dbatoolsciCaseServer, dbatoolsciCaseDb -Scope Global
            }
        }
    }

    Context "When using SetSourceOffline parameter" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Create a dedicated database for offline testing
            $offlineTestDb = "dbatoolsci_offline$random"

            # Clean up any existing test database
            Remove-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Database $offlineTestDb -ErrorAction SilentlyContinue

            # Create test database on source
            $splatCreateOfflineDb = @{
                SqlInstance = $TestConfig.InstanceCopy1
                Query       = "CREATE DATABASE $offlineTestDb; ALTER DATABASE $offlineTestDb SET AUTO_CLOSE OFF WITH ROLLBACK IMMEDIATE"
            }
            Invoke-DbaQuery @splatCreateOfflineDb

            # Create a backup so UseLastBackup can find it
            $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database $offlineTestDb -BackupDirectory $backupPath

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # Run migration with SetSourceOffline
            $splatOfflineMigration = @{
                Source           = $TestConfig.InstanceCopy1
                Destination      = $TestConfig.InstanceCopy2
                BackupRestore    = $true
                UseLastBackup    = $true
                SetSourceOffline = $true
                Force            = $true
                Exclude          = "Logins", "SpConfigure", "SysDbUserObjects", "AgentServer", "CentralManagementServer", "ExtendedEvents", "PolicyManagement", "ResourceGovernor", "Endpoints", "ServerAuditSpecifications", "Audits", "LinkedServers", "SystemTriggers", "DataCollector", "DatabaseMail", "BackupDevices", "Credentials", "StartupProcedures", "MasterCertificates"
            }
            $offlineResults = Start-DbaMigration @splatOfflineMigration
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Bring database back online before cleanup
            Set-DbaDbState -SqlInstance $TestConfig.InstanceCopy1 -Database $offlineTestDb -Online -Force -ErrorAction SilentlyContinue

            # Clean up
            Remove-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Database $offlineTestDb -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should set source database offline after successful migration" {
            $sourceDb = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy1 -Database $offlineTestDb
            $sourceDb.Status | Should -BeLike "*Offline*"
        }

        It "Should have destination database online" {
            $destDb = Get-DbaDatabase -SqlInstance $TestConfig.InstanceCopy2 -Database $offlineTestDb
            $destDb | Should -Not -BeNullOrEmpty
            $destDb.Status | Should -Be "Normal"
        }
    }

    Context "When the pipeline is stopped" {
        BeforeAll {
            # The command runs in a runspace of its own, created by the PowerShell API without a host. There
            # Write-Progress puts every record into Streams.Progress, so a bar that was never completed shows
            # as an Id whose last record is not a completed one. The pipeline is stopped as soon as the first
            # migration record arrives, which is what Ctrl+C does. WhatIf keeps the instances unchanged, and
            # ExcludePassword avoids the dedicated admin connection. The runspace imports the manifest: an
            # import of the psm1 without a command line skips the type data.
            $splatStopMigration = @{
                Source          = $TestConfig.InstanceCopy1
                Destination     = $TestConfig.InstanceCopy2
                Exclude         = "Databases"
                ExcludePassword = $true
                WhatIf          = $true
            }
            if ($TestConfig.SqlCred) {
                $splatStopMigration.SourceSqlCredential = $TestConfig.SqlCred
                $splatStopMigration.DestinationSqlCredential = $TestConfig.SqlCred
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
            $null = $stopShell.AddCommand("Start-DbaMigration").AddParameters($splatStopMigration)
            $stopAsync = $stopShell.BeginInvoke()
            $stopWatch = [System.Diagnostics.Stopwatch]::StartNew()
            while (-not ($stopShell.Streams.Progress | Where-Object Activity -eq "Performing instance migration") -and -not $stopAsync.IsCompleted -and $stopWatch.Elapsed.TotalSeconds -lt 60) {
                Start-Sleep -Milliseconds 10
            }
            $stopShell.Stop()
            $stopState = $stopShell.InvocationStateInfo.State
            $stopRecords = @($stopShell.Streams.Progress)
            $stopShell.Dispose()
            $stopRunspace.Dispose()
        }

        It "Was stopped while it was running" {
            $stopState | Should -Be "Stopped"
        }

        It "Completes its progress bar" {
            # An Id stays on screen when its last record is not a completed one. Windows PowerShell completes its
            # own bar for loading modules with Id 0 as well, so a completed record somewhere is not enough.
            $openIds = $stopRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $stopRecords | Where-Object Activity -eq "Performing instance migration" | Should -Not -BeNullOrEmpty
            $openIds | Should -BeNullOrEmpty
        }
    }

    Context "When the pipeline is stopped while the dedicated admin connection is open" {
        BeforeAll {
            # The same stop as above, but with the passwords, so the command opens a dedicated admin connection to the
            # source before the first migration record. It was closed in the end block only, which a stopped pipeline
            # skips, and SQL Server allows only one per instance. WhatIf keeps the instances unchanged; the connection is
            # opened anyway. The sessions are counted before the runspace goes away, while a leaked connection still exists.
            $splatDacMigration = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy2
                Exclude     = "Databases"
                WhatIf      = $true
            }
            if ($TestConfig.SqlCred) {
                $splatDacMigration.SourceSqlCredential = $TestConfig.SqlCred
                $splatDacMigration.DestinationSqlCredential = $TestConfig.SqlCred
            }
            $dacSessionQuery = "SELECT COUNT(*) AS DacSessions FROM sys.dm_exec_sessions AS s INNER JOIN sys.endpoints AS e ON e.endpoint_id = s.endpoint_id WHERE e.is_admin_endpoint = 1"
            $dacRunspace = [runspacefactory]::CreateRunspace()
            $dacRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $dacRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $dacShell = [powershell]::Create()
            $dacShell.Runspace = $dacRunspace
            $null = $dacShell.AddCommand("Start-DbaMigration").AddParameters($splatDacMigration)
            $dacAsync = $dacShell.BeginInvoke()
            $dacWatch = [System.Diagnostics.Stopwatch]::StartNew()
            while (-not ($dacShell.Streams.Progress | Where-Object Activity -eq "Performing instance migration") -and -not $dacAsync.IsCompleted -and $dacWatch.Elapsed.TotalSeconds -lt 60) {
                Start-Sleep -Milliseconds 10
            }
            $dacShell.Stop()
            $dacStopState = $dacShell.InvocationStateInfo.State
            # The session can take a moment to end on the server after the client closed the connection.
            $dacWatch.Restart()
            do {
                $dacSessions = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query $dacSessionQuery).DacSessions
                if ($dacSessions -gt 0) {
                    Start-Sleep -Milliseconds 200
                }
            } while ($dacSessions -gt 0 -and $dacWatch.Elapsed.TotalSeconds -lt 5)
            $dacShell.Dispose()
            $dacRunspace.Dispose()
        }

        It "Was stopped while it was running" {
            $dacStopState | Should -Be "Stopped"
        }

        It "Closes the dedicated admin connection" {
            $dacSessions | Should -Be 0
        }
    }

    Context "When the pipeline is stopped while the normal source connection is opened" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The command opens the dedicated admin connection first and the normal connection after it. A logon trigger
            # on the source holds every login of a test login for a while, but not its dedicated admin connection, for
            # which logon triggers do not fire. The pipeline is stopped while the normal connection waits in the trigger:
            # a stop there skipped the catch of the connections and came before the finally of the migration.
            $initRandom = Get-Random
            $initLoginName = "dbatoolsci_miginit_$initRandom"
            $initTriggerName = "dbatoolsci_miginit_$initRandom"
            $initPassword = ConvertTo-SecureString -String "dbatools.IO.Init6" -AsPlainText -Force
            $initCredential = New-Object System.Management.Automation.PSCredential($initLoginName, $initPassword)
            $splatInitLogin = @{
                SqlInstance    = $TestConfig.InstanceCopy1
                Login          = $initLoginName
                SecurePassword = $initPassword
            }
            $null = New-DbaLogin @splatInitLogin
            $splatInitSysadmin = @{
                SqlInstance = $TestConfig.InstanceCopy1
                ServerRole  = "sysadmin"
                Login       = $initLoginName
                Confirm     = $false
            }
            $null = Add-DbaServerRoleMember @splatInitSysadmin
            $initTrigger = @"
CREATE TRIGGER [$initTriggerName] ON ALL SERVER FOR LOGON AS
BEGIN
    IF ORIGINAL_LOGIN() = N'$initLoginName'
        WAITFOR DELAY '00:00:08';
END
"@
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query $initTrigger

            $splatInitMigration = @{
                Source              = $TestConfig.InstanceCopy1
                SourceSqlCredential = $initCredential
                Destination         = $TestConfig.InstanceCopy2
                Exclude             = "Databases"
                WhatIf              = $true
            }
            if ($TestConfig.SqlCred) {
                $splatInitMigration.DestinationSqlCredential = $TestConfig.SqlCred
            }
            $splatInitWaiting = @{
                SqlInstance  = $TestConfig.InstanceCopy1
                Query        = "SELECT COUNT(*) AS Waiting FROM sys.dm_exec_requests AS r INNER JOIN sys.dm_exec_sessions AS s ON s.session_id = r.session_id WHERE s.original_login_name = @loginName AND r.wait_type = N'WAITFOR'"
                SqlParameter = @{ loginName = $initLoginName }
            }
            $splatInitDacSessions = @{
                SqlInstance  = $TestConfig.InstanceCopy1
                Query        = "SELECT COUNT(*) AS DacSessions FROM sys.dm_exec_sessions AS s INNER JOIN sys.endpoints AS e ON e.endpoint_id = s.endpoint_id WHERE e.is_admin_endpoint = 1 AND s.original_login_name = @loginName"
                SqlParameter = @{ loginName = $initLoginName }
            }

            $initRunspace = [runspacefactory]::CreateRunspace()
            $initRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $initRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $initShell = [powershell]::Create()
            $initShell.Runspace = $initRunspace
            $null = $initShell.AddCommand("Start-DbaMigration").AddParameters($splatInitMigration)
            $initAsync = $initShell.BeginInvoke()
            $initWatch = [System.Diagnostics.Stopwatch]::StartNew()
            do {
                $initWaiting = (Invoke-DbaQuery @splatInitWaiting).Waiting
                if ($initWaiting -eq 0) {
                    Start-Sleep -Milliseconds 100
                }
            } while ($initWaiting -eq 0 -and -not $initAsync.IsCompleted -and $initWatch.Elapsed.TotalSeconds -lt 60)
            # Stop returns once the login the trigger holds is through.
            $initShell.Stop()
            $initStopState = $initShell.InvocationStateInfo.State
            # The session can take a moment to end on the server after the client closed the connection.
            $initWatch.Restart()
            do {
                $initDacSessions = (Invoke-DbaQuery @splatInitDacSessions).DacSessions
                if ($initDacSessions -gt 0) {
                    Start-Sleep -Milliseconds 200
                }
            } while ($initDacSessions -gt 0 -and $initWatch.Elapsed.TotalSeconds -lt 5)
            $initShell.Dispose()
            $initRunspace.Dispose()

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query "IF EXISTS (SELECT 1 FROM sys.server_triggers WHERE name = N'$initTriggerName') DROP TRIGGER [$initTriggerName] ON ALL SERVER"
            # Force ends the sessions the stopped runspace left behind.
            $splatRemoveInitLogin = @{
                SqlInstance = $TestConfig.InstanceCopy1
                Login       = $initLoginName
                Force       = $true
            }
            $null = Remove-DbaLogin @splatRemoveInitLogin

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Was stopped while the normal connection was opened" {
            $initWaiting | Should -BeGreaterThan 0
            $initStopState | Should -Be "Stopped"
        }

        It "Closes the dedicated admin connection" {
            $initDacSessions | Should -Be 0
        }
    }

    Context "When the dedicated admin connection cannot be opened" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # SQL Server allows only one dedicated admin connection per instance, so the command cannot open its own while
            # the test holds it. A blocked DAC port or remote admin connections switched off fail on the same line.
            $heldDac = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCopy1 -DedicatedAdminConnection
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # Only the credentials, so the dedicated admin connection is the first thing the migration needs. WhatIf keeps
            # the instances unchanged; the connection is opened anyway.
            $splatCredentialMigration = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy2
                Exclude     = @(
                    "Databases",
                    "Logins",
                    "AgentServer",
                    "LinkedServers",
                    "SpConfigure",
                    "CentralManagementServer",
                    "DatabaseMail",
                    "SysDbUserObjects",
                    "SystemTriggers",
                    "BackupDevices",
                    "Audits",
                    "Endpoints",
                    "ExtendedEvents",
                    "PolicyManagement",
                    "ResourceGovernor",
                    "ServerAuditSpecifications",
                    "CustomErrors",
                    "ServerRoles",
                    "DataCollector",
                    "StartupProcedures",
                    "ExtendedStoredProcedures",
                    "AgentServerProperties",
                    "MasterCertificates",
                    "SsisCatalog"
                )
                WhatIf      = $true
            }
            if ($TestConfig.SqlCred) {
                $splatCredentialMigration.SourceSqlCredential = $TestConfig.SqlCred
                $splatCredentialMigration.DestinationSqlCredential = $TestConfig.SqlCred
            }
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = $heldDac | Disconnect-DbaInstance
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Warns that the passwords need the dedicated admin connection" {
            $dacResult = Start-DbaMigration @splatCredentialMigration -WarningAction SilentlyContinue
            $dacResult | Should -BeNullOrEmpty
            # The warning variable also holds the warning of Connect-DbaInstance, which the command keeps off the console.
            @($WarnVar | Where-Object { "$PSItem" -like "*Could not open a dedicated admin connection (DAC) to $($TestConfig.InstanceCopy1), which is needed to decrypt the passwords.*Use -ExcludePassword to skip the passwords, or read them over a DAC on the host*commands.passworddecryption.dac -Value Local*" }) | Should -HaveCount 1
        }

        Context "With the configuration commands.passworddecryption.dac set to Local" {
            BeforeAll {
                $previousDacLocation = Get-DbatoolsConfigValue -FullName "commands.passworddecryption.dac"
                Set-DbatoolsConfig -FullName "commands.passworddecryption.dac" -Value "Local"
            }

            AfterAll {
                Set-DbatoolsConfig -FullName "commands.passworddecryption.dac" -Value $previousDacLocation
            }

            It "Opens no dedicated admin connection of its own" {
                # The passwords are read over a dedicated admin connection on the host, which fails while the test holds the
                # DAC. The warning names that one, and the DAC that the command opens without the configuration is not tried.
                $null = Start-DbaMigration @splatCredentialMigration -WarningAction SilentlyContinue
                @($WarnVar | Where-Object { "$PSItem" -like "*Could not open the dedicated admin connection on * over tcp:*" }) | Should -Not -BeNullOrEmpty
                @($WarnVar | Where-Object { "$PSItem" -like "*Could not open a dedicated admin connection (DAC) to*" }) | Should -BeNullOrEmpty
            }

            It "Stops under EnableException as well" {
                # The dedicated admin connection on the host fails inside Copy-DbaCredential. The migration must stop there, as
                # it does when its own connection fails.
                { Start-DbaMigration @splatCredentialMigration -EnableException } | Should -Throw "*Could not open the dedicated admin connection on * over tcp:*"
            }
        }
    }
}