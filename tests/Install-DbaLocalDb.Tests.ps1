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

    Context "Staging folder" -Skip:([System.Environment]::OSVersion.Platform -ne "Win32NT") {
        It "is private to SYSTEM, the administrators and the current user, and does not inherit from the temporary folder" {
            $module = Get-Module -Name dbatools | Where-Object ModuleType -eq "Script"
            $stagingPath = & $module { New-LocalDbStagingFolder }
            try {
                Test-Path -LiteralPath $stagingPath -PathType Container | Should -BeTrue
                @(Get-ChildItem -LiteralPath $stagingPath -Force).Count | Should -Be 0
                $security = Get-Acl -LiteralPath $stagingPath
                $security.AreAccessRulesProtected | Should -BeTrue
                $allowedSids = @(
                    "S-1-5-18",
                    "S-1-5-32-544",
                    [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
                )
                $ruleSids = @($security.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]) | ForEach-Object { $PSItem.IdentityReference.Value })
                $ruleSids | Where-Object { $PSItem -notin $allowedSids } | Should -BeNullOrEmpty
                $ruleSids | Should -Contain ([System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
            } finally {
                $splatRemoveStaging = @{
                    LiteralPath = $stagingPath
                    Recurse     = $true
                    Force       = $true
                    ErrorAction = "SilentlyContinue"
                }
                Remove-Item @splatRemoveStaging
            }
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
            $newestMajor = ($installedBefore | Measure-Object -Maximum).Maximum
            $newestRelease = $releases.Keys | Where-Object { $releases[$PSItem].Major -eq $newestMajor } | Select-Object -First 1
            if (-not $newestRelease) {
                throw "The newest LocalDB version on the runner is not one that Install-DbaLocalDb knows. Installed: $($installedBefore -join ", ")."
            }
            $targetRelease = "2022", "2019" | Where-Object { $releases[$PSItem].Major -notin $installedBefore -and $releases[$PSItem].Major -lt $newestMajor } | Select-Object -First 1
            if (-not $targetRelease) {
                throw "The runner has no older LocalDB version left to install below LocalDB $newestMajor. Installed: $($installedBefore -join ", ")."
            }
            $targetMajor = $releases[$targetRelease].Major
            $instanceName = "dbatoolsci_installed_$(Get-Random)"
            $newerInstanceName = "dbatoolsci_newer_$(Get-Random)"
            $newestRemoved = $false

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

            # Installing a newer LocalDB has to switch the session to the API of that version. To
            # test it, the newest version of the runner is uninstalled here, an older one is
            # installed and used, and the newest is downloaded again. The first command that
            # manages an instance loads the API and keeps its DLL open, so the workflow runs this
            # file in a process of its own, and nothing has loaded the newest API yet.
            $uninstallRoots = @(
                "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall",
                "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"
            )
            $newestProducts = @(Get-ChildItem -Path $uninstallRoots -ErrorAction SilentlyContinue |
                    Get-ItemProperty |
                    Where-Object { $PSItem.DisplayName -match "LocalDB" -and "$($PSItem.DisplayVersion)" -match "^$newestMajor\." -and $PSItem.PSChildName -match "^\{[0-9A-Fa-f-]+\}$" })
            if (-not $newestProducts) {
                throw "Could not find the Windows Installer product of LocalDB $newestMajor."
            }
            foreach ($newestProduct in $newestProducts) {
                $splatUninstall = @{
                    FilePath     = Join-Path $env:SystemRoot "System32\msiexec.exe"
                    ArgumentList = "/x", $newestProduct.PSChildName, "/qn", "/norestart"
                    Wait         = $true
                    PassThru     = $true
                }
                $uninstall = Start-Process @splatUninstall
                # 3010 asks for a restart, 1605 means the product is no longer installed.
                if ($uninstall.ExitCode -notin 0, 3010, 1605) {
                    throw "Could not uninstall LocalDB $newestMajor (exit code $($uninstall.ExitCode))."
                }
            }
            $newestRemoved = $true
            if (Test-Path -LiteralPath "$versionsKey\$newestMajor.0") {
                throw "LocalDB $newestMajor is still registered after it was uninstalled."
            }
            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true
            try {
                foreach ($createdName in $instanceName, $newerInstanceName) {
                    $splatRemoveInstance = @{
                        Name            = $createdName
                        Force           = $true
                        WarningAction   = "SilentlyContinue"
                        EnableException = $false
                    }
                    $null = Remove-DbaLocalDbInstance @splatRemoveInstance
                }
                # Leave the runner with the LocalDB version it had, also when a test failed.
                if ($newestRemoved -and -not (Test-Path -LiteralPath "$versionsKey\$newestMajor.0")) {
                    $splatRestoreNewest = @{
                        Version         = $newestRelease
                        WarningAction   = "SilentlyContinue"
                        EnableException = $false
                    }
                    $null = Install-DbaLocalDb @splatRestoreNewest
                }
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
            Test-Path -LiteralPath $result[0].LogFile | Should -BeTrue

            # An installed version is reported without running the installer.
            $repeated = @(Install-DbaLocalDb -Path $packagePath)
            $WarnVar | Should -BeNullOrEmpty
            $repeated.Count | Should -Be 1
            $repeated[0].Status | Should -Be "AlreadyInstalled"
            $repeated[0].Version.Major | Should -Be $targetMajor
            $repeated[0].LogFile | Should -BeNullOrEmpty

            $instance = New-DbaLocalDbInstance -Name $instanceName -Version "$targetMajor.0"
            $WarnVar | Should -BeNullOrEmpty
            $instance.Version.Major | Should -Be $targetMajor
        }

        It "downloads a newer version and switches the session to its API" {
            # This test sets up its own precondition: an older version is installed, an instance
            # of it exists, and its API is loaded in this session before the newer version is
            # installed. Only the test instance is read: the runner's automatic instance belongs to
            # the version uninstalled above, and LocalDB cannot read an instance of a missing version.
            if (-not (Test-Path -LiteralPath "$versionsKey\$targetMajor.0")) {
                $null = Install-DbaLocalDb -Path $packagePath -EnableException
            }
            if (-not (Get-DbaLocalDbInstance -Name $instanceName -EnableException)) {
                $splatOlderInstance = @{
                    Name            = $instanceName
                    Version         = "$targetMajor.0"
                    EnableException = $true
                }
                $null = New-DbaLocalDbInstance @splatOlderInstance
            }

            $result = @(Install-DbaLocalDb -Version $newestRelease)
            $WarnVar | Should -BeNullOrEmpty
            $result.Count | Should -Be 1
            $result[0].Status | Should -Be "Installed"
            $result[0].Version.Major | Should -Be $newestMajor
            $result[0].Source | Should -Be $releases[$newestRelease].Uri
            Test-Path -LiteralPath $result[0].LogFile | Should -BeTrue

            $instance = New-DbaLocalDbInstance -Name $newerInstanceName -Version "$newestMajor.0"
            $WarnVar | Should -BeNullOrEmpty
            $instance.Version.Major | Should -Be $newestMajor
            # The instances of both versions are listed through the newer API.
            $listed = @(Get-DbaLocalDbInstance -Name $instanceName, $newerInstanceName)
            @($listed | Where-Object { $PSItem.Version.Major -eq $targetMajor }).Count | Should -Be 1
            @($listed | Where-Object { $PSItem.Version.Major -eq $newestMajor }).Count | Should -Be 1
        }

        It "starts nothing when the instance is replaced by another version while waiting for confirmation" {
            # This test sets up its own precondition: both versions are installed. The command prompts
            # for real, and LocalDB replaces the instance while the prompt waits.
            if (-not (Test-Path -LiteralPath "$versionsKey\$targetMajor.0")) {
                $null = Install-DbaLocalDb -Path $packagePath -EnableException
            }
            if (-not (Test-Path -LiteralPath "$versionsKey\$newestMajor.0")) {
                $null = Install-DbaLocalDb -Version $newestRelease -EnableException
            }
            $newestLocalDb = Get-ChildItem "$env:ProgramFiles\Microsoft SQL Server\*\Tools\Binn\SqlLocalDB.exe" |
                Sort-Object -Property FullName -Descending |
                Select-Object -First 1 -ExpandProperty FullName
            $replacedName = "dbatoolsci_replaced_$(Get-Random)"
            $splatReplacedInstance = @{
                Name            = $replacedName
                Version         = "$targetMajor.0"
                EnableException = $true
            }
            $null = New-DbaLocalDbInstance @splatReplacedInstance
            try {
                $module = Get-Module dbatools | Where-Object ModuleType -eq "Script"
                $splatReplaceDuringConfirmation = @{
                    ScriptBlock = { param($Name) Start-DbaLocalDbInstance -Name $Name -Confirm }
                    Parameters  = @{ Name = $replacedName }
                    Program     = @(
                        @{ FilePath = $newestLocalDb; ArgumentList = "delete", $replacedName },
                        @{ FilePath = $newestLocalDb; ArgumentList = "create", $replacedName, "$newestMajor.0" }
                    )
                }
                $confirmed = & $module { param($Splat) Invoke-TestConfirmation @Splat } $splatReplaceDuringConfirmation
                $confirmed.PromptCount | Should -Be 1
                $confirmed.Output.Count | Should -Be 0
                $confirmedWarnings = $confirmed.Warnings -join " "
                $confirmedWarnings | Should -Match "changed from version $targetMajor\.\S+ to $newestMajor\."
                $confirmedWarnings | Should -Match "It was not started"
                $replaced = Get-DbaLocalDbInstance -Name $replacedName
                $replaced.Version.Major | Should -Be $newestMajor
                $replaced.State | Should -Be "Stopped"
            } finally {
                $null = & $newestLocalDb stop $replacedName -k
                $null = & $newestLocalDb delete $replacedName
            }
        }

        It "removes nothing when the instance is replaced by another version while waiting for confirmation" {
            # This test sets up its own precondition: both versions are installed. The command prompts
            # for real, and LocalDB replaces the instance while the prompt waits.
            if (-not (Test-Path -LiteralPath "$versionsKey\$targetMajor.0")) {
                $null = Install-DbaLocalDb -Path $packagePath -EnableException
            }
            if (-not (Test-Path -LiteralPath "$versionsKey\$newestMajor.0")) {
                $null = Install-DbaLocalDb -Version $newestRelease -EnableException
            }
            $newestLocalDb = Get-ChildItem "$env:ProgramFiles\Microsoft SQL Server\*\Tools\Binn\SqlLocalDB.exe" |
                Sort-Object -Property FullName -Descending |
                Select-Object -First 1 -ExpandProperty FullName
            $replacedRemoveName = "dbatoolsci_replacedremove_$(Get-Random)"
            $splatReplacedRemoveInstance = @{
                Name            = $replacedRemoveName
                Version         = "$targetMajor.0"
                EnableException = $true
            }
            $null = New-DbaLocalDbInstance @splatReplacedRemoveInstance
            try {
                $module = Get-Module dbatools | Where-Object ModuleType -eq "Script"
                $splatReplaceDuringRemoval = @{
                    ScriptBlock = { param($Name) Remove-DbaLocalDbInstance -Name $Name -Force -Confirm }
                    Parameters  = @{ Name = $replacedRemoveName }
                    Program     = @(
                        @{ FilePath = $newestLocalDb; ArgumentList = "delete", $replacedRemoveName },
                        @{ FilePath = $newestLocalDb; ArgumentList = "create", $replacedRemoveName, "$newestMajor.0" }
                    )
                }
                $confirmed = & $module { param($Splat) Invoke-TestConfirmation @Splat } $splatReplaceDuringRemoval
                $confirmed.PromptCount | Should -Be 1
                $confirmed.Output.Count | Should -Be 0
                $confirmedWarnings = $confirmed.Warnings -join " "
                $confirmedWarnings | Should -Match "changed from version $targetMajor\.\S+ to $newestMajor\."
                $confirmedWarnings | Should -Match "It was not removed"
                $replaced = @(Get-DbaLocalDbInstance -Name $replacedRemoveName)
                $replaced.Count | Should -Be 1
                $replaced[0].Version.Major | Should -Be $newestMajor
            } finally {
                $null = & $newestLocalDb stop $replacedRemoveName -k
                $null = & $newestLocalDb delete $replacedRemoveName
            }
        }

        It "runs the installer again with Force" {
            # This test sets up its own precondition, so it does not depend on the tests above.
            if (-not (Test-Path -LiteralPath "$versionsKey\$targetMajor.0")) {
                $null = Install-DbaLocalDb -Path $packagePath -EnableException
            }
            $withoutForce = @(Install-DbaLocalDb -Path $packagePath)
            $WarnVar | Should -BeNullOrEmpty
            $withoutForce.Count | Should -Be 1
            $withoutForce[0].Status | Should -Be "AlreadyInstalled"

            $result = @(Install-DbaLocalDb -Path $packagePath -Force)
            $WarnVar | Should -BeNullOrEmpty
            $result.Count | Should -Be 1
            $result[0].Status | Should -Be "Installed"
            $result[0].Version.Major | Should -Be $targetMajor
            $result[0].Source | Should -Be $packagePath
            Test-Path -LiteralPath $result[0].LogFile | Should -BeTrue
        }
    }
}
