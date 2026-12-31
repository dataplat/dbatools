#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Set-DbaDbOwner",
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
                "InputObject",
                "TargetLogin",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # Logins whose names differ only in case exist on a case sensitive instance only. No CI environment has such an
        # instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Get-DbaLogin, and these
        # tests skip themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $svr = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $owner = "dbatoolssci_owner_$(Get-Random)"
        $ownertwo = "dbatoolssci_owner2_$(Get-Random)"
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $owner -Password ("Password1234!" | ConvertTo-SecureString -asPlainText -Force)
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $ownertwo -Password ("Password1234!" | ConvertTo-SecureString -asPlainText -Force)
        $dbname = "dbatoolsci_$(Get-Random)"
        $dbnametwo = "dbatoolsci_$(Get-Random)"
        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbname -Owner sa
        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbnametwo -Owner sa

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }
    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbname, $dbnametwo
        $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $owner, $ownertwo

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }
    Context "Should set the database owner" {
        It "Sets the database owner on a specific database" {
            $results = Set-DbaDbOwner -SqlInstance $TestConfig.InstanceSingle -Database $dbName -TargetLogin $owner
            $results.Owner | Should -Be $owner
        }
        It "Check it actually set the owner" {
            $svr.Databases[$dbname].refresh()
            $svr.Databases[$dbname].Owner | Should -Be $owner
        }
    }

    Context "Sets multiple database owners" {
        BeforeAll {
            $results = Set-DbaDbOwner -SqlInstance $TestConfig.InstanceSingle -Database $dbName, $dbnametwo -TargetLogin $ownertwo
        }

        It "Sets the database owner on multiple databases" {
            foreach ($r in $results) {
                $r.owner | Should -Be $ownertwo
            }
        }
        It "Set 2 database owners" {
            $results.Count | Should -Be 2
        }
    }

    Context "Excludes databases" {
        BeforeAll {
            $svr.Databases[$dbName].refresh()
            $results = Set-DbaDbOwner -SqlInstance $TestConfig.InstanceSingle -ExcludeDatabase $dbnametwo -TargetLogin $owner
        }

        It "Excludes specified database" {
            $results.Database | Should -Not -Contain $dbnametwo
        }
        It "Updates at least one database" {
            @($results).Count | Should -BeGreaterOrEqual 1
        }
    }

    Context "Enables input from Get-DbaDatabase" {
        BeforeAll {
            $svr.Databases[$dbnametwo].refresh()
            $db = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbnametwo
            $results = Set-DbaDbOwner -InputObject $db -TargetLogin $owner
        }

        It "Includes specified database" {
            $results.Database | Should -Be $dbnametwo
        }
        It "Sets the database owner on databases" {
            $results.owner | Should -Be $owner
        }
    }

    Context "Sets database owner to sa" {
        BeforeAll {
            $results = Set-DbaDbOwner -SqlInstance $TestConfig.InstanceSingle
        }

        It "Sets the database owner on multiple databases" {
            foreach ($r in $results) {
                $r.owner | Should -Be "sa"
            }
        }
        It "Updates at least one database" {
            @($results).Count | Should -BeGreaterOrEqual 1
        }
    }

    Context "When the target login is a user in the database" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $mapRandom = Get-Random
            $mapLogin = "dbatoolsci_ownermap_$mapRandom"
            $otherLogin = "dbatoolsci_ownerother_$mapRandom"
            $mappedDb = "dbatoolsci_ownermapped_$mapRandom"
            $namedDb = "dbatoolsci_ownernamed_$mapRandom"
            foreach ($mapLoginName in $mapLogin, $otherLogin) {
                $splatMapLogin = @{
                    SqlInstance = $TestConfig.InstanceSingle
                    Login       = $mapLoginName
                    Password    = ("Password1234!" | ConvertTo-SecureString -AsPlainText -Force)
                }
                $null = New-DbaLogin @splatMapLogin
            }
            $splatMapDatabases = @{
                SqlInstance = $TestConfig.InstanceSingle
                Name        = $mappedDb, $namedDb
                Owner       = "sa"
            }
            $null = New-DbaDatabase @splatMapDatabases

            # In the first database the login is a user under another name.
            $splatMappedUser = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $mappedDb
                Login       = $mapLogin
                User        = "dbatoolsci_mappeduser_$mapRandom"
            }
            $null = New-DbaDbUser @splatMappedUser
            # In the second database a user of the other login has the name of the login.
            $splatNamedUser = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $namedDb
                Login       = $otherLogin
                User        = $mapLogin
            }
            $null = New-DbaDbUser @splatNamedUser

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $mappedDb, $namedDb
            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $mapLogin, $otherLogin

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "refuses a login that is a user under another name" {
            $splatMappedOwner = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Database      = $mappedDb
                TargetLogin   = $mapLogin
                WarningAction = "SilentlyContinue"
            }
            $results = Set-DbaDbOwner @splatMappedOwner
            $results | Should -BeNullOrEmpty
            ($WarnVar -join " ") | Should -BeLike "*has $mapLogin as a mapped user*"
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $mappedDb).Owner | Should -Be "sa"
        }

        It "sets a login whose name a user of another login has" {
            $splatNamedOwner = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $namedDb
                TargetLogin = $mapLogin
            }
            $results = Set-DbaDbOwner @splatNamedOwner
            $WarnVar | Should -BeNullOrEmpty
            $results.Owner | Should -Be $mapLogin
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $namedDb).Owner | Should -Be $mapLogin
        }

        It "sets a login given in another case under the name of the server" {
            $splatOtherCaseOwner = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $mappedDb
                TargetLogin = $otherLogin.ToUpperInvariant()
            }
            $results = Set-DbaDbOwner @splatOtherCaseOwner
            $WarnVar | Should -BeNullOrEmpty
            $results.Owner | Should -BeExactly $otherLogin
            (Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $mappedDb).Owner | Should -Be $otherLogin
        }
    }

    Context "When a login name differs only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csLogin = "dbatoolsci_OwnerCase_$csRandom"
            $csOtherCase = $csLogin.ToLowerInvariant()
            $csDb = "dbatoolsci_ownercasedb_$csRandom"

            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            # In master, whose collation is the collation of the server, whatever the default database of the login is.
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive", "master")
            $splatCsLogin = @{
                SqlInstance = $csServer
                Login       = $csLogin
                Password    = ("Password1234!" | ConvertTo-SecureString -AsPlainText -Force)
            }
            $null = New-DbaLogin @splatCsLogin
            $null = New-DbaDatabase -SqlInstance $csServer -Name $csDb

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # The database first, because the login can own it.
            $null = Get-DbaDatabase -SqlInstance $csInstance -Database $csDb | Remove-DbaDatabase
            $null = $csServer.Query("IF SUSER_ID(N'$csLogin') IS NOT NULL DROP LOGIN [$csLogin]", "master")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs on an instance that compares names with case" {
            # On any other instance the tests below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "refuses a name in another case as no valid login" {
            $splatOtherCaseOwner = @{
                SqlInstance   = $csInstance
                Database      = $csDb
                TargetLogin   = $csOtherCase
                WarningAction = "SilentlyContinue"
            }
            $results = Set-DbaDbOwner @splatOtherCaseOwner
            $results | Should -BeNullOrEmpty
            ($WarnVar -join " ") | Should -BeLike "*$csOtherCase is not a valid login*"
        }

        It "sets the login of the name given" {
            $splatExactOwner = @{
                SqlInstance = $csInstance
                Database    = $csDb
                TargetLogin = $csLogin
            }
            $results = Set-DbaDbOwner @splatExactOwner
            $WarnVar | Should -BeNullOrEmpty
            $results.Owner | Should -BeExactly $csLogin
        }
    }

    # The two servers of this context need logins with the ID 1 of different names. No CI lane of this file has a second
    # instance, so the instance of InstanceCaseSensitive from the lab gets another name for its sa while the context runs.
    Context "When the databases come from two servers whose sa has different names" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $saRandom = Get-Random
            $renamedSaName = "dbatoolsci_sa_$saRandom"
            $saOwnerDb = "dbatoolsci_saownerdb_$saRandom"
            $saNameQuery = "SELECT name FROM sys.server_principals WHERE principal_id = 1"
            $saOwnerQuery = "SELECT SUSER_SNAME(owner_sid) AS Owner FROM sys.databases WHERE name = N'$saOwnerDb'"
            # Gives sa (principal 1) the name @NewName, whatever its name is now.
            $renameSaQuery = @"
DECLARE @saName sysname = (SELECT name FROM sys.server_principals WHERE principal_id = 1);
DECLARE @renameSa nvarchar(max) = N'ALTER LOGIN ' + QUOTENAME(@saName) + N' WITH NAME = ' + QUOTENAME(@NewName);
IF @saName <> @NewName EXEC (@renameSa);
"@

            $renamedSaServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCaseSensitive -NonPooledConnection
            $plainSaServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -NonPooledConnection
            $originalSaName = $renamedSaServer.Query($saNameQuery, "master").name
            $plainSaName = $plainSaServer.Query($saNameQuery, "master").name

            $null = New-DbaDatabase -SqlInstance $renamedSaServer -Name $saOwnerDb
            $null = New-DbaDatabase -SqlInstance $plainSaServer -Name $saOwnerDb
            # An ordinary login of the other server carries the name of the renamed sa. It must not become the owner there.
            $splatSaNameLogin = @{
                SqlInstance = $plainSaServer
                Login       = $renamedSaName
                Password    = ("Password1234!" | ConvertTo-SecureString -AsPlainText -Force)
            }
            $null = New-DbaLogin @splatSaNameLogin
            $splatRenameSa = @{
                SqlInstance  = $renamedSaServer
                Database     = "master"
                Query        = $renameSaQuery
                SqlParameter = @{
                    NewName = $renamedSaName
                }
            }
            Invoke-DbaQuery @splatRenameSa

            # The server objects have not read their logins yet, so they read the new name of sa.
            $saOwnerDatabases = @(
                Get-DbaDatabase -SqlInstance $renamedSaServer -Database $saOwnerDb
                Get-DbaDatabase -SqlInstance $plainSaServer -Database $saOwnerDb
            )

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $saOwnerResults = Set-DbaDbOwner -InputObject $saOwnerDatabases
            $saOwnerWarnings = $WarnVar
            $renamedSaOwner = $renamedSaServer.Query($saOwnerQuery, "master").Owner
            $plainSaOwner = $plainSaServer.Query($saOwnerQuery, "master").Owner
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            try {
                # sa gets its name back first, whatever else fails.
                $splatRestoreSa = @{
                    SqlInstance  = $renamedSaServer
                    Database     = "master"
                    Query        = $renameSaQuery
                    SqlParameter = @{
                        NewName = $originalSaName
                    }
                }
                Invoke-DbaQuery @splatRestoreSa
            } finally {
                # The databases first, because the login could own one.
                $null = Remove-DbaDatabase -SqlInstance $renamedSaServer -Database $saOwnerDb
                $null = Remove-DbaDatabase -SqlInstance $plainSaServer -Database $saOwnerDb
                $null = $plainSaServer.Query("IF SUSER_ID(N'$renamedSaName') IS NOT NULL DROP LOGIN [$renamedSaName]", "master")
                $null = $renamedSaServer, $plainSaServer | Disconnect-DbaInstance
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs on two servers whose sa has different names" {
            # Otherwise the test below would pass without proving anything.
            $renamedSaServer.Query($saNameQuery, "master").name | Should -BeExactly $renamedSaName
            $plainSaName | Should -Not -Be $renamedSaName
        }

        It "gives the database of each server the sa of that server" {
            $saOwnerWarnings | Should -BeNullOrEmpty
            @($saOwnerResults).Count | Should -Be 2
            $renamedSaOwner | Should -BeExactly $renamedSaName
            $plainSaOwner | Should -BeExactly $plainSaName
        }
    }
}