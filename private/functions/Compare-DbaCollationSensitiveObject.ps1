<#
    .SYNOPSIS
        Filters InputObject, Compares a property to value(s) using a given sql server collation

    .DESCRIPTION
        The Compare-DbaCollationSensitiveObject command filters an Inputobject using a string comparer builder provided by the SMO, for a given sql server collation.

    .PARAMETER InputObject
        The Object to Filter

    .PARAMETER Property
        Name of the Property of InputObject to compare

    .PARAMETER Value
        Object that Property is compared against

    .PARAMETER In
        Members of InputObject where the value of the Property is within the Value set are returned

    .PARAMETER NotIn
        Members of InputObject where the value of the Property is not within the Value set are returned

    .PARAMETER Eq
        Members of InputObject where the value of the Property is equivalent to the Value

    .PARAMETER Ne
        Members of InputObject where the value of the Property is not not equivalent to the Value

    .PARAMETER Collation
        Name of the collation to use for comparison

    .PARAMETER Comparer
        The string comparer to use for comparison instead of a collation, usually the one of a connected server from
        $server.GetStringComparer(). SMO uses that comparer for the collections of the server, so the names match as the
        server matches them. A collation that SMO does not know makes the comparer of a collation fail, because SMO then
        asks a server for it and the comparer of a collation has none to ask.


    .NOTES
        Tags: Database
        Author: Charles Hightower

        Website: https://dbatools.io
        Copyright: (c) 2021 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT
    .EXAMPLE
        PS C:\> $server = Connect-DbaInstance -SqlInstance localhost
        PS C:\> $lastCopyOnlyBackups = Get-DbaDbBackupHistory -SqlInstance $server -LastFull -IncludeCopyOnly | Where-Object IsCopyOnly
        PS C:\> $server.Databases | Compare-DbaCollationSensitiveObject -Property Name -In -Value $lastCopyOnlyBackups.Database -Collation $server.Collation

        Returns all databases on the local default SQL Server instance with copy only backups using the collation of the SqlInstance

    .EXAMPLE
        PS C:\> $server = Connect-DbaInstance -SqlInstance localhost
        PS C:\> $lastFullBackups = Get-DbaDbBackupHistory -SqlInstance $server -LastFull
        PS C:\> $server.Databases | Compare-DbaCollationSensitiveObject -Property Name -NotIn -Value $lastFullBackups.Database -Collation $server.Collation

        Returns only the databases on the local default SQL Server instance without a Full Backup, using the collation of the SqlInstance

    .EXAMPLE
        PS C:\> $server = Connect-DbaInstance -SqlInstance localhost
        PS C:\> $server.Databases | Compare-DbaCollationSensitiveObject -Property Name -In -Value "AppDb" -Comparer $server.GetStringComparer()

        Returns the database AppDb as the server finds it: on a case sensitive server only AppDb, on any other one also appdb

#>
Function Compare-DbaCollationSensitiveObject {
    [CmdletBinding()]
    param(
        # A filter that leaves nothing hands on $null, which passes nothing, as Where-Object does.
        [parameter(Mandatory, ValueFromPipeline)]
        [AllowNull()]
        [psObject]$InputObject,
        [parameter(Mandatory)]
        [string]$Property,
        [parameter(Mandatory, ParameterSetName = 'In')]
        [switch]$In,
        [parameter(Mandatory, ParameterSetName = 'NotIn')]
        [switch]$NotIn,
        [parameter(Mandatory, ParameterSetName = 'Eq')]
        [switch]$Eq,
        [parameter(Mandatory, ParameterSetName = 'Ne')]
        [switch]$Ne,
        [object]$Value,
        [String]$Collation,
        [object]$Comparer)
    begin {
        #If InputObject is passed in by name, change it to a pipeline, so we can use the process block
        if ($PSBoundParameters["InputObject"]) {
            $newParamaters = $PSBoundParameters
            $null = $newParamaters.Remove("InputObject")
            return $InputObject | Compare-DbaCollationSensitiveObject @newParamaters
        }
        if ($Comparer) {
            $stringComparer = $Comparer
        } elseif ($Collation) {
            $stringComparer = (New-Object -TypeName Microsoft.SqlServer.Management.Smo.Server).getStringComparer($Collation)
        } else {
            throw "Compare-DbaCollationSensitiveObject needs a Comparer or a Collation"
        }
        # Both sides are compared as strings. A NULL of a query comes as DBNull, which the comparer cannot cast to a string,
        # and for a number PowerShell picks the overload of the comparer that takes objects, which cannot cast it either.
        # DBNull and $null are no name, which matches no name, as with -in and -eq.
        $valueNames = @(
            foreach ($dif in $Value) {
                if ($null -ne $dif -and $dif -isnot [System.DBNull]) { [string]$dif }
            }
        )
    }
    process {
        $obj = $_
        if (-not $obj) { return }
        $propertyValue = $obj.$Property
        if ($null -eq $propertyValue -or $propertyValue -is [System.DBNull]) {
            $propertyName = $null
        } else {
            $propertyName = [string]$propertyValue
        }
        switch ($PsCmdlet.ParameterSetName) {
            "In" {
                foreach ($valueName in $valueNames) {
                    if ($null -ne $propertyName -and $stringComparer.Compare($propertyName, $valueName) -eq 0) {
                        return $obj
                    }
                }
                break
            }
            "NotIn" {
                $matchFound = $false
                foreach ($valueName in $valueNames) {
                    if ($null -ne $propertyName -and $stringComparer.Compare($propertyName, $valueName) -eq 0) {
                        $matchFound = $true
                    }
                }
                if (-not $matchFound) {
                    return $obj
                }
                break
            }
            "Eq" {
                if ($null -ne $propertyName -and $stringComparer.Compare($propertyName, $valueNames[0]) -eq 0) {
                    return $obj
                }
                break
            }
            "Ne" {
                if ($null -eq $propertyName -or $stringComparer.Compare($propertyName, $valueNames[0]) -ne 0) {
                    return $obj
                }
                break
            }
        }
    }
    end { }
}