function Invoke-DbaXEReplay {
    <#
    .SYNOPSIS
        Replays SQL queries captured in Extended Event files against target SQL Server instances

    .DESCRIPTION
        This command replays SQL workloads captured in Extended Event files against one or more target SQL Server instances for performance testing and load simulation. It extracts SQL statements from Extended Event data piped from Read-DbaXEFile and executes them sequentially against your specified targets.

        The function works by collecting SQL queries from the Extended Event stream, writing them to a temporary SQL file with proper batch separators, then executing the file using sqlcmd to ensure batches run correctly. This approach allows you to replay production workloads in test environments to validate performance changes, test capacity, or troubleshoot query behavior under realistic conditions.

        The queries go to a temporary staging file while the events arrive, and are copied into the file that sqlcmd reads when the last event has arrived. The staging file is removed as soon as it is closed, and the file for sqlcmd after the replay, also when the replay fails. When the command that sends the events stops with a terminating error, the staging file is removed when PowerShell releases it, on Windows at the latest when PowerShell ends. A query that cannot be written to the staging file stops the command before anything is replayed.

        By default, it processes sql_batch_completed and rpc_completed events, but you can filter to specific event types. The replay maintains the original SQL structure while allowing you to redirect the workload to different databases or instances as needed.

    .PARAMETER SqlInstance
        Target SQL Server(s)

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

        The replay itself runs in sqlcmd, which logs in with the user name of the credential (-U) and gets the password through the environment variable SQLCMDPASSWORD of the sqlcmd process, so that it never shows on the command line of sqlcmd and never enters the environment of the PowerShell session. That is SQL Server Authentication.

    .PARAMETER Database
        Sets the initial database context for the replayed SQL statements. This determines which database sqlcmd connects to before executing the captured queries.
        Use this when you need to replay workloads in a specific database context, especially when the captured queries don't include explicit database references.

    .PARAMETER Event
        Filters which Extended Event types to replay from the input stream. Defaults to sql_batch_completed and rpc_completed events.
        Use this to replay only specific event types when you want to test particular workload patterns or exclude certain query types from the replay.

    .PARAMETER Raw
        Shows all sqlcmd output immediately without cleanup or formatting. By default, results are collected, cleaned, and filtered for readability.
        Use this when you need to see complete sqlcmd output including headers and formatting, or when troubleshooting query execution issues during replay.

    .PARAMETER InputObject
        Accepts Extended Event objects from Read-DbaXEFile or Read-DbaXESession containing captured SQL statements for replay.
        This is typically piped from Read-DbaXEFile when processing Extended Event files or from Read-DbaXESession for live session data.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: ExtendedEvent, XE, XEvent
        Author: Chrissy LeMaire (@cl), netnerds.net

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Invoke-DbaXEReplay

    .OUTPUTS
        System.String

        Returns the output from sqlcmd execution. The exact content depends on the SQL queries being replayed.

        When -Raw is specified, the output of sqlcmd is returned unmodified, including headers and formatting lines. The error output of sqlcmd is not part of it, see below.

        When -Raw is not specified, every line is trimmed, and empty lines and lines with a run of 84 or more dashes, which sqlcmd writes under the header of a wide column, are left out. Every other line stays, also the underline of a narrower column: in the output of sqlcmd it cannot be told apart from a result row or a message made of dashes.

        If a replayed batch fails, the error message from sqlcmd is returned as a string. If no output is produced by the queries, nothing is returned.

        If sqlcmd cannot run the replay at all and exits with a code other than 0, for example because it cannot connect to the instance or open the database, the command writes a warning with the exit code and the reason sqlcmd gave (its error output, or else the last lines of its output), or throws with -EnableException.

    .EXAMPLE
        PS C:\> Read-DbaXEFile -Path C:\temp\sample.xel | Invoke-DbaXEReplay -SqlInstance sql2017

        Replays the sql_batch_completed and rpc_completed events of sample.xel on sql2017, in the default database of the login.

    .EXAMPLE
        PS C:\> Read-DbaXEFile -Path C:\temp\sample.xel | Invoke-DbaXEReplay -SqlInstance sql2017 -Database planning -Event sql_batch_completed

        Sets the *initial* database to planning then runs only sql_batch_completed against sql2017.

    .EXAMPLE
        PS C:\> Read-DbaXEFile -Path C:\temp\sample.xel | Invoke-DbaXEReplay -SqlInstance sql2017, sql2016

        Replays the sql_batch_completed and rpc_completed events of sample.xel on sql2017 and on sql2016, in the default database of the login.


    #>
    [Cmdletbinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute("PSUseOutputTypeCorrectly", "", Justification = "PSSA Rule Ignored by BOH")]
    param (
        [Parameter(Mandatory)]
        [DbaInstance[]]$SqlInstance,
        [PSCredential]$SqlCredential,
        [string[]]$Database,
        [string[]]$Event = @("sql_batch_completed", "rpc_completed"),
        [Parameter(Mandatory, ValueFromPipeline)]
        [object]$InputObject,
        [switch]$Raw,
        [switch]$EnableException
    )

    begin {
        # Set before anything can stop, so that the cleanup in the end block never sees a variable of the caller.
        $filename = $null
        $stagingWriter = $null
        #Variable marked as unused by PSScriptAnalyzer
        #$querycolumns = 'statement', 'batch_text'

        $sqlcmdCommand = Get-Command -Name sqlcmd -CommandType Application -ErrorAction Ignore | Select-Object -First 1
        if (-not $sqlcmdCommand) {
            Stop-Function -Message "sqlcmd is not installed. Please install the SQL Server Command Line Utilities."
            return
        }
        $sqlcmdPath = $sqlcmdCommand.Path

        function Join-SqlcmdArgument {
            # Builds the command line of sqlcmd from single arguments, so that sqlcmd gets them back as they were: the C
            # runtime of the ODBC sqlcmd, the Go sqlcmd and .NET on Linux and macOS all split it by the same rules. An
            # argument with a space, a tab or a quote goes in quotes, a quote inside it gets a backslash, and the
            # backslashes right before such a quote or before the closing quote are doubled.
            param (
                [string[]]$Argument
            )
            $quote = [char]34
            $backslash = [char]92
            $parts = foreach ($item in $Argument) {
                if ($item.Length -gt 0 -and $item.IndexOfAny([char[]]@([char]32, [char]9, $quote)) -lt 0) {
                    $item
                    continue
                }
                $builder = New-Object System.Text.StringBuilder
                $null = $builder.Append($quote)
                $backslashCount = 0
                foreach ($character in $item.ToCharArray()) {
                    if ($character -eq $backslash) {
                        $backslashCount++
                        continue
                    }
                    if ($character -eq $quote) {
                        $null = $builder.Append($backslash, 2 * $backslashCount + 1)
                    } elseif ($backslashCount -gt 0) {
                        $null = $builder.Append($backslash, $backslashCount)
                    }
                    $null = $builder.Append($character)
                    $backslashCount = 0
                }
                if ($backslashCount -gt 0) {
                    $null = $builder.Append($backslash, 2 * $backslashCount)
                }
                $null = $builder.Append($quote)
                $builder.ToString()
            }
            $parts -join " "
        }

        # The statements go to a staging file that is removed as soon as it is closed. PowerShell does not run the end block
        # of a command whose upstream command fails, so a replay file written here and in the process block stayed in the
        # temp folder then, with the captured statements in it (#10926). A clean block, which would run, cannot be parsed
        # by Windows PowerShell. The staging file is closed when .NET collects its stream, on Windows at the latest when
        # the process ends, and the operating system removes it then. In memory, the statements of a long capture could
        # exceed what .NET can hold. No other process can open the staging file, so the end block copies it into the
        # replay file that sqlcmd reads.
        try {
            $stagingPath = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "dbatools-replay-$(Get-Random).staging")
            $stagingShare = [System.IO.FileShare]::Read -bor [System.IO.FileShare]::Delete
            $stagingStream = New-Object System.IO.FileStream($stagingPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::ReadWrite, $stagingShare, 65536, [System.IO.FileOptions]::DeleteOnClose)
            $stagingWriter = New-Object System.IO.StreamWriter($stagingStream, (New-Object System.Text.UTF8Encoding($false)))
        } catch {
            Stop-Function -Message "Could not create the staging file for the statements in $([System.IO.Path]::GetTempPath())." -ErrorRecord $_
            return
        }
    }
    process {
        if (Test-FunctionInterrupt) { return }
        # return, not continue: the process block is no loop, so a continue would leave the command and end the pipeline
        # of the caller at the first event that is not in -Event, before the end block replays anything.
        if ($InputObject.Name -notin $Event) {
            return
        }

        # A statement that cannot be staged stops the replay. Without it, the end block would replay a workload that misses it.
        try {
            if ($InputObject.statement) {
                if ($InputObject.statement -notmatch "ALTER EVENT SESSION") {
                    $stagingWriter.Write("$($InputObject.statement)`r`nGO`r`n")
                }
            } else {
                if ($InputObject.batch_text -notmatch "ALTER EVENT SESSION") {
                    $stagingWriter.Write("$($InputObject.batch_text)`r`nGO`r`n")
                }
            }
        } catch {
            Stop-Function -Message "Could not write a statement to the staging file, so nothing is replayed." -ErrorRecord $_ -Target $InputObject
            return
        }
    }
    end {
        # The replay file holds the captured statements, so it is removed in the finally, also when the replay stops
        # early or throws under -EnableException.
        try {
            if (Test-FunctionInterrupt) { return }

            # The random part keeps two replays that start in the same minute from sharing one file. Path.Combine and not a
            # backslash: on Linux and macOS the file methods of .NET below keep a backslash as a character of the file name.
            $timestamp = (Get-Date -Format yyyyMMddHHmm)
            $filename = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "dbatools-replay-$timestamp-$(Get-Random).sql")

            # The file starts with the byte order mark of UTF-8. Without a mark every sqlcmd reads the file in an encoding
            # of its own: the ODBC sqlcmd in the ANSI code page, the Go sqlcmd as UTF-8. Add-Content writes the ANSI code page
            # in Windows PowerShell and UTF-8 without a mark in PowerShell 7, so one of the two would break the characters
            # outside ASCII. With the mark the ODBC sqlcmd 17 and 18 and the Go sqlcmd all read the file as UTF-8. The Go
            # sqlcmd does not know the -f option, so the code page cannot be passed instead.
            # The mark comes first, then the bytes of the staging file, which holds the statements as UTF-8 without a mark.
            try {
                $stagingWriter.Flush()
                $replayStream = New-Object System.IO.FileStream($filename, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
                try {
                    $byteOrderMark = (New-Object System.Text.UTF8Encoding($true)).GetPreamble()
                    $replayStream.Write($byteOrderMark, 0, $byteOrderMark.Length)
                    $stagingWriter.BaseStream.Position = 0
                    $stagingWriter.BaseStream.CopyTo($replayStream)
                } finally {
                    $replayStream.Dispose()
                }
            } catch {
                Stop-Function -Message "Could not write the replay file $filename, so nothing is replayed." -ErrorRecord $_ -Target $filename
                return
            }

            foreach ($instance in $SqlInstance) {
                try {
                    $server = Connect-DbaInstance -SqlInstance $instance -SqlCredential $SqlCredential
                } catch {
                    Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $instance -Continue
                }


                # The file is replayed once per database context. Without -Database, sqlcmd runs it once in the
                # default database of the login, which is what the command always did.
                $databaseContexts = $Database
                if (-not $databaseContexts) {
                    $databaseContexts = @($null)
                }

                foreach ($databaseContext in $databaseContexts) {
                    $sqlcmdArguments = @("-S", "$instance", "-i", $filename)
                    if ($databaseContext) {
                        $sqlcmdArguments += "-d", $databaseContext
                    }
                    if (Test-Bound -ParameterName SqlCredential) {
                        $sqlcmdArguments += "-U", $SqlCredential.UserName
                    }
                    # The ODBC sqlcmd 18 encrypts and validates the certificate of the server by default, so it refuses a
                    # server whose certificate the connection of dbatools trusts, for example by sql.connection.trustcert.
                    # -C makes sqlcmd trust it as well; the ODBC sqlcmd 17 and the Go sqlcmd know -C too.
                    if ($server.ConnectionContext.TrustServerCertificate) {
                        $sqlcmdArguments += "-C"
                    }

                    $replayTarget = "$instance"
                    if ($databaseContext) {
                        $replayTarget += " in database $databaseContext"
                    }

                    # sqlcmd runs as a process of its own, and with -SqlCredential the password goes into the environment of
                    # that process only, as SQLCMDPASSWORD, which sqlcmd reads for -U. With -P on the command line every user
                    # of the computer could read it from the process list, and in the environment of this process every
                    # runspace sees it: two replays at the same time started sqlcmd with the password of each other.
                    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
                    $startInfo.FileName = $sqlcmdPath
                    $startInfo.Arguments = Join-SqlcmdArgument -Argument $sqlcmdArguments
                    $startInfo.UseShellExecute = $false
                    $startInfo.CreateNoWindow = $true
                    $startInfo.RedirectStandardOutput = $true
                    $startInfo.RedirectStandardError = $true
                    if (Test-Bound -ParameterName SqlCredential) {
                        $startInfo.EnvironmentVariables["SQLCMDPASSWORD"] = $SqlCredential.GetNetworkCredential().Password
                    }
                    # A Go sqlcmd built with Go 1.23 or later refuses a server certificate with a negative serial number,
                    # also with -C, because the TLS handshake of Go parses the certificate also when it does not validate it.
                    # SQL Server makes a certificate of its own when none is configured, and before SQL Server 2019 CU32 and
                    # 2022 CU18 its random serial number can be negative: in the containers of SQL Server 2019 CU18 on Linux
                    # about every second start gave one, and the replay failed with "x509: negative serial number" against a
                    # server that the connection of dbatools accepts. x509negativeserial=1 in GODEBUG lets the Go sqlcmd read
                    # such a certificate again. Only with -C, where the certificate is not validated anyway, and only for the
                    # sqlcmd process. A setting of the caller wins; the ODBC sqlcmd does not read GODEBUG.
                    if ($server.ConnectionContext.TrustServerCertificate) {
                        $goDebug = $startInfo.EnvironmentVariables["GODEBUG"]
                        if (-not $goDebug) {
                            $startInfo.EnvironmentVariables["GODEBUG"] = "x509negativeserial=1"
                        } elseif ($goDebug -notmatch "(^|,)\s*x509negativeserial=") {
                            $startInfo.EnvironmentVariables["GODEBUG"] = "$goDebug,x509negativeserial=1"
                        }
                    }

                    if ($Raw) {
                        Write-Message -Message "Invoking XEReplay against $instance running on $($server.name) with raw output" -Level Verbose
                    } else {
                        Write-Message -Message "Invoking XEReplay against $instance running on $($server.name)" -Level Verbose
                    }
                    try {
                        $process = [System.Diagnostics.Process]::Start($startInfo)
                    } catch {
                        Stop-Function -Message "Could not start sqlcmd ($sqlcmdPath) to replay the file on $replayTarget." -ErrorRecord $_ -Target $instance -Continue
                    }

                    $replayFinished = $false
                    try {
                        # The error output is read in the background, so that neither of the two outputs can fill its pipe
                        # and stop sqlcmd while the other one is read.
                        $errorOutput = $process.StandardError.ReadToEndAsync()
                        # The last lines of the output, for the warning below. The array is cut back to ten lines whenever
                        # it reaches twenty.
                        $outputTail = @()
                        # sqlcmd underlines every column header with dashes as wide as the column. A result row or a message
                        # can be made of dashes as well, and the text of sqlcmd cannot tell them apart from an underline,
                        # after an empty cell or a message not even by its position. So only empty lines and lines with a
                        # run of 84 dashes, the underline of a wide column, are left out, as always.
                        while ($null -ne ($line = $process.StandardOutput.ReadLine())) {
                            $newline = $line.Trim()
                            if ($newline) {
                                $outputTail += $newline
                                if ($outputTail.Count -ge 20) {
                                    $outputTail = $outputTail[-10..-1]
                                }
                            }
                            if ($Raw) {
                                $line
                                continue
                            }
                            if ($newline -and $newline -notmatch "-{84}") {
                                "$newline"
                            }
                        }
                        $process.WaitForExit()
                        $replayFinished = $true
                        $exitCode = $process.ExitCode
                        $sqlcmdErrors = @($errorOutput.Result -split "\r?\n" | ForEach-Object { $PSItem.Trim() } | Where-Object { $PSItem })
                    } finally {
                        # A consumer that stops the pipeline early, as Select-Object -First does, ends the command here while
                        # sqlcmd still replays. Dispose only lets go of the process: sqlcmd went on with the remaining
                        # batches, or waited on its full output with its session and any transaction it had opened.
                        if (-not $replayFinished) {
                            try {
                                if (-not $process.HasExited) {
                                    $process.Kill()
                                    $null = $process.WaitForExit(10000)
                                }
                            } catch {
                                Write-Message -Level Verbose -Message "Could not stop sqlcmd after the replay on $replayTarget ended early: $_"
                            }
                        }
                        $process.Dispose()
                    }

                    # Errors of the replayed batches come back as messages in the output and leave the exit code at 0.
                    # An exit code other than 0 means sqlcmd could not run the replay at all, for example because it could
                    # not log in. The ODBC sqlcmd writes the reason to its error output only, the Go sqlcmd to its output, so
                    # the warning takes the error output or else the last lines of the output.
                    if ($exitCode -ne 0) {
                        $failureReason = $sqlcmdErrors
                        if (-not $failureReason) {
                            $failureReason = $outputTail | Select-Object -Last 10
                        }
                        Stop-Function -Message "sqlcmd could not replay the file on $replayTarget, exit code $exitCode. $($failureReason -join " ")" -Target $instance -Continue
                    }
                }
            }
        } finally {
            # Closing the staging file removes it.
            if ($stagingWriter) {
                $stagingWriter.Dispose()
            }
            # Removed with the file methods of .NET that wrote it, so that both see the same path on every platform.
            if ($filename) {
                try {
                    [System.IO.File]::Delete($filename)
                } catch {
                    Write-Message -Level Warning -Message "Could not remove the replay file $filename, which holds the replayed statements." -ErrorRecord $_ -Target $filename
                }
            }
        }
    }
}