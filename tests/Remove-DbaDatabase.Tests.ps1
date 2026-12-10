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
param(`$ModulePath, `$SqlInstance, `$Database)
Import-Module `$ModulePath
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
"STATUS:`$(`$result.Status)"
"WARNING:`$childWarning"
"@
            Set-Content -Path $childScript -Value $childCode
            $childModulePath = Join-Path -Path (Get-Module -Name dbatools | Where-Object ModuleType -eq "Script").ModuleBase -ChildPath "dbatools.psd1"

            function Start-PromptedRemove {
                param(
                    # The login the child connects with, instead of the one of the tests.
                    [System.Management.Automation.PSCredential]$Credential = $TestConfig.SqlCred,
                    [switch]$EnableException
                )
                $startInfo = New-Object System.Diagnostics.ProcessStartInfo
                $startInfo.FileName = (Get-Process -Id $PID).Path
                $startInfo.Arguments = "-NoProfile -NoLogo -ExecutionPolicy Bypass -File `"$childScript`" `"$childModulePath`" `"$($TestConfig.InstanceSingle)`" `"$dbName`""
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

            Remove-Item -Path $childScript -ErrorAction SilentlyContinue
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "IF DB_ID(N'$snapshotName') IS NOT NULL DROP DATABASE [$snapshotName]"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "IF DB_ID(N'$dbName') IS NOT NULL BEGIN ALTER DATABASE [$dbName] SET MULTI_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$dbName] END"
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $limitedLoginName -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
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
    }
}