function Install-DbaLocalDb {
    <#
    .SYNOPSIS
        Installs SQL Server Express LocalDB on the local computer.

    .DESCRIPTION
        Installs the LocalDB runtime from SqlLocalDB.msi, either from installation media you
        provide with -Path or from the SQL Server Express installer that the command downloads
        from Microsoft. The command first lists the LocalDB versions already installed and does
        nothing when the requested version is one of them.

        Requirements:
        - Installing LocalDB changes the whole computer and needs an elevated session (Run as
          administrator). Reporting an installed version does not.
        - Running the command accepts the Microsoft SQL Server Express license terms on your behalf,
          because a silent installation of SqlLocalDB.msi requires IACCEPTSQLLOCALDBLICENSETERMS=YES.
          Read the terms before you install: they are shown by the SQL Server Express installer and
          published at https://www.microsoft.com/useterms. The command asks for confirmation unless
          you pass -Confirm:$false.
        - The downloaded installer and every LocalDB package, also one given with -Path, have to carry
          a valid signature of Microsoft Corporation, or they are not run.

        Only one installation of each LocalDB major version can exist on a computer, but several
        major versions can be installed side by side. LocalDB instances are not created by the
        installation: every Windows user creates their own with New-DbaLocalDbInstance, or gets the
        automatic instance MSSQLLocalDB on first use.

        A restart is rarely needed; the output reports it when Windows Installer asks for one.

    .PARAMETER Version
        The SQL Server release whose LocalDB is downloaded and installed: 2016, 2017, 2019, 2022 or
        2025. Defaults to 2022. The command downloads the SQL Server Express installer of that release
        from Microsoft and lets it download only the LocalDB package. Cannot be combined with -Path.

    .PARAMETER Path
        The path to SqlLocalDB.msi, or to a folder that contains it, such as extracted SQL Server
        Express installation media, where it sits under <LCID>_ENU_LP\x64\Setup\x64. The LocalDB
        version is read from the package. Use it on computers without internet access.

    .PARAMETER Force
        Runs the installer even when the same LocalDB major version is already installed, for
        example to apply a package with a newer build of that version.

    .PARAMETER WhatIf
        Shows what would happen if the command were to run. No actions are actually performed.

    .PARAMETER Confirm
        Prompts you for confirmation before executing any changing operations within the command.

    .PARAMETER EnableException
        Throws exceptions instead of writing warnings so that callers can handle failures
        with try and catch.

    .OUTPUTS
        PSCustomObject

        Returns one object that describes the result.

        Properties:
        - ComputerName (String) - The local computer name
        - Version (Version) - The LocalDB release, as LocalDB registers it, such as 16.0
        - Status (String) - Installed, or AlreadyInstalled when the version was present and nothing ran
        - RestartRequired (Boolean) - True when Windows Installer reported that a restart completes the installation
        - InstalledVersions (Version[]) - All LocalDB versions installed on the computer afterwards
        - Source (String) - The package from -Path, or the download link of the Express installer
        - LogFile (String) - The Windows Installer log of the installation, empty when nothing ran

    .NOTES
        Tags: LocalDB, Install, Instance
        Author: the dbatools team + Claude

        Website: https://dbatools.io
        Copyright: (c) 2026 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Install-DbaLocalDb

    .EXAMPLE
        PS C:\> Install-DbaLocalDb -WhatIf

        Lists the installed LocalDB versions in the verbose stream and shows whether LocalDB for
        SQL Server 2022 would be installed.

    .EXAMPLE
        PS C:\> Install-DbaLocalDb

        Downloads LocalDB for SQL Server 2022 from Microsoft and installs it after asking for
        confirmation. Run it in an elevated session.

    .EXAMPLE
        PS C:\> Install-DbaLocalDb -Path "D:\Media\SQLEXPRADV_x64_ENU" -Confirm:$false

        Installs LocalDB from the SqlLocalDB.msi in the extracted installation media without asking,
        and without downloading anything.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "High")]
    param (
        [ValidateSet("2016", "2017", "2019", "2022", "2025")]
        [string]$Version = "2022",
        [ValidateNotNullOrEmpty()]
        [string]$Path,
        [switch]$Force,
        [switch]$EnableException
    )

    process {
        if (-not $script:isWindows) {
            Stop-Function -Message "Install-DbaLocalDb is only supported on Windows."
            return
        }
        $usePath = Test-Bound -ParameterName Path
        if ($usePath -and (Test-Bound -ParameterName Version)) {
            Stop-Function -Message "Use either -Path or -Version. With -Path, the version comes from the package."
            return
        }

        # The SQL Server Express installers that Microsoft links from the LocalDB documentation.
        $releases = @{
            "2016" = @{ Major = 13; Uri = "https://go.microsoft.com/fwlink/?linkid=799012" }
            "2017" = @{ Major = 14; Uri = "https://go.microsoft.com/fwlink/?linkid=853017" }
            "2019" = @{ Major = 15; Uri = "https://go.microsoft.com/fwlink/?linkid=866658" }
            "2022" = @{ Major = 16; Uri = "https://go.microsoft.com/fwlink/?linkid=2215160" }
            "2025" = @{ Major = 17; Uri = "https://go.microsoft.com/fwlink/?linkid=2216019" }
        }

        $installedBefore = @(Get-LocalDbInstalledVersion | Where-Object IsValid)
        $installedText = "none"
        if ($installedBefore) {
            $installedText = ($installedBefore | ForEach-Object { "$($PSItem.Version)" }) -join ", "
        }
        Write-Message -Level Verbose -Message "LocalDB versions installed on $($env:COMPUTERNAME): $installedText."

        $package = $null
        if ($usePath) {
            if (Test-Path -LiteralPath $Path -PathType Container) {
                $splatFindPackage = @{
                    LiteralPath = $Path
                    Filter      = "SqlLocalDB.msi"
                    Recurse     = $true
                    ErrorAction = "SilentlyContinue"
                }
                $package = Get-ChildItem @splatFindPackage |
                    Where-Object { -not $PSItem.PSIsContainer } |
                    Select-Object -First 1 -ExpandProperty FullName
            } elseif (Test-Path -LiteralPath $Path -PathType Leaf) {
                $package = (Get-Item -LiteralPath $Path).FullName
            }
            if (-not $package) {
                Stop-Function -Message "No SqlLocalDB.msi was found at $Path." -Target $Path
                return
            }
            # The package is installed elevated, so only a signed LocalDB package is accepted.
            try {
                Assert-MicrosoftSignature -Path $package
                $packageInfo = Get-MsiProductInfo -Path $package
                if ($packageInfo.ProductName -notmatch "LocalDB") {
                    throw "$package is $($packageInfo.ProductName), not a SQL Server Express LocalDB package."
                }
            } catch {
                $splatPackageFailure = @{
                    Message     = "Could not use $package. $($PSItem.Exception.Message)"
                    ErrorRecord = $PSItem
                    Target      = $package
                }
                Stop-Function @splatPackageFailure
                return
            }
            $targetMajor = $packageInfo.ProductVersion.Major
            $source = $package
        } else {
            $targetMajor = $releases[$Version].Major
            $source = $releases[$Version].Uri
        }

        # LocalDB registers one release per major version. Packages of a service pack can carry
        # another minor version than the registry key, such as 13.1 for LocalDB 13.0.
        $installedTarget = $installedBefore | Where-Object { $PSItem.Version.Major -eq $targetMajor } | Select-Object -First 1
        $targetVersion = [version]"$targetMajor.0"
        if ($installedTarget) {
            $targetVersion = $installedTarget.Version
        }

        if ($installedTarget -and -not $Force) {
            Write-Message -Level Verbose -Message "LocalDB $targetVersion is already installed on $($env:COMPUTERNAME). Use -Force to run the installer anyway."
            [PSCustomObject]@{
                ComputerName      = $env:COMPUTERNAME
                Version           = $targetVersion
                Status            = "AlreadyInstalled"
                RestartRequired   = $false
                InstalledVersions = [version[]]$installedBefore.Version
                Source            = $source
                LogFile           = $null
            }
            return
        }

        if (-not $PSCmdlet.ShouldProcess($env:COMPUTERNAME, "Install SQL Server Express LocalDB $targetVersion and accept the Microsoft SQL Server Express license terms")) {
            return
        }
        # The installation was confirmed as a whole. An explicit -Confirm must not prompt again for
        # the folder, copy and cleanup steps, where declining one would leave a partial installation.
        $ConfirmPreference = "None"

        $isElevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        if (-not $isElevated) {
            Stop-Function -Message "Installing LocalDB changes the whole computer and requires an elevated session. Start PowerShell with Run as administrator and run the command again."
            return
        }

        $downloadFolder = $null
        # The temporary folder of an elevated session belongs to the administrator. The random name
        # keeps the log from being predicted or replaced by another process.
        $logFile = Join-Path ([System.IO.Path]::GetTempPath()) "dbatools-localdb-install-$([guid]::NewGuid()).log"
        try {
            # The media are downloaded and staged in a folder that only SYSTEM, the administrators
            # and the current user can access, whatever the temporary folder allows.
            $downloadFolder = New-LocalDbStagingFolder
            if ($usePath) {
                # The package from -Path can sit in a folder that other users may write to. It is copied
                # into the new folder of the elevated session, and that copy is verified again and
                # installed, so the package cannot be replaced between the check and the installation.
                $packageDescription = "The package $source"
                $stagedPackage = Join-Path $downloadFolder "SqlLocalDB.msi"
                $splatCopyPackage = @{
                    LiteralPath = $source
                    Destination = $stagedPackage
                    ErrorAction = "Stop"
                }
                Copy-Item @splatCopyPackage
                $package = $stagedPackage
            } else {
                $packageDescription = "The download for SQL Server $Version"
                $bootstrapper = Join-Path $downloadFolder "SQL$Version-SSEI-Expr.exe"
                Write-Message -Level Verbose -Message "Downloading the SQL Server $Version Express installer from $source."
                # Invoke-TlsWebRequest forwards its arguments unbound, so a switch cannot go in the splat.
                $splatDownloadInstaller = @{
                    Uri         = $source
                    OutFile     = $bootstrapper
                    ErrorAction = "Stop"
                }
                Invoke-TlsWebRequest @splatDownloadInstaller -UseBasicParsing
                Assert-MicrosoftSignature -Path $bootstrapper

                # The Express installer downloads the LocalDB package alone with /MEDIATYPE=LocalDB.
                $mediaFolder = Join-Path $downloadFolder "media"
                $splatDownload = @{
                    FilePath     = $bootstrapper
                    ArgumentList = "/ACTION=Download", "`"/MEDIAPATH=$mediaFolder`"", "/MEDIATYPE=LocalDB", "/QUIET"
                    Wait         = $true
                    PassThru     = $true
                    ErrorAction  = "Stop"
                }
                Write-Message -Level Verbose -Message "Downloading SqlLocalDB.msi to $mediaFolder."
                $downloadProcess = Start-Process @splatDownload
                if ($downloadProcess.ExitCode -ne 0) {
                    throw "The SQL Server $Version Express installer could not download LocalDB (exit code $($downloadProcess.ExitCode)). Download the LocalDB media with that installer and use -Path."
                }
                $splatFindDownload = @{
                    LiteralPath = $mediaFolder
                    Filter      = "SqlLocalDB.msi"
                    Recurse     = $true
                    ErrorAction = "SilentlyContinue"
                }
                $package = Get-ChildItem @splatFindDownload |
                    Where-Object { -not $PSItem.PSIsContainer } |
                    Select-Object -First 1 -ExpandProperty FullName
                if (-not $package) {
                    throw "The SQL Server $Version Express installer did not download SqlLocalDB.msi. Download the LocalDB media with that installer and use -Path."
                }
            }

            # These checks run on the file that is installed.
            Assert-MicrosoftSignature -Path $package
            $packageInfo = Get-MsiProductInfo -Path $package
            if ($packageInfo.ProductName -notmatch "LocalDB") {
                throw "$packageDescription is $($packageInfo.ProductName), not a SQL Server Express LocalDB package. Nothing was installed."
            }
            if ($packageInfo.ProductVersion.Major -ne $targetMajor) {
                throw "$packageDescription contains LocalDB $($packageInfo.ProductVersion) instead of $targetMajor.x. Nothing was installed."
            }

            Write-Message -Level Verbose -Message "Installing $package. The Windows Installer log is $logFile."
            $splatInstall = @{
                FilePath     = Join-Path $env:SystemRoot "System32\msiexec.exe"
                ArgumentList = "/i", "`"$package`"", "/qn", "/norestart", "IACCEPTSQLLOCALDBLICENSETERMS=YES", "/l*v", "`"$logFile`""
                Wait         = $true
                PassThru     = $true
                ErrorAction  = "Stop"
            }
            $installProcess = Start-Process @splatInstall
            $exitCode = $installProcess.ExitCode
        } catch {
            Stop-Function -Message "Could not install LocalDB $targetVersion. $($PSItem.Exception.Message)" -ErrorRecord $PSItem
            return
        } finally {
            if ($downloadFolder) {
                $splatCleanup = @{
                    LiteralPath = $downloadFolder
                    Recurse     = $true
                    Force       = $true
                    ErrorAction = "SilentlyContinue"
                }
                Remove-Item @splatCleanup
            }
        }

        # 3010 is ERROR_SUCCESS_REBOOT_REQUIRED, 1638 is ERROR_PRODUCT_VERSION.
        if ($exitCode -eq 1638) {
            Stop-Function -Message "Another build of LocalDB $targetVersion is already installed and Windows Installer did not replace it. See $logFile."
            return
        }
        if ($exitCode -notin 0, 3010) {
            Stop-Function -Message "Windows Installer could not install LocalDB $targetVersion (exit code $exitCode). See $logFile."
            return
        }

        $installedAfter = @(Get-LocalDbInstalledVersion | Where-Object IsValid)
        $registeredTarget = $installedAfter | Where-Object { $PSItem.Version.Major -eq $targetMajor } | Select-Object -First 1
        if (-not $registeredTarget) {
            Stop-Function -Message "Windows Installer finished, but LocalDB $targetMajor.x is not registered on $($env:COMPUTERNAME). See $logFile."
            return
        }

        [PSCustomObject]@{
            ComputerName      = $env:COMPUTERNAME
            Version           = $registeredTarget.Version
            Status            = "Installed"
            RestartRequired   = $exitCode -eq 3010
            InstalledVersions = [version[]]$installedAfter.Version
            Source            = $source
            LogFile           = $logFile
        }
    }
}
