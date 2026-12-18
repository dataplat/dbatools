#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Remove-DbaDatabase",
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
                "InputObject",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "Should not munge system databases." {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $dbs = @( "master", "model", "tempdb", "msdb" )

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should not attempt to remove system databases." {
            foreach ($db in $dbs) {
                $db1 = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $db
                Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $db
                $db2 = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $db
                $db2.Name | Should -Be $db1.Name
            }
        }

        It "Should not take system databases offline or change their status." {
            foreach ($db in $dbs) {
                $db1 = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $db
                Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $db
                $db2 = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $db
                $db2.Status | Should -Be $db1.Status
                $db2.IsAccessible | Should -Be $db1.IsAccessible
            }
        }
    }
    Context "Should remove user databases and return useful errors if it cannot." {
        It "Should remove a non system database." {
            Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database singlerestore
            Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Database singlerestore | Stop-DbaProcess
            Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -WithReplace
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database singlerestore).IsAccessible | Should -BeTrue
            Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database singlerestore
            Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database singlerestore | Should -BeNullOrEmpty
        }
    }
    Context "Should remove restoring database and return useful errors if it cannot." {
        It "Should remove a non system database." {
            Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database singlerestore
            Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Database singlerestore | Stop-DbaProcess
            Restore-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Path "$($TestConfig.appveyorlabrepo)\singlerestore\singlerestore.bak" -WithReplace -NoRecovery
            (Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle).Databases['singlerestore'].IsAccessible | Should -BeFalse
            Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database singlerestore
            Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database singlerestore | Should -BeNullOrEmpty
        }
    }
    Context "Should report a drop that fails and leave the user access as it was." {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $dbName = "dbatoolsci_rmfail_$(Get-Random)"
            $snapshotName = "${dbName}_snap"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbName
            $splatDbInfo = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
            }
            $dbInfo = Get-DbaDatabase @splatDbInfo
            # The snapshot file goes to the data directory of the instance, which its service account can write to. The path is built with the
            # separator of the instance, not of the machine that runs the tests: Join-Path on Linux would join D:\SQLData with a slash.
            $dataPath = (Get-DbaDefaultPath -SqlInstance $TestConfig.InstanceSingle).Data.TrimEnd("\", "/")
            $pathSeparator = if ($dataPath.Contains("/") -and -not $dataPath.Contains("\")) { "/" } else { "\" }
            $snapshotFile = "$dataPath$pathSeparator$snapshotName.ss"
            $logicalName = $dbInfo.FileGroups[0].Files[0].Name
            # A database that has a snapshot cannot be dropped, whatever method is tried.
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "CREATE DATABASE [$snapshotName] ON (NAME = [$logicalName], FILENAME = N'$snapshotFile') AS SNAPSHOT OF [$dbName]"

            # A login that may alter and drop databases but not end the sessions of others, for the test of a cleanup that fails as well.
            $limitedLoginName = "dbatoolsci_rmlimited_$(Get-Random)"
            $limitedPassword = ConvertTo-SecureString -String "dbatools.IO$(Get-Random)!" -AsPlainText -Force
            $limitedCredential = New-Object System.Management.Automation.PSCredential ($limitedLoginName, $limitedPassword)
            $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $limitedLoginName -SecurePassword $limitedPassword
            $splatLimitedRole = @{
                SqlInstance = $TestConfig.InstanceSingle
                ServerRole  = "dbcreator"
                Login       = $limitedLoginName
            }
            $null = Add-DbaServerRoleMember @splatLimitedRole

            # Prompts can only be answered on a console, so the tests that decline a method run the command in a child process and answer on its standard input.
            $childScript = Join-Path -Path $TestConfig.Temp -ChildPath "Remove-DbaDatabase-prompted-$(Get-Random).ps1"
            $childCode = @"
param(`$ModulePath, `$SqlInstance, `$Database, `$StopFlag)
Import-Module `$ModulePath
if (`$StopFlag) {
    # Stands in for Ctrl+C: once the test creates the flag file, the running pipeline is stopped, and the prompt that is answered next ends it.
    `$watcher = [PowerShell]::Create()
    `$null = `$watcher.AddScript({
        param(`$Runspace, `$Flag)
        while (-not (Test-Path -Path `$Flag)) { Start-Sleep -Milliseconds 100 }
        `$bindingFlags = [System.Reflection.BindingFlags]"Instance, Public, NonPublic"
        `$Runspace.GetType().GetMethod("GetCurrentlyRunningPipeline", `$bindingFlags).Invoke(`$Runspace, `$null).StopAsync()
        Set-Content -Path "`$Flag.stopped" -Value "stopped"
    }).AddArgument(`$Host.Runspace).AddArgument(`$StopFlag)
    `$null = `$watcher.BeginInvoke()
}
`$splatRemove = @{
    SqlInstance     = `$SqlInstance
    Database        = `$Database
    Confirm         = `$true
    WarningVariable = "childWarning"
    WarningAction   = "SilentlyContinue"
}
if (`$env:DBATOOLSCI_USER) {
    `$splatRemove.SqlCredential = New-Object System.Management.Automation.PSCredential (`$env:DBATOOLSCI_USER, (ConvertTo-SecureString `$env:DBATOOLSCI_PASSWORD -AsPlainText -Force))
}
try {
    if (`$env:DBATOOLSCI_ENABLEEXCEPTION) {
        `$splatRemove.EnableException = `$true
        try {
            `$result = Remove-DbaDatabase @splatRemove
        } catch {
            "THROWN:`$(`$PSItem.Exception.Message)"
            "DROPERROR:`$(`$PSItem.Exception.Data[`"DropError`"].Message)"
            "CLEANUPERROR:`$(`$PSItem.Exception.Data[`"CleanupError`"].Message)"
        }
    } else {
        `$result = Remove-DbaDatabase @splatRemove
    }
} finally {
    if (`$StopFlag) {
        # A stopped pipeline ends the script here, and writing to the output stream would end this finally too, so the warnings go to the console.
        [Console]::Out.WriteLine("STOPPEDWARNING:`$childWarning")
    }
}
"STATUS:`$(`$result.Status)"
"WARNING:`$childWarning"
"@
            Set-Content -Path $childScript -Value $childCode
            $childModulePath = Join-Path -Path (Get-Module -Name dbatools | Where-Object ModuleType -eq "Script").ModuleBase -ChildPath "dbatools.psd1"

            function Start-PromptedRemove {
                param(
                    # The login the child connects with, instead of the one of the tests.
                    [System.Management.Automation.PSCredential]$Credential = $TestConfig.SqlCred,
                    [switch]$EnableException,
                    # A file whose creation stops the pipeline of the child, like Ctrl+C.
                    [string]$StopFlag
                )
                $startInfo = New-Object System.Diagnostics.ProcessStartInfo
                $startInfo.FileName = (Get-Process -Id $PID).Path
                $startInfo.Arguments = "-NoProfile -NoLogo -ExecutionPolicy Bypass -File `"$childScript`" `"$childModulePath`" `"$($TestConfig.InstanceSingle)`" `"$dbName`""
                if ($StopFlag) {
                    $startInfo.Arguments += " `"$StopFlag`""
                }
                $startInfo.UseShellExecute = $false
                $startInfo.RedirectStandardInput = $true
                $startInfo.RedirectStandardOutput = $true
                if ($Credential) {
                    # Only the child process gets the credential.
                    $startInfo.EnvironmentVariables["DBATOOLSCI_USER"] = $Credential.UserName
                    $startInfo.EnvironmentVariables["DBATOOLSCI_PASSWORD"] = $Credential.GetNetworkCredential().Password
                }
                if ($EnableException) {
                    $startInfo.EnvironmentVariables["DBATOOLSCI_ENABLEEXCEPTION"] = "1"
                }
                $process = [System.Diagnostics.Process]::Start($startInfo)
                [PSCustomObject]@{
                    Process = $process
                    Output  = $process.StandardOutput.ReadToEndAsync()
                }
            }

            function Wait-PromptedRemove {
                param($Child)
                # A child that still waits for an answer after three minutes fails the test instead of blocking the run.
                $Child.Process.StandardInput.Close()
                if ($Child.Process.WaitForExit(180000)) {
                    $Child.Output.Result
                }
            }

            function Stop-PromptedRemove {
                param($Child)
                if (-not $Child.Process.HasExited) {
                    $Child.Process.Kill()
                }
                $Child.Process.Dispose()
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Each step runs even when a step before it throws, such as the ALTER DATABASE that fails with error 5064 while a session holds the
            # single user slot of the database: the login and the test defaults are cleaned up all the same, and an error still fails the run.
            try {
                try {
                    Remove-Item -Path $childScript -ErrorAction SilentlyContinue
                    $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "IF DB_ID(N'$snapshotName') IS NOT NULL DROP DATABASE [$snapshotName]"
                } finally {
                    try {
                        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "IF DB_ID(N'$dbName') IS NOT NULL BEGIN ALTER DATABASE [$dbName] SET MULTI_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$dbName] END"
                    } finally {
                        $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $limitedLoginName -ErrorAction SilentlyContinue
                    }
                }
            } finally {
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }
        }

        It "Should warn and return the error as Status" {
            $WarnVar = $null
            $splatRemove = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Database      = $dbName
                WarningAction = "SilentlyContinue"
            }
            $result = Remove-DbaDatabase @splatRemove
            $WarnVar | Should -Match "Failed to drop database"
            $result.Database | Should -Be $dbName
            $result.Status | Should -Match "snapshot"
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName) | Should -Not -BeNullOrEmpty
        }

        It "Should throw with -EnableException" {
            $splatRemove = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $dbName
                EnableException = $true
            }
            { Remove-DbaDatabase @splatRemove } | Should -Throw "*snapshot*"
        }

        It "Should not leave the database in SINGLE_USER" {
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName -WarningAction SilentlyContinue
            $query = "SELECT user_access_desc FROM sys.databases WHERE name = N'$dbName'"
            (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $query).user_access_desc | Should -Be "MULTI_USER"
        }

        It "Should not leave a session of its own in the database" {
            # With the SMO database as the target of the error, the logging runspace of this process reads the whole object tree in the background.
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName -WarningAction SilentlyContinue
            $splatConnectionString = @{
                SqlInstance         = $TestConfig.InstanceSingle
                Credential          = $TestConfig.SqlCred
                Database            = "master"
                NonPooledConnection = $true
            }
            $watchConnection = New-Object Microsoft.Data.SqlClient.SqlConnection (New-DbaConnectionString @splatConnectionString)
            $watchCommand = $watchConnection.CreateCommand()
            $watchCommand.CommandText = "SELECT COUNT(*) FROM sys.sysprocesses WHERE dbid = DB_ID(N'$dbName') AND RTRIM(hostprocess) = '$PID'"
            $ownSessions = 0
            try {
                $watchConnection.Open()
                $deadline = (Get-Date).AddSeconds(5)
                while ((Get-Date) -lt $deadline) {
                    $ownSessions += $watchCommand.ExecuteScalar()
                    Start-Sleep -Milliseconds 100
                }
            } finally {
                $watchConnection.Dispose()
            }
            $ownSessions | Should -Be 0
        }

        It "Should give back RESTRICTED_USER when the database was restricted before" {
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "ALTER DATABASE [$dbName] SET RESTRICTED_USER WITH ROLLBACK IMMEDIATE"
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName -WarningAction SilentlyContinue
            $query = "SELECT user_access_desc FROM sys.databases WHERE name = N'$dbName'"
            (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $query).user_access_desc | Should -Be "RESTRICTED_USER"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "ALTER DATABASE [$dbName] SET MULTI_USER WITH ROLLBACK IMMEDIATE"
        }

        It "Should read the user access from the server for a piped database" {
            # The SMO object still caches MULTI_USER after another session restricts the database.
            $pipedDb = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName
            $pipedDb.UserAccess | Should -Be "Multiple"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "ALTER DATABASE [$dbName] SET RESTRICTED_USER WITH ROLLBACK IMMEDIATE"
            $result = $pipedDb | Remove-DbaDatabase -WarningAction SilentlyContinue
            $result.Status | Should -Match "snapshot"
            $query = "SELECT user_access_desc FROM sys.databases WHERE name = N'$dbName'"
            (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $query).user_access_desc | Should -Be "RESTRICTED_USER"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "ALTER DATABASE [$dbName] SET MULTI_USER WITH ROLLBACK IMMEDIATE"
        }

        It "Should give back the user access and report the failure when the last method is declined" {
            # Confirm KillDatabase and the T-SQL fallback, which both set SINGLE_USER before their drop fails, then decline the SMO drop.
            $child = Start-PromptedRemove
            try {
                $child.Process.StandardInput.WriteLine("Y")
                $child.Process.StandardInput.WriteLine("Y")
                $child.Process.StandardInput.WriteLine("N")
                $childText = Wait-PromptedRemove -Child $child
            } finally {
                Stop-PromptedRemove -Child $child
            }
            $childText | Should -Match "STATUS:(.|\n)*snapshot"
            $childText | Should -Match "WARNING:.*Failed to drop database"
            $query = "SELECT user_access_desc FROM sys.databases WHERE name = N'$dbName'"
            (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $query).user_access_desc | Should -Be "MULTI_USER"
        }

        It "Should give back the user access when the pipeline is stopped at a later prompt" {
            # Confirm KillDatabase, which leaves the database in SINGLE_USER when its drop fails, then stop the pipeline at the second prompt, as
            # Ctrl+C would. Nothing after the attempts runs then, so only a finally can give the user access back.
            $stopFlag = Join-Path -Path $TestConfig.Temp -ChildPath "Remove-DbaDatabase-stop-$(Get-Random)"
            $query = "SELECT user_access_desc FROM sys.databases WHERE name = N'$dbName'"
            $child = Start-PromptedRemove -StopFlag $stopFlag
            try {
                $child.Process.StandardInput.WriteLine("Y")
                $deadline = (Get-Date).AddSeconds(120)
                do {
                    Start-Sleep -Milliseconds 250
                    $accessAtPrompt = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $query).user_access_desc
                } until ($accessAtPrompt -eq "SINGLE_USER" -or $child.Process.HasExited -or (Get-Date) -gt $deadline)
                $accessAtPrompt | Should -Be "SINGLE_USER"
                Set-Content -Path $stopFlag -Value "stop"
                $deadline = (Get-Date).AddSeconds(30)
                while (-not (Test-Path -Path "$stopFlag.stopped") -and (Get-Date) -lt $deadline) {
                    Start-Sleep -Milliseconds 100
                }
                "$stopFlag.stopped" | Should -Exist
                $child.Process.StandardInput.WriteLine("Y")
                $childText = Wait-PromptedRemove -Child $child
                $accessAfter = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $query).user_access_desc
            } finally {
                Stop-PromptedRemove -Child $child
                Remove-Item -Path $stopFlag, "$stopFlag.stopped" -ErrorAction SilentlyContinue
                # A database left in SINGLE_USER would fail the tests after this one too.
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "ALTER DATABASE [$dbName] SET MULTI_USER WITH ROLLBACK IMMEDIATE"
            }
            # The stopped pipeline never reaches the lines after the command.
            $childText | Should -Not -Match "STATUS:"
            $accessAfter | Should -Be "MULTI_USER"
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName).Name | Should -Be $dbName
        }

        It "Should give back the user access the database had when the first drop was confirmed" {
            # Another session restricts the database while the command waits at the first prompt. The failed drop then gives back RESTRICTED_USER,
            # not the MULTI_USER the database had when the command started.
            $query = "SELECT user_access_desc FROM sys.databases WHERE name = N'$dbName'"
            $child = Start-PromptedRemove
            try {
                # The child is at the first prompt once its session is connected and has had a moment to list the databases.
                $deadline = (Get-Date).AddSeconds(120)
                do {
                    Start-Sleep -Milliseconds 250
                    $childSessions = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "SELECT COUNT(*) AS Sessions FROM sys.dm_exec_sessions WHERE host_process_id = $($child.Process.Id)").Sessions
                } until ($childSessions -gt 0 -or $child.Process.HasExited -or (Get-Date) -gt $deadline)
                $childSessions | Should -BeGreaterThan 0
                Start-Sleep -Seconds 5
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "ALTER DATABASE [$dbName] SET RESTRICTED_USER WITH ROLLBACK IMMEDIATE"
                # Confirm KillDatabase, whose drop fails, then decline the T-SQL fallback.
                $child.Process.StandardInput.WriteLine("Y")
                $child.Process.StandardInput.WriteLine("N")
                $childText = Wait-PromptedRemove -Child $child
                $accessAfter = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $query).user_access_desc
            } finally {
                Stop-PromptedRemove -Child $child
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "ALTER DATABASE [$dbName] SET MULTI_USER WITH ROLLBACK IMMEDIATE"
            }
            $childText | Should -Match "WARNING:.*Failed to drop database"
            $accessAfter | Should -Be "RESTRICTED_USER"
        }

        It "Should end a session that holds the single user slot to give back the user access" {
            # Confirm KillDatabase, which leaves the database in SINGLE_USER when its drop fails. While the command waits at the second prompt,
            # another session takes the only slot, so SQL Server refuses a plain ALTER DATABASE with error 5064. Then decline the T-SQL fallback.
            $splatConnectionString = @{
                SqlInstance         = $TestConfig.InstanceSingle
                Credential          = $TestConfig.SqlCred
                Database            = $dbName
                NonPooledConnection = $true
            }
            $slotConnectionBuilder = New-Object Microsoft.Data.SqlClient.SqlConnectionStringBuilder (New-DbaConnectionString @splatConnectionString)
            # Without this, the connection would silently come back after it was ended.
            $slotConnectionBuilder["Connect Retry Count"] = 0
            $slotConnection = New-Object Microsoft.Data.SqlClient.SqlConnection $slotConnectionBuilder.ConnectionString
            $slotCommand = $slotConnection.CreateCommand()
            $slotCommand.CommandText = "SELECT user_access_desc FROM sys.databases WHERE database_id = DB_ID()"
            # The database is watched on a connection of its own in master, so that nothing of this test but the slot connection enters the database.
            $splatConnectionString.Database = "master"
            $watchConnection = New-Object Microsoft.Data.SqlClient.SqlConnection (New-DbaConnectionString @splatConnectionString)
            $watchCommand = $watchConnection.CreateCommand()
            $watchCommand.CommandText = "SELECT user_access_desc FROM sys.databases WHERE name = N'$dbName'"
            $child = Start-PromptedRemove
            try {
                $watchConnection.Open()
                $child.Process.StandardInput.WriteLine("Y")
                $deadline = (Get-Date).AddSeconds(120)
                do {
                    Start-Sleep -Milliseconds 250
                    $accessAtPrompt = $watchCommand.ExecuteScalar()
                } until ($accessAtPrompt -eq "SINGLE_USER" -or $child.Process.HasExited -or (Get-Date) -gt $deadline)
                $accessAtPrompt | Should -Be "SINGLE_USER"
                $slotConnection.Open()
                $slotCommand.ExecuteScalar() | Should -Be "SINGLE_USER"
                $child.Process.StandardInput.WriteLine("N")
                $childText = Wait-PromptedRemove -Child $child
                $accessAfter = $watchCommand.ExecuteScalar()
                { $slotCommand.ExecuteScalar() } | Should -Throw
            } finally {
                Stop-PromptedRemove -Child $child
                $slotConnection.Dispose()
                $watchConnection.Dispose()
            }
            $childText | Should -Match "WARNING:.*Failed to drop database"
            $childText | Should -Not -Match "Could not set it back"
            $accessAfter | Should -Be "MULTI_USER"
        }

        It "Should name both failures in the exception when the user access cannot be given back either" {
            # The child connects with the login that may alter and drop databases but not end the sessions of others, so the KILL of the
            # cleanup finds no session to end. While the command waits at the second prompt, a session of the tests takes the only slot, so
            # every attempt to give back the user access fails with error 5064. The T-SQL fallback and the SMO drop are declined, and the
            # command stops with -EnableException.
            $splatConnectionString = @{
                SqlInstance         = $TestConfig.InstanceSingle
                Credential          = $TestConfig.SqlCred
                Database            = $dbName
                NonPooledConnection = $true
            }
            $slotConnectionBuilder = New-Object Microsoft.Data.SqlClient.SqlConnectionStringBuilder (New-DbaConnectionString @splatConnectionString)
            $slotConnectionBuilder["Connect Retry Count"] = 0
            $slotConnection = New-Object Microsoft.Data.SqlClient.SqlConnection $slotConnectionBuilder.ConnectionString
            $splatConnectionString.Database = "master"
            $watchConnection = New-Object Microsoft.Data.SqlClient.SqlConnection (New-DbaConnectionString @splatConnectionString)
            $watchCommand = $watchConnection.CreateCommand()
            $watchCommand.CommandText = "SELECT user_access_desc FROM sys.databases WHERE name = N'$dbName'"
            $child = Start-PromptedRemove -Credential $limitedCredential -EnableException
            try {
                $watchConnection.Open()
                $child.Process.StandardInput.WriteLine("Y")
                $deadline = (Get-Date).AddSeconds(120)
                do {
                    Start-Sleep -Milliseconds 250
                    $accessAtPrompt = $watchCommand.ExecuteScalar()
                } until ($accessAtPrompt -eq "SINGLE_USER" -or $child.Process.HasExited -or (Get-Date) -gt $deadline)
                $accessAtPrompt | Should -Be "SINGLE_USER"
                $slotConnection.Open()
                # Decline the T-SQL fallback and the SMO drop.
                $child.Process.StandardInput.WriteLine("N")
                $child.Process.StandardInput.WriteLine("N")
                $childText = Wait-PromptedRemove -Child $child
                $accessAfter = $watchCommand.ExecuteScalar()
            } finally {
                Stop-PromptedRemove -Child $child
                $slotConnection.Dispose()
                $watchConnection.Dispose()
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "IF EXISTS (SELECT * FROM sys.databases WHERE name = N'$dbName' AND user_access_desc = 'SINGLE_USER') ALTER DATABASE [$dbName] SET MULTI_USER WITH ROLLBACK IMMEDIATE"
            }
            $accessAfter | Should -Be "SINGLE_USER"
            # The drop failure and the failure to give back the user access, in the message and in the Data of the exception.
            $childText | Should -Match "THROWN:.*snapshot.*Could not set it back to MULTI_USER either, so it stays in SINGLE_USER:.*single-user mode"
            $childText | Should -Match "DROPERROR:.*Kill database failed"
            $childText | Should -Match "CLEANUPERROR:.*single-user mode"
        }

        It "Should warn when the user access cannot be given back after the pipeline is stopped" {
            # As above, the child cannot end the session of the tests that takes the only slot, so giving back the user access fails. The pipeline
            # is stopped at the second prompt, so nothing after the attempts runs, and the finally has to report it.
            $splatConnectionString = @{
                SqlInstance         = $TestConfig.InstanceSingle
                Credential          = $TestConfig.SqlCred
                Database            = $dbName
                NonPooledConnection = $true
            }
            $slotConnectionBuilder = New-Object Microsoft.Data.SqlClient.SqlConnectionStringBuilder (New-DbaConnectionString @splatConnectionString)
            $slotConnectionBuilder["Connect Retry Count"] = 0
            $slotConnection = New-Object Microsoft.Data.SqlClient.SqlConnection $slotConnectionBuilder.ConnectionString
            $splatConnectionString.Database = "master"
            $watchConnection = New-Object Microsoft.Data.SqlClient.SqlConnection (New-DbaConnectionString @splatConnectionString)
            $watchCommand = $watchConnection.CreateCommand()
            $watchCommand.CommandText = "SELECT user_access_desc FROM sys.databases WHERE name = N'$dbName'"
            $stopFlag = Join-Path -Path $TestConfig.Temp -ChildPath "Remove-DbaDatabase-stop-$(Get-Random)"
            $child = Start-PromptedRemove -Credential $limitedCredential -StopFlag $stopFlag
            try {
                $watchConnection.Open()
                $child.Process.StandardInput.WriteLine("Y")
                $deadline = (Get-Date).AddSeconds(120)
                do {
                    Start-Sleep -Milliseconds 250
                    $accessAtPrompt = $watchCommand.ExecuteScalar()
                } until ($accessAtPrompt -eq "SINGLE_USER" -or $child.Process.HasExited -or (Get-Date) -gt $deadline)
                $accessAtPrompt | Should -Be "SINGLE_USER"
                $slotConnection.Open()
                Set-Content -Path $stopFlag -Value "stop"
                $deadline = (Get-Date).AddSeconds(30)
                while (-not (Test-Path -Path "$stopFlag.stopped") -and (Get-Date) -lt $deadline) {
                    Start-Sleep -Milliseconds 100
                }
                "$stopFlag.stopped" | Should -Exist
                $child.Process.StandardInput.WriteLine("Y")
                $childText = Wait-PromptedRemove -Child $child
                $accessAfter = $watchCommand.ExecuteScalar()
            } finally {
                Stop-PromptedRemove -Child $child
                $slotConnection.Dispose()
                $watchConnection.Dispose()
                Remove-Item -Path $stopFlag, "$stopFlag.stopped" -ErrorAction SilentlyContinue
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "IF EXISTS (SELECT * FROM sys.databases WHERE name = N'$dbName' AND user_access_desc = 'SINGLE_USER') ALTER DATABASE [$dbName] SET MULTI_USER WITH ROLLBACK IMMEDIATE"
            }
            $accessAfter | Should -Be "SINGLE_USER"
            $childText | Should -Not -Match "STATUS:"
            $childText | Should -Match "STOPPEDWARNING:.*stays in SINGLE_USER, could not set it back to MULTI_USER.*single-user mode"
        }

        It "Should leave a database that replaced the one it could not drop alone" {
            # Confirm KillDatabase, which leaves the database in SINGLE_USER when its drop fails. While the command waits at the second prompt,
            # another session drops the snapshot and the database, creates a new database with the same name and takes its single user slot for
            # maintenance. Then decline the T-SQL fallback. The cleanup must not end that session or change the mode of the new database.
            $splatConnectionString = @{
                SqlInstance         = $TestConfig.InstanceSingle
                Credential          = $TestConfig.SqlCred
                Database            = "master"
                NonPooledConnection = $true
            }
            $watchConnection = New-Object Microsoft.Data.SqlClient.SqlConnection (New-DbaConnectionString @splatConnectionString)
            $watchCommand = $watchConnection.CreateCommand()
            $watchCommand.CommandText = "SELECT user_access_desc FROM sys.databases WHERE name = N'$dbName'"
            $slotConnectionBuilder = New-Object Microsoft.Data.SqlClient.SqlConnectionStringBuilder (New-DbaConnectionString @splatConnectionString)
            # Without this, the connection would silently come back after it was ended.
            $slotConnectionBuilder["Connect Retry Count"] = 0
            $slotConnection = New-Object Microsoft.Data.SqlClient.SqlConnection $slotConnectionBuilder.ConnectionString
            $slotCommand = $slotConnection.CreateCommand()
            $slotCommand.CommandText = "SELECT user_access_desc FROM sys.databases WHERE database_id = DB_ID() AND name = N'$dbName'"
            $child = Start-PromptedRemove
            try {
                $watchConnection.Open()
                $child.Process.StandardInput.WriteLine("Y")
                $deadline = (Get-Date).AddSeconds(120)
                do {
                    Start-Sleep -Milliseconds 250
                    $accessAtPrompt = $watchCommand.ExecuteScalar()
                } until ($accessAtPrompt -eq "SINGLE_USER" -or $child.Process.HasExited -or (Get-Date) -gt $deadline)
                $accessAtPrompt | Should -Be "SINGLE_USER"
                $replaceCommand = $watchConnection.CreateCommand()
                $replaceCommand.CommandText = "DROP DATABASE [$snapshotName]; DROP DATABASE [$dbName]; CREATE DATABASE [$dbName]"
                $null = $replaceCommand.ExecuteNonQuery()
                # The session that sets SINGLE_USER holds the slot, so the maintenance session sets it itself and then goes into the database.
                $slotConnection.Open()
                $holdSlotCommand = $slotConnection.CreateCommand()
                $holdSlotCommand.CommandText = "ALTER DATABASE [$dbName] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; USE [$dbName]"
                $null = $holdSlotCommand.ExecuteNonQuery()
                $slotCommand.ExecuteScalar() | Should -Be "SINGLE_USER"
                $child.Process.StandardInput.WriteLine("N")
                $childText = Wait-PromptedRemove -Child $child
                $accessAfter = $watchCommand.ExecuteScalar()
                $slotAccessAfter = $slotCommand.ExecuteScalar()
            } finally {
                Stop-PromptedRemove -Child $child
                $slotConnection.Dispose()
                $watchConnection.Dispose()
                # Put back the database with its snapshot for the tests after this one.
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "IF DB_ID(N'$snapshotName') IS NOT NULL DROP DATABASE [$snapshotName]"
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "IF DB_ID(N'$dbName') IS NOT NULL BEGIN ALTER DATABASE [$dbName] SET MULTI_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$dbName] END"
                $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbName
                # New-DbaDatabase names the data file as it did in BeforeAll, so the snapshot uses the same logical name. Reading it through SMO again
                # would leave a pooled session in the database, and the drop in AfterAll would find the database in use.
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "CREATE DATABASE [$snapshotName] ON (NAME = [$logicalName], FILENAME = N'$snapshotFile') AS SNAPSHOT OF [$dbName]"
            }
            $childText | Should -Match "WARNING:.*Failed to drop database"
            $slotAccessAfter | Should -Be "SINGLE_USER"
            $accessAfter | Should -Be "SINGLE_USER"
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
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $ciDbName = "dbatoolsci_removecase_$(Get-Random)"
            # A database whose name is a number, which PowerShell passes on as a number when it is given without quotes.
            $ciNumericDbName = "$(Get-Random -Minimum 100000000 -Maximum 999999999)"
            # Only the databases this test created may be dropped, not one that had the name before.
            $ciCreatedDbs = @()
            foreach ($ciNewDb in $ciDbName, $ciNumericDbName) {
                $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $ciNewDb
                $ciCreatedDbs += $ciNewDb
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            foreach ($ciDb in $ciCreatedDbs) {
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "IF DB_ID(N'$ciDb') IS NOT NULL DROP DATABASE [$ciDb]"
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Removes the database" {
            $result = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $ciDbName.ToUpperInvariant()
            # Before the query below, which sets the warning variable of its own.
            $WarnVar | Should -BeNullOrEmpty
            $result.Database | Should -BeExactly $ciDbName
            $result.Status | Should -Be "Dropped"
            (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "SELECT name FROM sys.databases").name | Should -Not -Contain $ciDbName
        }

        It "Removes a database named like a number that is given as a number" {
            # -Database takes objects, so the number reaches the comparison as a number.
            $result = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database ([int]$ciNumericDbName)
            # Before the query below, which sets the warning variable of its own.
            $WarnVar | Should -BeNullOrEmpty
            $result.Database | Should -BeExactly $ciNumericDbName
            $result.Status | Should -Be "Dropped"
            (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "SELECT name FROM sys.databases").name | Should -Not -Contain $ciNumericDbName
        }

        It "Leaves msdb out when it was looked up in another case" {
            # SMO keeps the spelling of the lookup, so this is msdb with the name MSDB.
            $msdbOtherCase = (Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle).Databases["MSDB"]
            $msdbOtherCase.Name | Should -BeExactly "MSDB"
            # -WhatIf, so that msdb stays as it is also when the command takes it for a user database. Then it would only ask
            # whether to drop it, and that question goes to the host, where the test cannot read it.
            $verboseRecords = $msdbOtherCase | Remove-DbaDatabase -WhatIf -Verbose 4>&1
            @($verboseRecords | Where-Object { "$PSItem" -like "*is the system database msdb, which cannot be removed*" }) | Should -HaveCount 1
            $WarnVar | Should -BeNullOrEmpty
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
            # A user database can be named MSDB only where names are compared with case.
            $csMsdbTmp = "dbatoolsci_MSDB_$csRandom"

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
            $null = New-DbaDatabase -SqlInstance $csServer -Name $csMsdbTmp
            # Only the database this test renamed may be dropped as MSDB, not one that was there before or came later.
            $csMsdbGuid = $csServer.Query("SELECT service_broker_guid FROM sys.databases WHERE name = N'$csMsdbTmp'").service_broker_guid
            $null = $csServer.Query("ALTER DATABASE [$csMsdbTmp] MODIFY NAME = [MSDB]")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            foreach ($csDb in $csUpperDb, $csLowerDb, "$($csLowerDb)_tmp", $csMsdbTmp) {
                $null = $csServer.Query("IF DB_ID(N'$csDb') IS NOT NULL DROP DATABASE [$csDb]")
            }
            # Only on an instance that compares names with case does [MSDB] name the user database and not msdb.
            if ($csMsdbGuid -and $csBehaviour.IsCaseSensitive -eq 1) {
                $null = $csServer.Query("IF EXISTS (SELECT 1 FROM sys.databases WHERE name = N'MSDB' AND service_broker_guid = N'$csMsdbGuid') DROP DATABASE [MSDB]")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Removes only the database of the name given" {
            $result = Remove-DbaDatabase -SqlInstance $csInstance -Database $csUpperDb
            @($result).Count | Should -Be 1
            $result.Database | Should -BeExactly $csUpperDb
            $result.Status | Should -Be "Dropped"
            $names = $csServer.Query("SELECT name FROM sys.databases").name
            $names -ccontains $csUpperDb | Should -BeFalse
            $names -ccontains $csLowerDb | Should -BeTrue
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Removes a user database named MSDB and keeps msdb" {
            $result = Remove-DbaDatabase -SqlInstance $csInstance -Database MSDB
            @($result).Count | Should -Be 1
            $result.Database | Should -BeExactly "MSDB"
            $result.Status | Should -Be "Dropped"
            $names = $csServer.Query("SELECT name FROM sys.databases").name
            $names -ccontains "MSDB" | Should -BeFalse
            $names -ccontains "msdb" | Should -BeTrue
            $WarnVar | Should -BeNullOrEmpty
        }
    }
}