function Get-XpDirTreeRestoreFile {
    <#
    .SYNOPSIS
        Internal Function to get SQL Server backfiles from a specified folder using xp_dirtree

    .DESCRIPTION
        Lists the files of a folder as the instance sees it, with sys.dm_os_enumerate_filesystem on SQL Server 2017 and later and with xp_dirtree before, and those of its subfolders unless -NoRecurse is used. Returns one object with the property FullName per file.

        A folder the instance cannot access and a URL (Azure Blob Storage or S3), which SQL Server cannot list, end with a warning, or an exception with -EnableException.

    .PARAMETER Path
        The path to retrieve the restore for.

    .PARAMETER SqlInstance
        The SQL Server that you're connecting to.

    .PARAMETER SqlCredential
        Credential object used to connect to the SQL Server as a different user

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .PARAMETER NoRecurse
        Lists only the files of the folder itself, not those of its subfolders.

    .EXAMPLE
        PS C:\> Get-XpDirTreeRestoreFile -Path "\\foo\bar\" -SqlInstance $SqlInstance

        Lists the files in \\foo\bar\ and its subfolders as the instance $SqlInstance sees them.
    #>
    [CmdletBinding()]
    param (
        [parameter(Mandatory, ValueFromPipeline)]
        [string]$Path,
        [parameter(Mandatory)]
        [DbaInstanceParameter]$SqlInstance,
        [System.Management.Automation.PSCredential]$SqlCredential,
        [switch]$EnableException,
        [switch]$NoRecurse
    )

    Write-Message -Level InternalComment -Message "Starting"

    # sys.dm_os_enumerate_filesystem and xp_dirtree list folders of the file system and return nothing for a URL, and
    # Test-DbaPath cannot check a URL either, so a URL is refused before the instance is asked.
    if ($Path -match "^(https?|s3)://") {
        # S3 paths cannot be enumerated via T-SQL (xp_dirtree/dm_os_enumerate_filesystem don't support S3)
        # SQL Server 2022+ supports S3 for BACKUP/RESTORE but has no built-in function to list S3 objects
        # Return empty array - caller should handle S3 enumeration in PowerShell or use explicit file paths
        Stop-Function -Message "Cannot list the files of $Path. SQL Server lists folders of the file system, not URLs, so pass the backup files themselves." -Target $Path
        return
    }

    $server = Connect-DbaInstance -SqlInstance $SqlInstance -SqlCredential $SqlCredential

    # Determine the correct path separator based on whether this is a URL or file system path
    $pathSep = Get-DbaPathSep -Server $server

    if (($path -like '*.bak') -or ($path -like '*.trn')) {
        # For a future person who knows what's up, please replace this comment with the reason this is empty
    } elseif ($Path[-1] -ne $pathSep) {
        $Path = $Path + $pathSep
    }

    if (-not (Test-DbaPath -SqlInstance $server -Path $Path)) {
        Stop-Function -Message "SqlInstance $SqlInstance cannot access $Path" -Target $Path
        return
    }

    # The path goes into the T-SQL as an nvarchar literal with its quotes doubled, so that an apostrophe in the name of a
    # folder does not end the literal and the characters outside the code page of the server stay what they are.
    $quotedPath = "N'" + $Path.Replace("'", "''") + "'"
    if ($server.VersionMajor -ge 14) {
        # this is all kinds of cool, api could be expanded sooo much here
        $sql = @"
SELECT file_or_directory_name AS subdirectory, ~CONVERT(BIT, is_directory) AS [file], 1 AS depth
FROM sys.dm_os_enumerate_filesystem($quotedPath, '*')
WHERE [level] = 0
"@
    } else {
        $sql = "EXEC master.sys.xp_dirtree $quotedPath,1,1;"
    }
    #$queryResult = Invoke-DbaQuery -SqlInstance $SqlInstance -Credential $SqlCredential -Database tempdb -Query $query
    Write-Message -Level Debug -Message $sql
    $queryResult = $server.Query($sql)

    $queryResult | Where-Object file -eq 1 | Select-Object @{ Name = "FullName"; Expression = { $Path + $PSItem.subdirectory } }

    if (-not $NoRecurse) {
        foreach ($d in ($queryResult | Where-Object file -eq 0)) {
            $fullpath = $Path + $d.subdirectory
            Write-Message -Level Verbose -Message "Enumerating subdirectory '$fullpath'"
            Get-XpDirTreeRestoreFile -Path $fullpath -SqlInstance $server -EnableException:$EnableException
        }
    }
}