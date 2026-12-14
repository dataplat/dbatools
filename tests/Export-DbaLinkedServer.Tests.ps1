#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Export-DbaLinkedServer",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "SqlInstance",
                "LinkedServer",
                "SqlCredential",
                "Credential",
                "Path",
                "FilePath",
                "ExcludePassword",
                "Append",
                "Passthru",
                "InputObject",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }

    Context "Decryption behavior" -Skip:($IsLinux -or $IsMacOS) {
        BeforeAll {
            Mock Test-ExportDirectory { } -ModuleName dbatools
            Mock Test-FunctionInterrupt { $false } -ModuleName dbatools
            Mock Connect-DbaInstance {
                $mockLinkedServer = New-Object Microsoft.SqlServer.Management.Smo.LinkedServer
                $mockLinkedServer.Name = "linked1"
                $mockLinkedServer | Add-Member -MemberType ScriptMethod -Name Script -Value {
                    "EXEC sp_addlinkedserver @server=N'linked1'"
                } -Force

                $server = New-Object Microsoft.SqlServer.Management.Smo.Server "sql1"
                $server | Add-Member -MemberType NoteProperty -Name LinkedServers -Value @($mockLinkedServer) -Force
                $server
            } -ModuleName dbatools
            Mock Disconnect-DbaInstance { } -ModuleName dbatools
            Mock Get-ExportFilePath { "C:\temp\linkedservers.sql" } -ModuleName dbatools
            Mock Get-DecryptedObject {
                [PSCustomObject]@{
                    Name     = "linked1"
                    Identity = "remoteuser"
                    Password = "Password1!"
                }
            } -ModuleName dbatools
        }

        It "Should request terminating decryption errors when EnableException is specified" {
            $null = Export-DbaLinkedServer -SqlInstance "sql1" -Passthru -EnableException

            Should -Invoke -CommandName Get-DecryptedObject -Exactly 1 -Scope It -ModuleName dbatools -ParameterFilter {
                $EnableException
            }
        }
    }
}
<#
    Integration test should appear below and are custom to the command you are writing.
    Read https://github.com/dataplat/dbatools/blob/development/contributing.md#tests
    for more guidence.
#>

Describe $CommandName -Tag IntegrationTests {
    Context "When there is nothing to export" {
        It "Closes the dedicated admin connection" {
            # The command opens a dedicated admin connection for the passwords. The continue for nothing to export skipped
            # the disconnect at the end of the loop, and SQL Server allows only one dedicated admin connection per instance.
            $nothingResult = Export-DbaLinkedServer -SqlInstance $TestConfig.InstanceSingle -LinkedServer "dbatoolsci_nosuchlinkedserver_$(Get-Random)"
            $nothingResult | Should -BeNullOrEmpty
            $WarnVar | Should -BeNullOrEmpty

            $dacSessionQuery = "SELECT COUNT(*) AS DacSessions FROM sys.dm_exec_sessions AS s INNER JOIN sys.endpoints AS e ON e.endpoint_id = s.endpoint_id WHERE e.is_admin_endpoint = 1"
            # The session can take a moment to end on the server after the client closed the connection.
            $dacWatch = [System.Diagnostics.Stopwatch]::StartNew()
            do {
                $dacSessions = (Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $dacSessionQuery).DacSessions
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
            $heldDac = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -DedicatedAdminConnection
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $null = $heldDac | Disconnect-DbaInstance
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Warns that the passwords need the dedicated admin connection" {
            $dacResult = Export-DbaLinkedServer -SqlInstance $TestConfig.InstanceSingle -Passthru -WarningAction SilentlyContinue
            $dacResult | Should -BeNullOrEmpty
            # The warning variable also holds the warning of Connect-DbaInstance, which the command keeps off the console.
            @($WarnVar | Where-Object { "$PSItem" -like "*Could not open a dedicated admin connection (DAC) to $($TestConfig.InstanceSingle), which is needed to decrypt the passwords.*Use -ExcludePassword to skip the passwords, or read them over a DAC on the host*commands.passworddecryption.dac -Value Local*" }) | Should -HaveCount 1
        }
    }

    Context "With the configuration commands.passworddecryption.dac set to Local" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A linked server with a remote login and a password, so that the export has a password to decrypt.
            $localDacLinkedServer = "dbatoolsci_localdac_$(Get-Random)"
            $localDacPassword = "dbatools.IO-$(Get-Random)"
            $createLocalDacLinkedServer = @"
EXEC master.dbo.sp_addlinkedserver @server = N'$localDacLinkedServer', @srvproduct = N'SQL Server';
EXEC master.dbo.sp_addlinkedsrvlogin @rmtsrvname = N'$localDacLinkedServer', @useself = N'False', @locallogin = NULL, @rmtuser = N'dbatoolsci_remoteuser', @rmtpassword = N'$localDacPassword';
"@
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $createLocalDacLinkedServer

            $previousDacLocation = Get-DbatoolsConfigValue -FullName "commands.passworddecryption.dac"
            Set-DbatoolsConfig -FullName "commands.passworddecryption.dac" -Value "Local"

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            Set-DbatoolsConfig -FullName "commands.passworddecryption.dac" -Value $previousDacLocation
            $dropLocalDacLinkedServer = @"
EXEC master.dbo.sp_dropserver @server = N'$localDacLinkedServer', @droplogins = 'droplogins';
"@
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Query $dropLocalDacLinkedServer

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Exports the password, read over a dedicated admin connection on the host" {
            $splatLocalDacExport = @{
                SqlInstance  = $TestConfig.InstanceSingle
                LinkedServer = $localDacLinkedServer
                Passthru     = $true
            }
            $localDacResult = Export-DbaLinkedServer @splatLocalDacExport
            $WarnVar | Should -BeNullOrEmpty
            "$localDacResult" | Should -BeLike "*@rmtuser=N'dbatoolsci_remoteuser',@rmtpassword='$localDacPassword'*"
        }

        Context "While the dedicated admin connection is in use" {
            BeforeAll {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

                # An export with the password, written while the dedicated admin connection is still free.
                $heldDacExportFile = "$($TestConfig.Temp)\$CommandName-$(Get-Random).sql"
                $splatGoodExport = @{
                    SqlInstance  = $TestConfig.InstanceSingle
                    LinkedServer = $localDacLinkedServer
                    FilePath     = $heldDacExportFile
                }
                $null = Export-DbaLinkedServer @splatGoodExport
                $heldDacExportHash = (Get-FileHash -Path $heldDacExportFile).Hash

                $heldDac = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle -DedicatedAdminConnection
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            AfterAll {
                $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
                # The export holds a password, so it goes first, before a disconnect that can throw.
                Remove-Item -Path $heldDacExportFile -ErrorAction SilentlyContinue
                $null = $heldDac | Disconnect-DbaInstance
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }

            It "Opens no dedicated admin connection of its own" {
                # The passwords are read over a dedicated admin connection on the host, which fails while the test holds the
                # DAC. The warning names that one, and the DAC that the command opens without the configuration is not tried.
                $splatHeldDacExport = @{
                    SqlInstance   = $TestConfig.InstanceSingle
                    LinkedServer  = $localDacLinkedServer
                    Passthru      = $true
                    WarningAction = "SilentlyContinue"
                }
                $heldDacResult = Export-DbaLinkedServer @splatHeldDacExport
                $heldDacResult | Should -BeNullOrEmpty
                @($WarnVar | Where-Object { "$PSItem" -like "*Failed to decrypt the linked server passwords on *, so nothing is exported for it.*Could not open the dedicated admin connection on * over tcp:*" }) | Should -HaveCount 1
                @($WarnVar | Where-Object { "$PSItem" -like "*Could not open a dedicated admin connection (DAC) to*" }) | Should -BeNullOrEmpty
            }

            It "Leaves an existing export alone when the passwords cannot be read" {
                # Without the passwords, the export overwrote the file with a placeholder in place of the password.
                $splatHeldDacFile = @{
                    SqlInstance   = $TestConfig.InstanceSingle
                    LinkedServer  = $localDacLinkedServer
                    FilePath      = $heldDacExportFile
                    WarningAction = "SilentlyContinue"
                }
                $heldDacFileResult = Export-DbaLinkedServer @splatHeldDacFile
                $heldDacFileResult | Should -BeNullOrEmpty
                @($WarnVar | Where-Object { "$PSItem" -like "*Failed to decrypt the linked server passwords on *, so nothing is exported for it.*" }) | Should -HaveCount 1
                (Get-FileHash -Path $heldDacExportFile).Hash | Should -Be $heldDacExportHash
                Get-Content -Path $heldDacExportFile -Raw | Should -BeLike "*@rmtpassword='$localDacPassword'*"
            }

            It "Throws instead, with -EnableException, and still leaves the export alone" {
                $splatHeldDacThrow = @{
                    SqlInstance     = $TestConfig.InstanceSingle
                    LinkedServer    = $localDacLinkedServer
                    FilePath        = $heldDacExportFile
                    EnableException = $true
                }
                { Export-DbaLinkedServer @splatHeldDacThrow } | Should -Throw "*Could not open the dedicated admin connection on * over tcp:*"
                (Get-FileHash -Path $heldDacExportFile).Hash | Should -Be $heldDacExportHash
            }
        }
    }
}