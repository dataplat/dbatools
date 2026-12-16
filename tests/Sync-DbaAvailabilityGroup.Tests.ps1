#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Sync-DbaAvailabilityGroup",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "Primary",
                "PrimarySqlCredential",
                "Secondary",
                "SecondarySqlCredential",
                "Credential",
                "AvailabilityGroup",
                "Exclude",
                "Login",
                "ExcludeLogin",
                "Job",
                "ExcludeJob",
                "DisableJobOnDestination",
                "UseJobLastModified",
                "UpdateExistingLogin",
                "InputObject",
                "ExcludePassword",
                "Force",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    Context "Connection behavior" {
        It "Should open one dedicated admin connection and share it with all password-aware copy commands" {
            InModuleScope "dbatools" {
                function Test-FunctionInterrupt { $false }
                function Write-ProgressHelper { }
                function Connect-DbaInstance {
                    param(
                        $SqlInstance,
                        $SqlCredential,
                        [switch]$DedicatedAdminConnection
                    )

                    if ($DedicatedAdminConnection) {
                        $script:dacConnections += $SqlInstance.Name
                        [PSCustomObject]@{
                            Name               = "ADMIN:$($SqlInstance.Name)"
                            DomainInstanceName = $SqlInstance.DomainInstanceName
                        }
                    } else {
                        [PSCustomObject]@{
                            Name               = $SqlInstance.ToString()
                            DomainInstanceName = $SqlInstance.ToString()
                        }
                    }
                }
                function Disconnect-DbaInstance {
                    [CmdletBinding(SupportsShouldProcess)]
                    param(
                        [Parameter(ValueFromPipeline)]
                        $InputObject
                    )

                    process {
                        $script:disconnectedConnections += $InputObject.Name
                    }
                }
                function Copy-DbaCredential {
                    param(
                        $Source,
                        $Destination,
                        $Credential,
                        [switch]$ExcludePassword,
                        [switch]$Force
                    )

                    $script:copyCredentialCall = [PSCustomObject]@{
                        Source          = $Source
                        Destination     = $Destination
                        Credential      = $Credential
                        ExcludePassword = $ExcludePassword.IsPresent
                    }
                }
                function Copy-DbaDbMail {
                    param(
                        $Source,
                        $Destination,
                        $Credential,
                        [switch]$ExcludePassword,
                        [switch]$Force
                    )

                    $script:copyDbMailCall = [PSCustomObject]@{
                        Source = $Source
                    }
                }
                function Copy-DbaLinkedServer {
                    param(
                        $Source,
                        $Destination,
                        $Credential,
                        [switch]$ExcludePassword,
                        [switch]$Force
                    )

                    $script:copyLinkedServerCall = [PSCustomObject]@{
                        Source = $Source
                    }
                }

                $script:dacConnections = @()
                $script:disconnectedConnections = @()
                $script:copyCredentialCall = $null
                $script:copyDbMailCall = $null
                $script:copyLinkedServerCall = $null

                $exclude = @(
                    "AgentAlert",
                    "AgentCategory",
                    "AgentJob",
                    "AgentOperator",
                    "AgentProxy",
                    "AgentSchedule",
                    "CustomErrors",
                    "DatabaseOwner",
                    "LoginPermissions",
                    "Logins",
                    "SpConfigure",
                    "SystemTriggers"
                )
                $securePassword = ConvertTo-SecureString "Password1!" -AsPlainText -Force
                $credential = New-Object System.Management.Automation.PSCredential("contoso\syncuser", $securePassword)

                $null = Sync-DbaAvailabilityGroup -Primary "sql1" -Secondary "sql2" -Credential $credential -Exclude $exclude

                $script:dacConnections.Count | Should -Be 1
                $script:dacConnections[0] | Should -Be "sql1"
                $script:copyCredentialCall.Source.Name | Should -Be "ADMIN:sql1"
                $script:copyDbMailCall.Source.Name | Should -Be "ADMIN:sql1"
                $script:copyLinkedServerCall.Source.Name | Should -Be "ADMIN:sql1"
                $script:disconnectedConnections.Count | Should -Be 1
                $script:disconnectedConnections[0] | Should -Be "ADMIN:sql1"
                $script:copyCredentialCall.Credential.UserName | Should -Be "contoso\syncuser"
                $script:copyCredentialCall.ExcludePassword | Should -BeFalse
            }
        }

        It "Should reuse a dedicated admin connection that is already open and use a normal connection for the other commands" {
            InModuleScope "dbatools" {
                function Test-FunctionInterrupt { $false }
                function Write-ProgressHelper { }
                function Connect-DbaInstance {
                    param(
                        $SqlInstance,
                        $SqlCredential,
                        [switch]$DedicatedAdminConnection
                    )

                    if ($DedicatedAdminConnection) {
                        $script:dacConnections += $SqlInstance.Name
                    }

                    if ($SqlInstance.ToString() -eq "sql1") {
                        # Simulates a primary that the user has already connected to with -DedicatedAdminConnection
                        [PSCustomObject]@{
                            Name               = "ADMIN:sql1"
                            DomainInstanceName = "sql1.contoso.com"
                        }
                    } else {
                        [PSCustomObject]@{
                            Name               = $SqlInstance.ToString()
                            DomainInstanceName = $SqlInstance.ToString()
                        }
                    }
                }
                function Disconnect-DbaInstance {
                    [CmdletBinding(SupportsShouldProcess)]
                    param(
                        [Parameter(ValueFromPipeline)]
                        $InputObject
                    )

                    process {
                        $script:disconnectedConnections += $InputObject.Name
                    }
                }
                function Copy-DbaSpConfigure {
                    param(
                        $Source,
                        $Destination
                    )

                    $script:copySpConfigureCall = [PSCustomObject]@{
                        Source = $Source
                    }
                }
                function Copy-DbaCredential {
                    param(
                        $Source,
                        $Destination,
                        $Credential,
                        [switch]$ExcludePassword,
                        [switch]$Force
                    )

                    $script:copyCredentialCall = [PSCustomObject]@{
                        Source = $Source
                    }
                }

                $script:dacConnections = @()
                $script:disconnectedConnections = @()
                $script:copySpConfigureCall = $null
                $script:copyCredentialCall = $null

                $exclude = @(
                    "AgentAlert",
                    "AgentCategory",
                    "AgentJob",
                    "AgentOperator",
                    "AgentProxy",
                    "AgentSchedule",
                    "CustomErrors",
                    "DatabaseMail",
                    "DatabaseOwner",
                    "LinkedServers",
                    "LoginPermissions",
                    "Logins",
                    "SystemTriggers"
                )

                $null = Sync-DbaAvailabilityGroup -Primary "sql1" -Secondary "sql2" -Exclude $exclude

                $script:dacConnections | Should -BeNullOrEmpty
                $script:copyCredentialCall.Source.Name | Should -Be "ADMIN:sql1"
                $script:copySpConfigureCall.Source.Name | Should -Be "sql1.contoso.com"
                $script:disconnectedConnections | Should -BeNullOrEmpty
            }
        }

        It "Should pass ExcludePassword to password-aware copy commands" {
            InModuleScope "dbatools" {
                function Test-FunctionInterrupt { $false }
                function Write-ProgressHelper { }
                function Connect-DbaInstance {
                    param(
                        $SqlInstance,
                        $SqlCredential,
                        [switch]$DedicatedAdminConnection
                    )

                    if ($DedicatedAdminConnection) {
                        $script:dacConnections += $SqlInstance.ToString()
                    }

                    [PSCustomObject]@{
                        Name               = $SqlInstance.ToString()
                        DomainInstanceName = $SqlInstance.ToString()
                    }
                }
                function Copy-DbaCredential {
                    param(
                        $Source,
                        $Destination,
                        $Credential,
                        [switch]$ExcludePassword,
                        [switch]$Force
                    )

                    $script:copyCredentialCall = [PSCustomObject]@{
                        Credential      = $Credential
                        ExcludePassword = $ExcludePassword.IsPresent
                    }
                }
                function Copy-DbaDbMail {
                    param(
                        $Source,
                        $Destination,
                        $Credential,
                        [switch]$ExcludePassword,
                        [switch]$Force
                    )

                    $script:copyDbMailCall = [PSCustomObject]@{
                        Credential      = $Credential
                        ExcludePassword = $ExcludePassword.IsPresent
                    }
                }
                function Copy-DbaLinkedServer {
                    param(
                        $Source,
                        $Destination,
                        $Credential,
                        [switch]$ExcludePassword,
                        [switch]$Force
                    )

                    $script:copyLinkedServerCall = [PSCustomObject]@{
                        Credential      = $Credential
                        ExcludePassword = $ExcludePassword.IsPresent
                    }
                }

                $script:dacConnections = @()
                $script:copyCredentialCall = $null
                $script:copyDbMailCall = $null
                $script:copyLinkedServerCall = $null

                $exclude = @(
                    "AgentAlert",
                    "AgentCategory",
                    "AgentJob",
                    "AgentOperator",
                    "AgentProxy",
                    "AgentSchedule",
                    "CustomErrors",
                    "DatabaseOwner",
                    "LoginPermissions",
                    "Logins",
                    "SpConfigure",
                    "SystemTriggers"
                )
                $securePassword = ConvertTo-SecureString "Password1!" -AsPlainText -Force
                $credential = New-Object System.Management.Automation.PSCredential("contoso\syncuser", $securePassword)

                $null = Sync-DbaAvailabilityGroup -Primary "sql1" -Secondary "sql2" -Credential $credential -ExcludePassword -Exclude $exclude

                $script:dacConnections | Should -BeNullOrEmpty
                $script:copyCredentialCall.Credential.UserName | Should -Be "contoso\syncuser"
                $script:copyCredentialCall.ExcludePassword | Should -BeTrue
                $script:copyDbMailCall.Credential.UserName | Should -Be "contoso\syncuser"
                $script:copyDbMailCall.ExcludePassword | Should -BeTrue
                $script:copyLinkedServerCall.Credential.UserName | Should -Be "contoso\syncuser"
                $script:copyLinkedServerCall.ExcludePassword | Should -BeTrue
            }
        }
    }

    Context "Agent job sync behavior" {
        It "Should request only local jobs and keep local jobs in category 1" {
            InModuleScope "dbatools" {
                function Test-FunctionInterrupt { $false }
                function Write-ProgressHelper { }
                function Connect-DbaInstance {
                    param(
                        $SqlInstance,
                        $SqlCredential,
                        [switch]$DedicatedAdminConnection
                    )

                    [PSCustomObject]@{
                        Name               = $SqlInstance.ToString()
                        DomainInstanceName = $SqlInstance.ToString()
                    }
                }
                function Get-DbaAgentJob {
                    param(
                        $SqlInstance,
                        $Job,
                        $ExcludeJob,
                        $Type
                    )

                    $script:getAgentJobCall = [PSCustomObject]@{
                        SqlInstance = $SqlInstance
                        Type        = $Type
                    }

                    [PSCustomObject]@{
                        Name       = "dbatoolsci_localjob"
                        JobType    = "Local"
                        CategoryID = 1
                    }
                }
                function Copy-DbaAgentJob {
                    param(
                        $Destination,
                        [switch]$Force,
                        [switch]$DisableOnDestination,
                        # Sync-DbaAvailabilityGroup always passes -UseLastModified from -UseJobLastModified
                        [switch]$UseLastModified,
                        $InputObject
                    )

                    $script:copyAgentJobCall = [PSCustomObject]@{
                        Destination = $Destination
                        InputObject = $InputObject
                    }
                }

                $script:getAgentJobCall = $null
                $script:copyAgentJobCall = $null

                $exclude = @(
                    "AgentAlert",
                    "AgentCategory",
                    "AgentOperator",
                    "AgentProxy",
                    "AgentSchedule",
                    "Credentials",
                    "CustomErrors",
                    "DatabaseMail",
                    "DatabaseOwner",
                    "LinkedServers",
                    "LoginPermissions",
                    "Logins",
                    "SpConfigure",
                    "SystemTriggers"
                )

                $null = Sync-DbaAvailabilityGroup -Primary "sql1" -Secondary "sql2" -Exclude $exclude

                $script:getAgentJobCall.SqlInstance.Name | Should -Be "sql1"
                $script:getAgentJobCall.Type | Should -Be "Local"
                $script:copyAgentJobCall.InputObject.Name | Should -Be "dbatoolsci_localjob"
                $script:copyAgentJobCall.InputObject.JobType | Should -Be "Local"
            }
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Sync-DbaAvailabilityGroup accepts -Primary and -Secondary without an availability group, so two standalone
        # instances are enough to run the real AgentJob sync, including Copy-DbaAgentJob, against SQL Server.
        $jobName = "dbatoolsci_syncag_job_$(Get-Random)"

        $null = New-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1 -Job $jobName
        $splatStep = @{
            SqlInstance = $TestConfig.InstanceCopy1
            Job         = $jobName
            StepName    = "step1"
            Subsystem   = "TransactSql"
            Database    = "master"
            Command     = "SELECT 1"
        }
        $null = New-DbaAgentJobStep @splatStep

        # Only the test job, and every object type except AgentJob, so nothing else is synced and no DAC is opened
        $splatSync = @{
            Primary            = $TestConfig.InstanceCopy1
            Secondary          = $TestConfig.InstanceCopy2
            Job                = $jobName
            UseJobLastModified = $true
            Exclude            = @(
                "AgentAlert",
                "AgentCategory",
                "AgentOperator",
                "AgentProxy",
                "AgentSchedule",
                "Credentials",
                "CustomErrors",
                "DatabaseMail",
                "DatabaseOwner",
                "LinkedServers",
                "LoginPermissions",
                "Logins",
                "SpConfigure",
                "SystemTriggers"
            )
        }

        # Read msdb on the secondary directly so assertions don't depend on cached SMO objects
        $splatDestJob = @{
            SqlInstance  = $TestConfig.InstanceCopy2
            Database     = "msdb"
            Query        = "
SELECT j.job_id, j.date_modified, s.command
FROM dbo.sysjobs AS j
INNER JOIN dbo.sysjobsteps AS s ON s.job_id = j.job_id
WHERE j.name = @jobName AND s.step_id = 1"
            SqlParameter = @{ jobName = $jobName }
        }

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Pipe from Get so a job that never reached the secondary doesn't turn cleanup into a second failure
        $null = Get-DbaAgentJob -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Job $jobName | Remove-DbaAgentJob

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Agent job sync with -UseJobLastModified" {
        It "creates the job on the secondary when it does not exist" {
            $null = Sync-DbaAvailabilityGroup @splatSync

            $WarnVar | Should -BeNullOrEmpty
            $destJob = Invoke-DbaQuery @splatDestJob
            $destJob.command | Should -Be "SELECT 1"
        }

        It "leaves an identical job untouched on a repeated sync" {
            $before = Invoke-DbaQuery @splatDestJob
            $before.job_id | Should -Not -BeNullOrEmpty

            $null = Sync-DbaAvailabilityGroup @splatSync

            $WarnVar | Should -BeNullOrEmpty
            $after = Invoke-DbaQuery @splatDestJob
            $after.job_id | Should -Be $before.job_id
            $after.date_modified | Should -Be $before.date_modified
        }

        It "propagates a newer changed job definition from the primary" {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            # Guarantee the primary's change lands after the secondary's copy was made
            Start-Sleep -Seconds 2
            $splatChangeStep = @{
                SqlInstance = $TestConfig.InstanceCopy1
                Job         = $jobName
                StepName    = "step1"
                Command     = "SELECT 2"
            }
            $null = Set-DbaAgentJobStep @splatChangeStep
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $null = Sync-DbaAvailabilityGroup @splatSync

            $WarnVar | Should -BeNullOrEmpty
            $destJob = Invoke-DbaQuery @splatDestJob
            $destJob.command | Should -Be "SELECT 2"
        }
    }

    Context "Login sync with -UpdateExistingLogin (#10772)" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $syncLoginName = "dbatoolsci_syncag_login_$(Get-Random)"
            $splatPrimaryLogin = @{
                SqlInstance            = $TestConfig.InstanceCopy1
                Login                  = $syncLoginName
                SecurePassword         = (ConvertTo-SecureString -String "dbatools.IO.Primary1" -AsPlainText -Force)
                PasswordPolicyEnforced = $true
            }
            $primaryLogin = New-DbaLogin @splatPrimaryLogin

            # The same SID as on the primary, as on a replica, but a password that never reached the secondary.
            $splatSecondaryLogin = @{
                SqlInstance            = $TestConfig.InstanceCopy2
                Login                  = $syncLoginName
                SecurePassword         = (ConvertTo-SecureString -String "dbatools.IO.Secondary1" -AsPlainText -Force)
                Sid                    = $primaryLogin.Sid
                PasswordPolicyEnforced = $true
            }
            $null = New-DbaLogin @splatSecondaryLogin

            # Only the test login, and every object type except Logins, so nothing else is synced and no DAC is opened
            $splatLoginSync = @{
                Primary             = $TestConfig.InstanceCopy1
                Secondary           = $TestConfig.InstanceCopy2
                Login               = $syncLoginName
                UpdateExistingLogin = $true
                Exclude             = @(
                    "AgentAlert",
                    "AgentCategory",
                    "AgentJob",
                    "AgentOperator",
                    "AgentProxy",
                    "AgentSchedule",
                    "Credentials",
                    "CustomErrors",
                    "DatabaseMail",
                    "DatabaseOwner",
                    "LinkedServers",
                    "LoginPermissions",
                    "SpConfigure",
                    "SystemTriggers"
                )
            }

            # Read from sys.sql_logins, so the assertions don't depend on cached SMO objects. The principal_id
            # changes when a login is dropped and recreated.
            $loginStateQuery = "SELECT principal_id, CONVERT(VARCHAR(514), password_hash, 1) AS password_hash FROM sys.sql_logins WHERE name = @name"
            $splatPrimaryState = @{
                SqlInstance  = $TestConfig.InstanceCopy1
                Query        = $loginStateQuery
                SqlParameter = @{ name = $syncLoginName }
            }
            $splatSecondaryState = @{
                SqlInstance  = $TestConfig.InstanceCopy2
                Query        = $loginStateQuery
                SqlParameter = @{ name = $syncLoginName }
            }
            $secondaryStateBefore = Invoke-DbaQuery @splatSecondaryState

            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $splatRemoveLogin = @{
                SqlInstance = $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2
                Login       = $syncLoginName
                ErrorAction = "SilentlyContinue"
            }
            $null = Remove-DbaLogin @splatRemoveLogin

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "updates the password of the existing login on the secondary without dropping it" {
            $null = Sync-DbaAvailabilityGroup @splatLoginSync

            $WarnVar | Should -BeNullOrEmpty
            $secondaryState = Invoke-DbaQuery @splatSecondaryState
            $secondaryState.principal_id | Should -Be $secondaryStateBefore.principal_id
            $secondaryState.password_hash | Should -Not -Be $secondaryStateBefore.password_hash
            $secondaryState.password_hash | Should -Be (Invoke-DbaQuery @splatPrimaryState).password_hash
        }
    }

    Context "When the pipeline is stopped" {
        BeforeAll {
            # The command runs in a runspace of its own, created by the PowerShell API without a host. There
            # Write-Progress puts every record into Streams.Progress, so a bar that was never completed shows
            # as an Id whose last record is not a completed one. The pipeline is stopped as soon as the first
            # sync record arrives, which is what Ctrl+C does. WhatIf keeps the instances unchanged. The runspace
            # imports the manifest: an import of the psm1 without a command line skips the type data.
            $splatStopSync = $splatSync.Clone()
            $splatStopSync.WhatIf = $true
            if ($TestConfig.SqlCred) {
                $splatStopSync.PrimarySqlCredential = $TestConfig.SqlCred
                $splatStopSync.SecondarySqlCredential = $TestConfig.SqlCred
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
            $null = $stopShell.AddCommand("Sync-DbaAvailabilityGroup").AddParameters($splatStopSync)
            $stopAsync = $stopShell.BeginInvoke()
            $stopWatch = [System.Diagnostics.Stopwatch]::StartNew()
            while (-not ($stopShell.Streams.Progress | Where-Object Activity -like "Syncing availability group*") -and -not $stopAsync.IsCompleted -and $stopWatch.Elapsed.TotalSeconds -lt 60) {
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
            $stopRecords | Where-Object Activity -like "Syncing availability group*" | Should -Not -BeNullOrEmpty
            $openIds | Should -BeNullOrEmpty
        }
    }

    Context "When the pipeline stops while the dedicated admin connection is open" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $dacCredentialName = "dbatoolsci_syncdac_$(Get-Random)"
            $splatDacCredential = @{
                SqlInstance    = $TestConfig.InstanceCopy1
                Name           = $dacCredentialName
                Identity       = $dacCredentialName
                SecurePassword = ConvertTo-SecureString "dbatools.IO" -AsPlainText -Force
            }
            $null = New-DbaCredential @splatDacCredential
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # Only the credentials are synced, so the dedicated admin connection is opened for Copy-DbaCredential, and
            # its first result is the first output of the command. Select-Object -First 1 stops the pipeline right
            # there, while the connection is open. The disconnect used to run only after the three commands that copy
            # passwords, so it stayed open, and SQL Server allows only one dedicated admin connection per instance.
            $splatDacSync = @{
                Primary   = $TestConfig.InstanceCopy1
                Secondary = $TestConfig.InstanceCopy2
                Exclude   = @(
                    "AgentAlert",
                    "AgentCategory",
                    "AgentJob",
                    "AgentOperator",
                    "AgentProxy",
                    "AgentSchedule",
                    "CustomErrors",
                    "DatabaseMail",
                    "DatabaseOwner",
                    "LinkedServers",
                    "LoginPermissions",
                    "Logins",
                    "SpConfigure",
                    "SystemTriggers"
                )
            }
            $dacSessionQuery = @"
SELECT COUNT(*) AS DacSessions
FROM sys.dm_exec_sessions AS s
INNER JOIN sys.endpoints AS e ON e.endpoint_id = s.endpoint_id
WHERE e.is_admin_endpoint = 1
"@
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = Get-DbaCredential -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Credential $dacCredentialName | Remove-DbaCredential
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Closes the dedicated admin connection" {
            $firstResult = Sync-DbaAvailabilityGroup @splatDacSync | Select-Object -First 1
            $firstResult.Name | Should -Be $dacCredentialName
            $WarnVar | Should -BeNullOrEmpty

            # The session can take a moment to end on the server after the client closed the connection.
            $dacWatch = [System.Diagnostics.Stopwatch]::StartNew()
            do {
                $dacSessions = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query $dacSessionQuery).DacSessions
                if ($dacSessions -gt 0) {
                    Start-Sleep -Milliseconds 200
                }
            } while ($dacSessions -gt 0 -and $dacWatch.Elapsed.TotalSeconds -lt 5)
            $dacSessions | Should -Be 0
        }
    }

    Context "When the dedicated admin connection cannot be opened" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # SQL Server allows only one dedicated admin connection per instance, so the command cannot open its own while
            # the test holds it. A blocked DAC port or remote admin connections switched off fail on the same line.
            $heldDac = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCopy1 -DedicatedAdminConnection
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # Only the credentials are synced, so the dedicated admin connection is opened for Copy-DbaCredential alone.
            $splatHeldDacSync = @{
                Primary   = $TestConfig.InstanceCopy1
                Secondary = $TestConfig.InstanceCopy2
                Exclude   = @(
                    "AgentAlert",
                    "AgentCategory",
                    "AgentJob",
                    "AgentOperator",
                    "AgentProxy",
                    "AgentSchedule",
                    "CustomErrors",
                    "DatabaseMail",
                    "DatabaseOwner",
                    "LinkedServers",
                    "LoginPermissions",
                    "Logins",
                    "SpConfigure",
                    "SystemTriggers"
                )
            }
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = $heldDac | Disconnect-DbaInstance
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Warns that the passwords need the dedicated admin connection and goes on" {
            # The failed connection used to end the command with the error of Connect-DbaInstance.
            $heldDacResult = Sync-DbaAvailabilityGroup @splatHeldDacSync -WarningAction SilentlyContinue
            $heldDacResult | Should -BeNullOrEmpty
            # One warning of the command itself, one of Copy-DbaCredential, which tries to open its own. The warning variable also
            # holds the warnings of Connect-DbaInstance, which both commands keep off the console.
            @($WarnVar | Where-Object { "$PSItem" -like "*Could not open a dedicated admin connection (DAC) to *Use -ExcludePassword to skip the passwords, or read them over a DAC on the host*commands.passworddecryption.dac -Value Local*" }) | Should -HaveCount 2
            @($WarnVar | Where-Object { "$PSItem" -like "*The commands that copy passwords will try to open their own.*" }) | Should -HaveCount 1
        }

        It "Stops with its own error under EnableException" {
            # With EnableException the failure stays terminating, so that a script cannot miss the passwords that were not copied.
            # The error comes from the command itself, no longer straight from Connect-DbaInstance.
            $heldDacError = $null
            try {
                $null = Sync-DbaAvailabilityGroup @splatHeldDacSync -EnableException
            } catch {
                $heldDacError = $PSItem
            }
            $heldDacError | Should -Not -BeNullOrEmpty
            $heldDacError.FullyQualifiedErrorId | Should -BeLike "dbatools_Sync-DbaAvailabilityGroup*"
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
                $null = Sync-DbaAvailabilityGroup @splatHeldDacSync -WarningAction SilentlyContinue
                @($WarnVar | Where-Object { "$PSItem" -like "*Could not open the dedicated admin connection on * over tcp:*" }) | Should -Not -BeNullOrEmpty
                @($WarnVar | Where-Object { "$PSItem" -like "*Could not open a dedicated admin connection (DAC) to*" }) | Should -BeNullOrEmpty
            }

            It "Stops under EnableException as well" {
                # The dedicated admin connection on the host fails inside Copy-DbaCredential. The sync must stop there, as it
                # does when its own connection fails, and not go on with the objects after the credentials.
                { Sync-DbaAvailabilityGroup @splatHeldDacSync -EnableException } | Should -Throw "*Could not open the dedicated admin connection on * over tcp:*"
            }
        }
    }

    Context "When Sync-DbaLoginPermission runs under the bar of the command" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            # A login on both instances, so Sync-DbaLoginPermission has one to sync and draws its bar
            $permissionLoginName = "dbatoolsci_syncag_perm_$(Get-Random)"
            $splatPermissionLogin = @{
                SqlInstance    = $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2
                Login          = $permissionLoginName
                SecurePassword = (ConvertTo-SecureString -String "dbatools.IO.Perm1" -AsPlainText -Force)
            }
            $null = New-DbaLogin @splatPermissionLogin
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            # Both commands draw their bar with Write-ProgressHelper. Without separate Ids the bar of
            # Sync-DbaLoginPermission replaced the one of Sync-DbaAvailabilityGroup, and its completion ended it.
            # Only the test login and every object type except LoginPermissions, so nothing else is synced and no
            # DAC is opened. The command runs in a runspace of its own, created by the PowerShell API without a host,
            # where Write-Progress puts every record into Streams.Progress.
            $splatPermissionSync = @{
                Primary   = $TestConfig.InstanceCopy1
                Secondary = $TestConfig.InstanceCopy2
                Login     = $permissionLoginName
                Exclude   = @(
                    "AgentAlert",
                    "AgentCategory",
                    "AgentJob",
                    "AgentOperator",
                    "AgentProxy",
                    "AgentSchedule",
                    "Credentials",
                    "CustomErrors",
                    "DatabaseMail",
                    "DatabaseOwner",
                    "LinkedServers",
                    "Logins",
                    "SpConfigure",
                    "SystemTriggers"
                )
            }
            if ($TestConfig.SqlCred) {
                $splatPermissionSync.PrimarySqlCredential = $TestConfig.SqlCred
                $splatPermissionSync.SecondarySqlCredential = $TestConfig.SqlCred
            }
            $permissionRunspace = [runspacefactory]::CreateRunspace()
            $permissionRunspace.Open()
            $importShell = [powershell]::Create()
            $importShell.Runspace = $permissionRunspace
            $manifestPath = Join-Path -Path (Get-Module -Name $ModuleName | Where-Object ModuleType -eq "Script" | Select-Object -First 1).ModuleBase -ChildPath "$ModuleName.psd1"
            $null = $importShell.AddCommand("Import-Module").AddParameter("Name", $manifestPath).Invoke()
            $importShell.Dispose()

            $permissionShell = [powershell]::Create()
            $permissionShell.Runspace = $permissionRunspace
            $permissionResult = $permissionShell.AddCommand("Sync-DbaAvailabilityGroup").AddParameters($splatPermissionSync).Invoke()
            $permissionRecords = @($permissionShell.Streams.Progress)
            $permissionWarnings = @($permissionShell.Streams.Warning)
            $permissionShell.Dispose()
            $permissionRunspace.Dispose()
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $splatRemovePermissionLogin = @{
                SqlInstance = $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2
                Login       = $permissionLoginName
                ErrorAction = "SilentlyContinue"
            }
            $null = Remove-DbaLogin @splatRemovePermissionLogin
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Syncs the permissions of the login" {
            $permissionWarnings | Should -BeNullOrEmpty
            ($permissionResult | Where-Object Name -eq $permissionLoginName).Status | Should -Be "Successful"
        }

        It "Shows the bar of Sync-DbaLoginPermission under its own bar and keeps its own bar until the end" {
            $syncIds = @($permissionRecords | Where-Object Activity -like "Syncing availability group*" | Select-Object -ExpandProperty ActivityId -Unique)
            $loginRecords = @($permissionRecords | Where-Object Activity -like "Executing Sync-DbaLoginPermission*")
            $syncIds | Should -HaveCount 1
            $loginRecords | Should -Not -BeNullOrEmpty
            $loginRecords.ActivityId | Should -Not -Contain $syncIds[0]
            $loginRecords | Where-Object RecordType -eq "Processing" | Should -Not -BeNullOrEmpty
            $loginRecords | Where-Object { $PSItem.RecordType -eq "Processing" -and $PSItem.ParentActivityId -ne $syncIds[0] } | Should -BeNullOrEmpty
            # Only the last record of the bar of the command completes it, and that comes after every record of the child
            $syncRecords = @($permissionRecords | Where-Object ActivityId -eq $syncIds[0])
            @($syncRecords | Where-Object RecordType -eq "Completed") | Should -HaveCount 1
            $syncRecords[-1].RecordType | Should -Be "Completed"
            $recordPositions = 0..($permissionRecords.Count - 1)
            $lastLoginPosition = ($recordPositions | Where-Object { $permissionRecords[$PSItem].Activity -like "Executing Sync-DbaLoginPermission*" } | Measure-Object -Maximum).Maximum
            $syncCompletedPosition = ($recordPositions | Where-Object { $permissionRecords[$PSItem].ActivityId -eq $syncIds[0] -and $permissionRecords[$PSItem].RecordType -eq "Completed" } | Measure-Object -Maximum).Maximum
            $lastLoginPosition | Should -BeLessThan $syncCompletedPosition
        }

        It "Leaves no bar behind" {
            # An Id stays on screen when its last record is not a completed one
            $openIds = $permissionRecords | Group-Object -Property ActivityId | Where-Object { @($PSItem.Group)[-1].RecordType -ne "Completed" } | Select-Object -ExpandProperty Name
            $openIds | Should -BeNullOrEmpty
        }
    }
}
