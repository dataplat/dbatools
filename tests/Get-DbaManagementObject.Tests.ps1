#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaManagementObject",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "ComputerName",
                "Credential",
                "VersionNumber",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}
<#
    Integration test should appear below and are custom to the command you are writing.
    Read https://github.com/dataplat/dbatools/blob/development/contributing.md#tests
    for more guidence.
#>
Describe $CommandName -Tag IntegrationTests {
    BeforeAll {
        # A connection loads the SNI module of SqlClient into the process on Windows.
        $null = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $sniModules = @((Get-Process -Id $PID).Modules | Where-Object ModuleName -like "*SNI*")
        $smoMajorVersion = [Microsoft.SqlServer.Management.Smo.Server].Assembly.GetName().Version.Major

        $results = Get-DbaManagementObject -ComputerName $env:COMPUTERNAME
        $versionResults = Get-DbaManagementObject -ComputerName $env:COMPUTERNAME -VersionNumber $smoMajorVersion
    }

    It "returns results" {
        $results | Should -Not -BeNullOrEmpty
    }

    It "Returns the version specified" {
        $versionResults | Should -Not -BeNullOrEmpty
        $versionResults | Where-Object { $PSItem.Version -notlike "$smoMajorVersion.*" } | Should -BeNullOrEmpty
        $versionResults.Path | Should -Contain ([Microsoft.SqlServer.Management.Smo.Server].Assembly.Location)
    }

    It "returns nothing for a version that is not there" {
        Get-DbaManagementObject -ComputerName $env:COMPUTERNAME -VersionNumber 99 | Should -BeNullOrEmpty
    }

    It "returns the SNI modules of the process" {
        if (-not $sniModules) {
            Set-ItResult -Skipped -Because "no SNI module is loaded in this process"
        }
        @($results | Where-Object Path -in $sniModules.FileName).Count | Should -Be $sniModules.Count
    }

    It "answers for an address of this computer like for its name" {
        $addressResults = Get-DbaManagementObject -ComputerName "127.0.0.1"
        $WarnVar | Should -BeNullOrEmpty
        @($addressResults).Count | Should -Be @($results).Count
    }

    It "writes load templates that pass each path as one argument" {
        # Without quotes a path with a space, as under C:\Program Files, was split into several arguments. In double
        # quotes a dollar sign of the path would be read as a variable.
        $pathTemplates = @($results | Where-Object LoadTemplate -like "Add-Type -Path *")
        $pathTemplates | Should -Not -BeNullOrEmpty
        foreach ($pathTemplate in $pathTemplates) {
            $parseErrors = $null
            $templateAst = [System.Management.Automation.Language.Parser]::ParseInput($pathTemplate.LoadTemplate, [ref]$null, [ref]$parseErrors)
            $parseErrors | Should -BeNullOrEmpty
            $commandAst = $templateAst.Find({ param ($ast) $ast -is [System.Management.Automation.Language.CommandAst] }, $true)
            $pathArgument = $commandAst.CommandElements[2]
            $pathArgument | Should -BeOfType [System.Management.Automation.Language.StringConstantExpressionAst]
            "$($pathArgument.StringConstantType)" | Should -Be "SingleQuoted"
            # The template of an SNI module loads SqlClient, so only the other templates name the path of their row.
            if ($pathTemplate.LoadTemplate -notlike "*-ReferencedAssemblies*") {
                $pathArgument.Value | Should -Be $pathTemplate.Path
            }
        }
    }

    It "writes the one SqlClient assembly of an SNI module into its template" {
        if (-not $sniModules) {
            Set-ItResult -Skipped -Because "no SNI module is loaded in this process"
        }
        # The other assemblies of the SqlClient package lie in the same folder, and all of them went into one path.
        $sniTemplates = @($results | Where-Object LoadTemplate -like "*-ReferencedAssemblies*")
        $sniTemplates | Should -Not -BeNullOrEmpty
        foreach ($sniTemplate in $sniTemplates) {
            $sniTemplateAst = [System.Management.Automation.Language.Parser]::ParseInput($sniTemplate.LoadTemplate, [ref]$null, [ref]$null)
            $sniCommandAst = $sniTemplateAst.Find({ param ($ast) $ast -is [System.Management.Automation.Language.CommandAst] }, $true)
            $sniSqlClientPath = $sniCommandAst.CommandElements[2].Value
            Split-Path -Path $sniSqlClientPath -Leaf | Should -Be "Microsoft.Data.SqlClient.dll"
            Test-Path -LiteralPath $sniSqlClientPath -PathType Leaf | Should -BeTrue
            $sniCommandAst.CommandElements[4].Value | Should -Be $sniTemplate.Path
        }
    }

    Context "A path with a typographic apostrophe and an SNI module without SqlClient" -Skip:($PSVersionTable.Platform -eq "Unix") {
        BeforeAll {
            # Both need modules loaded from folders of the test, and a loaded module keeps its file locked as long as the
            # process lives. So a child process of the same edition loads them, runs the command and ends, and the folders
            # can be removed afterwards.
            $probeRoot = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "ManagementObjectProbe-$(Get-Random)"
            # A typographic apostrophe, which PowerShell takes for a single quote as well.
            $quoteFolder = Join-Path -Path $probeRoot -ChildPath "a\b\O$([char]0x2019)Connor"
            # No folder above this one holds a SqlClient assembly.
            $sniFolder = Join-Path -Path $probeRoot -ChildPath "sni"
            $buildFolder = Join-Path -Path $probeRoot -ChildPath "build"
            $null = New-Item -Path $quoteFolder, $sniFolder, $buildFolder -ItemType Directory

            # An assembly whose name contains SqlClient, which the command reports with a load template. Windows PowerShell
            # builds it, because it names the assembly after its file, while PowerShell 7 gives it a random name. It is
            # built in a plain folder and copied, so the compiler never sees the apostrophe.
            $buildPath = Join-Path -Path $buildFolder -ChildPath "dbatoolsci.SqlClient.Probe.dll"
            $buildScript = {
                param (
                    $OutputPath
                )
                Add-Type -TypeDefinition "namespace DbatoolsCiProbe { public class SqlClientProbe { } }" -OutputAssembly $OutputPath -OutputType Library
            }
            $null = & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -Command $buildScript -args $buildPath

            $probeScript = {
                param (
                    $ModuleManifest,
                    $BuildPath,
                    $QuoteFolder,
                    $SniFolder
                )
                try {
                    $probeAssemblyPath = Join-Path -Path $QuoteFolder -ChildPath "dbatoolsci.SqlClient.Probe.dll"
                    Copy-Item -Path $BuildPath -Destination $probeAssemblyPath
                    Copy-Item -Path $buildPath -Destination $probeAssemblyPath
                    $null = [System.Reflection.Assembly]::LoadFrom($probeAssemblyPath)

                    # A native module whose name contains SNI: a copy of a small system library.
                    $probeSniPath = Join-Path -Path $SniFolder -ChildPath "dbatoolsciSNIprobe.dll"
                    Copy-Item -Path "$env:SystemRoot\System32\version.dll" -Destination $probeSniPath
                    $loaderDefinition = @"
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
public static extern System.IntPtr LoadLibrary(string lpFileName);
"@
                    Add-Type -Name ProbeLoader -Namespace DbatoolsCiProbe -MemberDefinition $loaderDefinition
                    $null = [DbatoolsCiProbe.ProbeLoader]::LoadLibrary($probeSniPath)

                    Import-Module $ModuleManifest
                    $probeObjects = Get-DbaManagementObject -ComputerName $env:COMPUTERNAME -WarningVariable probeWarnings -WarningAction SilentlyContinue
                    $probeObjects | Where-Object Path -like "*dbatoolsci*probe*"
                    foreach ($probeWarning in $probeWarnings) {
                        [PSCustomObject]@{
                            Warning = "$probeWarning"
                        }
                    }
                } catch {
                    [PSCustomObject]@{
                        Warning = "The probe failed: $($PSItem.Exception.Message)"
                    }
                }
            }
            $moduleManifest = Join-Path -Path (Get-Module -Name dbatools | Where-Object ModuleType -eq "Script").ModuleBase -ChildPath "dbatools.psd1"
            $probeOutput = & (Get-Process -Id $PID).Path -NoProfile -Command $probeScript -args $moduleManifest, $buildPath, $quoteFolder, $sniFolder
            $probeRows = @($probeOutput | Where-Object Path)
            $probeWarningTexts = @($probeOutput | Where-Object Warning | ForEach-Object Warning)
        }

        AfterAll {
            Remove-Item -Path $probeRoot -Recurse -Force -ErrorAction SilentlyContinue
        }

        It "passes the path with the typographic apostrophe as one argument" {
            $probeWarningTexts | Should -BeNullOrEmpty
            $quoteRow = @($probeRows | Where-Object { (Split-Path -Path $PSItem.Path -Leaf) -eq "dbatoolsci.SqlClient.Probe.dll" })
            $quoteRow | Should -HaveCount 1
            $quoteRow[0].Path | Should -BeLike "*O$([char]0x2019)Connor*"
            $quoteParseErrors = $null
            $quoteAst = [System.Management.Automation.Language.Parser]::ParseInput($quoteRow[0].LoadTemplate, [ref]$null, [ref]$quoteParseErrors)
            $quoteParseErrors | Should -BeNullOrEmpty
            $quoteCommand = $quoteAst.Find({ param ($ast) $ast -is [System.Management.Automation.Language.CommandAst] }, $true)
            $quoteCommand.CommandElements | Should -HaveCount 3
            $quoteCommand.CommandElements[2].Value | Should -Be $quoteRow[0].Path
        }

        It "reports the SNI module without SqlClient above it, with an empty load template" {
            $probeWarningTexts | Should -BeNullOrEmpty
            $sniRow = @($probeRows | Where-Object { (Split-Path -Path $PSItem.Path -Leaf) -eq "dbatoolsciSNIprobe.dll" })
            $sniRow | Should -HaveCount 1
            $sniRow[0].LoadTemplate | Should -BeNullOrEmpty
        }
    }
}