#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Remove-DbaDbOrphanUser",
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
                "ExcludeDatabase",
                "User",
                "Force",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $random = Get-Random
        $dbname = "dbatoolsci_$random"
        $login1 = "dbatoolssci_user1_$random"
        $login2 = "dbatoolssci_user2_$random"
        $schema = "dbatoolssci_Schema_$random"
        $securePassword = ConvertTo-SecureString "MyV3ry`$ecur3P@ssw0rd" -AsPlainText -Force
        $plaintext = "BigOlPassword!"

        $null = New-DbaDatabase -SqlInstance $server -Name $dbname -Owner sa

        $loginWindows = "db$random"
        $computerName = Resolve-DbaComputerName -ComputerName $TestConfig.InstanceSingle -Property ComputerName
        $splatInvoke = @{
            ComputerName = $computerName
            ScriptBlock  = { New-LocalUser -Name $args[0] -Password $args[1] -Disabled:$false }
            ArgumentList = $loginWindows, $securePassword
        }
        Invoke-Command2 @splatInvoke

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }
    BeforeEach {
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login1 -Password $securePassword -Force
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login2 -Password $securePassword -Force
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "$computerName\$loginWindows" -Force

        $null = New-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Login $login1 -Username $login1
        $null = New-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Login $login2 -Username $login2
        $null = New-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Login "$computerName\$loginWindows" -Username "$computerName\$loginWindows" -Force
        $null = New-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database msdb -Login $login1 -Username $login1 -IncludeSystem
        $null = New-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database msdb -Login $login2 -Username $login2 -IncludeSystem
        $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login1
        $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login2
        $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "$computerName\$loginWindows"
    }
    AfterEach {
        $users = Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname, msdb
        if ($users.Name -contains $login1) {
            $null = Remove-DbaDbUser $TestConfig.InstanceSingle -Database $dbname, msdb -User $login1
        }
        if ($users.Name -contains $login2) {
            $null = Remove-DbaDbUser $TestConfig.InstanceSingle -Database $dbname, msdb -User $login2
        }
    }
    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbname -ErrorAction SilentlyContinue
        $splatInvoke = @{
            ComputerName = $computerName
            ScriptBlock  = { Remove-LocalUser -Name $args[0] -ErrorAction SilentlyContinue }
            ArgumentList = $loginWindows
        }
        Invoke-Command2 @splatInvoke

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    It "Removes Orphan Users" {
        $results0 = Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname, msdb

        $null = Remove-DbaDbOrphanUser -SqlInstance $TestConfig.InstanceSingle
        $results1 = Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname, msdb

        $results0.Name -contains $login1 | Should -Be $true
        $results0.Name -contains $login2 | Should -Be $true
        $results0.Count | Should -BeGreaterThan $results1.Count
    }

    It "Removes selected Orphan Users" {
        $results0 = Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname, msdb

        $null = Remove-DbaDbOrphanUser -SqlInstance $TestConfig.InstanceSingle -User $login1
        $results1 = Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname, msdb

        $results0.Count | Should -BeGreaterThan $results1.Count
        $results1.Name -contains $login1 | Should -Be $false
        $results1.Name -contains $login2 | Should -Be $true
    }

    It "Removes Orphan Users for Database" {
        $null = Remove-DbaDbOrphanUser -SqlInstance $TestConfig.InstanceSingle -Database msdb -User $login1, $login2
        $results1 = Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname, msdb
        $results1 = $results1 | Where-Object { $_.Name -eq $login1 -or $_.Name -eq $login2 }

        $results1.Name -contains $login1 | Should -Be $true
        $results1.Name -contains $login2 | Should -Be $true
        $results1.Database -contains "msdb" | Should -Be $false
        $results1.Database -contains $dbname | Should -Be $true

    }

    It "Removes Orphan Users except for excluded databases" {
        $null = Remove-DbaDbOrphanUser -SqlInstance $TestConfig.InstanceSingle -ExcludeDatabase msdb -User $login1, $login2
        $results1 = Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname, msdb
        $results1 = $results1 | Where-Object { $_.Name -eq $login1 -or $_.Name -eq $login2 }

        $results1.Name -contains $login1 | Should -Be $true
        $results1.Name -contains $login2 | Should -Be $true
        $results1.Database -contains "msdb" | Should -Be $true
        $results1.Database -contains $dbname | Should -Be $false
    }

    It "Removes Orphan Users with unmapped logins if force specified" {
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login1 -Password $securePassword -Force
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login2 -Password $securePassword -Force

        $null = Remove-DbaDbOrphanUser -SqlInstance $TestConfig.InstanceSingle -User $login1 -Force
        $null = Remove-DbaDbOrphanUser -SqlInstance $TestConfig.InstanceSingle -User $login2 -WarningAction SilentlyContinue
        $results1 = Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname, msdb

        $results1.Name -contains $login1 | Should -Be $false
        $results1.Name -contains $login2 | Should -Be $true

        $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login1
        $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $login2

    }

    It "Removes Orphan Logins that own Schemas without objects " {
        $sql = "CREATE SCHEMA $schema AUTHORIZATION $login2"
        $server.Query($sql, $dbname)

        $null = Remove-DbaDbOrphanUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname, msdb -User $login1, $login2 -Force -WarningAction SilentlyContinue
        $results1 = Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname, msdb

        $results1.Name -contains $login1 | Should -Be $false
        $results1.Name -contains $login2 | Should -Be $false

        $sql = "DROP SCHEMA $schema"
        $server.Query($sql, $dbname)
    }

    It "Removes Orphan Logins that own Schemas with objects only if force specified" {
        $sql = "CREATE SCHEMA $schema AUTHORIZATION $login1"
        $server.Query($sql, $dbname)
        $sql = "CREATE SCHEMA $login2 AUTHORIZATION $login2"
        $server.Query($sql, $dbname)
        $sql = "CREATE TABLE $schema.test1(Id int NULL)"
        $server.Query($sql, $dbname)
        $sql = "CREATE TABLE [$login2].test2(Id int NULL)"
        $server.Query($sql, $dbname)

        $null = Remove-DbaDbOrphanUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -User $login1 -WarningAction SilentlyContinue
        $null = Remove-DbaDbOrphanUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -User $login2 -Force
        $results1 = Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname

        $results1.Name -contains $login1 | Should -Be $true
        $results1.Name -contains $login2 | Should -Be $false

        $sql = "DROP TABLE $schema.test1;DROP TABLE [$login2].test2;DROP SCHEMA $schema;DROP SCHEMA [$login2];"
        $server.Query($sql, $dbname)
    }

    It "Removes the orphaned windows login" {
        $null = Remove-DbaDbOrphanUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname -User "$($TestConfig.InstanceSingle)\$loginWindows"
        $results1 = Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $dbname
        $results1.Name -contains $loginWindows | Should -Be $false
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "The connection of the caller is left in the database it was in (#10555)" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $contextDbName = "dbatoolsci_ctx_orphanremove_$(Get-Random)"
            $contextLoginName = "dbatoolsci_ctx_login_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $contextDbName

            # A user whose login is gone is an orphan, which is what gives the command something to do.
            $splatContextLogin = @{
                SqlInstance = $TestConfig.InstanceSingle
                Login       = $contextLoginName
                Password    = (ConvertTo-SecureString -String "dbatools.IO" -AsPlainText -Force)
            }
            $null = New-DbaLogin @splatContextLogin
            $null = New-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $contextDbName -Login $contextLoginName -Username $contextLoginName
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $contextLoginName

            # Only a non-pooled connection can show this. A pooled connection that is closed between two
            # calls reconnects at its default database, which puts the database back by accident.
            $callerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -NonPooledConnection
            $contextBefore = $callerServer.ConnectionContext.ExecuteScalar("SELECT DB_NAME()")

            $null = Remove-DbaDbOrphanUser -SqlInstance $callerServer -Database $contextDbName

            $contextAfter = $callerServer.ConnectionContext.ExecuteScalar("SELECT DB_NAME()")
            $contextUsers = Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $contextDbName
            # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $callerServer | Disconnect-DbaInstance
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $contextDbName -ErrorAction SilentlyContinue

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "still removes the orphaned user" {
            # Only a command that really did something can move the connection, so without this the
            # assertion below would pass for the wrong reason.
            $contextUsers.Name | Should -Not -Contain $contextLoginName
        }

        It "leaves the connection in the database it was in" {
            $contextAfter | Should -Be $contextBefore
        }
    }

    Context "Names with an apostrophe and a closing bracket" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $oddDbName = "dbatoolsci_odd's]orphan_$(Get-Random)"
            $oddUserName = "dbatoolsci_odd's]user_$(Get-Random)"
            $quotedUserName = "[$($oddUserName.Replace("]", "]]"))]"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $oddDbName
            $oddServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            $null = $oddServer.Query("CREATE LOGIN $quotedUserName WITH PASSWORD = N'dbatools.IO', CHECK_POLICY = OFF")

            # The user owns a schema of its own name, a schema without objects and a schema with a table
            $setupQueries = @(
                "CREATE USER $quotedUserName FOR LOGIN $quotedUserName",
                "CREATE SCHEMA $quotedUserName AUTHORIZATION $quotedUserName",
                "CREATE SCHEMA [odd's]]empty] AUTHORIZATION $quotedUserName",
                "CREATE SCHEMA [odd's]]used] AUTHORIZATION $quotedUserName",
                "CREATE TABLE [odd's]]used].orphantest (id INT)"
            )
            foreach ($setupQuery in $setupQueries) {
                $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName -Query $setupQuery
            }
            $null = $oddServer.Query("DROP LOGIN $quotedUserName")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatOddOrphan = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Database      = $oddDbName
                Force         = $true
                WarningAction = "SilentlyContinue"
            }
            $oddResults = @(Remove-DbaDbOrphanUser @splatOddOrphan)
            $oddWarnings = @($WarnVar)
            $schemaQuery = "SELECT name, USER_NAME(principal_id) AS owner FROM sys.schemas"
            $oddSchemas = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName -Query $schemaQuery
            $oddUsers = Get-DbaDbUser -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName
            $null = $oddServer.Query("IF SUSER_ID(N'$($oddUserName.Replace("'", "''"))') IS NOT NULL DROP LOGIN $quotedUserName")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "removes the user" {
            $oddResults | Should -HaveCount 3
            $oddUsers.Name | Should -Contain "dbo"
            $oddUsers.Name | Should -Not -Contain $oddUserName
            # The change of the owner of a schema without objects is announced, nothing else is
            $oddWarnings | Should -HaveCount 1
            "$oddWarnings" | Should -BeLike "*Ownership will be changed to 'dbo'*"
        }

        It "drops the schema of the same name and hands the others over to dbo" {
            $oddSchemas.name | Should -Not -Contain $oddUserName
            ($oddSchemas | Where-Object name -eq "odd's]empty").owner | Should -Be "dbo"
            ($oddSchemas | Where-Object name -eq "odd's]used").owner | Should -Be "dbo"
        }
    }
}
