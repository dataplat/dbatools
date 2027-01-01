function Get-DbaPrivilege {
    <#
    .SYNOPSIS
        Retrieves Windows security privileges critical for SQL Server performance from target computers.

    .DESCRIPTION
        Audits six Windows privileges that directly impact SQL Server performance and functionality: Lock Pages in Memory, Instant File Initialization, Logon as Batch, Generate Security Audits, Logon as a Service, and Create Global Objects. These privileges are essential for SQL Server service accounts to achieve optimal performance and proper operation.

        Use this to verify that SQL Server service accounts have the necessary Windows privileges configured, troubleshoot performance issues related to missing privileges, or audit security configurations across your SQL Server environment. The function exports the local security policy using secedit and parses the results to show which users and groups hold these critical privileges.

        Requires Local Admin rights on destination computer(s).

    .PARAMETER ComputerName
        Specifies the target computer names where you want to audit Windows privileges. Accepts multiple computer names for bulk privilege auditing.
        Use this to check privilege configurations on SQL Server host machines, especially when troubleshooting performance issues related to missing Lock Pages in Memory or Instant File Initialization rights.

    .PARAMETER Credential
        Credential object used to connect to the computer as a different user.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .NOTES
        Tags: Privilege, OS, Security
        Author: Klaas Vandenberghe (@PowerDBAKlaas)

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Get-DbaPrivilege

    .OUTPUTS
        PSCustomObject

        Returns one object per unique user or group found across the six Windows security privileges being audited.

        Properties:
        - ComputerName: The name of the computer where the privilege audit was performed
        - User: The user or group account name; converted from SID to account name if applicable
        - LogonAsBatch: Boolean indicating if the user has SeBatchLogonRight privilege
        - InstantFileInitialization: Boolean indicating if the user has SeManageVolumePrivilege (Instant File Initialization)
        - LockPagesInMemory: Boolean indicating if the user has SeLockMemoryPrivilege
        - GenerateSecurityAudit: Boolean indicating if the user has SeAuditPrivilege
        - LogonAsAService: Boolean indicating if the user has SeServiceLogonRight privilege
        - CreateGlobalObjects: Boolean indicating if the user has SeCreateGlobalPrivilege (required by some backup agents)

    .EXAMPLE
        PS C:\> Get-DbaPrivilege -ComputerName sqlserver2014a

        Gets the local privileges on computer sqlserver2014a.

    .EXAMPLE
        PS C:\> 'sql1','sql2','sql3' | Get-DbaPrivilege

        Gets the local privileges on computers sql1, sql2 and sql3.

    .EXAMPLE
        PS C:\> Get-DbaPrivilege -ComputerName sql1,sql2 | Out-GridView

        Gets the local privileges on computers sql1 and sql2, and shows them in a grid view.

    #>
    [CmdletBinding()]
    param (
        [parameter(ValueFromPipeline)]
        [Alias("cn", "host", "Server")]
        [DbaInstanceParameter[]]$ComputerName = $env:COMPUTERNAME,
        [PSCredential]$Credential,
        [switch]$EnableException
    )

    begin {
        $ResolveSIDToAccountName = @"
function Convert-SIDToUserName ([string] `$SID ) {
    try {
        `$objSID = New-Object System.Security.Principal.SecurityIdentifier (`$SID)
        `$objUser = `$objSID.Translate([System.Security.Principal.NTAccount])
        `$objUser.Value
    } catch {
        `$SID
    }
}
"@

        $ComputerName = $ComputerName.ComputerName | Select-Object -Unique

    }
    process {
        foreach ($computer in $ComputerName) {
            # Invoke-Command2 executes on the local computer under the process identity and ignores
            # -Credential, so the connectivity test has to authenticate the same way: with the
            # credential only for remote targets. Otherwise a credential that is valid on the remote
            # computers of a mixed list but not locally would reject the local computer although the
            # actual operation would succeed. Without a credential the implicit identity is used,
            # which fails when it cannot authenticate to the target - for example when the caller
            # itself runs in a remoting session with a network logon token (double hop).
            $useCredentialForPreflight = $Credential -and -not ([DbaInstanceParameter]$computer).IsLocalHost
            try {
                if ($useCredentialForPreflight) {
                    $null = Test-PSRemoting -ComputerName $Computer -Credential $Credential -EnableException
                } else {
                    $null = Test-PSRemoting -ComputerName $Computer -EnableException
                }
            } catch {
                if ($useCredentialForPreflight) {
                    Stop-Function -Message "Failure on $computer" -ErrorRecord $_ -Continue
                } else {
                    Stop-Function -Message "Failure on $computer. If this session itself runs in a remote session (for example via WinRM or Ansible), its network logon cannot authenticate to $computer (double hop). Pass -Credential or connect with an authentication that supports delegation, like CredSSP." -ErrorRecord $_ -Continue
                }
            }

            try {
                Write-Message -Level Verbose -Message "Exporting Privileges on $computer and cleaning up temporary files"
                $privData = Invoke-Command2 -Raw -ComputerName $computer -Credential $Credential -ArgumentList $ResolveSIDToAccountName -ScriptBlock {
                    param ($ResolveSIDToAccountName)
                    . ([ScriptBlock]::Create($ResolveSIDToAccountName))

                    $temp = ([System.IO.Path]::GetTempPath()).TrimEnd("")
                    # A random token keeps the file apart from the one of another run against the same computer.
                    $cfgFile = "$temp\secpolByDbatools-$(Get-Random).cfg"
                    $cleanupError = $null
                    try {
                        secedit /export /cfg $cfgFile > $null
                        if ($LASTEXITCODE -ne 0) {
                            throw "secedit /export failed with exit code $LASTEXITCODE"
                        }
                        $CFG = Get-Content -LiteralPath $cfgFile -Force -ErrorAction Stop
                    } finally {
                        # A failed export can leave no file, so only a file that exists is removed. A failure to remove it is
                        # kept here and reported below, after a successful export, so that it cannot replace an error of the
                        # export or of the read.
                        if (Test-Path -LiteralPath $cfgFile) {
                            $splatRemoveCfgFile = @{
                                LiteralPath   = $cfgFile
                                Force         = $true
                                ErrorAction   = "SilentlyContinue"
                                ErrorVariable = "cleanupError"
                            }
                            Remove-Item @splatRemoveCfgFile
                        }
                    }
                    if ($cleanupError) {
                        # The caller sees the error of Remove-Item, as for any other error of this script block.
                        Write-Error -ErrorRecord $cleanupError[0]
                    }

                    $blEntries = $CFG | Where-Object { $_ -like "SeBatchLogonRight*" }
                    $bl = if ($null -ne $blEntries) {
                        $blEntries.Substring(20).Split(",") | ForEach-Object {
                            if ($_ -match '^\*S-') {
                                <# DO NOT use Write-Message as this is inside of a script block #>
                                Convert-SIDToUserName -SID $_.TrimStart('*')
                            } else {
                                $_
                            }
                        }
                    }

                    $ifiEntries = $CFG | Where-Object { $_ -like 'SeManageVolumePrivilege*' }
                    $ifi = if ($null -ne $ifiEntries) {
                        $ifiEntries.Substring(26).Split(",") | ForEach-Object {
                            if ($_ -match '^\*S-') {
                                <# DO NOT use Write-Message as this is inside of a script block #>
                                Convert-SIDToUserName -SID $_.TrimStart('*')
                            } else {
                                $_
                            }
                        }
                    }

                    $lpimEntries = $CFG | Where-Object { $_ -like 'SeLockMemoryPrivilege*' }
                    $lpim = if ($null -ne $lpimEntries) {
                        $lpimEntries.Substring(24).Split(",") | ForEach-Object {
                            if ($_ -match '^\*S-') {
                                <# DO NOT use Write-Message as this is inside of a script block #>
                                Convert-SIDToUserName -SID $_.TrimStart('*')
                            } else {
                                $_
                            }
                        }
                    }

                    $gsaEntries = $CFG | Where-Object { $_ -like 'SeAuditPrivilege*' }
                    $gsa = if ($null -ne $gsaEntries) {
                        $gsaEntries.Substring(19).Split(",") | ForEach-Object {
                            if ($_ -match '^\*S-') {
                                <# DO NOT use Write-Message as this is inside of a script block #>
                                Convert-SIDToUserName -SID $_.TrimStart('*')
                            } else {
                                $_
                            }
                        }
                    }

                    $losEntries = $CFG | Where-Object { $_ -like "SeServiceLogonRight*" }
                    $los = if ($null -ne $losEntries) {
                        $losEntries.Substring(22).split(",") | ForEach-Object {
                            if ($_ -match '^\*S-') {
                                <# DO NOT use Write-Message as this is inside of a script block #>
                                Convert-SIDToUserName -SID $_.TrimStart('*')
                            } else {
                                $_
                            }
                        }
                    }

                    $cgoEntries = $CFG | Where-Object { $_ -like "SeCreateGlobalPrivilege*" }
                    $cgo = if ($null -ne $cgoEntries) {
                        $cgoEntries.Substring(26).Split(",") | ForEach-Object {
                            if ($_ -match '^\*S-') {
                                <# DO NOT use Write-Message as this is inside of a script block #>
                                Convert-SIDToUserName -SID $_.TrimStart('*')
                            } else {
                                $_
                            }
                        }
                    }

                    [PSCustomObject]@{
                        BatchLogon                = $bl
                        InstantFileInitialization = $ifi
                        LockPagesInMemory         = $lpim
                        GenerateSecurityAudit     = $gsa
                        LogonAsAService           = $los
                        CreateGlobalObjects       = $cgo
                    }
                }

                $bl   = @($privData.BatchLogon)
                $ifi  = @($privData.InstantFileInitialization)
                $lpim = @($privData.LockPagesInMemory)
                $gsa  = @($privData.GenerateSecurityAudit)
                $los  = @($privData.LogonAsAService)
                $cgo  = @($privData.CreateGlobalObjects)

                Write-Message -Level Verbose -Message "Getting Batch Logon Privileges on $computer"
                if ($bl.count -eq 0) {
                    Write-Message -Level Verbose -Message "No users with Batch Logon Rights on $computer"
                }

                Write-Message -Level Verbose -Message "Getting Instant File Initialization Privileges on $computer"
                if ($ifi.count -eq 0) {
                    Write-Message -Level Verbose -Message "No users with Instant File Initialization Rights on $computer"
                }

                Write-Message -Level Verbose -Message "Getting Lock Pages in Memory Privileges on $computer"
                if ($lpim.count -eq 0) {
                    Write-Message -Level Verbose -Message "No users with Lock Pages in Memory Rights on $computer"
                }

                Write-Message -Level Verbose -Message "Getting Generate Security Audits Privileges on $computer"
                if ($gsa.count -eq 0) {
                    Write-Message -Level Verbose -Message "No users with Generate Security Audits Rights on $computer"
                }

                Write-Message -Level Verbose -Message "Getting Logon as a service Privileges on $computer"
                if ($los.count -eq 0) {
                    Write-Message -Level Verbose -Message "No users with Logon as a service Rights on $computer"
                }

                Write-Message -Level Verbose -Message "Getting Create Global Objects Privileges on $computer"
                if ($cgo.count -eq 0) {
                    Write-Message -Level Verbose -Message "No users with Create Global Objects Rights on $computer"
                }

                $users = @() + $bl + $ifi + $lpim + $gsa + $los + $cgo | Select-Object -Unique
                $users | ForEach-Object {
                    [PSCustomObject]@{
                        ComputerName              = $computer
                        User                      = $_
                        LogonAsBatch              = $bl -contains $_
                        InstantFileInitialization = $ifi -contains $_
                        LockPagesInMemory         = $lpim -contains $_
                        GenerateSecurityAudit     = $gsa -contains $_
                        LogonAsAService           = $los -contains $_
                        CreateGlobalObjects       = $cgo -contains $_
                    }
                }

            } catch {
                Stop-Function -Continue -Message "Failure" -ErrorRecord $_ -Target $computer
            }
        }
    }
}
