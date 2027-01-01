#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Stop-DbaProcess",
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
                "Spid",
                "ExcludeSpid",
                "Database",
                "Login",
                "Hostname",
                "Program",
                "InputObject",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # Logins and databases whose names differ only in case exist on a case sensitive instance only. No CI environment has
        # such an instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Get-DbaLogin, and
        # these tests skip themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    Context "System sessions" {
        BeforeAll {
            # SQL Server refuses to KILL a system session with "Only user processes can be killed", and the
            # command used to try anyway and warn about every one of them. Every instance has system
            # sessions, so any of them shows the behaviour. It matters most on SQL Server 2025, which
            # parks workers such as the DB MIRROR tasks above spid 50 and in user databases, where a call
            # with -Database finds them - and so does every restore that clears the database out first.
            $systemSession = Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle | Where-Object IsSystem | Select-Object -First 1
        }

        It "has a system session to test with" {
            $systemSession | Should -Not -BeNullOrEmpty
            $systemSession.IsSystem | Should -BeTrue
        }

        It "skips a system session that is piped in, without a warning" {
            $results = $systemSession | Stop-DbaProcess
            $results | Should -BeNullOrEmpty
            $WarnVar | Should -BeNullOrEmpty
        }

        It "skips a system session that is selected by spid, without a warning" {
            $results = Stop-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Spid $systemSession.Spid
            $results | Should -BeNullOrEmpty
            $WarnVar | Should -BeNullOrEmpty
        }
    }

    Context "When sessions are protected with -ExcludeSpid" {
        BeforeDiscovery {
            # What a lookup of the sessions to protect gives when it found none. Each binds to [int[]] as no spid or as spid 0.
            $emptyExcludeCases = @(
                @{
                    CaseName     = "empty"
                    ExcludeValue = @()
                },
                @{
                    CaseName     = "as an empty string"
                    ExcludeValue = ""
                },
                @{
                    CaseName     = "as an array holding `$null"
                    ExcludeValue = @($null)
                },
                @{
                    CaseName     = "as 0"
                    ExcludeValue = 0
                }
            )
        }

        BeforeAll {
            # The sessions of these tests. The connections are not pooled, so each keeps its session until the test closes it.
            $splatProtectedSession = @{
                SqlInstance         = $TestConfig.InstanceSingle
                NonPooledConnection = $true
            }
        }

        It "does not kill a session that -Spid selects and -ExcludeSpid protects" {
            $protectedServer = Connect-DbaInstance @splatProtectedSession -ClientName "dbatoolsci_protected_$(Get-Random)"
            try {
                $protectedSpid = $protectedServer.ConnectionContext.ProcessID
                $splatSpidAndExclude = @{
                    SqlInstance = $TestConfig.InstanceSingle
                    Spid        = $protectedSpid
                    ExcludeSpid = $protectedSpid
                }
                $results = Stop-DbaProcess @splatSpidAndExclude
                $results | Should -BeNullOrEmpty
                $WarnVar | Should -BeNullOrEmpty
                (Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Spid $protectedSpid).Spid | Should -Contain $protectedSpid
            } finally {
                $null = $protectedServer | Disconnect-DbaInstance
            }
        }

        It "does not kill a session passed through the pipeline that -ExcludeSpid protects" {
            $pipedClientName = "dbatoolsci_protected_$(Get-Random)"
            $protectedServer = Connect-DbaInstance @splatProtectedSession -ClientName $pipedClientName
            $killedServer = Connect-DbaInstance @splatProtectedSession -ClientName $pipedClientName
            try {
                $protectedSpid = $protectedServer.ConnectionContext.ProcessID
                $killedSpid = $killedServer.ConnectionContext.ProcessID
                $results = Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Program $pipedClientName | Stop-DbaProcess -ExcludeSpid $protectedSpid
                @($results).Count | Should -Be 1
                $results.Spid | Should -Be $killedSpid
                (Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Spid $protectedSpid).Spid | Should -Contain $protectedSpid
            } finally {
                $null = $protectedServer, $killedServer | Disconnect-DbaInstance -WarningAction SilentlyContinue
            }
        }

        It "kills no session for -ExcludeSpid <CaseName> without another filter" -ForEach $emptyExcludeCases {
            # With -WhatIf, because a regression would kill every user session of the instance, the sessions of this test
            # run included. -WhatIf keeps it to the message, and the missing warning fails the test.
            $splatEmptyExclude = @{
                SqlInstance   = $TestConfig.InstanceSingle
                ExcludeSpid   = $ExcludeValue
                WhatIf        = $true
                WarningAction = "SilentlyContinue"
            }
            $results = Stop-DbaProcess @splatEmptyExclude
            $results | Should -BeNullOrEmpty
            ($WarnVar -join " ") | Should -BeLike "*-ExcludeSpid names no session*"
        }

        It "kills no session passed through the pipeline for -ExcludeSpid <CaseName> and warns once" -ForEach $emptyExcludeCases {
            $pipedClientName = "dbatoolsci_emptyexclude_$(Get-Random)"
            $firstServer = Connect-DbaInstance @splatProtectedSession -ClientName $pipedClientName
            $secondServer = Connect-DbaInstance @splatProtectedSession -ClientName $pipedClientName
            try {
                $pipedSessions = @(Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Program $pipedClientName)
                $pipedSessions | Should -HaveCount 2
                # Without -WhatIf, because the sessions are those of this test, and a session that is gone shows a kill
                $splatEmptyPiped = @{
                    ExcludeSpid     = $ExcludeValue
                    WarningVariable = "emptyPipedWarn"
                    WarningAction   = "SilentlyContinue"
                }
                $results = $pipedSessions | Stop-DbaProcess @splatEmptyPiped
                $results | Should -BeNullOrEmpty
                @($emptyPipedWarn) | Should -HaveCount 1
                "$emptyPipedWarn" | Should -BeLike "*-ExcludeSpid names no session*passed through the pipeline*"
                @(Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Program $pipedClientName) | Should -HaveCount 2
            } finally {
                $null = $firstServer, $secondServer | Disconnect-DbaInstance -WarningAction SilentlyContinue
            }
        }
    }

    Context "When sessions are passed through the pipeline together with a filter that selects sessions" {
        It "kills none of them and warns once" {
            $pipedClientName = "dbatoolsci_piped_$(Get-Random)"
            $splatPipedSession = @{
                SqlInstance         = $TestConfig.InstanceSingle
                ClientName          = $pipedClientName
                NonPooledConnection = $true
            }
            $firstServer = Connect-DbaInstance @splatPipedSession
            $secondServer = Connect-DbaInstance @splatPipedSession
            try {
                $firstSpid = $firstServer.ConnectionContext.ProcessID
                $secondSpid = $secondServer.ConnectionContext.ProcessID
                $splatPipedStop = @{
                    Spid            = $firstSpid
                    WarningVariable = "pipedWarn"
                    WarningAction   = "SilentlyContinue"
                }
                $results = Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Program $pipedClientName | Stop-DbaProcess @splatPipedStop
                $results | Should -BeNullOrEmpty
                @($pipedWarn).Count | Should -Be 1
                ($pipedWarn -join " ") | Should -BeLike "*cannot filter the sessions passed through the pipeline*"
                $aliveSpids = (Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Spid $firstSpid, $secondSpid).Spid
                $aliveSpids | Should -Contain $firstSpid
                $aliveSpids | Should -Contain $secondSpid
            } finally {
                $null = $firstServer, $secondServer | Disconnect-DbaInstance -WarningAction SilentlyContinue
            }
        }
    }

    Context "When the session of -Spid blocks another session" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $blockDbName = "dbatoolsci_blocking_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $blockDbName
            $splatBlockTable = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $blockDbName
                Query       = "CREATE TABLE dbo.blocked (Id INT); INSERT dbo.blocked VALUES (1);"
            }
            $null = Invoke-DbaQuery @splatBlockTable

            # A session that holds a lock in an open transaction and a session whose query waits for it. The connections are
            # not pooled, so each keeps its session. The waiting query runs asynchronously on the connection of the second one.
            # Each session gets a client name of its own, so that -Program can select one of them.
            function New-BlockingPair {
                param (
                    [string]$BlockerClientName,
                    [string]$VictimClientName
                )
                $pair = [PSCustomObject]@{
                    BlockerServer = $null
                    VictimServer  = $null
                    BlockerSpid   = $null
                    VictimSpid    = $null
                    BlockingSpid  = $null
                    VictimTask    = $null
                }
                try {
                    $splatBlockSession = @{
                        SqlInstance         = $TestConfig.InstanceSingle
                        Database            = $blockDbName
                        NonPooledConnection = $true
                    }
                    $pair.BlockerServer = Connect-DbaInstance @splatBlockSession -ClientName $BlockerClientName
                    $pair.VictimServer = Connect-DbaInstance @splatBlockSession -ClientName $VictimClientName
                    $pair.BlockerSpid = $pair.BlockerServer.ConnectionContext.ProcessID
                    $pair.VictimSpid = $pair.VictimServer.ConnectionContext.ProcessID

                    $blockerCommand = $pair.BlockerServer.ConnectionContext.SqlConnectionObject.CreateCommand()
                    $blockerCommand.CommandText = "BEGIN TRANSACTION; UPDATE dbo.blocked SET Id = 2;"
                    $null = $blockerCommand.ExecuteNonQuery()
                    # READCOMMITTEDLOCK, because with READ_COMMITTED_SNAPSHOT, which a database can take over from model,
                    # the query would read the last committed row instead of waiting.
                    $victimCommand = $pair.VictimServer.ConnectionContext.SqlConnectionObject.CreateCommand()
                    $victimCommand.CommandText = "SELECT Id FROM dbo.blocked WITH (READCOMMITTEDLOCK)"
                    $victimCommand.CommandTimeout = 60
                    $pair.VictimTask = $victimCommand.ExecuteScalarAsync()

                    $blockedUntil = (Get-Date).AddSeconds(10)
                    do {
                        Start-Sleep -Milliseconds 200
                        $splatBlockingQuery = @{
                            SqlInstance = $TestConfig.InstanceSingle
                            Query       = "SELECT blocking_session_id FROM sys.dm_exec_requests WHERE session_id = $($pair.VictimSpid)"
                        }
                        $pair.BlockingSpid = (Invoke-DbaQuery @splatBlockingQuery).blocking_session_id
                    } while ($pair.BlockingSpid -ne $pair.BlockerSpid -and (Get-Date) -lt $blockedUntil)
                } catch {
                    # A pair that is only partly set up is closed again, so that neither a connection nor the open
                    # transaction is left behind.
                    Close-BlockingPair -Pair $pair
                    throw
                }
                $pair
            }

            function Close-BlockingPair {
                param (
                    $Pair
                )
                if (-not $Pair) {
                    return
                }
                # The blocking session first: closing its connection rolls its transaction back and releases the lock.
                # The query of the blocked session has to end before its connection is closed. It ends once the lock is
                # gone, or with an error when its session was killed.
                $null = $Pair.BlockerServer | Where-Object { $PSItem } | Disconnect-DbaInstance -WarningAction SilentlyContinue
                if ($Pair.VictimTask) {
                    try {
                        $null = $Pair.VictimTask.Wait(30000)
                    } catch {
                        $null = $PSItem
                    }
                }
                $null = $Pair.VictimServer | Where-Object { $PSItem } | Disconnect-DbaInstance -WarningAction SilentlyContinue
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $blockDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "kills the session of -Spid and leaves the session it blocks" {
            $pair = New-BlockingPair -BlockerClientName "dbatoolsci_blocker_$(Get-Random)" -VictimClientName "dbatoolsci_victim_$(Get-Random)"
            try {
                $pair.BlockingSpid | Should -Be $pair.BlockerSpid -Because "the second session has to wait for the first one"
                $results = Stop-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Spid $pair.BlockerSpid
                $WarnVar | Should -BeNullOrEmpty
                @($results).Count | Should -Be 1
                $results.Spid | Should -Be $pair.BlockerSpid
                (Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Spid $pair.VictimSpid).Spid | Should -Contain $pair.VictimSpid
            } finally {
                Close-BlockingPair -Pair $pair
            }
        }

        It "kills a session it blocks when another filter selects that session" {
            $victimClientName = "dbatoolsci_victim_$(Get-Random)"
            $pair = New-BlockingPair -BlockerClientName "dbatoolsci_blocker_$(Get-Random)" -VictimClientName $victimClientName
            try {
                $pair.BlockingSpid | Should -Be $pair.BlockerSpid -Because "the second session has to wait for the first one"
                $splatSpidAndVictimProgram = @{
                    SqlInstance = $TestConfig.InstanceSingle
                    Spid        = $pair.BlockerSpid
                    Program     = $victimClientName
                }
                $results = Stop-DbaProcess @splatSpidAndVictimProgram
                $WarnVar | Should -BeNullOrEmpty
                @($results).Count | Should -Be 2
                $results.Spid | Should -Contain $pair.BlockerSpid
                $results.Spid | Should -Contain $pair.VictimSpid
            } finally {
                Close-BlockingPair -Pair $pair
            }
        }

        It "leaves a session it blocks when another filter does not select that session" {
            $blockerClientName = "dbatoolsci_blocker_$(Get-Random)"
            $pair = New-BlockingPair -BlockerClientName $blockerClientName -VictimClientName "dbatoolsci_victim_$(Get-Random)"
            try {
                $pair.BlockingSpid | Should -Be $pair.BlockerSpid -Because "the second session has to wait for the first one"
                $splatSpidAndBlockerProgram = @{
                    SqlInstance = $TestConfig.InstanceSingle
                    Spid        = $pair.BlockerSpid
                    Program     = $blockerClientName
                }
                $results = Stop-DbaProcess @splatSpidAndBlockerProgram
                $WarnVar | Should -BeNullOrEmpty
                @($results).Count | Should -Be 1
                $results.Spid | Should -Be $pair.BlockerSpid
                (Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Spid $pair.VictimSpid).Spid | Should -Contain $pair.VictimSpid
            } finally {
                Close-BlockingPair -Pair $pair
            }
        }
    }

    Context "When logins and databases differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperLogin = "dbatoolsci_StopLogin_$csRandom"
            $csLowerLogin = $csUpperLogin.ToLowerInvariant()
            $csUpperDb = "dbatoolsci_StopDb_$csRandom"
            $csLowerDb = $csUpperDb.ToLowerInvariant()
            $csRenameDb = "dbatoolsci_stoprename_$csRandom"
            $splatCsPassword = @{
                String      = "dbatools.IO!$(Get-Random)"
                AsPlainText = $true
                Force       = $true
            }
            $csPassword = ConvertTo-SecureString @splatCsPassword

            $csServer = Connect-DbaInstance -SqlInstance $csInstance
            # In master, whose collation is the collation of the server, whatever the default database of the login is.
            $csBehaviour = $csServer.Query("SELECT CASE WHEN N'A' = N'a' THEN 0 ELSE 1 END AS IsCaseSensitive", "master")

            foreach ($csLogin in $csUpperLogin, $csLowerLogin) {
                $splatCsLogin = @{
                    SqlInstance    = $csServer
                    Login          = $csLogin
                    SecurePassword = $csPassword
                }
                $null = New-DbaLogin @splatCsLogin
            }

            # The file names that New-DbaDatabase derives from the two names would differ only in case, which the file
            # system does not tell apart. So the database in lower case is created under a name of its own and renamed.
            $null = New-DbaDatabase -SqlInstance $csServer -Name $csUpperDb
            $null = New-DbaDatabase -SqlInstance $csServer -Name $csRenameDb
            $null = $csServer.Query("ALTER DATABASE [$csRenameDb] MODIFY NAME = [$csLowerDb]", "master")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            foreach ($csLogin in $csUpperLogin, $csLowerLogin) {
                $null = $csServer.Query("IF SUSER_ID(N'$csLogin') IS NOT NULL DROP LOGIN [$csLogin]", "master")
            }
            # By the name of the instance: the server object of BeforeAll does not know the database by its new name.
            $null = Get-DbaDatabase -SqlInstance $csInstance -Database $csUpperDb, $csLowerDb, $csRenameDb | Remove-DbaDatabase

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "runs on an instance that compares names with case" {
            # On any other instance the tests below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "kills only the sessions of the login of the name given" {
            # A session of each login. The connections are not pooled, so each keeps its session until the test closes it.
            $splatUpperLoginSession = @{
                SqlInstance         = $csInstance
                SqlCredential       = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList $csUpperLogin, $csPassword
                NonPooledConnection = $true
            }
            $splatLowerLoginSession = @{
                SqlInstance         = $csInstance
                SqlCredential       = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList $csLowerLogin, $csPassword
                NonPooledConnection = $true
            }
            $upperLoginServer = Connect-DbaInstance @splatUpperLoginSession
            $lowerLoginServer = Connect-DbaInstance @splatLowerLoginSession
            try {
                $upperLoginSpid = $upperLoginServer.ConnectionContext.ProcessID
                $lowerLoginSpid = $lowerLoginServer.ConnectionContext.ProcessID
                $results = Stop-DbaProcess -SqlInstance $csInstance -Login $csUpperLogin
                $WarnVar | Should -BeNullOrEmpty
                $results.Spid | Should -Contain $upperLoginSpid
                $results.Spid | Should -Not -Contain $lowerLoginSpid
                (Get-DbaProcess -SqlInstance $csInstance -Spid $lowerLoginSpid).Spid | Should -Contain $lowerLoginSpid
            } finally {
                $null = $upperLoginServer, $lowerLoginServer | Disconnect-DbaInstance -WarningAction SilentlyContinue
            }
        }

        It "kills only the sessions in the database of the name given" {
            # A session in each database. The connections are not pooled, so each keeps its session until the test closes it.
            $splatUpperDbSession = @{
                SqlInstance         = $csInstance
                Database            = $csUpperDb
                NonPooledConnection = $true
            }
            $splatLowerDbSession = @{
                SqlInstance         = $csInstance
                Database            = $csLowerDb
                NonPooledConnection = $true
            }
            $upperDbServer = Connect-DbaInstance @splatUpperDbSession
            $lowerDbServer = Connect-DbaInstance @splatLowerDbSession
            try {
                $upperDbSpid = $upperDbServer.ConnectionContext.ProcessID
                $lowerDbSpid = $lowerDbServer.ConnectionContext.ProcessID
                $results = Stop-DbaProcess -SqlInstance $csInstance -Database $csUpperDb
                $WarnVar | Should -BeNullOrEmpty
                $results.Spid | Should -Contain $upperDbSpid
                $results.Spid | Should -Not -Contain $lowerDbSpid
                (Get-DbaProcess -SqlInstance $csInstance -Spid $lowerDbSpid).Spid | Should -Contain $lowerDbSpid
            } finally {
                $null = $upperDbServer, $lowerDbServer | Disconnect-DbaInstance -WarningAction SilentlyContinue
            }
        }
    }

    Context "Command execution and functionality" {
        It "kills only this specific process" {
            $fakeapp = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -ClientName 'dbatoolsci test app'
            $results = Stop-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Program 'dbatoolsci test app'
            $results.Program.Count | Should -Be 1
            $results.Program | Should -Be 'dbatoolsci test app'
            $results.Status | Should -Be 'Killed'
        }

        It "supports piping" {
            $fakeapp = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -ClientName 'dbatoolsci test app'
            $results = Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Program 'dbatoolsci test app' | Stop-DbaProcess
            $results.Program.Count | Should -Be 1
            $results.Program | Should -Be 'dbatoolsci test app'
            $results.Status | Should -Be 'Killed'
        }
    }
}