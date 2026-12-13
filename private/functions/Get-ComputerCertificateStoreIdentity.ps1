function Get-ComputerCertificateStoreIdentity {
    # A computer can be reached by several names: a short name, a full name, an address or an alias. The names alone cannot tell
    # that a destination of Add-DbaComputerCertificate is the computer a certificate came from, so this asks the computer itself.
    # The name of the computer is not unique across domains, and a cloned computer that was not generalized keeps the MachineGuid
    # of its image, so both go into the identity. CurrentUser is a different store for every account, so its user goes in too.
    [CmdletBinding()]
    [OutputType([string])]
    param (
        [Parameter(Mandatory)]
        [DbaInstanceParameter]$ComputerName,
        [PSCredential]$Credential,
        [Parameter(Mandatory)]
        [string]$Store
    )

    $identityScript = {
        param (
            $Store
        )
        $machineGuid = $null
        $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey("LocalMachine", "Registry64")
        try {
            $cryptographyKey = $baseKey.OpenSubKey("SOFTWARE\Microsoft\Cryptography")
            if ($cryptographyKey) {
                $machineGuid = $cryptographyKey.GetValue("MachineGuid")
                $cryptographyKey.Close()
            }
        } finally {
            $baseKey.Close()
        }
        # Without the MachineGuid two computers of the same name in different domains would look the same
        if (-not $machineGuid) {
            throw "Could not read the MachineGuid of $env:COMPUTERNAME, so it cannot tell whether it is the source computer."
        }
        $identity = "$env:COMPUTERNAME|$machineGuid"
        if ($Store -eq "CurrentUser") {
            $identity += "|$([System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value)"
        }
        $identity
    }

    $splatIdentity = @{
        ComputerName = $ComputerName
        Credential   = $Credential
        ScriptBlock  = $identityScript
        ArgumentList = $Store
        ErrorAction  = "Stop"
        Raw          = $true
    }
    [string](Invoke-Command2 @splatIdentity)
}
