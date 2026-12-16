#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Export-DbaInstance",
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
                "NoRecovery",
                "IncludeDbMasterKey",
                "EncryptionPassword",
                "DecryptionPassword",
                "Exclude",
                "BatchSeparator",
                "ScriptingOption",
                "NoPrefix",
                "ExcludePassword",
                "AzureCredential",
                "Force",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    Context "DAC cleanup behavior" {
        It "Should disconnect an opened DAC connection when credential export fails" {
            InModuleScope dbatools {
                $functionNames = @(
                    "Connect-DbaInstance",
                    "Disconnect-DbaInstance",
                    "Export-DbaCredential",
                    "Stop-Function",
                    "Test-ExportDirectory",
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
                    function Test-ExportDirectory { }
                    function Test-FunctionInterrupt { $false }
                    function Write-Message { }
                    function Write-ProgressHelper { }
                    function Test-Path { $true }
                    function Stop-Function {
                        param(
                            $Message,
                            $ErrorRecord
                        )
                        throw "$Message | inner: $($ErrorRecord.Exception.Message)"
                    }
                    function Connect-DbaInstance {
                        $server = [PSCustomObject]@{
                            DomainInstanceName = "sql1"
                        }
                        $server.PSObject.TypeNames.Clear()
                        $server.PSObject.TypeNames.Add("Microsoft.SqlServer.Management.Smo.Server")
                        $server
                    }
                    function Export-DbaCredential { throw "credential export failed" }
                    function Disconnect-DbaInstance { $script:dacDisconnected = $true }

                    $script:dacDisconnected = $false
                    $excludedObjects = @(
                        "AgentServer",
                        "Audits",
                        "AvailabilityGroups",
                        "BackupDevices",
                        "CentralManagementServer",
                        "CustomErrors",
                        "DatabaseMail",
                        "Databases",
                        "Endpoints",
                        "ExtendedEvents",
                        "LinkedServers",
                        "Logins",
                        "PolicyManagement",
                        "ReplicationSettings",
                        "ResourceGovernor",
                        "ServerAuditSpecifications",
                        "ServerRoles",
                        "SpConfigure",
                        "SysDbUserObjects",
                        "SystemTriggers",
                        "OleDbProvider"
                    )

                    { Export-DbaInstance -SqlInstance "sql1" -Path "C:\temp" -Exclude $excludedObjects -Force } | Should -Throw "*credential export failed*"

                    $script:dacDisconnected | Should -BeTrue
                } finally {
                    foreach ($functionName in $functionNames) {
                        if ($originalFunctions.ContainsKey($functionName)) {
                            Set-Item -Path "Function:\$functionName" -Value $originalFunctions[$functionName]
                        } else {
                            Remove-Item -Path "Function:\$functionName" -ErrorAction Ignore
                        }
                    }
                    Remove-Item -Path Function:\Test-Path -ErrorAction Ignore
                }
            }
        }

        It "Should complete progress when credential export failure continues" {
            InModuleScope dbatools {
                $functionNames = @(
                    "Connect-DbaInstance",
                    "Disconnect-DbaInstance",
                    "Export-DbaCredential",
                    "Stop-Function",
                    "Test-ExportDirectory",
                    "Test-FunctionInterrupt",
                    "Write-Message",
                    "Write-Progress",
                    "Write-ProgressHelper"
                )
                $originalFunctions = @{ }
                foreach ($functionName in $functionNames) {
                    if (Test-Path "Function:\$functionName") {
                        $originalFunctions[$functionName] = (Get-Item -Path "Function:\$functionName").ScriptBlock
                    }
                }

                try {
                    function Test-ExportDirectory { }
                    function Test-FunctionInterrupt { $false }
                    function Write-Message { }
                    function Write-ProgressHelper { }
                    function Write-Progress {
                        param(
                            $Activity,
                            [switch]$Completed
                        )
                        if ($Completed) {
                            $script:progressCompleted = $true
                        }
                    }
                    function Test-Path { $true }
                    function Stop-Function {
                        param(
                            $Message,
                            $ErrorRecord,
                            [switch]$Continue
                        )
                        if ($Continue) {
                            continue
                        }
                        throw "$Message | inner: $($ErrorRecord.Exception.Message)"
                    }
                    function Connect-DbaInstance {
                        $server = [PSCustomObject]@{
                            DomainInstanceName = "sql1"
                        }
                        $server.PSObject.TypeNames.Clear()
                        $server.PSObject.TypeNames.Add("Microsoft.SqlServer.Management.Smo.Server")
                        $server
                    }
                    function Export-DbaCredential { throw "credential export failed" }
                    function Disconnect-DbaInstance { $script:dacDisconnected = $true }

                    $script:dacDisconnected = $false
                    $script:progressCompleted = $false
                    $excludedObjects = @(
                        "AgentServer",
                        "Audits",
                        "AvailabilityGroups",
                        "BackupDevices",
                        "CentralManagementServer",
                        "CustomErrors",
                        "DatabaseMail",
                        "Databases",
                        "Endpoints",
                        "ExtendedEvents",
                        "LinkedServers",
                        "Logins",
                        "PolicyManagement",
                        "ReplicationSettings",
                        "ResourceGovernor",
                        "ServerAuditSpecifications",
                        "ServerRoles",
                        "SpConfigure",
                        "SysDbUserObjects",
                        "SystemTriggers",
                        "OleDbProvider"
                    )

                    $null = Export-DbaInstance -SqlInstance "sql1" -Path "C:\temp" -Exclude $excludedObjects -Force

                    $script:dacDisconnected | Should -BeTrue
                    $script:progressCompleted | Should -BeTrue
                } finally {
                    foreach ($functionName in $functionNames) {
                        if ($originalFunctions.ContainsKey($functionName)) {
                            Set-Item -Path "Function:\$functionName" -Value $originalFunctions[$functionName]
                        } else {
                            Remove-Item -Path "Function:\$functionName" -ErrorAction Ignore
                        }
                    }
                    Remove-Item -Path Function:\Test-Path -ErrorAction Ignore
                }
            }
        }
    }

    Context "Database key export behavior" {
        It "Should stage certificate and master key exports and still return FileInfo objects" {
            InModuleScope dbatools {
                $functionNames = @(
                    "Backup-DbaDbCertificate",
                    "Backup-DbaDbMasterKey",
                    "Connect-DbaInstance",
                    "Copy-Item",
                    "Get-ChildItem",
                    "Join-AdminUnc",
                    "Remove-Item",
                    "Stop-Function",
                    "Test-DbaPath",
                    "Test-ExportDirectory",
                    "Test-FunctionInterrupt",
                    "Test-Path",
                    "Write-Message",
                    "Write-Progress",
                    "Write-ProgressHelper"
                )
                $originalFunctions = @{ }
                foreach ($functionName in $functionNames) {
                    if (Test-Path "Function:\$functionName") {
                        $originalFunctions[$functionName] = (Get-Item -Path "Function:\$functionName").ScriptBlock
                    }
                }

                try {
                    function Test-ExportDirectory { }
                    function Test-FunctionInterrupt { $false }
                    function Write-Message { }
                    function Write-Progress { }
                    function Write-ProgressHelper { }
                    function Test-Path { $true }
                    function Stop-Function {
                        param(
                            $Message,
                            $ErrorRecord
                        )
                        if ($ErrorRecord) {
                            throw "$Message | inner: $($ErrorRecord.Exception.Message)"
                        }
                        throw $Message
                    }
                    function Connect-DbaInstance {
                        $server = [PSCustomObject]@{
                            ComputerName       = "sql1"
                            DomainInstanceName = "sql1"
                        }
                        $server.PSObject.TypeNames.Clear()
                        $server.PSObject.TypeNames.Add("Microsoft.SqlServer.Management.Smo.Server")
                        $server
                    }
                    function Test-DbaPath {
                        param(
                            $SqlInstance,
                            $Path
                        )
                        $Path -ne "C:\temp\sql1"
                    }
                    function Join-AdminUnc {
                        param(
                            $Servername,
                            $Filepath
                        )
                        $adminSharePath = $Filepath.Substring(0, 1) + [char]36 + $Filepath.Substring(2)
                        "\\$Servername\$adminSharePath"
                    }
                    function Copy-Item {
                        param(
                            $Path,
                            $Destination,
                            [switch]$Force,
                            $ErrorAction
                        )
                        $script:copiedFiles += [PSCustomObject]@{
                            Path        = $Path
                            Destination = $Destination
                        }
                    }
                    function Remove-Item {
                        param(
                            $Path,
                            [switch]$Force,
                            $ErrorAction
                        )
                        if ("$Path" -like "\\sql1\*") {
                            $script:removedFiles += $Path
                        }
                    }
                    function Get-ChildItem {
                        param(
                            $Path,
                            $ErrorAction
                        )
                        New-Object -TypeName System.IO.FileInfo -ArgumentList $Path
                    }
                    function Backup-DbaDbCertificate {
                        $script:certificateBackupParams = $PSBoundParameters
                        [PSCustomObject]@{
                            Path = "D:\sqlbackup\cert1.cer"
                            Key  = "D:\sqlbackup\cert1.pvk"
                        }
                    }
                    function Backup-DbaDbMasterKey {
                        $script:masterKeyBackupParams = $PSBoundParameters
                        [PSCustomObject]@{
                            Filename = "D:\sqlbackup\db1-masterkey.key"
                        }
                    }

                    $script:certificateBackupParams = $null
                    $script:masterKeyBackupParams = $null
                    $script:copiedFiles = @()
                    $script:removedFiles = @()
                    $excludedObjects = @(
                        "AgentServer",
                        "Audits",
                        "AvailabilityGroups",
                        "BackupDevices",
                        "CentralManagementServer",
                        "Credentials",
                        "CustomErrors",
                        "DatabaseMail",
                        "Databases",
                        "Endpoints",
                        "ExtendedEvents",
                        "LinkedServers",
                        "Logins",
                        "PolicyManagement",
                        "ReplicationSettings",
                        "ResourceGovernor",
                        "ServerAuditSpecifications",
                        "ServerRoles",
                        "SpConfigure",
                        "SysDbUserObjects",
                        "SystemTriggers",
                        "OleDbProvider"
                    )
                    $encryptionPassword = ConvertTo-SecureString -String "P@ssw0rd!" -AsPlainText -Force

                    $results = Export-DbaInstance -SqlInstance "sql1" -Path "C:\temp" -IncludeDbMasterKey -EncryptionPassword $encryptionPassword -Exclude $excludedObjects -Force

                    $script:certificateBackupParams.ContainsKey("Path") | Should -BeFalse
                    $script:masterKeyBackupParams.ContainsKey("Path") | Should -BeFalse
                    @($results).Count | Should -Be 3
                    $results.FullName | Should -Be @(
                        "C:\temp\sql1\cert1.cer",
                        "C:\temp\sql1\cert1.pvk",
                        "C:\temp\sql1\db1-masterkey.key"
                    )
                    foreach ($result in $results) {
                        $result.GetType().FullName | Should -Be "System.IO.FileInfo"
                    }
                    $script:copiedFiles.Destination | Should -Be $results.FullName
                    $script:removedFiles | Should -Be @(
                        "\\sql1\D$\sqlbackup\cert1.cer",
                        "\\sql1\D$\sqlbackup\cert1.pvk",
                        "\\sql1\D$\sqlbackup\db1-masterkey.key"
                    )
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
    BeforeEach {
        $results = $null
    }

    AfterEach {
        $dirToRemove = $null

        if (($results -ne $null) -and ($results.length -gt 1)) {
            $dirToRemove = $results[0].Directory.FullName
        } elseif ($results -ne $null) {
            $dirToRemove = $results.Directory.FullName
        }

        if ($dirToRemove -ne $null) {
            $null = Remove-Item -Path $dirToRemove -Force -Recurse
        }
    }

    BeforeAll {
        $random = Get-Random
        $dbName = "dbatoolsci_$random"
        $exportDir = "$($TestConfig.Temp)\dbatools_export_dbainstance"
        if (-not (Test-Path $exportDir -PathType Container)) {
            $null = New-Item -Path $exportDir -ItemType Container
        }

        # registered server and group
        $testServer = $TestConfig.InstanceSingle
        $srvName = "dbatoolsci-server1"
        $group = "dbatoolsci-group1"
        $regSrvName = "dbatoolsci-server12"
        $regSrvDesc = "dbatoolsci-server123"

        $newGroup = Add-DbaRegServerGroup -SqlInstance $testServer -Name $group
        $newServer = Add-DbaRegServer -SqlInstance $testServer -ServerName $srvName -Name $regSrvName -Description $regSrvDesc

        # custom error message
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "EXEC sp_addmessage 250000, 16, N'Sample error message1'"
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "EXEC sp_addmessage 250001, 16, N'Sample error message2'"

        # A second language for one of the custom errors. sp_addmessage only accepts a localized message
        # when the us_english version of that message id already exists, so the export has to script the
        # us_english messages first. The language name is built from a char code to keep this file ASCII.
        $frenchLanguage = "Fran" + [char]0xE7 + "ais"
        $addFrenchCustomErrorQuery = @"
EXEC sp_addmessage 250000, 16, N'Exemple de message1', @lang = '$frenchLanguage'
"@
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query $addFrenchCustomErrorQuery

        # credentials
        New-DbaCredential -SqlInstance $testServer -Name "dbatools1$random" -Identity "dbatools1$random" -SecurePassword (ConvertTo-SecureString -String "dbatools1" -AsPlainText -Force)
        New-DbaCredential -SqlInstance $testServer -Name "dbatools2$random" -Identity "dbatools2$random" -SecurePassword (ConvertTo-SecureString -String "dbatools2" -AsPlainText -Force)

        # logins
        New-DbaLogin -SqlInstance $testServer -Login "dbatools$random" -SecurePassword (ConvertTo-SecureString -String "dbatools1" -AsPlainText -Force)

        # backup device
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "EXEC sp_addumpdevice 'disk', 'backupdevice$random', '$($TestConfig.Temp)\backupdevice$random.bak'"

        # linked server
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "EXEC sp_addlinkedserver @server = N'server$random', @srvproduct=N'SQL Server'"

        # system trigger
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "CREATE TRIGGER [create_database_$random] ON ALL SERVER FOR CREATE_DATABASE AS SELECT 1"

        # database restore scripts
        $backupdir = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"
        $null = New-Item -Path $backupdir -ItemType Directory
        New-DbaDatabase -SqlInstance $testServer -Name $dbName
        Backup-DbaDatabase -SqlInstance $testServer -Database $dbName -BackupDirectory $backupdir

        # server audit and spec
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "CREATE SERVER AUDIT [Audit_$random] TO FILE (FILEPATH = N'$($TestConfig.Temp)', MAXSIZE = 8 MB, MAX_ROLLOVER_FILES = 2, RESERVE_DISK_SPACE = OFF) WITH (QUEUE_DELAY = 1000, ON_FAILURE = CONTINUE)"

        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "CREATE SERVER AUDIT SPECIFICATION [Audit_Specification_$random] FOR SERVER AUDIT [Audit_$random] ADD (FAILED_LOGIN_GROUP) WITH (STATE=ON)"

        # database audit
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database $dbName -Query "CREATE DATABASE AUDIT SPECIFICATION [DatabaseAuditSpecification_$random] FOR SERVER AUDIT [Audit_$random] ADD (DELETE ON DATABASE::[$dbName] BY [public])"

        # endpoint
        New-DbaEndpoint -SqlInstance $testServer -Type DatabaseMirroring -Name dbatoolsci_$random

        # policies
        $output = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "Declare @condition_id int;
                                                                                    EXEC msdb.dbo.sp_syspolicy_add_condition @name=N'dbatoolsci_condition_$random', @description=N'dbatools_test', @facet=N'Database', @expression=N'<Operator>
                                                                                      <TypeClass>Bool</TypeClass>
                                                                                      <OpType>GE</OpType>
                                                                                      <Count>2</Count>
                                                                                      <Attribute>
                                                                                        <TypeClass>Numeric</TypeClass>
                                                                                        <Name>SpaceAvailable</Name>
                                                                                      </Attribute>
                                                                                      <Constant>
                                                                                        <TypeClass>Numeric</TypeClass>
                                                                                        <ObjType>System.Double</ObjType>
                                                                                        <Value>0</Value>
                                                                                      </Constant>
                                                                                    </Operator>', @is_name_condition=0, @obj_name=N'', @condition_id=@condition_id OUTPUT;
                                                                                    Select @condition_id AS ConditionId;"

        $policyConditionId = $output.ConditionId

        $output = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "Declare @object_set_id int;
                                                                                    EXEC msdb.dbo.sp_syspolicy_add_object_set @object_set_name=N'dbatoolsci_$random', @facet=N'Database', @object_set_id=@object_set_id OUTPUT;
                                                                                    Select @object_set_id AS ObjectSetId;"

        $objectSetId = $output.ObjectSetId

        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "Declare @target_set_id int;
                                                                                    EXEC msdb.dbo.sp_syspolicy_add_target_set @object_set_name=N'dbatoolsci_$random', @type_skeleton=N'Server/Database', @type=N'DATABASE', @enabled=True, @target_set_id=@target_set_id OUTPUT;
                                                                                    EXEC msdb.dbo.sp_syspolicy_add_target_set_level @target_set_id=@target_set_id, @type_skeleton=N'Server/Database', @level_name=N'Database', @condition_name=N'', @target_set_level_id=0;"

        $output = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "Declare @policy_id int;
                                                                                    EXEC msdb.dbo.sp_syspolicy_add_policy @name=N'dbatools_test_$random', @condition_name=N'dbatoolsci_condition_$random', @execution_mode=0, @policy_id=@policy_id OUTPUT, @object_set=N'dbatoolsci_$random';
                                                                                    Select @policy_id AS PolicyId;"

        $policyId = $output.PolicyId

        # add a procedure to the master db for the export of user objects in system databases
        Install-DbaWhoIsActive -SqlInstance $testServer -Database master
    }

    AfterAll {
        # registered server and group
        Get-DbaRegServer -SqlInstance $testServer | Where-Object Name -Match dbatoolsci | Remove-DbaRegServer
        Get-DbaRegServerGroup -SqlInstance $testServer | Where-Object Name -Match dbatoolsci | Remove-DbaRegServerGroup

        # custom error messages
        # The replay test drops them all and lets the exported script recreate them, so we drop whatever
        # is still there instead of two fixed ids. Dropping with "all" also removes the localized versions.
        foreach ($leftoverCustomErrorId in @(Get-DbaCustomError -SqlInstance $testServer | Select-Object -ExpandProperty ID | Sort-Object -Unique)) {
            $dropCustomErrorQuery = @"
EXEC sp_dropmessage $leftoverCustomErrorId, 'all'
"@
            $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query $dropCustomErrorQuery
        }

        # credentials
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "DROP CREDENTIAL [dbatools1$random]"
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "DROP CREDENTIAL [dbatools2$random]"

        # logins
        Remove-DbaLogin -SqlInstance $testServer -Login "dbatools$random"

        # backup devices
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "EXEC sp_dropdevice 'backupdevice$random'"

        # linked server
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "EXEC sp_dropserver @server = 'server$random'"

        # system trigger
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "DROP TRIGGER [create_database_$random] ON ALL SERVER"

        # database restore scripts
        Remove-Item -Path $backupdir -Recurse

        # database audit
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database $dbName -Query "ALTER DATABASE AUDIT SPECIFICATION [DatabaseAuditSpecification_$random] WITH (STATE = OFF); DROP DATABASE AUDIT SPECIFICATION [DatabaseAuditSpecification_$random]"

        # server audit and spec
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "ALTER SERVER AUDIT SPECIFICATION [Audit_Specification_$random] WITH (STATE = OFF); DROP SERVER AUDIT SPECIFICATION [Audit_Specification_$random]"

        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "ALTER SERVER AUDIT [Audit_$random] WITH (STATE = OFF); DROP SERVER AUDIT [Audit_$random];"

        # endpoint
        Remove-DbaEndpoint -SqlInstance $testServer -EndPoint dbatoolsci_$random

        # policies
        $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query "EXEC msdb.dbo.sp_syspolicy_delete_policy @policy_id=$policyId;
                                                                                  EXEC msdb.dbo.sp_syspolicy_delete_condition @condition_id=$policyConditionId;
                                                                                  EXEC msdb.dbo.sp_syspolicy_delete_object_set @object_set_id=$objectSetId;"

        # last step to remove sample db
        Remove-DbaDatabase -SqlInstance $testServer -Database $dbName

        # remove export dir
        Remove-Item -Path $exportDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "Export dir should have the date in the correct format" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'
        $results.length | Should -BeGreaterThan 0

        # parse the exact format of the date
        $indexOfDateTimeStamp = $results[0].Directory.Name.Split("-").length
        $dateTimeStampOnFolder = [datetime]::parseexact($results[0].Directory.Name.Split("-")[$indexOfDateTimeStamp - 1], "yyyyMMddHHmmss", $null)

        $dateTimeStampOnFolder | Should -Not -BeNullOrEmpty
    }

    It "Ensure the -Force param replaces existing files" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider' -Force

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0

        $originalLength = $results.Length
        $originalLastWriteTime = $results.LastWriteTime

        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider' -Force

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
        $results.Length | Should -Be $originalLength
        $results.LastWriteTime | Should -BeGreaterThan $originalLastWriteTime
    }

    It "Export sp_configure values" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export CentralManagementServer" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export custom errors" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export server roles" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export credentials" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export credentials without passwords" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider' -ExcludePassword

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export credentials with preopend dac" {
        $dac = Connect-DbaInstance -SqlInstance $testServer -DedicatedAdminConnection
        $results = Export-DbaInstance -SqlInstance $dac -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider' -ExcludePassword
        $null = $dac | Disconnect-DbaInstance

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export logins" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export database mail settings" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export backup devices" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export linked servers" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export system triggers" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export database restore scripts" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export server audits" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export server audit specifications" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export endpoints" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export policies" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export resource governor settings" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export extended events" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export agent server" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export replication settings" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SysDbUserObjects', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Export system db user objects" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SystemTriggers', 'OleDbProvider'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    It "Exports oledb providers" {
        $results = Export-DbaInstance -SqlInstance $testServer -Path $exportDir -Exclude 'AgentServer', 'Audits', 'AvailabilityGroups', 'BackupDevices', 'CentralManagementServer', 'Credentials', 'CustomErrors', 'DatabaseMail', 'Databases', 'Endpoints', 'ExtendedEvents', 'LinkedServers', 'Logins', 'PolicyManagement', 'ReplicationSettings', 'ResourceGovernor', 'ServerAuditSpecifications', 'ServerRoles', 'SpConfigure', 'SystemTriggers', 'SysDbUserObjects'

        $results.FullName | Should -Exist
        $results.Length | Should -BeGreaterThan 0
    }

    # This has to stay the last test, because it drops all custom errors of the instance and relies on
    # the exported script to recreate them.
    It "Exports custom errors in an order that can be replayed" {
        $splatExportCustomErrors = @{
            SqlInstance = $testServer
            Path        = $exportDir
            Exclude     = @(
                "AgentServer",
                "Audits",
                "AvailabilityGroups",
                "BackupDevices",
                "CentralManagementServer",
                "Credentials",
                "DatabaseMail",
                "Databases",
                "Endpoints",
                "ExtendedEvents",
                "LinkedServers",
                "Logins",
                "PolicyManagement",
                "ReplicationSettings",
                "ResourceGovernor",
                "ServerAuditSpecifications",
                "ServerRoles",
                "SpConfigure",
                "SysDbUserObjects",
                "SystemTriggers",
                "OleDbProvider"
            )
        }
        $results = Export-DbaInstance @splatExportCustomErrors

        $customErrorFile = $results | Where-Object Name -eq "customererrors.sql"
        $customErrorFile | Should -Not -BeNullOrEmpty

        # sp_addmessage refuses a message that is already there, so the instance has to be empty before
        # the exported script can be replayed. A successful replay puts the messages back for AfterAll.
        foreach ($exportedCustomErrorId in @(Get-DbaCustomError -SqlInstance $testServer | Select-Object -ExpandProperty ID | Sort-Object -Unique)) {
            $dropExportedCustomErrorQuery = @"
EXEC sp_dropmessage $exportedCustomErrorId, 'all'
"@
            $null = Invoke-DbaQuery -SqlInstance $testServer -Database master -Query $dropExportedCustomErrorQuery -EnableException
        }

        # Before the fix the localized message was scripted first and this failed with
        # "You must add the us_english version of this message before you can add the ... version."
        { Invoke-DbaQuery -SqlInstance $testServer -Database master -File $customErrorFile.FullName -EnableException } | Should -Not -Throw

        $replayedCustomError = Get-DbaCustomError -SqlInstance $testServer | Where-Object ID -eq 250000
        $replayedCustomError.Language | Should -Contain "us_english"
        $replayedCustomError.Language | Should -Contain $frenchLanguage
    }

    Context "When the dedicated admin connection cannot be opened" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # SQL Server allows only one dedicated admin connection per instance, so the command cannot open its own while
            # the test holds it. A blocked DAC port or remote admin connections switched off fail on the same line.
            $heldDac = Connect-DbaInstance -SqlInstance $testServer -DedicatedAdminConnection
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # Only the credentials, so the dedicated admin connection is the only one the export needs.
            $splatExportCredentials = @{
                SqlInstance = $testServer
                Path        = $exportDir
                Exclude     = @(
                    "AgentServer",
                    "Audits",
                    "AvailabilityGroups",
                    "BackupDevices",
                    "CentralManagementServer",
                    "CustomErrors",
                    "DatabaseMail",
                    "Databases",
                    "Endpoints",
                    "ExtendedEvents",
                    "LinkedServers",
                    "Logins",
                    "PolicyManagement",
                    "ReplicationSettings",
                    "ResourceGovernor",
                    "ServerAuditSpecifications",
                    "ServerRoles",
                    "SpConfigure",
                    "SysDbUserObjects",
                    "SystemTriggers",
                    "OleDbProvider"
                )
            }
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = $heldDac | Disconnect-DbaInstance
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Warns that the passwords need the dedicated admin connection" {
            $results = Export-DbaInstance @splatExportCredentials -WarningAction SilentlyContinue
            $results | Should -BeNullOrEmpty
            # The warning variable also holds the warning of Connect-DbaInstance, which the command keeps off the console.
            @($WarnVar | Where-Object { "$PSItem" -like "*Could not open a dedicated admin connection (DAC) to $testServer, which is needed to decrypt the passwords.*Use -ExcludePassword to skip the passwords, or read them over a DAC on the host*commands.passworddecryption.dac -Value Local*" }) | Should -HaveCount 1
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
                $results = Export-DbaInstance @splatExportCredentials -WarningAction SilentlyContinue
                @($WarnVar | Where-Object { "$PSItem" -like "*Could not open the dedicated admin connection on * over tcp:*" }) | Should -Not -BeNullOrEmpty
                @($WarnVar | Where-Object { "$PSItem" -like "*Could not open a dedicated admin connection (DAC) to*" }) | Should -BeNullOrEmpty
            }

            Context "With an earlier export in the same folder" {
                BeforeAll {
                    $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

                    # With -Force the export goes to the same folder every time. The earlier export is written without the
                    # passwords, which needs no dedicated admin connection, into a folder of this context.
                    $splatForcedExportFolder = @{
                        Path        = "$exportDir\forced-$(Get-Random)"
                        ItemType    = "Directory"
                        ErrorAction = "Stop"
                    }
                    $forcedExportFolder = New-Item @splatForcedExportFolder
                    $forcedExportPath = $forcedExportFolder.FullName
                    $splatEarlierExport = $splatExportCredentials.Clone()
                    $splatEarlierExport.Path = $forcedExportPath
                    $splatEarlierExport.Force = $true
                    $splatEarlierExport.ExcludePassword = $true
                    $earlierFile = Export-DbaInstance @splatEarlierExport | Where-Object Name -eq "credentials.sql"
                    $earlierHash = (Get-FileHash -Path $earlierFile.FullName).Hash

                    $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
                }

                AfterAll {
                    # Only the folder that this context created.
                    if ($forcedExportFolder) {
                        $splatRemoveForcedExport = @{
                            LiteralPath = $forcedExportFolder.FullName
                            Recurse     = $true
                            Force       = $true
                            ErrorAction = "SilentlyContinue"
                        }
                        Remove-Item @splatRemoveForcedExport
                    }
                }

                It "Leaves the earlier credentials.sql out of the result when the passwords cannot be read" {
                    # The earlier credentials.sql was listed again as exported.
                    $earlierFile | Should -Not -BeNullOrEmpty
                    $splatForcedExport = $splatExportCredentials.Clone()
                    $splatForcedExport.Path = $forcedExportPath
                    $splatForcedExport.Force = $true
                    $splatForcedExport.WarningAction = "SilentlyContinue"
                    $forcedResults = Export-DbaInstance @splatForcedExport
                    @($WarnVar | Where-Object { "$PSItem" -like "*Could not open the dedicated admin connection on * over tcp:*" }) | Should -Not -BeNullOrEmpty
                    $forcedResults | Where-Object Name -eq "credentials.sql" | Should -BeNullOrEmpty
                    (Get-FileHash -Path $earlierFile.FullName).Hash | Should -Be $earlierHash
                }
            }
        }
    }

    # placeholder for a future test with availability groups
    # It "Export availability groups" {
    # }
}