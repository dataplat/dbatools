#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Copy-DbaLinkedServer",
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
                "LinkedServer",
                "ExcludeLinkedServer",
                "UpgradeSqlClient",
                "ExcludePassword",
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

        $server1 = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCopy1
        $server2 = Connect-DbaInstance -SqlInstance $TestConfig.InstanceCopy2

        $createSql = "EXEC master.dbo.sp_addlinkedserver @server = N'dbatoolsci_localhost', @srvproduct=N'SQL Server';
        EXEC master.dbo.sp_addlinkedsrvlogin @rmtsrvname=N'dbatoolsci_localhost',@useself=N'False',@locallogin=NULL,@rmtuser=N'testuser1',@rmtpassword='supfool'"

        $server1.Query($createSql)

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $dropSql = "IF EXISTS (SELECT 1 FROM sys.servers WHERE name = N'dbatoolsci_localhost') EXEC master.dbo.sp_dropserver @server=N'dbatoolsci_localhost', @droplogins='droplogins'"

        $server1.Query($dropSql)
        $server2.Query($dropSql)

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "When copying linked server with the same properties" {
        It "Copies successfully" {
            $splatCopy = @{
                Source        = $TestConfig.InstanceCopy1
                Destination   = $TestConfig.InstanceCopy2
                LinkedServer  = "dbatoolsci_localhost"
                WarningAction = "SilentlyContinue"
            }
            $result = Copy-DbaLinkedServer @splatCopy
            $result | Select-Object -ExpandProperty Name -Unique | Should -BeExactly "dbatoolsci_localhost"
            $result | Select-Object -ExpandProperty Status -Unique | Should -BeExactly "Successful"
        }

        It "Retains the same properties" {
            $splatGetLink = @{
                LinkedServer  = "dbatoolsci_localhost"
                WarningAction = "SilentlyContinue"
            }
            $LinkedServer1 = Get-DbaLinkedServer -SqlInstance $server1 @splatGetLink
            $LinkedServer2 = Get-DbaLinkedServer -SqlInstance $server2 @splatGetLink

            $LinkedServer1.Name | Should -BeExactly $LinkedServer2.Name
            $LinkedServer1.LinkedServer | Should -BeExactly $LinkedServer2.LinkedServer
        }

        It "Skips existing linked servers" {
            $splatCopySkip = @{
                Source        = $TestConfig.InstanceCopy1
                Destination   = $TestConfig.InstanceCopy2
                LinkedServer  = "dbatoolsci_localhost"
                WarningAction = "SilentlyContinue"
            }
            $results = Copy-DbaLinkedServer @splatCopySkip
            $results.Status | Should -BeExactly "Skipped"
        }
    }

    Context "When copying a SQL Server linked server whose network name differs from its name" {
        BeforeAll {
            # The copy runs sp_setnetname on the destination only for such a linked server
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $netNameSql = @"
EXEC master.dbo.sp_addlinkedserver @server = N'dbatoolsci_netname', @srvproduct = N'SQL Server';
EXEC master.dbo.sp_setnetname @server = N'dbatoolsci_netname', @netname = N'localhost';
"@
            $null = $server1.Query($netNameSql)

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")

            $splatCopyNetName = @{
                Source        = $TestConfig.InstanceCopy1
                Destination   = $TestConfig.InstanceCopy2
                LinkedServer  = "dbatoolsci_netname"
                WarningAction = "SilentlyContinue"
            }
            $netNameResults = Copy-DbaLinkedServer @splatCopyNetName
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $dropNetNameSql = @"
IF EXISTS (SELECT 1 FROM sys.servers WHERE name = N'dbatoolsci_netname')
    EXEC master.dbo.sp_dropserver @server = N'dbatoolsci_netname', @droplogins = 'droplogins';
"@
            $null = $server1.Query($dropNetNameSql)
            $null = $server2.Query($dropNetNameSql)

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Returns one successful result" {
            # Counts the output itself, $netNameResults.Status.Count would skip a $null written by the command
            @($netNameResults).Count | Should -Be 1
            $netNameResults.Status | Should -BeExactly "Successful"
        }

        It "Keeps the network name on the destination" {
            $server2.LinkedServers.Refresh()
            $server2.LinkedServers["dbatoolsci_netname"].DataSource | Should -BeExactly "localhost"
        }
    }

    Context "When the names of the linked server contain special characters" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $specialLink = "dbatoolsci_it's]link"
            $specialNetName = "net'name"
            $specialLinkSql = @"
EXEC master.dbo.sp_addlinkedserver @server = N'$($specialLink.Replace("'", "''"))', @srvproduct = N'SQL Server';
EXEC master.dbo.sp_setnetname @server = N'$($specialLink.Replace("'", "''"))', @netname = N'$($specialNetName.Replace("'", "''"))';
"@
            $null = $server1.Query($specialLinkSql)

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $dropSpecialLinkSql = @"
IF EXISTS (SELECT 1 FROM sys.servers WHERE name = N'$($specialLink.Replace("'", "''"))')
    EXEC master.dbo.sp_dropserver @server = N'$($specialLink.Replace("'", "''"))', @droplogins = 'droplogins';
"@
            $null = $server1.Query($dropSpecialLinkSql)
            $null = $server2.Query($dropSpecialLinkSql)

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Copies the linked server with its network name" {
            $specialResult = Copy-DbaLinkedServer -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -LinkedServer $specialLink
            $WarnVar | Should -BeNullOrEmpty
            $specialResult.Status | Should -Be "Successful"
            $server2.LinkedServers.Refresh()
            $server2.LinkedServers[$specialLink].DataSource | Should -BeExactly $specialNetName
        }
    }

    Context "When the pipeline ends at the first linked server" {
        It "Closes the dedicated admin connection" {
            # The command opens a dedicated admin connection to the source for the passwords. It was closed in the end
            # block only, which Select-Object -First 1 skips, and SQL Server allows only one per instance.
            $splatFirstLinkedServer = @{
                Source        = $TestConfig.InstanceCopy1
                Destination   = $TestConfig.InstanceCopy2
                LinkedServer  = "dbatoolsci_localhost"
                WarningAction = "SilentlyContinue"
            }
            $firstLinkedServer = Copy-DbaLinkedServer @splatFirstLinkedServer | Select-Object -First 1
            $firstLinkedServer.Name | Should -BeExactly "dbatoolsci_localhost"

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
            $dacResult = Copy-DbaLinkedServer -Source $TestConfig.InstanceCopy1 -Destination $TestConfig.InstanceCopy2 -WarningAction SilentlyContinue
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
                # The passwords are read over a dedicated admin connection on the host, which fails while the test holds the
                # DAC. The warning names that one, and the DAC that the command opens without the configuration is not tried.
                $splatLocalDacCopy = @{
                    Source        = $TestConfig.InstanceCopy1
                    Destination   = $TestConfig.InstanceCopy2
                    LinkedServer  = "dbatoolsci_nosuchlinkedserver"
                    WarningAction = "SilentlyContinue"
                }
                $localDacResult = Copy-DbaLinkedServer @splatLocalDacCopy
                $localDacResult | Should -BeNullOrEmpty
                @($WarnVar | Where-Object { "$PSItem" -like "*Could not open the dedicated admin connection on * over tcp:*" }) | Should -Not -BeNullOrEmpty
                @($WarnVar | Where-Object { "$PSItem" -like "*Could not open a dedicated admin connection (DAC) to*" }) | Should -BeNullOrEmpty
            }

            It "Leaves the linked server on the destination alone when the passwords cannot be read, also with -Force" {
                # Without the passwords, -Force replaced the linked server on the destination with one whose login had none.
                # A replaced linked server gets a new server_id.
                $serverIdQuery = @"
SELECT server_id FROM sys.servers WHERE name = N'dbatoolsci_localhost'
"@
                $serverIdBefore = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Query $serverIdQuery).server_id
                $splatForcedCopy = @{
                    Source        = $TestConfig.InstanceCopy1
                    Destination   = $TestConfig.InstanceCopy2
                    LinkedServer  = "dbatoolsci_localhost"
                    Force         = $true
                    WarningAction = "SilentlyContinue"
                }
                $forcedResult = Copy-DbaLinkedServer @splatForcedCopy
                $forcedResult | Should -BeNullOrEmpty
                @($WarnVar | Where-Object { "$PSItem" -like "*Failed to decrypt the linked server passwords on *, so no linked server is copied.*" }) | Should -HaveCount 1
                $serverIdBefore | Should -Not -BeNullOrEmpty
                (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceCopy2 -Query $serverIdQuery).server_id | Should -Be $serverIdBefore
            }
        }
    }
}