function Get-DatabaseOwnerInfo {
    <#
    .SYNOPSIS
        Internal function. Returns the owner of a database and whether the database is TRUSTWORTHY, read from the instance.

        Sid is the SID of the owner as a string such as 0x01, which is sa, whatever its name is. Returns nothing if the database does not exist.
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
    CONVERT(varchar(200), owner_sid, 1) AS OwnerSid,
    is_trustworthy_on AS Trustworthy
FROM sys.databases
WHERE name = N'$($Database.Replace("'", "''"))'
"@
    foreach ($row in $Server.Query($query)) {
        [PSCustomObject]@{
            Name        = [string]$row.OwnerName
            Sid         = [string]$row.OwnerSid
            Trustworthy = [bool]$row.Trustworthy
        }
    }
}