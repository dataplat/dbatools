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
    }
}