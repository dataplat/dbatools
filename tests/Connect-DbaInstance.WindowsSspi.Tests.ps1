#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Connect-DbaInstance",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

BeforeDiscovery {
    $script:unsupportedPlatform = $PSVersionTable.PSEdition -ne "Core" -or -not $IsWindows
    # Two databases whose names differ only in case exist on a case sensitive instance only. No CI environment has one, so
    # InstanceCaseSensitive comes from a lab configuration. Everywhere else that context is not defined at all, rather than
    # skipped, because the PowerShell 7 step of ci-azure.yml fails when a test of this file is skipped.
    $script:hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
}

Describe "$CommandName Windows SSPI" -Tag IntegrationTests {
    Context "explicit Windows credentials use the SqlClient SSPI provider" -Skip:$script:unsupportedPlatform {
        BeforeAll {
            if (-not ("Dataplat.Dbatools.Connection.NetworkCredentialSspiContextProvider" -as [type])) {
                throw "The PowerShell 7 SSPI integration test requires a dbatools.library build with NetworkCredentialSspiContextProvider."
            }

            $script:sspiUserName = "dbasspi$([guid]::NewGuid().ToString("N").Substring(0, 8))"
            $splatPassword = @{
                String      = "Dba!$(New-Guid)9x"
                AsPlainText = $true
                Force       = $true
            }
            $script:sspiPassword = ConvertTo-SecureString @splatPassword
            $script:sspiUserCreated = $false

            # The test logs in with a local Windows user of the computer of the instance, because a local
            # account of another computer cannot be resolved there: CREATE LOGIN fails with error 15401.
            # The CI runners host their instances locally, a lab reaches the computer through remoting.
            $newLocalUserScriptBlock = {
                $splatNewLocalUser = @{
                    Name                 = $args[0]
                    Password             = $args[1]
                    AccountNeverExpires  = $true
                    PasswordNeverExpires = $true
                    ErrorAction          = "Stop"
                }
                $null = New-LocalUser @splatNewLocalUser
                $env:COMPUTERNAME
            }
            $splatLocalUser = @{
                ComputerName = $TestConfig.InstanceSingle
                ArgumentList = $script:sspiUserName, $script:sspiPassword
                ScriptBlock  = $newLocalUserScriptBlock
                Raw          = $true
            }
            $script:sspiComputerName = Invoke-Command2 @splatLocalUser
            $script:sspiUserCreated = $true
            $script:sspiPrincipal = "$script:sspiComputerName\$script:sspiUserName"
            $script:sspiCredential = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList $script:sspiPrincipal, $script:sspiPassword

            $splatAdmin = @{
                SqlInstance            = $TestConfig.InstanceSingle
                SqlCredential          = $TestConfig.SqlCred
                TrustServerCertificate = $true
                ErrorAction            = "Stop"
            }
            $adminServer = Connect-DbaInstance @splatAdmin
            try {
                $escapedPrincipal = $script:sspiPrincipal.Replace("]", "]]")
                $adminServer.Query("CREATE LOGIN [$escapedPrincipal] FROM WINDOWS")
            } finally {
                $adminServer.ConnectionContext.Disconnect()
            }
        }

        AfterAll {
            try {
                if ($script:sspiUserCreated) {
                    $splatAdmin = @{
                        SqlInstance            = $TestConfig.InstanceSingle
                        SqlCredential          = $TestConfig.SqlCred
                        TrustServerCertificate = $true
                        ErrorAction            = "Stop"
                    }
                    $adminServer = Connect-DbaInstance @splatAdmin
                    try {
                        $escapedPrincipal = $script:sspiPrincipal.Replace("]", "]]")
                        $escapedLiteral = $script:sspiPrincipal.Replace("'", "''")
                        $adminServer.Query("IF SUSER_ID(N'$escapedLiteral') IS NOT NULL DROP LOGIN [$escapedPrincipal]")
                    } finally {
                        $adminServer.ConnectionContext.Disconnect()
                    }
                }
            } finally {
                if ($script:sspiUserCreated) {
                    $splatRemoveLocalUser = @{
                        ComputerName = $TestConfig.InstanceSingle
                        ArgumentList = $script:sspiUserName
                        ScriptBlock  = { Remove-LocalUser -Name $args[0] -ErrorAction SilentlyContinue }
                    }
                    Invoke-Command2 @splatRemoveLocalUser
                }
                $script:sspiCredential = $null
                $script:sspiPassword = $null
            }
        }

        It "reopens the same provider-backed connection" {
            $splatConnect = @{
                SqlInstance            = $TestConfig.InstanceSingle
                SqlCredential          = $script:sspiCredential
                NonPooledConnection    = $true
                TrustServerCertificate = $true
                ErrorAction            = "Stop"
            }
            $server = Connect-DbaInstance @splatConnect
            $connection = $server.ConnectionContext.SqlConnectionObject
            $provider = $connection.SspiContextProvider

            try {
                $provider | Should -BeOfType Dataplat.Dbatools.Connection.NetworkCredentialSspiContextProvider
                $server.ConnectionContext.Disconnect()

                foreach ($attempt in 1..2) {
                    $connection.Open()
                    $command = $connection.CreateCommand()
                    try {
                        $command.CommandText = "SELECT ORIGINAL_LOGIN()"
                        $command.ExecuteScalar() | Should -Be $script:sspiPrincipal
                    } finally {
                        $command.Dispose()
                        $connection.Close()
                    }
                }
            } finally {
                if ($connection.State -ne [System.Data.ConnectionState]::Closed) {
                    $connection.Close()
                }
                $connection.Dispose()
                if ($provider) {
                    $provider.Dispose()
                }
            }
        }

        It "logs in with the same credential when a connection to another database is derived from the server" {
            # The derived connection names the database in its connection string, which gets a connection pool
            # without the SSPI provider, so it logged in as the account that runs the tests.
            $splatConnect = @{
                SqlInstance            = $TestConfig.InstanceSingle
                SqlCredential          = $script:sspiCredential
                TrustServerCertificate = $true
                ErrorAction            = "Stop"
            }
            $server = Connect-DbaInstance @splatConnect
            $derivedServer = $null

            try {
                $splatDerived = @{
                    SqlInstance = $server
                    Database    = "msdb"
                    ErrorAction = "Stop"
                }
                $derivedServer = Connect-DbaInstance @splatDerived

                $derivedLogin = $derivedServer.Query("SELECT ORIGINAL_LOGIN() AS OriginalLogin, DB_NAME() AS DatabaseName")
                $derivedLogin.OriginalLogin | Should -Be $script:sspiPrincipal
                $derivedLogin.DatabaseName | Should -Be "msdb"

                $splatQuery = @{
                    SqlInstance = $server
                    Database    = "msdb"
                    Query       = "SELECT ORIGINAL_LOGIN() AS OriginalLogin"
                }
                $queryLogin = Invoke-DbaQuery @splatQuery
                $queryLogin.OriginalLogin | Should -Be $script:sspiPrincipal

                $sourceLogin = $server.Query("SELECT ORIGINAL_LOGIN() AS OriginalLogin, DB_NAME() AS DatabaseName")
                $sourceLogin.OriginalLogin | Should -Be $script:sspiPrincipal
                $sourceLogin.DatabaseName | Should -Be "master"
            } finally {
                # Connections with the provider are kept out of the connection hash, so they are released by hand.
                foreach ($sspiServer in $derivedServer, $server) {
                    if ($sspiServer) {
                        $sspiConnection = $sspiServer.ConnectionContext.SqlConnectionObject
                        $sspiProvider = $sspiConnection.SspiContextProvider
                        $sspiServer.ConnectionContext.Disconnect()
                        $sspiConnection.Dispose()
                        if ($sspiProvider) {
                            $sspiProvider.Dispose()
                        }
                    }
                }
            }
        }

        It "logs in with the same credential when a dedicated admin connection is derived from the server" {
            # The call of Export-DbaCredential and the other commands that read passwords, when they are given a server.
            $splatAdmin = @{
                SqlInstance            = $TestConfig.InstanceSingle
                SqlCredential          = $TestConfig.SqlCred
                TrustServerCertificate = $true
                ErrorAction            = "Stop"
            }
            $adminServer = Connect-DbaInstance @splatAdmin
            $server = $null
            $dacServer = $null

            try {
                # A dedicated admin connection needs a member of sysadmin.
                $adminServer.Roles["sysadmin"].AddMember($script:sspiPrincipal)

                $splatConnect = @{
                    SqlInstance            = $TestConfig.InstanceSingle
                    SqlCredential          = $script:sspiCredential
                    TrustServerCertificate = $true
                    ErrorAction            = "Stop"
                }
                $server = Connect-DbaInstance @splatConnect

                $splatDac = @{
                    SqlInstance              = $server
                    DedicatedAdminConnection = $true
                    ErrorAction              = "Stop"
                }
                $dacServer = Connect-DbaInstance @splatDac

                # Of a server built from a SqlConnection, the copy changes the connection string, and SMO does not show
                # the new data source in ServerInstance. The endpoint of the session tells.
                $dacSession = $dacServer.Query("SELECT ORIGINAL_LOGIN() AS OriginalLogin, e.name AS EndpointName FROM sys.dm_exec_sessions AS s JOIN sys.endpoints AS e ON e.endpoint_id = s.endpoint_id WHERE s.session_id = @@SPID")
                $dacSession.OriginalLogin | Should -Be $script:sspiPrincipal
                $dacSession.EndpointName | Should -Be "Dedicated Admin Connection"
            } finally {
                # Connections with the provider are kept out of the connection hash, so they are released by hand.
                foreach ($sspiServer in $dacServer, $server) {
                    if ($sspiServer) {
                        $sspiConnection = $sspiServer.ConnectionContext.SqlConnectionObject
                        $sspiProvider = $sspiConnection.SspiContextProvider
                        $sspiServer.ConnectionContext.Disconnect()
                        $sspiConnection.Dispose()
                        if ($sspiProvider) {
                            $sspiProvider.Dispose()
                        }
                    }
                }
                $adminServer.Roles["sysadmin"].DropMember($script:sspiPrincipal)
                $adminServer.ConnectionContext.Disconnect()
            }
        }

        It "keeps the database of the server in a derived connection, also in one derived from a derived one" {
            # A copy of the connection keeps the database of its connection string. A copy that only changes the
            # statement timeout keeps the connection string, so it logged in with the provider of the pool, but it
            # did not carry the provider itself, and a copy made of it logged in as the account that runs the tests.
            $splatConnect = @{
                SqlInstance            = $TestConfig.InstanceSingle
                SqlCredential          = $script:sspiCredential
                Database               = "msdb"
                TrustServerCertificate = $true
                ErrorAction            = "Stop"
            }
            $server = Connect-DbaInstance @splatConnect
            $derivedServer = $null
            $otherDatabaseServer = $null
            $copyOfCopyServer = $null

            try {
                $derivedServer = Connect-DbaInstance -SqlInstance $server -StatementTimeout 123 -ErrorAction Stop
                $derivedLogin = $derivedServer.Query("SELECT ORIGINAL_LOGIN() AS OriginalLogin, DB_NAME() AS DatabaseName")
                $derivedLogin.OriginalLogin | Should -Be $script:sspiPrincipal
                $derivedLogin.DatabaseName | Should -Be "msdb"
                $derivedServer.ConnectionContext.StatementTimeout | Should -Be 123

                $splatOtherDatabase = @{
                    SqlInstance      = $server
                    StatementTimeout = 123
                    Database         = "tempdb"
                    ErrorAction      = "Stop"
                }
                $otherDatabaseServer = Connect-DbaInstance @splatOtherDatabase
                $otherDatabaseLogin = $otherDatabaseServer.Query("SELECT ORIGINAL_LOGIN() AS OriginalLogin, DB_NAME() AS DatabaseName")
                $otherDatabaseLogin.OriginalLogin | Should -Be $script:sspiPrincipal
                $otherDatabaseLogin.DatabaseName | Should -Be "tempdb"

                $copyOfCopyServer = Connect-DbaInstance -SqlInstance $derivedServer -Database tempdb -ErrorAction Stop
                $copyOfCopyLogin = $copyOfCopyServer.Query("SELECT ORIGINAL_LOGIN() AS OriginalLogin, DB_NAME() AS DatabaseName")
                $copyOfCopyLogin.OriginalLogin | Should -Be $script:sspiPrincipal
                $copyOfCopyLogin.DatabaseName | Should -Be "tempdb"

                $sourceLogin = $server.Query("SELECT ORIGINAL_LOGIN() AS OriginalLogin, DB_NAME() AS DatabaseName")
                $sourceLogin.OriginalLogin | Should -Be $script:sspiPrincipal
                $sourceLogin.DatabaseName | Should -Be "msdb"
            } finally {
                # Connections with the provider are kept out of the connection hash, so they are released by hand.
                foreach ($sspiServer in $copyOfCopyServer, $otherDatabaseServer, $derivedServer, $server) {
                    if ($sspiServer) {
                        $sspiConnection = $sspiServer.ConnectionContext.SqlConnectionObject
                        $sspiProvider = $sspiConnection.SspiContextProvider
                        $sspiServer.ConnectionContext.Disconnect()
                        $sspiConnection.Dispose()
                        if ($sspiProvider) {
                            $sspiProvider.Dispose()
                        }
                    }
                }
            }
        }

        It "keeps the application intent of the server in a derived connection" {
            # A derived connection is a copy, which keeps every setting of the connection string of the server.
            $splatConnect = @{
                SqlInstance            = $TestConfig.InstanceSingle
                SqlCredential          = $script:sspiCredential
                ApplicationIntent      = "ReadOnly"
                TrustServerCertificate = $true
                ErrorAction            = "Stop"
            }
            $server = Connect-DbaInstance @splatConnect
            $timeoutServer = $null
            $otherDatabaseServer = $null

            try {
                $timeoutServer = Connect-DbaInstance -SqlInstance $server -StatementTimeout 123 -ErrorAction Stop
                $timeoutServer.Query("SELECT ORIGINAL_LOGIN() AS OriginalLogin").OriginalLogin | Should -Be $script:sspiPrincipal
                $timeoutConnectionString = New-Object -TypeName Microsoft.Data.SqlClient.SqlConnectionStringBuilder -ArgumentList $timeoutServer.ConnectionContext.ConnectionString
                $timeoutConnectionString.ApplicationIntent | Should -Be "ReadOnly"

                $otherDatabaseServer = Connect-DbaInstance -SqlInstance $server -Database tempdb -ErrorAction Stop
                $otherDatabaseLogin = $otherDatabaseServer.Query("SELECT ORIGINAL_LOGIN() AS OriginalLogin, DB_NAME() AS DatabaseName")
                $otherDatabaseLogin.OriginalLogin | Should -Be $script:sspiPrincipal
                $otherDatabaseLogin.DatabaseName | Should -Be "tempdb"
                $otherDatabaseConnectionString = New-Object -TypeName Microsoft.Data.SqlClient.SqlConnectionStringBuilder -ArgumentList $otherDatabaseServer.ConnectionContext.ConnectionString
                $otherDatabaseConnectionString.ApplicationIntent | Should -Be "ReadOnly"
            } finally {
                # Connections with the provider are kept out of the connection hash, so they are released by hand.
                foreach ($sspiServer in $otherDatabaseServer, $timeoutServer, $server) {
                    if ($sspiServer) {
                        $sspiConnection = $sspiServer.ConnectionContext.SqlConnectionObject
                        $sspiProvider = $sspiConnection.SspiContextProvider
                        $sspiServer.ConnectionContext.Disconnect()
                        $sspiConnection.Dispose()
                        if ($sspiProvider) {
                            $sspiProvider.Dispose()
                        }
                    }
                }
            }
        }

        It "runs Invoke-DbaQuery -ReadOnly in the database of the server" {
            # Invoke-DbaQuery passes its -Database on also when it is not given, as an empty string.
            $splatConnect = @{
                SqlInstance            = $TestConfig.InstanceSingle
                SqlCredential          = $script:sspiCredential
                Database               = "msdb"
                TrustServerCertificate = $true
                ErrorAction            = "Stop"
            }
            $server = Connect-DbaInstance @splatConnect

            try {
                $splatReadOnlyQuery = @{
                    SqlInstance = $server
                    ReadOnly    = $true
                    Query       = "SELECT ORIGINAL_LOGIN() AS OriginalLogin, DB_NAME() AS DatabaseName"
                }
                $queryLogin = Invoke-DbaQuery @splatReadOnlyQuery
                $WarnVar | Should -BeNullOrEmpty
                $queryLogin.OriginalLogin | Should -Be $script:sspiPrincipal
                $queryLogin.DatabaseName | Should -Be "msdb"
            } finally {
                # Connections with the provider are kept out of the connection hash, so they are released by hand.
                $sspiConnection = $server.ConnectionContext.SqlConnectionObject
                $sspiProvider = $sspiConnection.SspiContextProvider
                $server.ConnectionContext.Disconnect()
                $sspiConnection.Dispose()
                if ($sspiProvider) {
                    $sspiProvider.Dispose()
                }
            }
        }

        It "logs in with the same credential when Invoke-DbaQuery runs on piped databases" {
            # For a database other than the one of the connection, Invoke-DbaQuery put the database into the
            # connection string of a copy, which gets a connection pool without the SSPI provider, so the query
            # ran as the account that runs the tests.
            $splatConnect = @{
                SqlInstance            = $TestConfig.InstanceSingle
                SqlCredential          = $script:sspiCredential
                TrustServerCertificate = $true
                ErrorAction            = "Stop"
            }
            $server = Connect-DbaInstance @splatConnect

            try {
                $queryLogin = $server.Databases["msdb"] | Invoke-DbaQuery -Query "SELECT ORIGINAL_LOGIN() AS OriginalLogin, DB_NAME() AS DatabaseName"
                $WarnVar | Should -BeNullOrEmpty
                $queryLogin.OriginalLogin | Should -Be $script:sspiPrincipal
                $queryLogin.DatabaseName | Should -Be "msdb"
            } finally {
                # Connections with the provider are kept out of the connection hash, so they are released by hand.
                $sspiConnection = $server.ConnectionContext.SqlConnectionObject
                $sspiProvider = $sspiConnection.SspiContextProvider
                $server.ConnectionContext.Disconnect()
                $sspiConnection.Dispose()
                if ($sspiProvider) {
                    $sspiProvider.Dispose()
                }
            }
        }

        It "does not cache the server when Invoke-DbaQuery uses its connection for a piped database" {
            # The connection is opened in master and moved to msdb, so the piped msdb is the database it is in. A
            # non-pooled server is appended to the cache, so every query would leave one more entry behind.
            $splatConnect = @{
                SqlInstance            = $TestConfig.InstanceSingle
                SqlCredential          = $script:sspiCredential
                NonPooledConnection    = $true
                TrustServerCertificate = $true
                ErrorAction            = "Stop"
            }
            $server = Connect-DbaInstance @splatConnect

            try {
                $msdb = $server.Databases["msdb"]
                $null = $server.ConnectionContext.ExecuteNonQuery("USE [msdb]")
                $server.ConnectionContext.CurrentDatabase | Should -Be "msdb"
                $cachedBefore = @(Get-DbaConnectedInstance).Count

                foreach ($attempt in 1..3) {
                    $queryLogin = $msdb | Invoke-DbaQuery -Query "SELECT ORIGINAL_LOGIN() AS OriginalLogin, DB_NAME() AS DatabaseName"
                    $queryLogin.OriginalLogin | Should -Be $script:sspiPrincipal
                    $queryLogin.DatabaseName | Should -Be "msdb"
                }

                @(Get-DbaConnectedInstance).Count | Should -Be $cachedBefore
            } finally {
                # Connections with the provider are kept out of the connection hash, so they are released by hand.
                $sspiConnection = $server.ConnectionContext.SqlConnectionObject
                $sspiProvider = $sspiConnection.SspiContextProvider
                $server.ConnectionContext.Disconnect()
                $sspiConnection.Dispose()
                if ($sspiProvider) {
                    $sspiProvider.Dispose()
                }
            }
        }

        It "leaves another connection with the same connection string in the cache when Invoke-DbaQuery runs on a piped database" {
            # The provider is not part of the connection string, so a connection of the account that runs the tests can have the
            # string of the connection that Invoke-DbaQuery opens and closes for the piped database.
            $splatConnect = @{
                SqlInstance            = $TestConfig.InstanceSingle
                SqlCredential          = $script:sspiCredential
                TrustServerCertificate = $true
                ErrorAction            = "Stop"
            }
            $server = Connect-DbaInstance @splatConnect

            try {
                $splatDerived = @{
                    SqlInstance         = $server
                    Database            = "msdb"
                    NonPooledConnection = $true
                }
                $derivedServer = Connect-DbaInstance @splatDerived
                $derivedConnectionString = $derivedServer.ConnectionContext.ConnectionString
                $derivedServer.ConnectionContext.Disconnect()

                $ordinaryConnection = New-Object -TypeName Microsoft.Data.SqlClient.SqlConnection -ArgumentList $derivedConnectionString
                $ordinaryServer = Connect-DbaInstance -SqlInstance $ordinaryConnection
                $ordinaryServer.ConnectionContext.ConnectionString | Should -BeExactly $derivedConnectionString
                @(Get-DbaConnectedInstance | Where-Object { $PSItem.ConnectionObject -contains $ordinaryServer }) | Should -HaveCount 1

                $queryLogin = $server.Databases["msdb"] | Invoke-DbaQuery -Query "SELECT ORIGINAL_LOGIN() AS OriginalLogin, DB_NAME() AS DatabaseName"
                $WarnVar | Should -BeNullOrEmpty
                $queryLogin.OriginalLogin | Should -Be $script:sspiPrincipal
                $queryLogin.DatabaseName | Should -Be "msdb"

                $cachedOrdinary = @(Get-DbaConnectedInstance | Where-Object { $PSItem.ConnectionObject -contains $ordinaryServer })
                $cachedOrdinary | Should -HaveCount 1
                $ordinaryConnection.State | Should -Be "Open"
                $null = $cachedOrdinary | Disconnect-DbaInstance
                $ordinaryConnection.State | Should -Be "Closed"
            } finally {
                if ($ordinaryServer) {
                    # Also takes it out of the connection cache when the test stopped early
                    $null = $ordinaryServer | Disconnect-DbaInstance
                }
                if ($ordinaryConnection) {
                    $ordinaryConnection.Dispose()
                }
                # Connections with the provider are kept out of the connection hash, so they are released by hand.
                $sspiConnection = $server.ConnectionContext.SqlConnectionObject
                $sspiProvider = $sspiConnection.SspiContextProvider
                $server.ConnectionContext.Disconnect()
                $sspiConnection.Dispose()
                if ($sspiProvider) {
                    $sspiProvider.Dispose()
                }
            }
        }

        It "still caches a Server input that follows an SSPI connection in the same call" {
            # The SSPI provider path suppresses connection caching for its own instance.
            # That suppression is tracked in a single loop variable, so a later element of
            # the same call must not inherit it. Only the string input path can set the
            # flag, which is why this needs a real connected Server object as the second
            # element rather than another string.
            $splatSeed = @{
                SqlInstance            = $TestConfig.InstanceSingle
                SqlCredential          = $TestConfig.SqlCred
                TrustServerCertificate = $true
                ErrorAction            = "Stop"
            }
            $seedServer = Connect-DbaInstance @splatSeed
            $servers = $null

            try {
                $null = Get-DbaConnectedInstance | Disconnect-DbaInstance
                Clear-DbaConnectionPool

                $splatMixed = @{
                    SqlInstance            = @($TestConfig.InstanceSingle, $seedServer)
                    SqlCredential          = $script:sspiCredential
                    TrustServerCertificate = $true
                    ErrorAction            = "Stop"
                }
                $servers = @(Connect-DbaInstance @splatMixed)

                $servers.Count | Should -Be 2

                # The SSPI element is never cached, so after the pre-call clear any entry
                # here has to come from the Server element. The leak suppressed it too,
                # leaving the cache empty.
                $cached = @(Get-DbaConnectedInstance | Where-Object ConnectionType -match "Smo\.Server$")
                $cached.Count | Should -Be 1
            } finally {
                # The SSPI-backed connection is deliberately kept out of the connection
                # hash, so Disconnect-DbaInstance cannot reach it. Release it by hand or
                # the connection and its provider outlive the test.
                if ($servers -and $servers[0]) {
                    $sspiConnection = $servers[0].ConnectionContext.SqlConnectionObject
                    $servers[0].ConnectionContext.Disconnect()
                    if ($sspiConnection) {
                        $sspiProvider = $sspiConnection.SspiContextProvider
                        if ($sspiConnection.State -ne [System.Data.ConnectionState]::Closed) {
                            $sspiConnection.Close()
                        }
                        $sspiConnection.Dispose()
                        if ($sspiProvider) {
                            $sspiProvider.Dispose()
                        }
                    }
                }
                $seedServer.ConnectionContext.Disconnect()
                $null = Get-DbaConnectedInstance | Disconnect-DbaInstance
                Clear-DbaConnectionPool
            }
        }
    }

    if ($script:hasCaseSensitive) {
        Context "databases whose names differ only in case on a case sensitive instance" -Skip:$script:unsupportedPlatform {
            BeforeAll {
                # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

                $caseRandom = Get-Random
                $caseInstance = $TestConfig.InstanceCaseSensitive
                $caseUpperDb = "dbatoolsci_SspiDb_$caseRandom"
                $caseLowerDb = $caseUpperDb.ToLowerInvariant()
                $caseRenameDb = "dbatoolsci_sspirename_$caseRandom"
                $caseUserName = "dbasspi$([guid]::NewGuid().ToString("N").Substring(0, 8))"
                $splatCasePassword = @{
                    String      = "Dba!$(New-Guid)9x"
                    AsPlainText = $true
                    Force       = $true
                }
                $casePassword = ConvertTo-SecureString @splatCasePassword

                # A local account can log in only on its own computer, see the context above.
                $splatCaseUser = @{
                    ComputerName = $caseInstance
                    ArgumentList = $caseUserName, $casePassword
                    ScriptBlock  = {
                        $splatNewCaseUser = @{
                            Name        = $args[0]
                            Password    = $args[1]
                            ErrorAction = "Stop"
                        }
                        $null = New-LocalUser @splatNewCaseUser
                        $env:COMPUTERNAME
                    }
                    Raw          = $true
                }
                $casePrincipal = "$(Invoke-Command2 @splatCaseUser)\$caseUserName"
                $caseCredential = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList $casePrincipal, $casePassword

                $caseAdmin = Connect-DbaInstance -SqlInstance $caseInstance
                $null = $caseAdmin.Query("CREATE LOGIN [$casePrincipal] FROM WINDOWS; ALTER SERVER ROLE [sysadmin] ADD MEMBER [$casePrincipal]", "master")

                # The file names that New-DbaDatabase derives from the two names would differ only in case, which the file
                # system does not tell apart. So the database in lower case is created under a name of its own and renamed.
                $null = New-DbaDatabase -SqlInstance $caseAdmin -Name $caseUpperDb
                $null = New-DbaDatabase -SqlInstance $caseAdmin -Name $caseRenameDb
                $null = $caseAdmin.Query("ALTER DATABASE [$caseRenameDb] MODIFY NAME = [$caseLowerDb]", "master")

                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            AfterAll {
                # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

                try {
                    # By the name of the instance: the server object of BeforeAll does not know the database by its new name.
                    $null = Get-DbaDatabase -SqlInstance $caseInstance -Database $caseUpperDb, $caseLowerDb, $caseRenameDb | Remove-DbaDatabase
                    if ($casePrincipal) {
                        $null = $caseAdmin.Query("IF SUSER_ID(N'$casePrincipal') IS NOT NULL DROP LOGIN [$casePrincipal]", "master")
                    }
                } finally {
                    $splatRemoveCaseUser = @{
                        ComputerName = $caseInstance
                        ArgumentList = $caseUserName
                        ScriptBlock  = { Remove-LocalUser -Name $args[0] -ErrorAction SilentlyContinue }
                    }
                    Invoke-Command2 @splatRemoveCaseUser
                }

                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            It "runs Invoke-DbaQuery in the piped database after the connection was moved to the other one" {
                $splatConnect = @{
                    SqlInstance            = $caseInstance
                    SqlCredential          = $caseCredential
                    NonPooledConnection    = $true
                    TrustServerCertificate = $true
                    ErrorAction            = "Stop"
                }
                $server = Connect-DbaInstance @splatConnect

                try {
                    $upperDatabase = $server.Databases[$caseUpperDb]
                    $upperDatabase.Name | Should -BeExactly $caseUpperDb
                    $null = $server.ConnectionContext.ExecuteNonQuery("USE [$caseLowerDb]")
                    $server.ConnectionContext.CurrentDatabase | Should -BeExactly $caseLowerDb

                    $queryLogin = $upperDatabase | Invoke-DbaQuery -Query "SELECT ORIGINAL_LOGIN() AS OriginalLogin, DB_NAME() AS DatabaseName"
                    $WarnVar | Should -BeNullOrEmpty
                    $queryLogin.DatabaseName | Should -BeExactly $caseUpperDb
                    $queryLogin.OriginalLogin | Should -Be $casePrincipal
                    $server.ConnectionContext.CurrentDatabase | Should -BeExactly $caseLowerDb
                } finally {
                    # Connections with the provider are kept out of the connection hash, so they are released by hand.
                    $sspiConnection = $server.ConnectionContext.SqlConnectionObject
                    $sspiProvider = $sspiConnection.SspiContextProvider
                    $server.ConnectionContext.Disconnect()
                    $sspiConnection.Dispose()
                    if ($sspiProvider) {
                        $sspiProvider.Dispose()
                    }
                }
            }
        }
    }
}
