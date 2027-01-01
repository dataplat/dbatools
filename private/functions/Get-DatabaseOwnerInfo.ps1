function Get-DatabaseOwnerInfo {
    <#
    .SYNOPSIS
        Internal function. Returns the owner of a database and whether the database is TRUSTWORTHY, read from the instance.

        IsSa is true for the login with the SID 0x01, whatever its name is. Returns nothing if the database does not exist.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [object]$Server,
        [Parameter(Mandatory)]
        [string]$Database
    )

    $query = @"
SELECT SUSER_SNAME(owner_sid) AS OwnerName,
    CAST(CASE WHEN owner_sid = 0x01 THEN 1 ELSE 0 END AS bit) AS IsSa,
    is_trustworthy_on AS Trustworthy
FROM sys.databases
WHERE name = N'$($Database.Replace("'", "''"))'
"@
    foreach ($row in $Server.Query($query)) {
        [PSCustomObject]@{
            Name        = [string]$row.OwnerName
            IsSa        = [bool]$row.IsSa
            Trustworthy = [bool]$row.Trustworthy
        }
    }
}