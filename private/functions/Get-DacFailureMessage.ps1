function Get-DacFailureMessage {
    <#
    .SYNOPSIS
        Internal function.

    .DESCRIPTION
        Returns the message for a dedicated admin connection (DAC) that a command could not open to decrypt passwords.

        The error of SQL Server alone does not say that a DAC was needed. A DAC that another session already uses fails with
        "An existing connection was forcibly closed by the remote host", a blocked DAC port with "The remote computer refused
        the network connection". The message names the DAC, what it needs, and the two ways to do without it: -ExcludePassword,
        or the configuration commands.passworddecryption.dac set to Local, which opens the DAC on the host of the instance.
        Stop-Function appends the error of SQL Server.

        This function is used by the following public functions:
        - Copy-DbaCredential
        - Copy-DbaDbMail
        - Copy-DbaLinkedServer
        - Export-DbaCredential
        - Export-DbaInstance
        - Export-DbaLinkedServer
        - Start-DbaMigration
        - Sync-DbaAvailabilityGroup

    .PARAMETER SqlInstance
        The instance the DAC was opened to, as the message shows it.

    .NOTES
        Tags: Connection, DAC
        Author: the dbatools team + Claude

        Website: https://dbatools.io
        Copyright: (c) 2018 by dbatools, licensed MIT
        License: MIT https://opensource.org/licenses/MIT

    .EXAMPLE
        Stop-Function -Message (Get-DacFailureMessage -SqlInstance $instance) -Category ConnectionError -ErrorRecord $_ -Target $instance

        Warns that the DAC to $instance could not be opened, followed by the error of SQL Server.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [object]$SqlInstance
    )

    "Could not open a dedicated admin connection (DAC) to $SqlInstance, which is needed to decrypt the passwords. SQL Server allows only one DAC at a time, and a DAC from another computer needs remote admin connections enabled on the instance (RemoteDacConnectionsEnabled) and the DAC port reachable from that computer. Use -ExcludePassword to skip the passwords, or read them over a DAC on the host of the instance through PowerShell remoting: Set-DbatoolsConfig -FullName commands.passworddecryption.dac -Value Local"
}
