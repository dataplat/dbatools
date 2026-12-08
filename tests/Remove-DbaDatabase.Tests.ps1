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
            $snapshotFile = Join-Path -Path (Split-Path -Path $dbInfo.PrimaryFilePath) -ChildPath "$snapshotName.ss"
            $logicalName = $dbInfo.FileGroups[0].Files[0].Name
            # A database that has a snapshot cannot be dropped, whatever method is tried.
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "CREATE DATABASE [$snapshotName] ON (NAME = [$logicalName], FILENAME = N'$snapshotFile') AS SNAPSHOT OF [$dbName]"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "IF DB_ID(N'$snapshotName') IS NOT NULL DROP DATABASE [$snapshotName]"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "IF DB_ID(N'$dbName') IS NOT NULL BEGIN ALTER DATABASE [$dbName] SET MULTI_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$dbName] END"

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
            # Confirm KillDatabase and the T-SQL fallback, which sets SINGLE_USER before its drop fails, then decline the SMO drop.
            # Prompts can only be answered on a console, so a child process gets the answers on its standard input.
            $childScript = Join-Path -Path $TestConfig.Temp -ChildPath "Remove-DbaDatabase-declined-$(Get-Random).ps1"
            $modulePath = (Get-Module -Name dbatools | Where-Object ModuleType -eq "Script").Path
            $credentialLine = ""
            if ($TestConfig.SqlCred) {
                $credentialLine = "`$PSDefaultParameterValues[`"*:SqlCredential`"] = New-Object System.Management.Automation.PSCredential (`$env:DBATOOLSCI_USER, (ConvertTo-SecureString `$env:DBATOOLSCI_PASSWORD -AsPlainText -Force))"
                $env:DBATOOLSCI_USER = $TestConfig.SqlCred.UserName
                $env:DBATOOLSCI_PASSWORD = $TestConfig.SqlCred.GetNetworkCredential().Password
            }
            $childCode = @"
Import-Module "$modulePath"
$credentialLine
`$result = Remove-DbaDatabase -SqlInstance "$($TestConfig.InstanceSingle)" -Database "$dbName" -Confirm -WarningVariable childWarning -WarningAction SilentlyContinue
"STATUS:`$(`$result.Status)"
"WARNING:`$childWarning"
"@
            Set-Content -Path $childScript -Value $childCode
            try {
                $hostPath = (Get-Process -Id $PID).Path
                $childOutput = "Y", "Y", "N" | & $hostPath -NoProfile -NoLogo -ExecutionPolicy Bypass -File $childScript
            } finally {
                Remove-Item -Path $childScript -ErrorAction SilentlyContinue
                Remove-Item -Path Env:\DBATOOLSCI_USER, Env:\DBATOOLSCI_PASSWORD -ErrorAction SilentlyContinue
            }
            $childText = $childOutput -join "`n"
            $childText | Should -Match "STATUS:(.|\n)*snapshot"
            $childText | Should -Match "WARNING:.*Failed to drop database"
            $query = "SELECT user_access_desc FROM sys.databases WHERE name = N'$dbName'"
            (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $query).user_access_desc | Should -Be "MULTI_USER"
        }

        It "Should give back the user access when another session takes the single user slot" {
            # A second session waits for SINGLE_USER, takes the only slot and holds it, so SQL Server refuses a plain ALTER DATABASE with error 5064.
            $splatConnectionString = @{
                SqlInstance         = $TestConfig.InstanceSingle
                Credential          = $TestConfig.SqlCred
                Database            = $dbName
                NonPooledConnection = $true
            }
            $slotConnectionString = New-DbaConnectionString @splatConnectionString
            $splatConnectionString.Database = "master"
            $watchConnectionString = New-DbaConnectionString @splatConnectionString
            $slotHolder = [PowerShell]::Create()
            $null = $slotHolder.AddScript({
                    param($ConnectionString, $WatchConnectionString, $DatabaseName)
                    $held = $false
                    $watchConnection = New-Object Microsoft.Data.SqlClient.SqlConnection $WatchConnectionString
                    $watchConnection.Open()
                    $watchCommand = $watchConnection.CreateCommand()
                    $watchCommand.CommandText = "SELECT user_access_desc FROM sys.databases WHERE name = N'$($DatabaseName.Replace("'", "''"))'"
                    $deadline = (Get-Date).AddSeconds(60)
                    while (-not $held -and (Get-Date) -lt $deadline) {
                        if ($watchCommand.ExecuteScalar() -eq "SINGLE_USER") {
                            $slotConnection = New-Object Microsoft.Data.SqlClient.SqlConnection $ConnectionString
                            try {
                                $slotConnection.Open()
                                $held = $true
                                Start-Sleep -Seconds 20
                            } catch {
                                Write-Verbose -Message "Could not take the single user slot: $($_.Exception.Message)"
                            } finally {
                                $slotConnection.Dispose()
                            }
                        }
                    }
                    $watchConnection.Dispose()
                    $held
                }).AddArgument($slotConnectionString).AddArgument($watchConnectionString).AddArgument($dbName)
            $slotHandle = $slotHolder.BeginInvoke()
            try {
                Start-Sleep -Seconds 1
                $result = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName -WarningAction SilentlyContinue
                $query = "SELECT user_access_desc FROM sys.databases WHERE name = N'$dbName'"
                $accessAfter = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $query).user_access_desc
                $slotTaken = $slotHolder.EndInvoke($slotHandle)
            } finally {
                $slotHolder.Dispose()
            }
            $slotTaken | Should -BeTrue
            $result.Status | Should -Match "snapshot"
            $accessAfter | Should -Be "MULTI_USER"
        }
    }
}