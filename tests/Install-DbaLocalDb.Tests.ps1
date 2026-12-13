#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Install-DbaLocalDb",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "Version",
                "Path",
                "Force",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }

        It "accepts only the releases it can download" {
            { Install-DbaLocalDb -Version "2014" } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
        }

        It "rejects an empty path instead of downloading" {
            { Install-DbaLocalDb -Path "" } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
        }

        It "refuses -Path together with -Version" {
            $result = @(Install-DbaLocalDb -Path $env:TEMP -Version 2022)
            $result.Count | Should -Be 0
            $WarnVar | Should -Match "Use either -Path or -Version"
        }
    }

    Context "Packages given with -Path" {
        BeforeAll {
            $packageFolder = Join-Path $env:TEMP "dbatoolsci_localdbpackage_$(Get-Random)"
            $null = New-Item -Path $packageFolder -ItemType Directory
            $emptyFolder = Join-Path $packageFolder "empty"
            $null = New-Item -Path $emptyFolder -ItemType Directory
            # A file with the name of the LocalDB package but without a signature.
            $unsignedFolder = Join-Path $packageFolder "unsigned"
            $null = New-Item -Path $unsignedFolder -ItemType Directory
            Set-Content -LiteralPath (Join-Path $unsignedFolder "SqlLocalDB.msi") -Value "not a package"
        }

        AfterAll {
            $splatRemovePackages = @{
                LiteralPath = $packageFolder
                Recurse     = $true
                ErrorAction = "SilentlyContinue"
            }
            Remove-Item @splatRemovePackages
        }

        It "warns when -Path holds no LocalDB package" {
            $result = @(Install-DbaLocalDb -Path $emptyFolder)
            $result.Count | Should -Be 0
            $WarnVar | Should -Match "No SqlLocalDB.msi was found"
        }

        It "refuses a package without a valid Microsoft signature" {
            $result = @(Install-DbaLocalDb -Path $unsignedFolder)
            $result.Count | Should -Be 0
            $WarnVar | Should -Match "signature .* is not valid"
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    # Installing LocalDB changes the computer and needs elevation. Only install on the disposable
    # hosted Windows runner, which runs elevated and already has one LocalDB version.
    Context "Installing on the hosted runner" -Skip:($env:RUNNER_ENVIRONMENT -ne "github-hosted") {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            $versionsKey = "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server Local DB\Installed Versions"
            $releases = @{
                "2016" = @{ Major = 13; Uri = "https://go.microsoft.com/fwlink/?linkid=799012" }
                "2017" = @{ Major = 14; Uri = "https://go.microsoft.com/fwlink/?linkid=853017" }
                "2019" = @{ Major = 15; Uri = "https://go.microsoft.com/fwlink/?linkid=866658" }
                "2022" = @{ Major = 16; Uri = "https://go.microsoft.com/fwlink/?linkid=2215160" }
                "2025" = @{ Major = 17; Uri = "https://go.microsoft.com/fwlink/?linkid=2216019" }
            }
            $installedBefore = @(Get-ChildItem -LiteralPath $versionsKey |
                    Where-Object PSChildName -Match "^\d+\.\d+$" |
                    ForEach-Object { ([version]$PSItem.PSChildName).Major })
            $installedRelease = $releases.Keys | Where-Object { $releases[$PSItem].Major -in $installedBefore } | Select-Object -First 1
            if (-not $installedRelease) {
                throw "The runner has no LocalDB version that Install-DbaLocalDb knows. Installed: $($installedBefore -join ", ")."
            }
            $targetRelease = "2022", "2019" | Where-Object { $releases[$PSItem].Major -notin $installedBefore } | Select-Object -First 1
            if (-not $targetRelease) {
                throw "LocalDB 2022 and 2019 are both installed on the runner, so there is no version left to install."
            }
            $targetMajor = $releases[$targetRelease].Major
            $instanceName = "dbatoolsci_installed_$(Get-Random)"

            # Offline media for the version to install, fetched the way Microsoft documents it:
            # the Express installer downloads the LocalDB package alone.
            $mediaRoot = Join-Path $env:TEMP "dbatoolsci_localdbmedia_$(Get-Random)"
            $null = New-Item -Path $mediaRoot -ItemType Directory
            $bootstrapper = Join-Path $mediaRoot "SSEI-Expr.exe"
            $ProgressPreference = "SilentlyContinue"
            $splatFetchInstaller = @{
                Uri             = $releases[$targetRelease].Uri
                OutFile         = $bootstrapper
                UseBasicParsing = $true
            }
            Invoke-WebRequest @splatFetchInstaller
            # The setup runs elevated, so it only runs an installer that Microsoft signed.
            $bootstrapperSignature = Get-AuthenticodeSignature -LiteralPath $bootstrapper
            if ($bootstrapperSignature.Status -ne "Valid" -or $bootstrapperSignature.SignerCertificate.Subject -notmatch "(^|, )O=Microsoft Corporation(,|$)") {
                throw "The SQL Server $targetRelease Express installer is not signed by Microsoft Corporation."
            }
            $mediaFolder = Join-Path $mediaRoot "media"
            $splatFetchMedia = @{
                FilePath     = $bootstrapper
                ArgumentList = "/ACTION=Download", "`"/MEDIAPATH=$mediaFolder`"", "/MEDIATYPE=LocalDB", "/QUIET"
                Wait         = $true
            }
            Start-Process @splatFetchMedia
            $splatFindPackage = @{
                LiteralPath = $mediaFolder
                Filter      = "SqlLocalDB.msi"
                Recurse     = $true
            }
            $packagePath = Get-ChildItem @splatFindPackage | Select-Object -First 1 -ExpandProperty FullName
            if (-not $packagePath) {
                throw "Could not download the LocalDB media of SQL Server $targetRelease."
            }

            # A genuine Microsoft package of another product, which has to be refused.
            $splatFindCached = @{
                LiteralPath = Join-Path $env:ProgramData "Package Cache"
                Filter      = "*.msi"
                Recurse     = $true
                ErrorAction = "SilentlyContinue"
            }
            $otherPackagePath = Get-ChildItem @splatFindCached |
                Where-Object Name -NotMatch "LocalDB" |
                Where-Object {
                    $cachedSignature = Get-AuthenticodeSignature -LiteralPath $PSItem.FullName
                    $cachedSignature.Status -eq "Valid" -and $cachedSignature.SignerCertificate.Subject -match "(^|, )O=Microsoft Corporation(,|$)"
                } |
                Select-Object -First 1 -ExpandProperty FullName
            if (-not $otherPackagePath) {
                throw "The runner has no Microsoft-signed Windows Installer package of another product in its package cache."
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            try {
                $splatRemoveInstance = @{
                    Name            = $instanceName
                    Force           = $true
                    WarningAction   = "SilentlyContinue"
                    EnableException = $false
                }
                $null = Remove-DbaLocalDbInstance @splatRemoveInstance
                $splatRemoveMedia = @{
                    LiteralPath = $mediaRoot
                    Recurse     = $true
                    ErrorAction = "SilentlyContinue"
                }
                Remove-Item @splatRemoveMedia
            } finally {
                $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
            }
        }

        It "reports an installed version without running the installer" {
            $result = @(Install-DbaLocalDb -Version $installedRelease)
            $WarnVar | Should -BeNullOrEmpty
            $result.Count | Should -Be 1
            $result[0].Status | Should -Be "AlreadyInstalled"
            $result[0].Version.Major | Should -Be $releases[$installedRelease].Major
            @($result[0].InstalledVersions | Where-Object Major -eq $releases[$installedRelease].Major).Count | Should -Be 1
            $result[0].LogFile | Should -BeNullOrEmpty
        }

        It "refuses a Microsoft package of another product" {
            $result = @(Install-DbaLocalDb -Path $otherPackagePath)
            $result.Count | Should -Be 0
            $WarnVar | Should -Match "not a SQL Server Express LocalDB package"
        }

        It "installs nothing with WhatIf" {
            $result = @(Install-DbaLocalDb -Path $packagePath -WhatIf)
            $result.Count | Should -Be 0
            Test-Path -LiteralPath "$versionsKey\$targetMajor.0" | Should -BeFalse
        }

        It "installs a missing version from offline media, reports it on a repeated call and uses it in the same session" {
            $result = @(Install-DbaLocalDb -Path $packagePath)
            $WarnVar | Should -BeNullOrEmpty
            $result.Count | Should -Be 1
            $result[0].Status | Should -Be "Installed"
            $result[0].Version.Major | Should -Be $targetMajor
            $result[0].Source | Should -Be $packagePath
            # The package is copied into a folder of the elevated session, installed from there,
            # and the copy is removed afterwards. The original stays where it was.
            Test-Path -LiteralPath $packagePath | Should -BeTrue
            $splatFindStaging = @{
                Path        = Join-Path ([System.IO.Path]::GetTempPath()) "dbatools-localdb-*"
                Directory   = $true
                ErrorAction = "SilentlyContinue"
            }
            @(Get-ChildItem @splatFindStaging).Count | Should -Be 0
            @($result[0].InstalledVersions | Where-Object Major -eq $targetMajor).Count | Should -Be 1
            @($result[0].InstalledVersions | Where-Object Major -eq $releases[$installedRelease].Major).Count | Should -Be 1
            Test-Path -LiteralPath $result[0].LogFile | Should -BeTrue

            $repeated = @(Install-DbaLocalDb -Path $packagePath)
            $repeated.Count | Should -Be 1
            $repeated[0].Status | Should -Be "AlreadyInstalled"

            $instance = New-DbaLocalDbInstance -Name $instanceName -Version "$targetMajor.0"
            $WarnVar | Should -BeNullOrEmpty
            $instance.Version.Major | Should -Be $targetMajor
        }

        It "downloads the installer and runs it again with Force" {
            # This test sets up its own precondition, so it does not depend on the test above.
            if (-not (Test-Path -LiteralPath "$versionsKey\$targetMajor.0")) {
                $null = Install-DbaLocalDb -Path $packagePath -EnableException
            }
            $withoutForce = @(Install-DbaLocalDb -Version $targetRelease)
            $WarnVar | Should -BeNullOrEmpty
            $withoutForce.Count | Should -Be 1
            $withoutForce[0].Status | Should -Be "AlreadyInstalled"

            $result = @(Install-DbaLocalDb -Version $targetRelease -Force)
            $WarnVar | Should -BeNullOrEmpty
            $result.Count | Should -Be 1
            $result[0].Status | Should -Be "Installed"
            $result[0].Version.Major | Should -Be $targetMajor
            $result[0].Source | Should -Be $releases[$targetRelease].Uri
            Test-Path -LiteralPath $result[0].LogFile | Should -BeTrue
        }
    }
}
