#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Connect-DbaInstance",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

BeforeDiscovery {
    $script:unsupportedPlatform = $PSVersionTable.PSEdition -ne "Core" -or -not $IsWindows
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

                $dacServer.ConnectionContext.ServerInstance | Should -Match "^ADMIN:"
                $dacServer.Query("SELECT ORIGINAL_LOGIN() AS OriginalLogin").OriginalLogin | Should -Be $script:sspiPrincipal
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

        It "keeps the database of the server when another setting needs a new connection" {
            # A copy of the connection keeps the database of its connection string. The new connection that
            # replaces the copy has to name it, or it opens in the default database of the login.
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

                $sourceLogin = $server.Query("SELECT ORIGINAL_LOGIN() AS OriginalLogin, DB_NAME() AS DatabaseName")
                $sourceLogin.OriginalLogin | Should -Be $script:sspiPrincipal
                $sourceLogin.DatabaseName | Should -Be "msdb"
            } finally {
                # Connections with the provider are kept out of the connection hash, so they are released by hand.
                foreach ($sspiServer in $otherDatabaseServer, $derivedServer, $server) {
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

        It "does not pass the settings of a derived connection on to the next instance of the same call" {
            # The new connection is opened with the parameters of this call, changed for it. A change that stayed
            # in the parameters of the call made the next server warn that its parameters are ignored.
            $splatConnect = @{
                SqlInstance            = $TestConfig.InstanceSingle
                SqlCredential          = $script:sspiCredential
                TrustServerCertificate = $true
                ErrorAction            = "Stop"
            }
            $server = Connect-DbaInstance @splatConnect
            $splatAdmin = @{
                SqlInstance            = $TestConfig.InstanceSingle
                SqlCredential          = $TestConfig.SqlCred
                TrustServerCertificate = $true
                ErrorAction            = "Stop"
            }
            $adminServer = Connect-DbaInstance @splatAdmin
            $servers = @()

            try {
                $servers = @(Connect-DbaInstance -SqlInstance $server, $adminServer -StatementTimeout 123 -ErrorAction Stop)
                $WarnVar | Should -BeNullOrEmpty
                $servers.Count | Should -Be 2
                $servers[0].Query("SELECT ORIGINAL_LOGIN() AS OriginalLogin").OriginalLogin | Should -Be $script:sspiPrincipal
            } finally {
                # Connections with the provider are kept out of the connection hash, so they are released by hand.
                foreach ($sspiServer in @($servers | Select-Object -First 1) + $server) {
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
                if ($servers.Count -gt 1) {
                    $servers[1].ConnectionContext.Disconnect()
                }
                $adminServer.ConnectionContext.Disconnect()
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
}
