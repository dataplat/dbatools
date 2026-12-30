#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName = "dbatools",
    $CommandName = "Export-DbaDacPackage",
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
                "AllUserDatabases",
                "Path",
                "FilePath",
                "DacOption",
                "ExtendedParameters",
                "ExtendedProperties",
                "Type",
                "Table",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag UnitTests {
    InModuleScope dbatools {
        Context "Table validation" {
            BeforeEach {
                Mock Test-ExportDirectory { }
                Mock Test-FunctionInterrupt { $false }
                Mock Connect-DbaInstance {
                    throw "Connect-DbaInstance should not be called for invalid table filters"
                }
                Mock Stop-Function {
                    throw $Message
                }
            }

            It "rejects invalid table names before connecting" {
                {
                    Export-DbaDacPackage -SqlInstance "sql1" -Database "db1" -Table "a.b.c.d" -Path "C:\temp"
                } | Should -Throw "*not a valid one-, two-, or three-part name*"

                Should -Invoke Connect-DbaInstance -Times 0 -Exactly
            }
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Install SqlPackage if needed.
        $null = Install-DbaSqlPackage

        # For all the backups that we want to clean up after the test, we create a directory that we can delete at the end.
        # Other files can be written there as well, maybe we change the name of that variable later. But for now we focus on backups.
        $testFolder = "$($TestConfig.Temp)\$CommandName-$(Get-Random)"

        $random = Get-Random
        $dbname = "dbatoolsci_exportdacpac_$random"
        $dbName2 = "dbatoolsci:2_$random"
        $dbName2Escaped = "dbatoolsci`$2_$random"
        $createTableSql = "CREATE TABLE dbo.example (id int, PRIMARY KEY (id))"
        $createDataSql = "INSERT dbo.example SELECT top 100 object_id FROM sys.objects"

        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbname
        Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Query $createTableSql
        Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Query $createDataSql

        $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $dbName2
        Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $dbname2 -Query $createTableSql
        Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $dbname2 -Query $createDataSql

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        # Cleanup all created object.
        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbname, $dbName2

        # Remove the backup directory.
        Remove-Item -Path $testFolder -Recurse -ErrorAction SilentlyContinue

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    # See https://github.com/dataplat/dbatools/issues/7038
    Context "Ensure the database name is part of the generated filename" {
        It "Database name is included in the output filename" {
            $result = Export-DbaDacPackage -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Path $testFolder
            $result.Path | Should -BeLike "*$($dbName)*"
        }

        It "Database names with invalid filesystem chars are successfully exported" {
            $result = Export-DbaDacPackage -SqlInstance $TestConfig.InstanceSingle -Database $dbName2 -Path $testFolder
            $result.Path | Should -BeLike "*$($dbName2Escaped)*"
        }
    }

    Context "Extract dacpac" {
        BeforeEach {
            $currentTestFolder = "$testFolder\dacpac-$(Get-Random)"
            New-Item $currentTestFolder -ItemType Directory -Force
            Push-Location $currentTestFolder
        }

        AfterEach {
            Pop-Location
            Remove-Item $currentTestFolder -Force -Recurse -ErrorAction SilentlyContinue
        }

        BeforeAll {
            $tableExists = Get-DbaDbTable -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Table example
        }

        It "exports a dacpac" {
            # Sometimes appveyor bombs
            $results = Export-DbaDacPackage -SqlInstance $TestConfig.InstanceSingle -Database $dbname
            $results.Path | Should -Not -BeNullOrEmpty
            Test-Path $results.Path | Should -BeTrue
            if (($results).Path) {
                Remove-Item -Path ($results).Path -ErrorAction SilentlyContinue
            }
        }

        It "exports to the correct directory" {
            $relativePath = ".\"
            $expectedPath = (Resolve-Path $relativePath).Path
            $expectedPath = $expectedPath -replace '^(.*::)?(.*)$', '$2'  # remove prefix like 'Microsoft.PowerShell.Core\FileSystem::'
            $results = Export-DbaDacPackage -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Path $relativePath
            $results.Path | Split-Path | Should -Be $expectedPath
            Test-Path $results.Path | Should -BeTrue
        }

        It "exports dacpac with a table list" {
            $relativePath = ".\extract.dacpac"
            $expectedPath = Join-Path (Get-Item .) "extract.dacpac"
            $splatExportTable = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbname
                FilePath    = $relativePath
                Table       = "example"
            }
            $results = Export-DbaDacPackage @splatExportTable
            $results.Path | Should -Be $expectedPath
            Test-Path $results.Path | Should -BeTrue
            if (($results).Path) {
                Remove-Item -Path ($results).Path -ErrorAction SilentlyContinue
            }
        }

        It "uses EXE to extract dacpac" {
            $exportProperties = "/p:ExtractAllTableData=True"
            $splatExportExtended = @{
                SqlInstance        = $TestConfig.InstanceSingle
                Database           = $dbname
                ExtendedProperties = $exportProperties
            }
            $results = Export-DbaDacPackage @splatExportExtended
            $results.Path | Should -Not -BeNullOrEmpty
            Test-Path $results.Path | Should -BeTrue
            if (($results).Path) {
                Remove-Item -Path ($results).Path -ErrorAction SilentlyContinue
            }
        }
    }

    Context "Extract bacpac" {
        BeforeEach {
            $currentTestFolder = "$testFolder\bacpac-$(Get-Random)"
            New-Item $currentTestFolder -ItemType Directory -Force
            Push-Location $currentTestFolder
        }

        AfterEach {
            Pop-Location
            Remove-Item $currentTestFolder -Force -Recurse -ErrorAction SilentlyContinue
        }

        BeforeAll {
            $tableExists = Get-DbaDbTable -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Table example
        }

        It "exports a bacpac" {
            # Sometimes appveyor bombs
            $results = Export-DbaDacPackage -SqlInstance $TestConfig.InstanceSingle -Database $dbname -Type Bacpac
            $results.Path | Should -Not -BeNullOrEmpty
            Test-Path $results.Path | Should -BeTrue
            if (($results).Path) {
                Remove-Item -Path ($results).Path -ErrorAction SilentlyContinue
            }
        }

        It "exports bacpac with a table list" {
            $relativePath = ".\extract.bacpac"
            $expectedPath = Join-Path (Get-Item .) "extract.bacpac"
            $splatExportBacpac = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbname
                FilePath    = $relativePath
                Table       = "example"
                Type        = "Bacpac"
            }
            $results = Export-DbaDacPackage @splatExportBacpac
            $results.Path | Should -Be $expectedPath
            Test-Path $results.Path | Should -BeTrue
            if (($results).Path) {
                Remove-Item -Path ($results).Path -ErrorAction SilentlyContinue
            }
        }

        It "uses EXE to extract bacpac" {
            $exportProperties = "/p:TargetEngineVersion=Default"
            $splatExportBacpacExt = @{
                SqlInstance        = $TestConfig.InstanceSingle
                Database           = $dbname
                ExtendedProperties = $exportProperties
                Type               = "Bacpac"
            }
            $results = Export-DbaDacPackage @splatExportBacpacExt
            $results.Path | Should -Not -BeNullOrEmpty
            Test-Path $results.Path | Should -BeTrue
            if (($results).Path) {
                Remove-Item -Path ($results).Path -ErrorAction SilentlyContinue
            }
        }
    }

    Context "When only ExcludeDatabase is given" {
        It "Warns without eating an iteration of the caller's loop" {
            # The database selection check used to run Stop-Function -Continue in the process block, where no
            # loop encloses it - the continue escaped the command and consumed an iteration of this very loop,
            # so the counter stayed at zero (#10638). The check fires before any connection is made.
            $loopCount = 0
            foreach ($i in 1..3) {
                $null = Export-DbaDacPackage -SqlInstance $TestConfig.InstanceSingle -ExcludeDatabase dbatoolsci_none -WarningAction SilentlyContinue
                $loopCount++
            }
            $loopCount | Should -Be 3
            ($WarnVar -join " ") | Should -BeLike "*Either -Database or -AllUserDatabases should be specified*"
        }
    }

    Context "Database name with characters that have a meaning in a connection string" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $oddDbName = "dbatoolsci_odd's;Connect Timeout=x`"_$(Get-Random)"
            $null = New-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Name $oddDbName
            $null = Invoke-DbaQuery -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName -Query $createTableSql

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "exports a dacpac" {
            $results = Export-DbaDacPackage -SqlInstance $TestConfig.InstanceSingle -Database $oddDbName -Path $testFolder
            $WarnVar | Should -BeNullOrEmpty
            $results.Database | Should -Be $oddDbName
            Test-Path -LiteralPath $results.Path | Should -BeTrue
        }

        It "uses EXE to extract dacpac" {
            $splatOddExtended = @{
                SqlInstance        = $TestConfig.InstanceSingle
                Database           = $oddDbName
                Path               = $testFolder
                ExtendedProperties = "/p:ExtractAllTableData=True"
            }
            $results = Export-DbaDacPackage @splatOddExtended
            $WarnVar | Should -BeNullOrEmpty
            $results.Database | Should -Be $oddDbName
            Test-Path -LiteralPath $results.Path | Should -BeTrue
        }
    }

    Context "Password of a SQL login" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $loginName = "dbatoolsci_dacpac_$(Get-Random)"
            $plainPassword = "aA1!$(New-Guid)"
            $securePassword = ConvertTo-SecureString -String $plainPassword -AsPlainText -Force
            $sqlCredential = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList $loginName, $securePassword
            $null = New-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $loginName -SecurePassword $securePassword

            # This replacement for SqlPackage returns its command line and the content of the response file
            $null = New-Item -Path $testFolder -ItemType Directory -Force
            $fakeSqlPackage = "$testFolder\fakesqlpackage.cmd"
            $fakeContent = "@echo off", "echo commandline: %*", "set file=%~3", "type `"%file:~1%`" 2>nul", "exit /b 0"
            Set-Content -Path $fakeSqlPackage -Value $fakeContent -Encoding Ascii

            # These replacements write down the name of the response file, one of them fails afterwards
            foreach ($exitCode in 0, 1) {
                $exitContent = "@echo off", "echo %~3> `"%~dp0responsefile$exitCode.txt`"", "exit /b $exitCode"
                Set-Content -Path "$testFolder\fakesqlpackage$exitCode.cmd" -Value $exitContent -Encoding Ascii
            }

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $null = Remove-DbaLogin -SqlInstance $TestConfig.InstanceSingle -Login $loginName -Force

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "is not on the command line of SqlPackage and not left in a file" {
            Mock -CommandName Get-DbaSqlPackagePath -ModuleName dbatools -MockWith { $fakeSqlPackage }
            $splatFakeExport = @{
                SqlInstance        = $TestConfig.InstanceSingle
                SqlCredential      = $sqlCredential
                Database           = $dbname
                Path               = $testFolder
                ExtendedProperties = "/p:ExtractAllTableData=True"
            }
            $results = Export-DbaDacPackage @splatFakeExport
            $WarnVar | Should -BeNullOrEmpty

            $commandLine, $responseContent = $results.Result -split "\r?\n", 2
            $commandLine | Should -BeLike "commandline: */p:ExtractAllTableData=True*"
            $commandLine | Should -Not -BeLike "*$plainPassword*"
            $responseContent | Should -BeLike "*$plainPassword*"

            $commandLine -match '"@([^"]+)"' | Should -BeTrue
            Test-Path -LiteralPath $Matches[1] | Should -BeFalse
        }

        It "is not left in a file with WhatIfPreference when the exit code of SqlPackage is <ExitCode>" -ForEach @(
            @{ ExitCode = 0; WarningCount = 0 }
            @{ ExitCode = 1; WarningCount = 1 }
        ) {
            $exitSqlPackage = "$testFolder\fakesqlpackage$ExitCode.cmd"
            Mock -CommandName Get-DbaSqlPackagePath -ModuleName dbatools -MockWith { $exitSqlPackage }
            $splatExitExport = @{
                SqlInstance        = $TestConfig.InstanceSingle
                SqlCredential      = $sqlCredential
                Database           = $dbname
                Path               = $testFolder
                ExtendedProperties = "/p:ExtractAllTableData=True"
                WarningAction      = "SilentlyContinue"
            }
            # The command has no -WhatIf, but a module sees the global preference
            $previousPreference = $global:WhatIfPreference
            try {
                $global:WhatIfPreference = $true
                $null = Export-DbaDacPackage @splatExitExport
            } finally {
                $global:WhatIfPreference = $previousPreference
            }
            @($WarnVar).Count | Should -Be $WarningCount

            $responseFileName = (Get-Content -Path "$testFolder\responsefile$ExitCode.txt").Trim().TrimStart("@")
            $responseFileName | Should -Not -BeNullOrEmpty
            Test-Path -LiteralPath $responseFileName | Should -BeFalse
        }
    }
}
