#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaDatabase",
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
                "Pattern",
                "ExcludeUser",
                "ExcludeSystem",
                "Owner",
                "Encrypted",
                "Status",
                "Access",
                "RecoveryModel",
                "NoFullBackup",
                "NoFullBackupSince",
                "NoLogBackup",
                "NoLogBackupSince",
                "IncludeLastUsed",
                "OnlyAccessible",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    Context "Count system databases on localhost" {
        It "reports the right number of databases" {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeUser
            $results.Count | Should -Be 4
        }
    }

    Context "Check that tempdb database is in Simple recovery mode" {
        It "tempdb's recovery mode is Simple" {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database tempdb
            $results.RecoveryModel | Should -Be "Simple"
        }
    }

    Context "Check that master database is accessible" {
        It "master is accessible" {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database master
            $results.IsAccessible | Should -BeTrue
        }
    }

    Context "When ExcludeUser and ExcludeSystem are combined" {
        It "Warns without eating an iteration of the caller's loop" {
            # The invalid combination used to run Stop-Function -Continue in the begin block, where no
            # loop encloses it - the continue escaped the command and consumed an iteration of this
            # very loop, so the counter stayed at zero.
            $loopCount = 0
            foreach ($i in 1..3) {
                $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -ExcludeUser -ExcludeSystem -WarningAction SilentlyContinue
                $loopCount++
            }
            $loopCount | Should -Be 3
            $WarnVar | Should -BeLike "*You cannot specify both ExcludeUser and ExcludeSystem*"
        }
    }

}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        $random = Get-Random
        $dbname1 = "dbatoolsci_Backup_$random"
        $dbname2 = "dbatoolsci_NoBackup_$random"
        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbname1 , $dbname2
        $null = Backup-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Type Full -FilePath nul -Database $dbname1
    }
    AfterAll {
        $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbname1, $dbname2 | Remove-DbaDatabase
    }

    Context "Results return if no backup" {
        It "Should not report as database has full backup" {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbname1 -NoFullBackup
            ($results).Count | Should -Be 0
        }
        It "Should report 1 database with no full backup" {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbname2 -NoFullBackup
            ($results).Count | Should -Be 1
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        $random = Get-Random
        $dbPrefix = "dbatoolsci_pattern"
        $dbname1 = "${dbPrefix}_test1_$random"
        $dbname2 = "${dbPrefix}_test2_$random"
        $dbname3 = "${dbPrefix}_prod1_$random"
        $dbname4 = "other_database_$random"
        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbname1, $dbname2, $dbname3, $dbname4
    }
    AfterAll {
        $null = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbname1, $dbname2, $dbname3, $dbname4 | Remove-DbaDatabase
    }

    Context "Pattern parameter filtering" {
        It "Should return databases matching pattern with regex" {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Pattern "^${dbPrefix}_"
            $results.Name | Should -Contain $dbname1
            $results.Name | Should -Contain $dbname2
            $results.Name | Should -Contain $dbname3
            $results.Name | Should -Not -Contain $dbname4
        }

        It "Should return databases matching pattern with _test segment" {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Pattern "^${dbPrefix}_test"
            $results.Name | Should -Contain $dbname1
            $results.Name | Should -Contain $dbname2
            $results.Name | Should -Not -Contain $dbname3
            $results.Name | Should -Not -Contain $dbname4
        }

        It "Should return databases matching multiple patterns" {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Pattern "^${dbPrefix}_test", "^${dbPrefix}_prod"
            $results.Name | Should -Contain $dbname1
            $results.Name | Should -Contain $dbname2
            $results.Name | Should -Contain $dbname3
            $results.Name | Should -Not -Contain $dbname4
        }

        It "Should return no results for non-matching pattern" {
            $results = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Pattern "^nonexistent_"
            $results | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $heldRandom = Get-Random
        $heldDbName = "dbatoolsci_held_$heldRandom"
        $laterDbName = "dbatoolsci_later_$heldRandom"
        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $heldDbName -RecoveryModel Full
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $heldDbName -Query "CREATE TABLE dbo.HeldTable (id int)"

        # Two server objects that the caller keeps, as in #10825: one has loaded the whole collection
        # (and LogReuseWaitStatus, like the displayed output of New-DbaDatabase), the other only one database by name.
        $heldServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $heldLoaded = Get-DbaDatabase -SqlInstance $heldServer -Database $heldDbName
        $null = $heldLoaded.LogReuseWaitStatus
        $indexerServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $null = $indexerServer.Databases[$heldDbName].RecoveryModel

        # Changes by other sessions after the objects were loaded
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "ALTER DATABASE [$heldDbName] SET RECOVERY SIMPLE"
        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $laterDbName

        # An open transaction lets the next checkpoint wait for it, so log_reuse_wait_desc becomes ACTIVE_TRANSACTION
        $tranServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -Database $heldDbName -NonPooledConnection
        $tranServer.ConnectionContext.BeginTransaction()
        $null = $tranServer.ConnectionContext.ExecuteNonQuery("INSERT dbo.HeldTable VALUES (1)")
        $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $heldDbName -Query "CHECKPOINT"

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }
    AfterAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $tranServer.ConnectionContext.RollBackTransaction()
        $null = $tranServer | Disconnect-DbaInstance
        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $heldDbName, $laterDbName -ErrorAction SilentlyContinue

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "When the caller passes a server object that has loaded databases before" {
        It "Returns the current values of a database the server object has loaded" {
            $result = Get-DbaDatabase -SqlInstance $heldServer -Database $heldDbName
            $result.RecoveryModel | Should -Be "Simple"
            $result.LogReuseWaitStatus | Should -Be "Transaction"
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Returns a database created after the server object loaded the collection" {
            $result = Get-DbaDatabase -SqlInstance $heldServer -Database $laterDbName
            $result.Name | Should -Be $laterDbName
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Returns the current values of a database the server object has loaded by name only" {
            $result = Get-DbaDatabase -SqlInstance $indexerServer -Database $heldDbName
            $result.RecoveryModel | Should -Be "Simple"
            $WarnVar | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # Databases and logins whose names differ only in case exist on a case sensitive instance only. No CI environment
        # has such an instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Copy-DbaLogin,
        # and these tests skip themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    Context "When a name is given in another case on an instance that is not case sensitive" {
        It "Finds the database and its owner" {
            $master = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database master
            $splatOtherCase = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = "MASTER"
                Owner       = $master.Owner.ToUpperInvariant()
            }
            $results = Get-DbaDatabase @splatOtherCase
            @($results).Count | Should -Be 1
            $results.Name | Should -BeExactly "master"
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Excludes the database" {
            $splatExcludeOtherCase = @{
                SqlInstance     = $TestConfig.InstanceSingle
                ExcludeUser     = $true
                ExcludeDatabase = "MASTER"
            }
            $results = Get-DbaDatabase @splatExcludeOtherCase
            @($results).Count | Should -Be 3
            $results.Name | Should -Not -Contain "master"
            $WarnVar | Should -BeNullOrEmpty
        }
    }

    Context "When databases and their owners differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperDb = "dbatoolsci_CaseDb_$csRandom"
            $csLowerDb = $csUpperDb.ToLowerInvariant()
            $csUpperOwner = "dbatoolsci_CaseOwner_$csRandom"
            $csLowerOwner = $csUpperOwner.ToLowerInvariant()
            $splatOwnerPassword = @{
                String      = "dbatools.IO!$csRandom"
                AsPlainText = $true
                Force       = $true
            }
            $csPassword = ConvertTo-SecureString @splatOwnerPassword

            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive")

            # The file names follow the database name, and the file system ignores case. So the second database gets a name
            # of its own first and is then renamed.
            $null = New-DbaDatabase -SqlInstance $csServer -Name $csUpperDb
            $null = New-DbaDatabase -SqlInstance $csServer -Name "$($csLowerDb)_tmp"
            $null = $csServer.Query("ALTER DATABASE [$($csLowerDb)_tmp] MODIFY NAME = [$csLowerDb]")
            # The logins only own the databases, so nobody logs in with them.
            foreach ($csOwner in $csUpperOwner, $csLowerOwner) {
                $splatOwnerLogin = @{
                    SqlInstance    = $csServer
                    Login          = $csOwner
                    SecurePassword = $csPassword
                    Disabled       = $true
                }
                $null = New-DbaLogin @splatOwnerLogin
            }
            $null = $csServer.Query("ALTER AUTHORIZATION ON DATABASE::[$csUpperDb] TO [$csUpperOwner]")
            $null = $csServer.Query("ALTER AUTHORIZATION ON DATABASE::[$csLowerDb] TO [$csLowerOwner]")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            foreach ($csDb in $csUpperDb, $csLowerDb, "$($csLowerDb)_tmp") {
                $null = $csServer.Query("IF DB_ID(N'$csDb') IS NOT NULL DROP DATABASE [$csDb]")
            }
            foreach ($csOwner in $csUpperOwner, $csLowerOwner) {
                $null = $csServer.Query("IF SUSER_ID(N'$csOwner') IS NOT NULL DROP LOGIN [$csOwner]")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Runs on an instance that compares names with case" {
            # On any other instance the tests below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "Returns only the database of the name given" {
            $results = Get-DbaDatabase -SqlInstance $csInstance -Database $csUpperDb
            @($results).Count | Should -Be 1
            $results.Name | Should -BeExactly $csUpperDb
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Excludes only the database of the name given" {
            $splatExcludeCase = @{
                SqlInstance     = $csInstance
                ExcludeSystem   = $true
                ExcludeDatabase = $csUpperDb
            }
            $names = (Get-DbaDatabase @splatExcludeCase).Name
            $names -ccontains $csUpperDb | Should -BeFalse
            $names -ccontains $csLowerDb | Should -BeTrue
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Returns only the databases of the owner of the name given" {
            $results = Get-DbaDatabase -SqlInstance $csInstance -Owner $csUpperOwner
            @($results).Count | Should -Be 1
            $results.Name | Should -BeExactly $csUpperDb
            $WarnVar | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag UnitTests -Skip {
    # Skip UnitTests because they need refactoring.

    BeforeAll {
        ## Ensure it is the module that is being coded that is in the session when running just this Pester test
        #  Remove-Module dbatools -Force -ErrorAction SilentlyContinue
        #  $Base = Split-Path -parent $PSCommandPath
        #  Import-Module $Base\..\dbatools.psd1
    }
    Context "Input validation" {
        BeforeAll {
            Mock Stop-Function { } -ModuleName dbatools
            Mock Test-FunctionInterrupt { } -ModuleName dbatools
        }
        Mock Connect-DbaInstance -MockWith {
            [object]@{
                Name      = 'SQLServerName'
                Databases = @(
                    @{
                        Name           = 'db1'
                        Status         = 'Normal'
                        ReadOnly       = 'false'
                        IsSystemObject = 'false'
                        RecoveryModel  = 'Full'
                        Owner          = 'sa'
                    }
                ) #databases
            } #object
        } -ModuleName dbatools #mock connect-SqlInstance
        function Invoke-QueryRawDatabases { }
        Mock Invoke-QueryRawDatabases -MockWith {
            [object]@(
                @{
                    name  = 'db1'
                    state = 0
                    Owner = 'sa'
                }
            )
        } -ModuleName dbatools
        It "Should Call Stop-Function if NoUserDbs and NoSystemDbs are specified" {
            # TODO: What does this do???
            Get-DbaDatabase -SqlInstance Dummy -ExcludeSystem -ExcludeUser -ErrorAction SilentlyContinue | Should Be
        }
        It "Validates that Stop Function Mock has been called" {
            $assertMockParams = @{
                'CommandName' = 'Stop-Function'
                'Times'       = 1
                'Exactly'     = $true
                'ModuleName'  = 'dbatools'
            }
            Should -Invoke @assertMockParams
        }
        It "Validates that Test-FunctionInterrupt Mock has been called" {
            $assertMockParams = @{
                'CommandName' = 'Test-FunctionInterrupt'
                'Times'       = 1
                'Exactly'     = $true
                'ModuleName'  = 'dbatools'
            }
            Should -Invoke @assertMockParams
        }
    }
    Context "Output" {
        It "Should have Last Read and Last Write Property when IncludeLastUsed switch is added" {
            Mock Connect-DbaInstance -MockWith {
                [object]@{
                    Name      = 'SQLServerName'
                    Databases = @(
                        @{
                            Name           = 'db1'
                            Status         = 'Normal'
                            ReadOnly       = 'false'
                            IsSystemObject = 'false'
                            RecoveryModel  = 'Full'
                            Owner          = 'sa'
                            IsAccessible   = $true
                        }
                    )
                } #object
            } -ModuleName dbatools #mock connect-SqlInstance
            function Invoke-QueryDBlastUsed { }
            Mock Invoke-QueryDBlastUsed -MockWith {
                [object]
                @{
                    dbname     = 'db1'
                    last_read  = (Get-Date).AddHours(-1)
                    last_write = (Get-Date).AddHours( - 1)
                }
            } -ModuleName dbatools
            function Invoke-QueryRawDatabases { }
            Mock Invoke-QueryRawDatabases -MockWith {
                [object]@(
                    @{
                        name  = 'db1'
                        state = 0
                        Owner = 'sa'
                    }
                )
            } -ModuleName dbatools
            (Get-DbaDatabase -SqlInstance SQLServerName -IncludeLastUsed).LastRead -ne $null | Should -BeTrue
            (Get-DbaDatabase -SqlInstance SQLServerName -IncludeLastUsed).LastWrite -ne $null | Should -BeTrue
        }
        It "Validates that Connect-DbaInstance Mock has been called" {
            $assertMockParams = @{
                'CommandName' = 'Connect-DbaInstance'
                'Times'       = 2
                'Exactly'     = $true
                'ModuleName'  = 'dbatools'
            }
            Should -Invoke @assertMockParams
        }
        It "Validates that Invoke-QueryDBlastUsed Mock has been called" {
            $assertMockParams = @{
                'CommandName' = 'Invoke-QueryDBlastUsed'
                'Times'       = 2
                'Exactly'     = $true
                'ModuleName'  = 'dbatools'
            }
            Should -Invoke @assertMockParams
        }
    }
}