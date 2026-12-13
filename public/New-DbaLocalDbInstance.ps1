function New-DbaLocalDbInstance {
    <#
    .SYNOPSIS
        Creates a SQL Server Express LocalDB instance for the current Windows user.

    .DESCRIPTION
        Creates a named LocalDB instance that belongs to the Windows user running the command.
        Other users on the computer cannot see or use a private instance, and each user can have
        an instance with the same name. The instance is created stopped; start it with
        Start-DbaLocalDbInstance or by connecting to it.

        LocalDB has to be installed on the computer first, for example with Install-DbaLocalDb.
        Creating an instance does not need elevation. The system databases of the instance are
        created under %LOCALAPPDATA%\Microsoft\Microsoft SQL Server Local DB\Instances\<Name>.

        An instance that already exists is left unchanged and reported with a warning.

    .PARAMETER Name
        The name of the instance to create. LocalDB names can have up to 128 characters and cannot
        contain characters that are invalid in a file name. Names in the shared namespace (.\Name)
        are not accepted: an administrator publishes a shared name for an existing instance.

    .PARAMETER Version
        The installed LocalDB version to create the instance with, such as 16.0 for SQL Server 2022.
        Use the major.minor format, optionally with build and revision. By default, the newest
        installed version is used. Install-DbaLocalDb lists the versions installed on the computer.

    .PARAMETER WhatIf
        Shows what would happen if the command were to run. No actions are actually performed.

    .PARAMETER Confirm
        Prompts you for confirmation before executing any changing operations within the command.

    .PARAMETER EnableException
        Throws exceptions instead of writing warnings so that callers can handle failures
        with try and catch.

    .OUTPUTS
        Dataplat.Dbatools.Discovery.DbaInstanceReport

        Returns the LocalDB instance report of Get-DbaLocalDbInstance for each instance created.

        Default display properties:
        - SqlInstance (String) - LocalDB connection name, such as (localdb)\ProjectTests
        - State (String) - Stopped for a new instance
        - Version (Version) - SQL Server engine version
        - Owner (String) - Windows account that owns the instance
        - SharedName (String) - Shared alias, empty for a new instance

        The additional properties are described in Get-DbaLocalDbInstance.

    .NOTES
        Tags: LocalDB, Instance
        Author: the dbatools team + Claude

        Website: https://dbatools.io
        Copyright: (c) 2026 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/New-DbaLocalDbInstance

    .EXAMPLE
        PS C:\> New-DbaLocalDbInstance -Name "ProjectTests"

        Creates the instance ProjectTests with the newest LocalDB version installed on the computer.

    .EXAMPLE
        PS C:\> New-DbaLocalDbInstance -Name "ProjectTests" -Version 15.0 | Start-DbaLocalDbInstance

        Creates the instance ProjectTests with LocalDB 15.0 (SQL Server 2019) and starts it.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "Low")]
    param (
        [Parameter(Mandatory, ValueFromPipeline)]
        [ValidateNotNullOrEmpty()]
        [string[]]$Name,
        [ValidateNotNullOrEmpty()]
        [string]$Version,
        [switch]$EnableException
    )

    begin {
        if (-not $script:isWindows) {
            Stop-Function -Message "New-DbaLocalDbInstance is only supported on Windows."
            return
        }

        try {
            $localDbApi = Initialize-LocalDbApi
            $installedVersions = @(Get-LocalDbInstalledVersion | Where-Object IsValid)
        } catch {
            Stop-Function -Message "Could not load LocalDB. $($PSItem.Exception.Message)" -ErrorRecord $PSItem
            return
        }

        $installedText = ($installedVersions | ForEach-Object { "$($PSItem.Version)" }) -join ", "
        if (Test-Bound -ParameterName Version) {
            $requestedVersion = $Version -as [version]
            if (-not $requestedVersion) {
                Stop-Function -Message "Version $Version is not a LocalDB version. Use the major.minor format, such as 16.0. Installed versions: $installedText."
                return
            }
            # LocalDB installs one release per major version, so the major version identifies it.
            if ($requestedVersion.Major -notin ($installedVersions | ForEach-Object { $PSItem.Version.Major })) {
                Stop-Function -Message "LocalDB $($requestedVersion.Major).x is not installed on $env:COMPUTERNAME. Installed versions: $installedText. Install-DbaLocalDb installs another version."
                return
            }
            $createVersion = $Version
        } else {
            $createVersion = "$($installedVersions[0].Version)"
        }
    }

    process {
        if (Test-FunctionInterrupt) { return }

        foreach ($requestedName in $Name) {
            # LocalDB ignores leading and trailing white space in instance names.
            $instanceName = $requestedName.Trim()
            if (-not $instanceName) {
                Stop-Function -Message "The instance name cannot be empty." -Continue
            }
            if ($instanceName.StartsWith(".\")) {
                $splatSharedName = @{
                    Message  = "$instanceName is a shared name. Create a private instance and let an administrator share it with SqlLocalDB.exe share."
                    Target   = $instanceName
                    Continue = $true
                }
                Stop-Function @splatSharedName
            }

            try {
                $state = Get-LocalDbInstanceState -Api $localDbApi -Name $instanceName
            } catch {
                $splatReadFailure = @{
                    Message     = "Could not read LocalDB instance $instanceName. $($PSItem.Exception.Message)"
                    ErrorRecord = $PSItem
                    Target      = $instanceName
                    Continue    = $true
                }
                Stop-Function @splatReadFailure
            }
            if ($state.Exists) {
                $splatExists = @{
                    Message  = "LocalDB instance $instanceName already exists with version $($state.Version). It was not changed."
                    Target   = $instanceName
                    Continue = $true
                }
                Stop-Function @splatExists
            }

            if (-not $PSCmdlet.ShouldProcess($instanceName, "Create LocalDB instance with version $createVersion")) {
                continue
            }

            # LocalDBCreateInstance also succeeds for an instance that exists with the same or a higher
            # version. Read again after the confirmation prompt, so an instance created meanwhile is not
            # reported as new.
            try {
                $state = Get-LocalDbInstanceState -Api $localDbApi -Name $instanceName
            } catch {
                $splatRecheckFailure = @{
                    Message     = "Could not read LocalDB instance $instanceName. $($PSItem.Exception.Message)"
                    ErrorRecord = $PSItem
                    Target      = $instanceName
                    Continue    = $true
                }
                Stop-Function @splatRecheckFailure
            }
            if ($state.Exists) {
                $splatLateExists = @{
                    Message  = "LocalDB instance $instanceName was created with version $($state.Version) while waiting for confirmation. It was not changed."
                    Target   = $instanceName
                    Continue = $true
                }
                Stop-Function @splatLateExists
            }

            try {
                $localDbApi::Create($createVersion, $instanceName)
            } catch {
                $splatCreateFailure = @{
                    Message     = "Could not create LocalDB instance $instanceName. $($PSItem.Exception.Message)"
                    ErrorRecord = $PSItem
                    Target      = $instanceName
                    Continue    = $true
                }
                Stop-Function @splatCreateFailure
            }

            Get-DbaLocalDbInstance -Name $instanceName -EnableException:$EnableException
        }
    }
}
