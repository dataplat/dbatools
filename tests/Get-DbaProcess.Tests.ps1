#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaProcess",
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
                "ExcludeSystemSpids",
                "EnableException",
                "Intersect"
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

    Context "Testing Get-DbaProcess results" {
        BeforeAll {
            $allResults = @(Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle)

            # Ask the instance what it calls this connection instead of guessing from the
            # environment. $env:USERNAME is the machine account under the LocalSystem
            # service runner and is not the login at all under SQL authentication, and
            # WindowsIdentity would tie the test to Windows.
            $expectedLogin = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query "SELECT SYSTEM_USER AS LoginName" -EnableException).LoginName
        }

        It "matches self as a login at least once" {
            $matching = $allResults | Where-Object Login -eq $expectedLogin
            $matching | Should -Not -BeNullOrEmpty
        }

        It "returns only dbatools processes when filtered by Program" {
            $dbatoolsResults = @(Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Program "dbatools PowerShell module - dbatools.io")
            foreach ($result in $dbatoolsResults) {
                $result.Program | Should -Be "dbatools PowerShell module - dbatools.io"
            }
        }

        It "returns only processes from master database when filtered by Database" {
            $masterResults = @(Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Database master)
            foreach ($result in $masterResults) {
                $result.Database | Should -Be "master"
            }
        }

        It "returns only dbatools processes and master when filtered by Program and Database and told to intersect" {
            $dbatoolsResults = @(Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Program "dbatools PowerShell module - dbatools.io" -Database master -Intersect)
            foreach ($result in $dbatoolsResults) {
                $result.Program | Should -Be "dbatools PowerShell module - dbatools.io"
                $result.Database | Should -Be "master"
            }
        }
    }

    Context "When sessions are excluded with -ExcludeSpid" {
        BeforeDiscovery {
            # What a lookup of the sessions to exclude gives when it found none. Each binds to [int[]] as no spid or as spid 0.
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
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Two sessions of this test. The connections are not pooled, so each keeps its session until AfterAll closes it.
            $splatExcludeSession = @{
                SqlInstance         = $TestConfig.InstanceSingle
                ClientName          = "dbatoolsci_excludespid_$(Get-Random)"
                NonPooledConnection = $true
            }
            $excludedServer = Connect-DbaInstance @splatExcludeSession
            $keptServer = Connect-DbaInstance @splatExcludeSession
            $excludedSpid = $excludedServer.ConnectionContext.ProcessID
            $keptSpid = $keptServer.ConnectionContext.ProcessID

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $excludedServer, $keptServer | Disconnect-DbaInstance

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "does not return a session that -Spid selects and -ExcludeSpid excludes" {
            $splatSpidAndExclude = @{
                SqlInstance = $TestConfig.InstanceSingle
                Spid        = $excludedSpid, $keptSpid
                ExcludeSpid = $excludedSpid
            }
            $results = Get-DbaProcess @splatSpidAndExclude
            $results.Spid | Should -Not -Contain $excludedSpid
            $results.Spid | Should -Contain $keptSpid
            $WarnVar | Should -BeNullOrEmpty
        }

        It "returns every other session for -ExcludeSpid alone" {
            $results = Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -ExcludeSpid $excludedSpid
            $results.Spid | Should -Not -Contain $excludedSpid
            $results.Spid | Should -Contain $keptSpid
            $WarnVar | Should -BeNullOrEmpty
        }

        It "returns no session for -ExcludeSpid <CaseName> without another filter" -ForEach $emptyExcludeCases {
            $splatEmptyExclude = @{
                SqlInstance   = $TestConfig.InstanceSingle
                ExcludeSpid   = $ExcludeValue
                WarningAction = "SilentlyContinue"
            }
            $results = Get-DbaProcess @splatEmptyExclude
            $results | Should -BeNullOrEmpty
            ($WarnVar -join " ") | Should -BeLike "*-ExcludeSpid names no session*"
        }

        It "passes no session on to Stop-DbaProcess for an empty -ExcludeSpid" {
            # With -WhatIf, because a regression would kill every user session of the instance, the sessions of this test
            # run included. The sessions passed on are what a kill would have reached.
            $splatEmptyExclude = @{
                SqlInstance   = $TestConfig.InstanceSingle
                ExcludeSpid   = @()
                OutVariable   = "passedOn"
                WarningAction = "SilentlyContinue"
            }
            $results = Get-DbaProcess @splatEmptyExclude | Stop-DbaProcess -WhatIf
            $results | Should -BeNullOrEmpty
            @($passedOn).Count | Should -Be 0
        }

        It "still applies another filter when -ExcludeSpid is empty" {
            $results = Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Spid $keptSpid -ExcludeSpid @()
            $results.Spid | Should -Contain $keptSpid
            $WarnVar | Should -BeNullOrEmpty
        }
    }

    Context "When system sessions are excluded with -ExcludeSystemSpids" {
        It "returns no system session" {
            # SQL Server runs system sessions above spid 50 as well, such as TASK MANAGER and BRKR TASK, so the spid alone
            # does not tell them apart.
            $results = Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -ExcludeSystemSpids
            $results | Should -Not -BeNullOrEmpty
            @($results | Where-Object IsSystem).Count | Should -Be 0
            $WarnVar | Should -BeNullOrEmpty
        }
    }

    Context "When a name is given in another case on an instance that is not case sensitive" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $ciDbName = "dbatoolsci_ProcessCase_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $ciDbName

            # A session in the database. The connection is not pooled, so it keeps its session until AfterAll closes it.
            $splatCiSession = @{
                SqlInstance         = $TestConfig.InstanceSingle
                Database            = $ciDbName
                NonPooledConnection = $true
            }
            $ciServer = Connect-DbaInstance @splatCiSession
            $ciSpid = $ciServer.ConnectionContext.ProcessID
            $ciLogin = $ciServer.Query("SELECT SYSTEM_USER AS LoginName").LoginName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $ciServer | Disconnect-DbaInstance
            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $ciDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "finds the session by its login" {
            $results = Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Login $ciLogin.ToUpperInvariant()
            $results.Spid | Should -Contain $ciSpid
            $WarnVar | Should -BeNullOrEmpty
        }

        It "finds the session by its database" {
            $results = Get-DbaProcess -SqlInstance $TestConfig.InstanceSingle -Database $ciDbName.ToUpperInvariant()
            $results.Spid | Should -Contain $ciSpid
            $WarnVar | Should -BeNullOrEmpty
        }

        It "finds the session by its login and its database with -Intersect" {
            $splatIntersect = @{
                SqlInstance = $TestConfig.InstanceSingle
                Login       = $ciLogin.ToUpperInvariant()
                Database    = $ciDbName.ToUpperInvariant()
                Intersect   = $true
            }
            $results = Get-DbaProcess @splatIntersect
            $results.Spid | Should -Contain $ciSpid
            $WarnVar | Should -BeNullOrEmpty
        }
    }

    Context "When logins and databases differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperLogin = "dbatoolsci_ProcLogin_$csRandom"
            $csLowerLogin = $csUpperLogin.ToLowerInvariant()
            $csUpperDb = "dbatoolsci_ProcDb_$csRandom"
            $csLowerDb = $csUpperDb.ToLowerInvariant()
            $csRenameDb = "dbatoolsci_procrename_$csRandom"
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

            # A session of each login and a session in each database. The connections are not pooled, so the sessions stay
            # open until AfterAll closes them. The keys of @{ } ignore case and would hold one entry for both names.
            $csLoginServers = New-Object -TypeName System.Collections.Hashtable -ArgumentList ([System.StringComparer]::Ordinal)
            foreach ($csLogin in $csUpperLogin, $csLowerLogin) {
                $splatLoginSession = @{
                    SqlInstance         = $csInstance
                    SqlCredential       = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList $csLogin, $csPassword
                    NonPooledConnection = $true
                }
                $csLoginServers[$csLogin] = Connect-DbaInstance @splatLoginSession
            }
            $csDbServers = New-Object -TypeName System.Collections.Hashtable -ArgumentList ([System.StringComparer]::Ordinal)
            foreach ($csDb in $csUpperDb, $csLowerDb) {
                $splatDbSession = @{
                    SqlInstance         = $csInstance
                    Database            = $csDb
                    NonPooledConnection = $true
                }
                $csDbServers[$csDb] = Connect-DbaInstance @splatDbSession
            }
            $csUpperLoginSpid = $csLoginServers[$csUpperLogin].ConnectionContext.ProcessID
            $csLowerLoginSpid = $csLoginServers[$csLowerLogin].ConnectionContext.ProcessID
            $csUpperDbSpid = $csDbServers[$csUpperDb].ConnectionContext.ProcessID
            $csLowerDbSpid = $csDbServers[$csLowerDb].ConnectionContext.ProcessID

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A login with an open session cannot be dropped, and neither can a database.
            $null = @($csLoginServers.Values) + @($csDbServers.Values) | Where-Object { $PSItem } | Disconnect-DbaInstance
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

        It "returns only the sessions of the login of the name given" {
            $results = Get-DbaProcess -SqlInstance $csInstance -Login $csUpperLogin
            $results.Spid | Should -Contain $csUpperLoginSpid
            $results.Spid | Should -Not -Contain $csLowerLoginSpid
            $WarnVar | Should -BeNullOrEmpty
        }

        It "returns only the sessions in the database of the name given" {
            $results = Get-DbaProcess -SqlInstance $csInstance -Database $csUpperDb
            $results.Spid | Should -Contain $csUpperDbSpid
            $results.Spid | Should -Not -Contain $csLowerDbSpid
            $WarnVar | Should -BeNullOrEmpty
        }

        It "returns only the sessions of the login of the name given with -Intersect" {
            $splatLoginIntersect = @{
                SqlInstance = $csInstance
                Login       = $csUpperLogin
                Spid        = $csUpperLoginSpid, $csLowerLoginSpid
                Intersect   = $true
            }
            $results = Get-DbaProcess @splatLoginIntersect
            $results.Spid | Should -Contain $csUpperLoginSpid
            $results.Spid | Should -Not -Contain $csLowerLoginSpid
            $WarnVar | Should -BeNullOrEmpty
        }

        It "returns only the sessions in the database of the name given with -Intersect" {
            $splatDbIntersect = @{
                SqlInstance = $csInstance
                Database    = $csUpperDb
                Spid        = $csUpperDbSpid, $csLowerDbSpid
                Intersect   = $true
            }
            $results = Get-DbaProcess @splatDbIntersect
            $results.Spid | Should -Contain $csUpperDbSpid
            $results.Spid | Should -Not -Contain $csLowerDbSpid
            $WarnVar | Should -BeNullOrEmpty
        }
    }
}
