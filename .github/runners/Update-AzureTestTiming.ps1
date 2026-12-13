#Requires -Version 7.4
# Pass successful full runs. Native redirection preserves the archive bytes in pwsh 7.4+.
param(
    [Parameter(Mandatory)]
    [long[]]$RunId,
    [string]$Path = "$PSScriptRoot/azure-test-seconds.csv"
)

$ErrorActionPreference = "Stop"
$samples = @{}
foreach ($id in $RunId | Sort-Object -Unique) {
    $archive = New-TemporaryFile
    try {
        gh api "repos/dataplat/dbatools/actions/runs/$id/logs" > $archive.FullName
        if ($LASTEXITCODE) {
            throw "Could not read logs for run $id."
        }
        $zip = [IO.Compression.ZipFile]::OpenRead($archive.FullName)
        try {
            $seconds = @{}
            foreach ($entry in $zip.Entries) {
                # Read only combined job logs, never the duplicate per-step logs.
                if ($entry.FullName -notmatch "^\d+_test \(.+\)\.txt$") {
                    continue
                }
                $reader = New-Object IO.StreamReader -ArgumentList $entry.Open()
                try {
                    $starts = @{}
                    while ($null -ne ($line = $reader.ReadLine())) {
                        if ($line -match "^(\S+Z) Running .*\\([\w.-]+\.Tests\.ps1) \.\.\.") {
                            if (-not $starts[$Matches[2]]) {
                                $starts[$Matches[2]] = [datetimeoffset]$Matches[1]
                            }
                        } elseif ($line -match "^(\S+Z) Completed .*\\([\w.-]+\.Tests\.ps1) in \d+ms$") {
                            $name = $Matches[2]
                            # First start through last completion includes harness overhead
                            # and recurring retries without counting attempts as extra files.
                            if ($starts[$name]) {
                                $seconds[$name] = ([datetimeoffset]$Matches[1] - $starts[$name]).TotalSeconds
                            }
                        }
                    }
                } finally {
                    $reader.Dispose()
                }
            }
            if (-not $seconds.Count) {
                throw "No file timings found in run $id."
            }
            Write-Host "Run $id supplied $($seconds.Count) file timings."
            foreach ($name in $seconds.Keys) {
                $samples[$name] += @($seconds[$name])
            }
        } finally {
            $zip.Dispose()
        }
    } finally {
        Remove-Item -LiteralPath $archive.FullName
    }
}

$timings = foreach ($name in $samples.Keys | Sort-Object) {
    $values = @($samples[$name] | Sort-Object)
    $middle = [int][math]::Floor($values.Count / 2)
    $median = ($values[$middle] + $values[$values.Count - 1 - $middle]) / 2
    [pscustomobject]@{
        File    = $name
        Seconds = [math]::Max(1, [int][math]::Round($median))
    }
}
# CSV files have no Git line-ending conversion. Keep refreshes portable.
$lines = $timings | ConvertTo-Csv -UseQuotes AsNeeded
$csv = ($lines -join [char]10) + [char]10
$splatOutput = @{
    LiteralPath = $Path
    Value       = $csv
    NoNewline   = $true
    Encoding    = "utf8NoBOM"
}
Set-Content @splatOutput
