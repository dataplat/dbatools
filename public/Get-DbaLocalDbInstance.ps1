function Get-DbaLocalDbInstance {
    <#
    .SYNOPSIS
        Lists SQL Server Express LocalDB instances visible to the current Windows user.

    .DESCRIPTION
        Reads the LocalDB instance catalog on this computer, including stopped instances and
        shared names. Listing instances does not connect to SQL Server or start the engine.
        Use Find-DbaInstance to discover SQL Server services on local or remote computers.

    .PARAMETER Name
        Selects one or more exact instance names, such as MSSQLLocalDB. Use the .\ prefix
        for a shared name. By default, returns all instances visible to the current user.

    .PARAMETER EnableException
        Throws exceptions instead of writing warnings so that callers can handle failures
        with try and catch.

    .OUTPUTS
        Dataplat.Dbatools.Discovery.DbaInstanceReport

        Returns a discovery report for each matching LocalDB instance.

        Default display properties:
        - SqlInstance (String) - LocalDB connection name, such as (localdb)\MSSQLLocalDB
        - State (String) - Running or Stopped
        - Version (Version) - SQL Server engine version
        - Owner (String) - Windows account or the owner SID if the account cannot be resolved
        - SharedName (String) - Shared alias, if any

        Also on the object:
        - OwnerSid (String) - Security identifier of the owner. Start-, Stop- and Remove-DbaLocalDbInstance compare it with the instance they find, so a report keeps naming the account it was read for, even after an account with the same name was created again

        Additional properties:
        - Name, InstanceName (String) - LocalDB name as listed in the instance catalog
        - MachineName (String) - Local computer name
        - ComputerName (String) - The (localdb) connection prefix
        - AutoCreated (Boolean) - Whether LocalDB manages this instance automatically
        - LastStartTime (DateTime) - Most recent start in local time, if known
        - NamedPipe (String) - Connection pipe for a running instance
        - Timestamp (DateTime) - Time the instance was inspected
        - Confidence (DbaInstanceConfidenceLevel) - High for an instance reported by LocalDB

        Network discovery fields on the report retain their defaults. No network scans are run.

    .NOTES
        Tags: LocalDB, Discovery, Instance
        Author: the dbatools team + Claude

        Website: https://dbatools.io
        Copyright: (c) 2026 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Get-DbaLocalDbInstance

    .EXAMPLE
        PS C:\> Get-DbaLocalDbInstance

        Lists the current user's LocalDB instances and shared names on this computer.

    .EXAMPLE
        PS C:\> Get-DbaLocalDbInstance -Name "MSSQLLocalDB" | Connect-DbaInstance

        Connects to the automatic instance if it is listed. Connecting can start the instance.
    #>
    [CmdletBinding()]
    param (
        [Alias("InstanceName")]
        [ValidateNotNullOrEmpty()]
        [string[]]$Name,
        [switch]$EnableException
    )

    process {
        if (-not $script:isWindows) {
            Stop-Function -Message "Get-DbaLocalDbInstance is only supported on Windows."
            return
        }

        try {
            $localDbApi = Initialize-LocalDbApi
            $instanceNames = $localDbApi::GetNames()
            $currentOwner = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            $currentOwnerSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        } catch {
            Stop-Function -Message "Could not list LocalDB instances. $($PSItem.Exception.Message)" -ErrorRecord $PSItem
            return
        }

        foreach ($instanceName in $instanceNames) {
            # LocalDB tells names apart by their characters, ignoring case. The PowerShell operators
            # compare by culture rules, which equate a composed and a decomposed character.
            if ($Name) {
                $isRequested = $false
                foreach ($requestedName in $Name) {
                    if ([string]::Equals($instanceName, $requestedName, [System.StringComparison]::OrdinalIgnoreCase)) {
                        $isRequested = $true
                        break
                    }
                }
                if (-not $isRequested) {
                    continue
                }
            }

            try {
                $info = $localDbApi::GetInfo($instanceName)
            } catch {
                $splatFailure = @{
                    Message     = "Could not read LocalDB instance $instanceName. $($PSItem.Exception.Message)"
                    ErrorRecord = $PSItem
                    Continue    = $true
                }
                Stop-Function @splatFailure
            }
            # GetInfo reports Exists = false for an instance deleted since it was listed.
            if (-not $info.Exists) {
                continue
            }

            $owner = $currentOwner
            $ownerSid = $currentOwnerSid
            if ($info.OwnerSid) {
                $ownerSid = $info.OwnerSid
                try {
                    $sid = [System.Security.Principal.SecurityIdentifier]$info.OwnerSid
                    $owner = $sid.Translate([System.Security.Principal.NTAccount]).Value
                } catch {
                    $owner = $info.OwnerSid
                }
            }

            # Windows PowerShell cannot parse a one-sided if followed by another hashtable entry.
            $lastStartTime = $null
            if ($info.LastStartUtc -gt 0) {
                $lastStartTime = [datetime]::FromFileTime($info.LastStartUtc)
            }

            # Connect-DbaInstance accepts discovery reports by value, including the (localdb) prefix.
            $report = New-Object Dataplat.Dbatools.Discovery.DbaInstanceReport -Property @{
                MachineName  = $env:COMPUTERNAME
                ComputerName = "(localdb)"
                InstanceName = $instanceName
                Timestamp    = Get-Date
                Confidence   = "High"
            }
            $report | Add-Member -NotePropertyMembers @{
                Name          = $instanceName
                Version       = [version]"$($info.Major).$($info.Minor).$($info.Build).$($info.Revision)"
                State         = if ($info.IsRunning) { "Running" } else { "Stopped" }
                Owner         = $owner
                OwnerSid      = $ownerSid
                SharedName    = $info.SharedName
                AutoCreated   = $info.IsAutomatic
                LastStartTime = $lastStartTime
                NamedPipe     = $info.Connection
            }
            $report | Select-DefaultView -Property SqlInstance, State, Version, Owner, SharedName -TypeName LocalDbInstance
        }
    }
}
