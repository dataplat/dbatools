#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaLogin",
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
                "IncludeFilter",
                "ExcludeLogin",
                "ExcludeFilter",
                "ExcludeSystemLogin",
                "Type",
                "HasAccess",
                "Locked",
                "Disabled",
                "MustChangePassword",
                "Detailed",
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

        $SkipLocalTest = $true # Change to $false to run the local-only tests on a local instance. This is being used because the 'locked' test makes assumptions the password policy configuration is enabled for the Windows OS.
        $random = Get-Random

        $password = ConvertTo-SecureString -String "password1A@" -AsPlainText -Force
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "testlogin1_$random" -Password $password
        $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "testlogin2_$random" -Password $password

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "testlogin1_$random", "testlogin2_$random" -Force

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "Does sql instance have a SA account" {
        It "Should report that one account named SA exists" {
            $results = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login sa
            $results.Count | Should -BeExactly 1
        }
    }

    Context "Check that SA account is enabled" {
        It "Should say the SA account is disabled FALSE" {
            $results = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login sa
            $results.IsDisabled | Should -Be $false
        }
    }

    Context "Check that SA account is SQL Login" {
        BeforeAll {
            $results = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login sa -Type SQL -Detailed
        }

        It "Should report that one SQL Login named SA exists" {
            $results.Count | Should -BeExactly 1
        }

        It "Should get LoginProperties via Detailed switch" {
            $results.BadPasswordCount | Should -Not -BeNullOrEmpty
            $results.PasswordHash | Should -Not -BeNullOrEmpty
        }
    }

    Context "Validate params" {

        It "Multiple logins" {
            $results = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "testlogin1_$random", "testlogin2_$random" -Type SQL
            $results.Count | Should -Be 2
            $results.Name | Should -Contain "testlogin1_$random"
            $results.Name | Should -Contain "testlogin2_$random"
        }

        It "ExcludeLogin" {
            $results = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -ExcludeLogin "testlogin2_$random" -Type SQL
            $results.Name | Should -Not -Contain "testlogin2_$random"
            $results.Name | Should -Contain "testlogin1_$random"

            $results = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -ExcludeLogin "testlogin1_$random", "testlogin2_$random" -Type SQL
            $results.Name | Should -Not -Contain "testlogin2_$random"
            $results.Name | Should -Not -Contain "testlogin1_$random"
        }

        It "IncludeFilter" {
            $results = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -IncludeFilter "*$random" -Type SQL
            $results.Count | Should -Be 2
            $results.Name | Should -Contain "testlogin1_$random"
            $results.Name | Should -Contain "testlogin2_$random"
        }

        It "ExcludeFilter" {
            $results = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -ExcludeFilter "*$random" -Type SQL
            $results.Name | Should -Not -Contain "testlogin1_$random"
            $results.Name | Should -Not -Contain "testlogin2_$random"
        }

        It "ExcludeSystemLogin" {
            $results = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -ExcludeSystemLogin -Type SQL
            $results.Name | Should -Not -Contain "sa"
        }

        It "HasAccess" {
            $results = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -HasAccess -Type SQL
            $results.Name | Should -Contain "testlogin1_$random"
            $results.Name | Should -Contain "testlogin2_$random"
        }

        It "Disabled" {
            $null = Set-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "testlogin1_$random" -Disable
            $result = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Disabled
            $result.Name | Should -Contain "testlogin1_$random"
            $null = Set-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "testlogin1_$random" -Enable
        }

        It "Detailed" {
            $results = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Detailed -Type SQL

            $results.Count | Should -BeGreaterOrEqual 2

            ($results[0].PSobject.Properties.Name -contains "BadPasswordCount") | Should -Be $true
            ($results[0].PSobject.Properties.Name -contains "BadPasswordTime") | Should -Be $true
            ($results[0].PSobject.Properties.Name -contains "DaysUntilExpiration") | Should -Be $true
            ($results[0].PSobject.Properties.Name -contains "HistoryLength") | Should -Be $true
            ($results[0].PSobject.Properties.Name -contains "IsMustChange") | Should -Be $true
            ($results[0].PSobject.Properties.Name -contains "LockoutTime") | Should -Be $true
            ($results[0].PSobject.Properties.Name -contains "PasswordHash") | Should -Be $true
            ($results[0].PSobject.Properties.Name -contains "PasswordLastSetTime") | Should -Be $true
        }

        It "Locked - Requires password policy enforcement" {
            # Skip this test if not running locally with proper password policy configured
            if ($SkipLocalTest) {
                Set-ItResult -Skipped -Because "Local test disabled - password policy configuration required"
                return
            }

            try {
                # Ensure password policy is enforced for the test login
                $policyResult = Set-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "testlogin1_$random" -PasswordPolicyEnforced -EnableException
                $policyResult.PasswordPolicyEnforced | Should -Be $true

                # simulate a lockout
                $invalidPassword = ConvertTo-SecureString -String "invalid" -AsPlainText -Force
                $invalidSqlCredential = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList "testlogin1_$random", $invalidPassword

                # exceed the lockout count
                for ($i = 0; $i -le 4; $i++) {
                    try {
                        Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -SqlCredential $invalidSqlCredential -ErrorAction SilentlyContinue
                    } catch {
                        Write-Debug "Invalid login attempt $i - expected for account lockout test"
                    }
                    Start-Sleep -Seconds 2
                }

                # Wait a moment for the lockout to register
                Start-Sleep -Seconds 5

                # Test that the account appears in locked accounts
                $lockedResults = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Locked

                # Validate we have results and they contain our test login
                if (-not $lockedResults) {
                    throw "No locked logins returned - account lockout may not be working in this environment"
                }

                # Ensure we have an array for proper Contains operation
                $lockedLoginNames = @($lockedResults | ForEach-Object { $_.Name })
                $lockedLoginNames | Should -Contain "testlogin1_$random"

                # Verify the specific login shows as locked
                $specificResult = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "testlogin1_$random" -Type SQL
                $specificResult.IsLocked | Should -Be $true

                # Unlock the account for cleanup
                $unlockResult = Set-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "testlogin1_$random" -Unlock -Force
                $unlockResult.IsLocked | Should -Be $false

                # Verify account no longer appears in locked list
                $lockedResultsAfterUnlock = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Locked
                if ($lockedResultsAfterUnlock) {
                    $unlockedLoginNames = @($lockedResultsAfterUnlock | ForEach-Object { $_.Name })
                    $unlockedLoginNames | Should -Not -Contain "testlogin1_$random"
                }

                # Final verification that the specific login is unlocked
                $finalResult = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "testlogin1_$random" -Type SQL
                $finalResult.IsLocked | Should -Be $false
            } catch {
                # Clean up in case of failure
                try {
                    Set-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "testlogin1_$random" -Unlock -Force -ErrorAction SilentlyContinue
                } catch {
                    Write-Warning "Failed to unlock test login during cleanup: $_"
                }
                throw
            }
        }

        It "MustChangePassword" {
            $changeResult = Set-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login "testlogin1_$random" -MustChange -Password $password -PasswordPolicyEnforced -PasswordExpirationEnabled
            $changeResult.MustChangePassword | Should -Be $true

            $result = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -MustChangePassword

            # Handle potential null results
            if ($result) {
                $resultNames = @($result | ForEach-Object { $_.Name })
                $resultNames | Should -Contain "testlogin1_$random"
            } else {
                throw "No logins requiring password change found when expected"
            }
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # Logins whose names differ only in case exist on a case sensitive instance only. No CI environment has such an
        # instance, so InstanceCaseSensitive comes from a lab configuration, as for the tests of Get-DbaDatabase, and these
        # tests skip themselves everywhere else. The value decides a Skip, so it has to exist at discovery time.
        $hasCaseSensitive = -not [string]::IsNullOrWhiteSpace($TestConfig.InstanceCaseSensitive)
    }

    Context "When a name is given in another case on an instance that is not case sensitive" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $ciLogin = "dbatoolsci_CaseLogin_$(Get-Random)"
            $splatCiPassword = @{
                String      = "dbatools.IO!$(Get-Random)"
                AsPlainText = $true
                Force       = $true
            }
            $splatCiLogin = @{
                SqlInstance    = $TestConfig.InstanceSingle
                Login          = $ciLogin
                SecurePassword = ConvertTo-SecureString @splatCiPassword
                Disabled       = $true
            }
            $null = New-DbaLogin @splatCiLogin

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $ciLogin

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Finds the login" {
            $results = Get-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $ciLogin.ToUpperInvariant()
            @($results).Count | Should -Be 1
            $results.Name | Should -BeExactly $ciLogin
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Excludes the login" {
            $splatExcludeOtherCase = @{
                SqlInstance  = $TestConfig.InstanceSingle
                ExcludeLogin = $ciLogin.ToUpperInvariant()
                Type         = "SQL"
            }
            $results = Get-DbaLogin @splatExcludeOtherCase
            $results.Name | Should -Not -Contain $ciLogin
            $results | Should -Not -BeNullOrEmpty
            $WarnVar | Should -BeNullOrEmpty
        }
    }

    Context "When the name of a login needs care in the query of Detailed" {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $detailRandom = Get-Random
            $apostropheLogin = "dbatoolsci_o'detail_$detailRandom"
            # An omega is in no code page of the Latin collations, so a literal without N turns it into a question mark.
            $unicodeLogin = "dbatoolsci_$([char]0x03A9)detail_$detailRandom"
            $splatDetailPassword = @{
                String      = "dbatools.IO!$(Get-Random)"
                AsPlainText = $true
                Force       = $true
            }
            $detailPassword = ConvertTo-SecureString @splatDetailPassword
            foreach ($detailLogin in $apostropheLogin, $unicodeLogin) {
                $splatDetailLogin = @{
                    SqlInstance    = $TestConfig.InstanceSingle
                    Login          = $detailLogin
                    SecurePassword = $detailPassword
                    Disabled       = $true
                }
                $null = New-DbaLogin @splatDetailLogin
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $apostropheLogin, $unicodeLogin

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Reads the properties of a login with an apostrophe in its name" {
            $splatApostropheDetail = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Login         = $apostropheLogin
                Detailed      = $true
                ErrorVariable = "detailError"
            }
            $result = Get-DbaLogin @splatApostropheDetail
            $result.Name | Should -BeExactly $apostropheLogin
            $result.PasswordHash | Should -BeLike "0x0*"
            $detailError | Should -BeNullOrEmpty
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Reads the properties of a login with a character outside the code page of the server in its name" {
            $splatUnicodeDetail = @{
                SqlInstance   = $TestConfig.InstanceSingle
                Login         = $unicodeLogin
                Detailed      = $true
                ErrorVariable = "detailError"
            }
            $result = Get-DbaLogin @splatUnicodeDetail
            $result.Name | Should -BeExactly $unicodeLogin
            $result.PasswordHash | Should -BeLike "0x0*"
            $detailError | Should -BeNullOrEmpty
            $WarnVar | Should -BeNullOrEmpty
        }
    }

    Context "When logins differ only in case on a case sensitive instance" -Skip:(-not $hasCaseSensitive) {
        BeforeAll {
            # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $csRandom = Get-Random
            $csInstance = $TestConfig.InstanceCaseSensitive
            $csUpperLogin = "dbatoolsci_CaseOps_$csRandom"
            $csLowerLogin = $csUpperLogin.ToLowerInvariant()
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

            # Only the login with the lower case name logs in, so only it has a last login time. The connection is not
            # pooled, so its session stays open until AfterAll closes it.
            $csLowerCredential = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList $csLowerLogin, $csPassword
            $splatLowerSession = @{
                SqlInstance         = $csInstance
                SqlCredential       = $csLowerCredential
                NonPooledConnection = $true
            }
            $csLowerServer = Connect-DbaInstance @splatLowerSession
            $null = $csLowerServer.Query("SELECT 1")

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A login with an open session cannot be dropped.
            if ($csLowerServer) {
                $null = $csLowerServer | Disconnect-DbaInstance
            }
            foreach ($csLogin in $csUpperLogin, $csLowerLogin) {
                $null = $csServer.Query("IF SUSER_ID(N'$csLogin') IS NOT NULL DROP LOGIN [$csLogin]")
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Runs on an instance that compares names with case" {
            # On any other instance the tests below would pass without proving anything.
            $csBehaviour.IsCaseSensitive | Should -Be 1
        }

        It "Returns only the login of the name given" {
            $results = Get-DbaLogin -SqlInstance $csInstance -Login $csUpperLogin
            @($results).Count | Should -Be 1
            $results.Name | Should -BeExactly $csUpperLogin
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Excludes only the login of the name given" {
            $splatExcludeCase = @{
                SqlInstance  = $csInstance
                ExcludeLogin = $csUpperLogin
                Type         = "SQL"
            }
            $names = (Get-DbaLogin @splatExcludeCase).Name
            $names -ccontains $csUpperLogin | Should -BeFalse
            $names -ccontains $csLowerLogin | Should -BeTrue
            $WarnVar | Should -BeNullOrEmpty
        }

        It "Gives each login only its own last login time" {
            # Without -Login, so that this test does not depend on how -Login compares the names.
            $results = Get-DbaLogin -SqlInstance $csInstance -Type SQL
            $upperResult = $results | Where-Object Name -ceq $csUpperLogin
            $lowerResult = $results | Where-Object Name -ceq $csLowerLogin
            $upperResult.LastLogin | Should -BeNullOrEmpty
            @($lowerResult.LastLogin).Count | Should -Be 1
            $lowerResult.LastLogin | Should -BeOfType [datetime]
            $WarnVar | Should -BeNullOrEmpty
        }
    }
}