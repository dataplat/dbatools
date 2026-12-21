#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Copy-DbaDbMail",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "Source",
                "SourceSqlCredential",
                "Destination",
                "DestinationSqlCredential",
                "Credential",
                "Type",
                "Force",
                "ExcludePassword",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # TODO: Maybe remove "-EnableException:$false -WarningAction SilentlyContinue" when we can rely on the setting beeing 0 when entering the test
        $null = Set-DbaSpConfigure -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Name "Database Mail XPs" -Value 1 -EnableException:$false -WarningAction SilentlyContinue

        $accountName = "dbatoolsci_test_$(Get-Random)"
        $profileName = "dbatoolsci_test_$(Get-Random)"

        $splatAccount = @{
            SqlInstance    = $TestConfig.InstanceCopy1
            Name           = $accountName
            Description    = "Mail account for email alerts"
            EmailAddress   = "dbatoolssci@dbatools.io"
            DisplayName    = "dbatoolsci mail alerts"
            ReplyToAddress = "no-reply@dbatools.io"
            MailServer     = "smtp.dbatools.io"
        }
        $null = New-DbaDbMailAccount @splatAccount -Force

        $splatProfile = @{
            SqlInstance         = $TestConfig.InstanceCopy1
            Name                = $profileName
            Description         = "Mail profile for email alerts"
            MailAccountName     = $accountName
            MailAccountPriority = 1
        }
        $null = New-DbaDbMailProfile @splatProfile

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Query "EXEC msdb.dbo.sysmail_delete_account_sp @account_name = '$accountName';"
        Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Query "EXEC msdb.dbo.sysmail_delete_profile_sp @profile_name = '$profileName';"

        $null = Set-DbaSpConfigure -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Name "Database Mail XPs" -Value 0

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "When copying DbMail" {
        BeforeAll {
            $results = Copy-DbaDbMail -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2
        }

        It "Should have copied database mail items" {
            $results | Should -Not -BeNullOrEmpty
        }

        It "Should have copied Mail Configuration from source to destination" {
            $result = $results | Where-Object { $_.Type -eq "Mail Configuration" -and $_.Name -eq "Server Configuration" }
            $result.SourceServer | Should -Be $TestConfig.InstanceCopy1
            $result.DestinationServer | Should -Be $TestConfig.InstanceCopy2
            $result.Status | Should -Be "Successful"
        }

        It "Should have copied Mail Account from source to destination" {
            $result = $results | Where-Object Type -eq "Mail Account"
            $result.SourceServer | Should -Be $TestConfig.InstanceCopy1
            $result.DestinationServer | Should -Be $TestConfig.InstanceCopy2
            $result.Status | Should -Be "Successful"
        }

        It "Should have copied Mail Profile from source to destination" {
            $result = $results | Where-Object Type -eq "Mail Profile"
            $result.SourceServer | Should -Be $TestConfig.InstanceCopy1
            $result.DestinationServer | Should -Be $TestConfig.InstanceCopy2
            $result.Status | Should -Be "Successful"
        }

        It "Should have copied Mail Server from source to destination" {
            $result = $results | Where-Object Type -eq "Mail Server"
            $result.SourceServer | Should -Be $TestConfig.InstanceCopy1
            $result.DestinationServer | Should -Be $TestConfig.InstanceCopy2
            $result.Status | Should -Be "Successful"
        }
    }

    Context "When copying MailServers specifically" {
        BeforeAll {
            $results = Copy-DbaDbMail -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -Type MailServers
        }

        It "Should have returned results" {
            $results | Should -Not -BeNullOrEmpty
        }

        It "Should have not reported on Mail Configuration" {
            $result = $results | Where-Object Type -eq "Mail Configuration"
            $result | Should -BeNullOrEmpty
        }

        It "Should have not reported on Mail Account" {
            $result = $results | Where-Object Type -eq "Mail Account"
            $result | Should -BeNullOrEmpty
        }

        It "Should have not reported on Mail Profile" {
            $result = $results | Where-Object Type -eq "Mail Profile"
            $result | Should -BeNullOrEmpty
        }

        It "Should have skipped Mail Server" {
            $result = $results | Where-Object Type -eq "Mail Server"
            $result.SourceServer | Should -Be $TestConfig.InstanceCopy1
            $result.DestinationServer | Should -Be $TestConfig.InstanceCopy2
            $result.Status | Should -Be "Skipped"
        }
    }

    Context "When Database Mail XPs status is reported" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = Set-DbaSpConfigure -SqlInstance $TestConfig.InstanceCopy2 -Name "Database Mail XPs" -Value 0
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $results = Copy-DbaDbMail -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -Force
        }

        It "Should report Database Mail XPs status" {
            $result = $results | Where-Object Name -eq "Database Mail XPs"
            $result | Should -Not -BeNullOrEmpty
            $result.Type | Should -Be "Mail Configuration"
        }

        It "Should have enabled Database Mail XPs on destination" {
            $result = $results | Where-Object Name -eq "Database Mail XPs"
            $result.Status | Should -Be "Successful"
            $result.Notes | Should -Match "enabled"
        }

        It "Should verify Database Mail XPs is enabled on destination" {
            $destConfig = Get-DbaSpConfigure -SqlInstance $TestConfig.InstanceCopy2 -Name "Database Mail XPs"
            $destConfig.ConfiguredValue | Should -Be 1
        }
    }

    Context "When the pipeline ends at the first mail item" {
        It "Closes the dedicated admin connection" {
            # The command opens a dedicated admin connection to the source for the passwords of the mail accounts. It was
            # closed in the end block only, which Select-Object -First 1 skips, and SQL Server allows only one per instance.
            $firstMailItem = Copy-DbaDbMail -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 | Select-Object -First 1
            $firstMailItem | Should -Not -BeNullOrEmpty

            $dacSessionQuery = "SELECT COUNT(*) AS DacSessions FROM sys.dm_exec_sessions AS s INNER JOIN sys.endpoints AS e ON e.endpoint_id = s.endpoint_id WHERE e.is_admin_endpoint = 1"
            # The session can take a moment to end on the server after the client closed the connection.
            $dacWatch = [System.Diagnostics.Stopwatch]::StartNew()
            do {
                $dacSessions = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1 -Query $dacSessionQuery).DacSessions
                if ($dacSessions -gt 0) {
                    Start-Sleep -Milliseconds 200
                }
            } while ($dacSessions -gt 0 -and $dacWatch.Elapsed.TotalSeconds -lt 5)
            $dacSessions | Should -Be 0
        }
    }

    Context "When the configuration values fail on the destination" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # sysmail_configure_sp updates this table, so the trigger makes the copy of the configuration values fail.
            $failTriggerQuery = @"
CREATE TRIGGER dbo.dbatoolsci_mailconfig_fail ON dbo.sysmail_configuration AFTER UPDATE AS
RAISERROR (N'dbatoolsci: the configuration cannot be changed', 16, 1);
"@
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Database msdb -Query $failTriggerQuery

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $resultsConfigFailed = Copy-DbaDbMail -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -Force
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Database msdb -Query "DROP TRIGGER dbo.dbatoolsci_mailconfig_fail"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Should report the configuration values as failed" {
            $result = $resultsConfigFailed | Where-Object Name -eq "Server Configuration"
            $result.Status | Should -Be "Failed"
        }

        It "Should still copy the account, the profile and the mail server" {
            ($resultsConfigFailed | Where-Object Type -eq "Mail Account").Status | Should -Be "Successful"
            ($resultsConfigFailed | Where-Object Type -eq "Mail Profile").Status | Should -Be "Successful"
            ($resultsConfigFailed | Where-Object Type -eq "Mail Server").Status | Should -Be "Successful"
        }

        It "Should still report Database Mail XPs" {
            $resultsConfigFailed | Where-Object Name -eq "Database Mail XPs" | Should -Not -BeNullOrEmpty
        }
    }

    Context "When the session has variables named like the mail objects" {
        BeforeAll {
            # A command in a module sees the global variables of the session.
            $global:accounts = "dbatoolsci_unrelated"
            $global:profiles = "dbatoolsci_unrelated"
            $global:mailServers = "dbatoolsci_unrelated"

            $resultsWithGlobals = Copy-DbaDbMail -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -Force
        }

        AfterAll {
            Remove-Variable -Name accounts, profiles, mailServers -Scope Global -ErrorAction SilentlyContinue
        }

        It "Should copy every mail object" {
            ($resultsWithGlobals | Where-Object Name -eq "Server Configuration").Status | Should -Be "Successful"
            ($resultsWithGlobals | Where-Object Type -eq "Mail Account").Status | Should -Be "Successful"
            ($resultsWithGlobals | Where-Object Type -eq "Mail Profile").Status | Should -Be "Successful"
            ($resultsWithGlobals | Where-Object Type -eq "Mail Server").Status | Should -Be "Successful"
        }
    }

    Context "When the password of a mail server has special characters" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $specialRandom = Get-Random
            $specialAccountName = "dbatoolsci_special_$(Get-Random)"
            $specialServerName = "$specialAccountName.dbatools.io"
            $specialPassword = "Pa`$`$w0rd'`$&-$specialRandom"
            $splatSpecialAccount = @{
                SqlInstance  = $TestConfig.InstanceCopy1
                Query        = "EXEC msdb.dbo.sysmail_add_account_sp @account_name = @accountName, @email_address = N'dbatoolssci@dbatools.io', @mailserver_name = @serverName, @username = N'dbatoolsci_smtpuser', @password = @password"
                SqlParameter = @{ accountName = $specialAccountName; serverName = $specialServerName; password = $specialPassword }
            }
            $null = Invoke-DbaQuery @splatSpecialAccount

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatSpecialCopy = @{
                Source      = $TestConfig.InstanceCopy1
                Destination = $TestConfig.InstanceCopy2
                Type        = "Accounts", "MailServers"
            }
            $specialResult = Copy-DbaDbMail @splatSpecialCopy
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $dropSpecialAccount = "IF EXISTS (SELECT 1 FROM msdb.dbo.sysmail_account WHERE name = N'$specialAccountName') EXEC msdb.dbo.sysmail_delete_account_sp @account_name = N'$specialAccountName'"
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Query $dropSpecialAccount

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Copies the password as it is" {
            ($specialResult | Where-Object Name -eq $specialServerName).Status | Should -Be "Successful"

            $credentialQuery = "SELECT c.name FROM msdb.dbo.sysmail_server AS s INNER JOIN sys.credentials AS c ON c.credential_id = s.credential_id WHERE s.servername = N'$specialServerName'"
            $specialCredential = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Query $credentialQuery).name
            $specialCredential | Should -Not -BeNullOrEmpty

            $exportedCredentials = (Export-DbaCredential -SqlInstance $TestConfig.InstanceCopy2 -Passthru) -split "`r?`n"
            $escapedPassword = $specialPassword.Replace("'", "''")
            $exportedCredentials | Where-Object { $PSItem -like "*$specialCredential*" } | Should -BeLikeExactly "*SECRET = N'$escapedPassword'*"
        }

        It "Does not write the password to the log" {
            $copyMessages = Get-DbatoolsLog | Where-Object FunctionName -like "Copy-DbaDbMail*"
            $copyMessages | Should -Not -BeNullOrEmpty
            $copyMessages | Where-Object { "$($PSItem.Message)" -like "*$specialRandom*" } | Should -BeNullOrEmpty
        }
    }

    Context "When the dedicated admin connection cannot be opened" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # SQL Server allows only one dedicated admin connection per instance, so the command cannot open its own while
            # the test holds it. A blocked DAC port or remote admin connections switched off fail on the same line.
            $heldDac = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCopy1 -DedicatedAdminConnection
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = $heldDac | Disconnect-DbaInstance
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Warns that the passwords need the dedicated admin connection" {
            $dacResult = Copy-DbaDbMail -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -WarningAction SilentlyContinue
            $dacResult | Should -BeNullOrEmpty
            # The warning variable also holds the warning of Connect-DbaInstance, which the command keeps off the console.
            @($WarnVar | Where-Object { "$PSItem" -like "*Could not open a dedicated admin connection (DAC) to $($TestConfig.InstanceCopy1), which is needed to decrypt the passwords.*Use -ExcludePassword to skip the passwords, or read them over a DAC on the host*commands.passworddecryption.dac -Value Local*" }) | Should -HaveCount 1
        }

        Context "With the configuration commands.passworddecryption.dac set to Local" {
            BeforeAll {
                $previousDacLocation = Get-DbatoolsConfigValue -FullName "commands.passworddecryption.dac"
                Set-DbatoolsConfig -FullName "commands.passworddecryption.dac" -Value "Local"
            }

            AfterAll {
                Set-DbatoolsConfig -FullName "commands.passworddecryption.dac" -Value $previousDacLocation
            }

            It "Opens no dedicated admin connection of its own" {
                # The command opens no DAC of its own, so it runs while the test holds the DAC. The configuration values need
                # no password, so nothing has to be decrypted.
                $splatLocalDacCopy = @{
                    Source      = $TestConfig.InstanceCopy1
                    Destination = $TestConfig.InstanceCopy2
                    Type        = "ConfigurationValues"
                }
                $localDacResult = Copy-DbaDbMail @splatLocalDacCopy
                $localDacResult | Should -Not -BeNullOrEmpty
                $WarnVar | Should -BeNullOrEmpty
            }

            Context "When a mail server of the source has a password" {
                BeforeAll {
                    $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

                    # The same account on both instances, each with a mail server that logs in with its own password.
                    $authAccountName = "dbatoolsci_auth_$(Get-Random)"
                    $authUserName = "dbatoolsci_smtpuser_$(Get-Random)"
                    foreach ($authInstance in $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2) {
                        $createAuthAccount = @"
EXEC msdb.dbo.sysmail_add_account_sp @account_name = N'$authAccountName', @email_address = N'dbatoolssci@dbatools.io', @mailserver_name = N'smtp.dbatools.io', @username = N'$authUserName', @password = N'dbatools.IO-$(Get-Random)';
"@
                        $null = Invoke-DbaQuery -SqlInstance $authInstance -Query $createAuthAccount
                    }

                    $authStateQuery = @"
SELECT a.account_id, s.credential_id, c.modify_date
FROM msdb.dbo.sysmail_account AS a
INNER JOIN msdb.dbo.sysmail_server AS s ON s.account_id = a.account_id
INNER JOIN sys.credentials AS c ON c.credential_id = s.credential_id
WHERE a.name = N'$authAccountName'
"@
                    $authStateBefore = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Query $authStateQuery

                    $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
                }

                AfterAll {
                    $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

                    $dropAuthAccount = @"
IF EXISTS (SELECT 1 FROM msdb.dbo.sysmail_account WHERE name = N'$authAccountName') EXEC msdb.dbo.sysmail_delete_account_sp @account_name = N'$authAccountName';
"@
                    $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy1, $TestConfig.InstanceCopy2 -Query $dropAuthAccount

                    $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
                }

                It "Copies nothing when the passwords cannot be read, also with -Force" {
                    # Without the passwords, -Force replaced the account on the destination with one whose mail server had an
                    # empty password, and reported it as copied. A replaced account gets a new account_id.
                    $splatForcedCopy = @{
                        Source        = $TestConfig.InstanceCopy1
                        Destination   = $TestConfig.InstanceCopy2
                        Force         = $true
                        WarningAction = "SilentlyContinue"
                    }
                    $forcedResult = Copy-DbaDbMail @splatForcedCopy
                    $forcedResult | Should -BeNullOrEmpty
                    @($WarnVar | Where-Object { "$PSItem" -like "*Failed to decrypt the passwords of the mail servers on *, so no Database Mail object is copied.*Could not open the dedicated admin connection on * over tcp:*" }) | Should -HaveCount 1
                    $authStateBefore | Should -Not -BeNullOrEmpty
                    $authStateAfter = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Query $authStateQuery
                    $authStateAfter.account_id | Should -Be $authStateBefore.account_id
                    $authStateAfter.credential_id | Should -Be $authStateBefore.credential_id
                    $authStateAfter.modify_date | Should -Be $authStateBefore.modify_date
                }
            }
        }
    }
}