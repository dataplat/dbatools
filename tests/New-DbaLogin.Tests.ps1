#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "New-DbaLogin",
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
                "Login",
                "InputObject",
                "LoginRenameHashtable",
                "SecurePassword",
                "HashedPassword",
                "MapToCertificate",
                "MapToAsymmetricKey",
                "MapToCredential",
                "Sid",
                "DefaultDatabase",
                "Language",
                "PasswordExpirationEnabled",
                "PasswordPolicyEnforced",
                "PasswordMustChange",
                "Disabled",
                "DenyWindowsLogin",
                "NewSid",
                "ExternalProvider",
                "Force",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    InModuleScope dbatools {
        Context "External provider fallback" {
            BeforeEach {
                $script:queryStatements = @()

                $script:createdLogin = [PSCustomObject]@{
                    Name               = $null
                    DenyWindowsLogin   = $null
                    MustChangePassword = $false
                }

                $script:pendingLogin = [PSCustomObject]@{
                    Name                      = "pending"
                    LoginType                 = $null
                    DefaultDatabase           = $null
                    Language                  = $null
                    PasswordExpirationEnabled = $null
                    PasswordPolicyEnforced    = $null
                    DenyWindowsLogin          = $null
                    MustChangePassword        = $false
                    AsymmetricKey             = $null
                    Certificate               = $null
                    Sid                       = $null
                }
                Add-Member -InputObject $script:pendingLogin -Name Set_Sid -MemberType ScriptMethod -Value {
                    param($sid)
                    $this.Sid = $sid
                } -Force
                Add-Member -InputObject $script:pendingLogin -Name Create -MemberType ScriptMethod -Value {
                    throw "SMO create failed for test"
                } -Force
                Add-Member -InputObject $script:pendingLogin -Name Refresh -MemberType ScriptMethod -Value { } -Force
                Add-Member -InputObject $script:pendingLogin -Name AddCredential -MemberType ScriptMethod -Value {
                    param($credential)
                    $this.Credential = $credential
                } -Force
                Add-Member -InputObject $script:pendingLogin -Name Drop -MemberType ScriptMethod -Value { } -Force
                Add-Member -InputObject $script:pendingLogin -Name Disable -MemberType ScriptMethod -Value { } -Force
                Add-Member -InputObject $script:pendingLogin -Name Alter -MemberType ScriptMethod -Value { } -Force
                Add-Member -InputObject $script:pendingLogin -Name ChangePassword -MemberType ScriptMethod -Value {
                    param($securePassword, $mustChange)
                    $this.MustChangePassword = $mustChange
                } -Force

                $script:mockLogins = @{ }
                Add-Member -InputObject $script:mockLogins -Name Refresh -MemberType ScriptMethod -Value { } -Force

                $script:mockServer = [DbaInstanceParameter]"sql2022"
                Add-Member -InputObject $script:mockServer -Name IsAzure -MemberType NoteProperty -Value $false -Force
                Add-Member -InputObject $script:mockServer -Name LoginMode -MemberType NoteProperty -Value ([Microsoft.SqlServer.Management.Smo.ServerLoginMode]::Mixed) -Force
                Add-Member -InputObject $script:mockServer -Name DatabaseEngineType -MemberType NoteProperty -Value "Standalone" -Force
                Add-Member -InputObject $script:mockServer -Name DatabaseEngineEdition -MemberType NoteProperty -Value "Enterprise" -Force
                Add-Member -InputObject $script:mockServer -Name VersionMajor -MemberType NoteProperty -Value 16 -Force
                Add-Member -InputObject $script:mockServer -Name Logins -MemberType NoteProperty -Value $script:mockLogins -Force
                Add-Member -InputObject $script:mockServer -Name Query -MemberType ScriptMethod -Value {
                    param($sql)
                    $script:queryStatements += $sql
                    if ($sql -match "^CREATE LOGIN \[(?<LoginName>.+)\] FROM EXTERNAL PROVIDER$") {
                        $script:createdLogin.Name = $Matches.LoginName
                        $this.Logins[$Matches.LoginName] = $script:createdLogin
                    }
                } -Force

                Mock Test-FunctionInterrupt { $false } -ModuleName dbatools
                Mock Connect-DbaInstance { $script:mockServer } -ModuleName dbatools
                Mock Add-TeppCacheItem { } -ModuleName dbatools
                Mock Get-DbaLogin {
                    [PSCustomObject]@{
                        Name      = $Login
                        LoginType = "ExternalUser"
                    }
                } -ModuleName dbatools
                Mock Stop-Function {
                    throw $Message
                } -ModuleName dbatools
                Mock New-Object {
                    $script:pendingLogin
                } -ModuleName dbatools
            }

            It "Should use ALTER LOGIN for external provider defaults after T-SQL fallback" {
                $null = New-DbaLogin -SqlInstance "sql2022" -Login "entra-user" -ExternalProvider -DefaultDatabase "tempdb" -Language "Deutsch"

                $script:queryStatements.Count | Should -Be 2
                $script:queryStatements[0] | Should -Be "CREATE LOGIN [entra-user] FROM EXTERNAL PROVIDER"
                $script:queryStatements[0] | Should -Not -Match "WITH"
                $script:queryStatements[1] | Should -Be "ALTER LOGIN [entra-user] WITH DEFAULT_DATABASE = [tempdb], DEFAULT_LANGUAGE = [Deutsch]"
            }
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $credLogin = "credologino"
        $certificateName = "dbatoolsPesterlogincertificate"
        $securePassword = ConvertTo-SecureString 'MyV3ry$ecur3P@ssw0rd' -AsPlainText -Force
        $sid = "0xDBA700131337C0D30123456789ABCDEF"
        $server1 = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1
        $server2 = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti2
        $servers = @($server1, $server2)
        $computerName = Resolve-DbaComputerName -ComputerName $TestConfig.InstanceMulti1 -Property ComputerName
        $winLogin = "$computerName\$credLogin"
        $logins = "claudio", "port", "tester", "certifico", $winLogin, "withMustChange", "mustChange"

        #cleanup
        try {
            foreach ($instance in $servers) {
                foreach ($login in $logins) {
                    if ($l = Get-DbaLogin -SqlInstance $instance -Login $login) {
                        $results = $instance.Query("IF EXISTS (SELECT * FROM sys.server_principals WHERE name = '$login') EXEC sp_who '$login'")
                        foreach ($spid in $results.spid) {
                            $null = $instance.Query("kill $spid")
                        }
                        if ($c = $l.EnumCredentials()) {
                            $l.DropCredential($c)
                        }
                        $l.Drop()
                    }
                }
            }
        } catch { <#nbd #> }

        if ($IsWindows -ne $false) {
            $splatInvoke = @{
                ComputerName = $computerName
                ScriptBlock  = { New-LocalUser -Name $args[0] -Password $args[1] -Disabled:$false }
                ArgumentList = $credLogin, $securePassword
            }
            Invoke-Command2 @splatInvoke
        }

        #create credential
        $null = New-DbaCredential -SqlInstance $server1 -Name $credLogin -CredentialIdentity $credLogin -Password $securePassword -Force

        try {
            #create certificate
            if ($crt = $server1.Databases["master"].Certificates[$certificateName]) {
                $crt.Drop()
            }
        } catch { <#nbd #> }
        $null = New-DbaDbCertificate $server1 -Name $certificateName -Password $null

        # Straight from the server, because the logins of a server object are cached and another connection changes them.
        $getSid = {
            param($Name)
            $server1.Query("SELECT CONVERT(varchar(200), sid, 1) AS sid FROM sys.server_principals WHERE name = '$Name'").sid
        }
        $removeLogin = {
            param($Server, $Name)
            $Server.Logins.Refresh()
            $loginToRemove = $Server.Logins[$Name]
            if ($loginToRemove) {
                # A login with a credential cannot be dropped.
                foreach ($credentialName in $loginToRemove.EnumCredentials()) {
                    $loginToRemove.DropCredential($credentialName)
                }
                $loginToRemove.Drop()
            }
        }

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        try {
            foreach ($instance in $servers) {
                foreach ($login in $logins) {
                    if ($l = Get-DbaLogin -SqlInstance $instance -Login $login) {
                        $results = $instance.Query("IF EXISTS (SELECT * FROM sys.server_principals WHERE name = '$login') EXEC sp_who '$login'")
                        foreach ($spid in $results.spid) {
                            $null = $instance.Query("kill $spid")
                        }
                        if ($c = $l.EnumCredentials()) {
                            $l.DropCredential($c)
                        }
                        $l.Drop()
                    }
                }
            }

            $server1.Credentials[$credLogin].Drop()
            $server1.Databases["master"].Certificates[$certificateName].Drop()
        } catch { <#nbd #> }

        $splatInvoke = @{
            ComputerName = $computerName
            ScriptBlock  = { Remove-LocalUser -Name $args[0] -ErrorAction SilentlyContinue }
            ArgumentList = $credLogin
        }
        Invoke-Command2 @splatInvoke

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Create new logins" {
        It "Should be created successfully - Hashed password" {
            $results = New-DbaLogin -SqlInstance $server1 -Login tester -HashedPassword (Get-PasswordHash $securePassword $server1.VersionMajor) -Force
            $results.Name | Should -Be "tester"
            $results.DefaultDatabase | Should -Be "master"
            $results.IsDisabled | Should -Be $false
            $results.PasswordExpirationEnabled | Should -Be $false
            $results.PasswordPolicyEnforced | Should -Be $false
            $results.MustChangePassword | Should -Be $false
            $results.LoginType | Should -Be "SqlLogin"
        }
        It "Should be created successfully - password, credential and a custom sid " {
            $results = New-DbaLogin -SqlInstance $server1 -Login claudio -Password $securePassword -Sid $sid -MapToCredential $credLogin
            $results.Name | Should -Be "claudio"
            $results.EnumCredentials() | Should -Be $credLogin
            $results.DefaultDatabase | Should -Be "master"
            $results.IsDisabled | Should -Be $false
            $results.PasswordExpirationEnabled | Should -Be $false
            $results.PasswordPolicyEnforced | Should -Be $false
            $results.MustChangePassword | Should -Be $false
            $results.Sid | Should -Be (Convert-HexStringToByte $sid)
            $results.LoginType | Should -Be "SqlLogin"
        }
        It "Should be created successfully - a sid that starts with a zero byte" {
            $zeroSidLogin = "dbatoolsci_zerosid$(Get-Random)"
            $zeroSid = "0x00A7" + [guid]::NewGuid().ToString("N").Substring(4).ToUpper()
            try {
                $null = New-DbaLogin -SqlInstance $server1 -Login $zeroSidLogin -SecurePassword $securePassword -Sid $zeroSid
                $WarnVar | Should -BeNullOrEmpty
                & $getSid $zeroSidLogin | Should -Be $zeroSid
            } finally {
                & $removeLogin $server1 $zeroSidLogin
            }
        }
        It "Should be created successfully - password and all the flags (exclude -PasswordMustChange)" {
            $results = New-DbaLogin -SqlInstance $server1 -Login port -Password $securePassword -PasswordPolicy -PasswordExpiration -DefaultDatabase tempdb -Disabled -Language Nederlands -DenyWindowsLogin
            $results.Name | Should -Be "port"
            $results.Language | Should -Be "Nederlands"
            $results.EnumCredentials() | Should -Be $null
            $results.DefaultDatabase | Should -Be "tempdb"
            $results.IsDisabled | Should -Be $true
            $results.PasswordExpirationEnabled | Should -Be $true
            $results.PasswordPolicyEnforced | Should -Be $true
            $results.MustChangePassword | Should -Be $false
            $results.LoginType | Should -Be "SqlLogin"
            $results.DenyWindowsLogin | Should -Be $true
        }
        It "Should be created successfully - password and all the flags (include -PasswordMustChange)" {
            $results = New-DbaLogin -SqlInstance $server1 -Login withMustChange -Password $securePassword -PasswordPolicy -PasswordExpiration -PasswordMustChange -DefaultDatabase tempdb -Disabled -Language Nederlands -DenyWindowsLogin
            $results.Name | Should -Be "withMustChange"
            $results.Language | Should -Be "Nederlands"
            $results.EnumCredentials() | Should -Be $null
            $results.DefaultDatabase | Should -Be "tempdb"
            $results.IsDisabled | Should -Be $true
            $results.PasswordExpirationEnabled | Should -Be $true
            $results.PasswordPolicyEnforced | Should -Be $true
            $results.MustChangePassword | Should -Be $true
            $results.LoginType | Should -Be "SqlLogin"
            $results.DenyWindowsLogin | Should -Be $true
        }
        It "Should be created successfully - password and just -PasswordMustChange" {
            $results = New-DbaLogin -SqlInstance $server1 -Login MustChange -Password $securePassword -PasswordMustChange -DefaultDatabase tempdb -Disabled -Language Nederlands -DenyWindowsLogin
            $results.Name | Should -Be "MustChange"
            $results.Language | Should -Be "Nederlands"
            $results.EnumCredentials() | Should -Be $null
            $results.DefaultDatabase | Should -Be "tempdb"
            $results.IsDisabled | Should -Be $true
            $results.PasswordExpirationEnabled | Should -Be $true
            $results.PasswordPolicyEnforced | Should -Be $true
            $results.MustChangePassword | Should -Be $true
            $results.LoginType | Should -Be "SqlLogin"
            $results.DenyWindowsLogin | Should -Be $true
        }
        if ($IsWindows -ne $false) {
            It "Should be created successfully - Windows login" {
                $results = New-DbaLogin -SqlInstance $server1 -Login $winLogin
                $results.Name | Should -Be "$winLogin"
                $results.DefaultDatabase | Should -Be "master"
                $results.IsDisabled | Should -Be $false
                $results.LoginType | Should -Be "WindowsUser"
            }
        }
        It "Should be created successfully - certificate" {
            $results = New-DbaLogin -SqlInstance $server1 -Login certifico -MapToCertificate $certificateName
            $results.Name | Should -Be "certifico"
            $results.DefaultDatabase | Should -Be "master"
            $results.IsDisabled | Should -Be $false
            $results.LoginType | Should -Be "Certificate"
        }

        It "Should be copied successfully" {
            $results = Get-DbaLogin -SqlInstance $server1 -Login tester | New-DbaLogin -SqlInstance $server2 -Disabled:$false -Force
            $results.Name | Should -Be "tester"

            $splatCopyLogins = @{
                SqlInstance          = $server2
                Force                = $true
                PasswordPolicy       = $true
                PasswordExpiration   = $true
                DefaultDatabase      = "tempdb"
                Disabled             = $true
                Language             = "Nederlands"
                NewSid               = $true
                LoginRenameHashtable = @{claudio = "port"; port = "claudio" }
                MapToCredential      = $null
            }
            $results = Get-DbaLogin -SqlInstance $server1 -Login claudio, port | New-DbaLogin @splatCopyLogins
            $results.Name | Should -Be @("port", "claudio")

            $splatRename = @{
                SqlInstance          = $server1
                LoginRenameHashtable = @{tester = "port" }
                Force                = $true
                NewSid               = $true
            }
            $results = Get-DbaLogin -SqlInstance $server1 -Login tester | New-DbaLogin @splatRename
            $results.Name | Should -Be "port"
        }

        It "Should retain its same properties" {
            $login1 = Get-DbaLogin -SqlInstance $TestConfig.InstanceMulti1 -Login tester
            $login2 = Get-DbaLogin -SqlInstance $TestConfig.InstanceMulti2 -Login tester

            $login2 | Should -Not -BeNullOrEmpty

            # Compare values
            $login1.Name | Should -Be $login2.Name
            $login1.Language | Should -Be $login2.Language
            $login1.EnumCredentials() | Should -Be $login2.EnumCredentials()
            $login1.DefaultDatabase | Should -Be $login2.DefaultDatabase
            $login1.IsDisabled | Should -Be $login2.IsDisabled
            $login1.PasswordExpirationEnabled | Should -Be $login2.PasswordExpirationEnabled
            $login1.PasswordPolicyEnforced | Should -Be $login2.PasswordPolicyEnforced
            $login1.MustChangePassword | Should -Be $login2.MustChangePassword
            $login1.Sid | Should -Be $login2.Sid
        }

        It "Should not have same properties because of the overrides" {
            $login1 = Get-DbaLogin -SqlInstance $TestConfig.InstanceMulti1 -Login claudio
            $login2 = Get-DbaLogin -SqlInstance $TestConfig.InstanceMulti2 -Login claudio

            $login2 | Should -Not -BeNullOrEmpty

            # Compare values
            $login1.Language | Should -Not -Be $login2.Language
            $login1.EnumCredentials() | Should -Not -Be $login2.EnumCredentials()
            $login1.DefaultDatabase | Should -Not -Be $login2.DefaultDatabase
            $login1.IsDisabled | Should -Not -Be $login2.IsDisabled
            $login1.PasswordExpirationEnabled | Should -Not -Be $login2.PasswordExpirationEnabled
            $login1.PasswordPolicyEnforced | Should -Not -Be $login2.PasswordPolicyEnforced
            $login1.Sid | Should -Not -Be $login2.Sid
        }
        if ($IsWindows -ne $false) {
            It "Should create a disabled account with deny Windows login" {
                $results = New-DbaLogin -SqlInstance $server1 -Login $winLogin -Disabled -DenyWindowsLogin -Force
                $results.Name | Should -Be "$winLogin"
                $results.DefaultDatabase | Should -Be "master"
                $results.IsDisabled | Should -Be $true
                $results.DenyWindowsLogin | Should -Be $true
                $results.LoginType | Should -Be "WindowsUser"
            }
        }
    }

    if ($TestConfig.InstanceMulti1 -and (Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1).LoginMode -eq "Mixed") {
        Context "Connect with a new login" {
            It "Should login with newly created Sql Login, get instance name and kill the process" {
                $cred = New-Object System.Management.Automation.PSCredential ("tester", $securePassword)
                $s = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1 -SqlCredential $cred
                $s.Name | Should -Be $TestConfig.InstanceMulti1
                Stop-DbaProcess -SqlInstance $TestConfig.InstanceMulti1 -Login tester
            }
        }
    }

    Context "No overwrite" {
        It "Should not attempt overwrite" {
            $null = Get-DbaLogin -SqlInstance $server1 -Login tester | New-DbaLogin -SqlInstance $server2 -WarningAction SilentlyContinue -WarningVariable warning 3>&1
            $warning | Should -Match "Login tester already exists"
        }
    }

    Context "Names with brackets" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $bracketSuffix = Get-Random
            $bracketLogin = "dbatoolsci_a]b[c$bracketSuffix"
            $plainLogin = "dbatoolsci_abc$bracketSuffix"
            $bracketDbName = "dbatoolsci_db]x$bracketSuffix"
            $bracketCredential = "dbatoolsci_cred]x$bracketSuffix"

            $null = New-DbaDatabase -SqlInstance $server1 -Name $bracketDbName
            $null = $server1.Query("CREATE CREDENTIAL [$($bracketCredential.Replace("]", "]]"))] WITH IDENTITY = 'dbatoolsci'")
            $null = New-DbaLogin -SqlInstance $server1 -Login $plainLogin -SecurePassword $securePassword
            $plainSid = & $getSid $plainLogin

            $splatBracket = @{
                SqlInstance     = $server1
                Login           = $bracketLogin
                SecurePassword  = $securePassword
                DefaultDatabase = $bracketDbName
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            foreach ($name in $bracketLogin, $plainLogin) {
                & $removeLogin $server1 $name
            }
            $null = $server1.Query("DROP CREDENTIAL [$($bracketCredential.Replace("]", "]]"))]")
            $null = Remove-DbaDatabase -SqlInstance $server1 -Database $bracketDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Creates the login with the name as given" {
            $result = New-DbaLogin @splatBracket -MapToCredential $bracketCredential
            $WarnVar | Should -BeNullOrEmpty
            $result.Name | Should -Be $bracketLogin
            $result.DefaultDatabase | Should -Be $bracketDbName
            $result.EnumCredentials() | Should -Be $bracketCredential
        }

        It "Replaces only the login with that name with -Force" {
            & $removeLogin $server1 $bracketLogin
            $null = $server1.Query("CREATE LOGIN [$($bracketLogin.Replace("]", "]]"))] WITH PASSWORD = 'Str0ng!Passw0rd', CHECK_POLICY = OFF")
            $server1.Logins.Refresh()
            $sidBefore = & $getSid $bracketLogin
            $sidBefore | Should -Not -BeNullOrEmpty

            $result = New-DbaLogin @splatBracket -Force
            $WarnVar | Should -BeNullOrEmpty
            $result.Name | Should -Be $bracketLogin
            $sidAfter = & $getSid $bracketLogin
            $sidAfter | Should -Not -BeNullOrEmpty
            $sidAfter | Should -Not -Be $sidBefore
            & $getSid $plainLogin | Should -Be $plainSid
        }

        It "Names a missing default database in the warning" {
            $splatMissingDb = @{
                SqlInstance     = $server1
                Login           = "dbatoolsci_nodb$bracketSuffix"
                SecurePassword  = $securePassword
                DefaultDatabase = "dbatoolsci_missing]x$bracketSuffix"
                WarningAction   = "SilentlyContinue"
            }
            $result = New-DbaLogin @splatMissingDb
            $result | Should -BeNullOrEmpty
            $WarnVar | Should -BeLike "*The database 'dbatoolsci_missing]x$bracketSuffix' does not exist*"
        }
    }

    Context "When -Force cannot create the new login" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $keptName = "dbatoolsci_kept$(Get-Random)"
            $keptCallerName = "dbatoolsci_caller$(Get-Random)"
            $null = New-DbaLogin -SqlInstance $server1 -Login $keptName -SecurePassword $securePassword
            $keptSid = & $getSid $keptName
            $keptServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceMulti1 -NonPooledConnection

            $splatKept = @{
                SqlInstance     = $keptServer
                Login           = $keptName
                SecurePassword  = $securePassword
                DefaultDatabase = "dbatoolsci_missing$(Get-Random)"
                Force           = $true
                WarningAction   = "SilentlyContinue"
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = $keptServer | Disconnect-DbaInstance
            foreach ($name in $keptName, $keptCallerName) {
                & $removeLogin $server1 $name
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Keeps the existing login" {
            $result = New-DbaLogin @splatKept
            $result | Should -BeNullOrEmpty
            $WarnVar | Should -BeLike "*does not exist*"
            $keptServer.ConnectionContext.ExecuteScalar("SELECT @@TRANCOUNT") | Should -Be 0
            & $getSid $keptName | Should -Be $keptSid
        }

        It "Keeps the existing login with -EnableException" {
            { New-DbaLogin @splatKept -EnableException } | Should -Throw
            $keptServer.ConnectionContext.ExecuteScalar("SELECT @@TRANCOUNT") | Should -Be 0
            & $getSid $keptName | Should -Be $keptSid
        }

        It "Keeps the transaction of the caller and the work in it" {
            $keptServer.ConnectionContext.BeginTransaction()
            $null = $keptServer.Query("CREATE LOGIN [$keptCallerName] WITH PASSWORD = 'Str0ng!Passw0rd', CHECK_POLICY = OFF")
            $null = New-DbaLogin @splatKept
            $tranCount = $keptServer.ConnectionContext.ExecuteScalar("SELECT @@TRANCOUNT")
            $keptServer.ConnectionContext.CommitTransaction()

            $tranCount | Should -Be 1
            & $getSid $keptName | Should -Be $keptSid
            & $getSid $keptCallerName | Should -Not -BeNullOrEmpty
        }

        It "Replaces the login when nothing fails" {
            $splatKept.DefaultDatabase = "tempdb"
            $splatKept.Disabled = $true
            $splatKept.DenyWindowsLogin = $true
            $splatKept.PasswordMustChange = $true
            $result = New-DbaLogin @splatKept
            $WarnVar | Should -BeNullOrEmpty
            $keptServer.ConnectionContext.ExecuteScalar("SELECT @@TRANCOUNT") | Should -Be 0
            $result.DefaultDatabase | Should -Be "tempdb"
            $result.IsDisabled | Should -BeTrue
            $result.DenyWindowsLogin | Should -BeTrue
            $result.MustChangePassword | Should -BeTrue
            $newSid = & $getSid $keptName
            $newSid | Should -Not -BeNullOrEmpty
            $newSid | Should -Not -Be $keptSid
        }
    }

    Context "When the credential does not exist" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $noCredentialSuffix = Get-Random
            $noCredentialLogin = "dbatoolsci_nocred$noCredentialSuffix"
            $noCredentialCertificate = "dbatoolsci_nocredcert$noCredentialSuffix"
            $null = New-DbaDbCertificate -SqlInstance $server1 -Name $noCredentialCertificate

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            & $removeLogin $server1 $noCredentialLogin
            $null = $server1.Query("DROP CERTIFICATE [$noCredentialCertificate]", "master")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Does not leave a login without the credential with -EnableException" {
            $splatNoCredential = @{
                SqlInstance      = $server1
                Login            = $noCredentialLogin
                MapToCertificate = $noCredentialCertificate
                MapToCredential  = "dbatoolsci_missing$noCredentialSuffix"
                EnableException  = $true
            }
            { New-DbaLogin @splatNoCredential } | Should -Throw
            & $getSid $noCredentialLogin | Should -BeNullOrEmpty
        }
    }

    Context "Copying several logins of which one has a credential" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $copySuffix = Get-Random
            $copyCredential = "dbatoolsci_copycred$copySuffix"
            # The one with the credential comes first.
            $copyLogins = "dbatoolsci_copy1_$copySuffix", "dbatoolsci_copy2_$copySuffix"
            foreach ($copyServer in $servers) {
                $null = $copyServer.Query("CREATE CREDENTIAL [$copyCredential] WITH IDENTITY = 'dbatoolsci'")
            }
            $null = New-DbaLogin -SqlInstance $server1 -Login $copyLogins[0] -SecurePassword $securePassword -MapToCredential $copyCredential
            $null = New-DbaLogin -SqlInstance $server1 -Login $copyLogins[1] -SecurePassword $securePassword

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            foreach ($copyServer in $servers) {
                foreach ($name in $copyLogins) {
                    & $removeLogin $copyServer $name
                }
                $null = $copyServer.Query("DROP CREDENTIAL [$copyCredential]")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Gives the credential only to the login that has it" {
            $sourceLogins = foreach ($name in $copyLogins) { Get-DbaLogin -SqlInstance $server1 -Login $name }
            $result = New-DbaLogin -SqlInstance $server2 -InputObject $sourceLogins
            $WarnVar | Should -BeNullOrEmpty
            $result.Name | Should -Be $copyLogins
            $result[0].EnumCredentials() | Should -Be $copyCredential
            $result[1].EnumCredentials() | Should -BeNullOrEmpty
        }
    }

    Context "On Azure SQL Database" {
        BeforeDiscovery {
            # Azure SQL Database takes no hashed password, so the command sends the password itself there. No CI
            # environment has one; a lab configuration supplies it through AzureSqlDbServer and everywhere else
            # the tests skip.
            $hasAzureSqlDb = -not [string]::IsNullOrWhiteSpace($TestConfig.AzureSqlDbServer)
        }

        BeforeAll {
            if ($TestConfig.AzureSqlDbServer) {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

                # Logins are created in master, which is never paused.
                $splatAzureMaster = @{
                    SqlInstance    = $TestConfig.AzureSqlDbServer
                    Database       = "master"
                    SqlCredential  = $TestConfig.AzureSqlDbCred
                    ConnectTimeout = 120
                }
                $azureMaster = Connect-DbaInstance @splatAzureMaster

                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

                $azureLogin = "dbatoolsci_o'login$(Get-Random)"
                $splatAzureLogin = @{
                    SqlInstance    = $azureMaster
                    Login          = $azureLogin
                    SecurePassword = ConvertTo-SecureString -String "Str0ng'Passw0rd" -AsPlainText -Force
                }
                $azureResult = New-DbaLogin @splatAzureLogin
                $azureWarning = $WarnVar
            }
        }

        AfterAll {
            if ($azureMaster) {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
                $azureMaster.Logins.Refresh()
                if ($azureMaster.Logins[$azureLogin]) {
                    $azureMaster.Logins[$azureLogin].Drop()
                }
                $null = $azureMaster | Disconnect-DbaInstance
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }
        }

        It "runs against Azure SQL Database" -Skip:(-not $hasAzureSqlDb) {
            $azureMaster.DatabaseEngineEdition | Should -Be "SqlDatabase"
        }

        It "creates and returns a login with an apostrophe in the name and the password" -Skip:(-not $hasAzureSqlDb) {
            $azureWarning | Should -BeNullOrEmpty
            @($azureResult).Count | Should -Be 1
            $azureResult.Name | Should -Be $azureLogin
            $azureResult.LoginType | Should -Be "SqlLogin"
            $azureResult.SqlInstance | Should -Be $azureMaster.DomainInstanceName
        }

        It "keeps an existing login when -Force comes with a hashed password only" -Skip:(-not $hasAzureSqlDb) {
            $keptLogin = "dbatoolsci_kept$(Get-Random)"
            $null = $azureMaster.Query("CREATE LOGIN [$keptLogin] WITH PASSWORD = 'Str0ng!Passw0rd'")
            $azureMaster.Logins.Refresh()
            try {
                $splatHashed = @{
                    SqlInstance    = $azureMaster
                    Login          = $keptLogin
                    HashedPassword = Get-PasswordHash $securePassword 16
                    Force          = $true
                    WarningAction  = "SilentlyContinue"
                }
                $result = New-DbaLogin @splatHashed

                $azureMaster.Query("SELECT name FROM sys.sql_logins WHERE name = '$keptLogin'").name | Should -Be $keptLogin
                $result | Should -BeNullOrEmpty
                $WarnVar | Should -BeLike "*does not accept a hashed password*"
            } finally {
                $null = $azureMaster.Query("IF EXISTS (SELECT 1 FROM sys.sql_logins WHERE name = '$keptLogin') DROP LOGIN [$keptLogin]")
            }
        }

        It "keeps an existing login when -Force cannot create the new one" -Skip:(-not $hasAzureSqlDb) {
            $failedLogin = "dbatoolsci_failed$(Get-Random)"
            $null = $azureMaster.Query("CREATE LOGIN [$failedLogin] WITH PASSWORD = 'Str0ng!Passw0rd'")
            $azureMaster.Logins.Refresh()
            try {
                $sidQuery = "SELECT CONVERT(varchar(200), sid, 1) AS sid FROM sys.sql_logins WHERE name = '$failedLogin'"
                $failedSid = $azureMaster.Query($sidQuery).sid
                $splatWeak = @{
                    SqlInstance    = $azureMaster
                    Login          = $failedLogin
                    SecurePassword = ConvertTo-SecureString -String "a" -AsPlainText -Force
                    Force          = $true
                    WarningAction  = "SilentlyContinue"
                }
                $result = New-DbaLogin @splatWeak

                $result | Should -BeNullOrEmpty
                $WarnVar | Should -BeLike "*Failed to add $failedLogin*"
                $failedSid | Should -Not -BeNullOrEmpty
                $azureMaster.Query($sidQuery).sid | Should -Be $failedSid
            } finally {
                $null = $azureMaster.Query("IF EXISTS (SELECT 1 FROM sys.sql_logins WHERE name = '$failedLogin') DROP LOGIN [$failedLogin]")
            }
        }

        It "sets the password as given" -Skip:(-not $hasAzureSqlDb) {
            # The login has no user in master. With the right password the server knows the login and refuses the
            # database (916), with a wrong one it refuses the login (18456).
            $connectErrors = foreach ($candidate in "Str0ng'Passw0rd", "Str0ng''Passw0rd") {
                $csb = New-Object Microsoft.Data.SqlClient.SqlConnectionStringBuilder
                $csb["Data Source"] = $TestConfig.AzureSqlDbServer
                $csb["Initial Catalog"] = "master"
                $csb["User ID"] = $azureLogin
                $csb["Password"] = $candidate
                $csb["Pooling"] = $false
                $csb["ConnectRetryCount"] = 0
                $connection = New-Object Microsoft.Data.SqlClient.SqlConnection $csb.ConnectionString
                try {
                    $connection.Open()
                    0
                } catch {
                    $PSItem.Exception.InnerException.Number
                } finally {
                    $connection.Dispose()
                }
            }
            $connectErrors | Should -Be 916, 18456
        }
    }
}