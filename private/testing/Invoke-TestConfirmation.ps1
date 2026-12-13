function Invoke-TestConfirmation {
<#
.SYNOPSIS
    Runs a command with a real confirmation prompt and changes the world while the prompt waits.

.DESCRIPTION
    Commands that read a resource, ask for confirmation and then act on it have a window in which
    the resource can change. This helper opens that window for real instead of mocking a step of
    the command: it runs the script in a new runspace whose host answers every confirmation prompt
    with Yes. Before the first answer the host runs the given programs, so the change happens while
    the command waits for its confirmation, exactly as it would when a user waits before answering.

    The runspace imports the dbatools.library and dbatools modules that are loaded in the caller.

.PARAMETER ScriptBlock
    The script to run. Pass -Confirm to the command under test, so that it prompts.

.PARAMETER Parameters
    Parameters for the script block, by name.

.PARAMETER Program
    The programs to run while the first prompt waits, in order. Every entry is a hashtable with
    FilePath and ArgumentList.

.OUTPUTS
    PSCustomObject with Output (the objects the script returned), Warnings (the warning messages),
    Errors (the error records) and PromptCount (how many confirmation prompts the host answered).

.EXAMPLE
    $splatConfirmation = @{
        ScriptBlock = { param($Name) Start-DbaLocalDbInstance -Name $Name -Confirm }
        Parameters  = @{ Name = "Test" }
        Program     = @{ FilePath = "SqlLocalDB.exe"; ArgumentList = "delete", "Test" }
    }
    Invoke-TestConfirmation @splatConfirmation

    Starts LocalDB instance Test, and deletes it while the confirmation prompt waits.
#>
    param (
        [Parameter(Mandatory)]
        [scriptblock]$ScriptBlock,
        [hashtable]$Parameters = @{ },
        [hashtable[]]$Program = @()
    )

    if (-not ("Dataplat.Dbatools.Testing.ConfirmationHost" -as [type])) {
        $hostSource = @"
using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Diagnostics;
using System.Globalization;
using System.Management.Automation;
using System.Management.Automation.Host;
using System.Security;
using System.Threading;

namespace Dataplat.Dbatools.Testing {
    // A host whose prompts for choice answer Yes, after running the queued programs once.
    public class ConfirmationHost : PSHost {
        private readonly Guid instanceId = Guid.NewGuid();
        private readonly ConfirmationHostUserInterface ui = new ConfirmationHostUserInterface();
        public override string Name { get { return "dbatools confirmation test host"; } }
        public override Version Version { get { return new Version(1, 0); } }
        public override Guid InstanceId { get { return instanceId; } }
        public override PSHostUserInterface UI { get { return ui; } }
        public override CultureInfo CurrentCulture { get { return Thread.CurrentThread.CurrentCulture; } }
        public override CultureInfo CurrentUICulture { get { return Thread.CurrentThread.CurrentUICulture; } }
        public override void SetShouldExit(int exitCode) { }
        public override void EnterNestedPrompt() { throw new NotSupportedException(); }
        public override void ExitNestedPrompt() { throw new NotSupportedException(); }
        public override void NotifyBeginApplication() { }
        public override void NotifyEndApplication() { }
        public void AddProgram(string fileName, string[] arguments) { ui.AddProgram(fileName, arguments); }
        public int PromptCount { get { return ui.PromptCount; } }
    }

    public class ConfirmationHostUserInterface : PSHostUserInterface {
        private readonly List<KeyValuePair<string, string[]>> programs = new List<KeyValuePair<string, string[]>>();
        public int PromptCount;

        public void AddProgram(string fileName, string[] arguments) {
            programs.Add(new KeyValuePair<string, string[]>(fileName, arguments));
        }

        public override int PromptForChoice(string caption, string message, Collection<ChoiceDescription> choices, int defaultChoice) {
            PromptCount++;
            foreach (KeyValuePair<string, string[]> program in programs) {
                List<string> quoted = new List<string>();
                foreach (string argument in program.Value) {
                    quoted.Add("\"" + argument.Replace("\"", "\\\"") + "\"");
                }
                ProcessStartInfo startInfo = new ProcessStartInfo(program.Key, string.Join(" ", quoted.ToArray()));
                startInfo.UseShellExecute = false;
                startInfo.CreateNoWindow = true;
                using (Process process = Process.Start(startInfo)) {
                    process.WaitForExit();
                }
            }
            programs.Clear();
            for (int i = 0; i < choices.Count; i++) {
                if (choices[i].Label.Replace("&", "") == "Yes") return i;
            }
            throw new InvalidOperationException("The prompt offers no Yes: " + message);
        }

        public override PSHostRawUserInterface RawUI { get { return null; } }
        public override string ReadLine() { throw new NotSupportedException(); }
        public override SecureString ReadLineAsSecureString() { throw new NotSupportedException(); }
        public override Dictionary<string, PSObject> Prompt(string caption, string message, Collection<FieldDescription> descriptions) { throw new NotSupportedException(); }
        public override PSCredential PromptForCredential(string caption, string message, string userName, string targetName) { throw new NotSupportedException(); }
        public override PSCredential PromptForCredential(string caption, string message, string userName, string targetName, PSCredentialTypes allowedCredentialTypes, PSCredentialUIOptions options) { throw new NotSupportedException(); }
        public override void Write(string value) { }
        public override void Write(ConsoleColor foregroundColor, ConsoleColor backgroundColor, string value) { }
        public override void WriteLine(string value) { }
        public override void WriteErrorLine(string value) { }
        public override void WriteDebugLine(string message) { }
        public override void WriteProgress(long sourceId, ProgressRecord record) { }
        public override void WriteVerboseLine(string message) { }
        public override void WriteWarningLine(string message) { }
    }
}
"@
        Add-Type -TypeDefinition $hostSource
    }

    $confirmationHost = New-Object Dataplat.Dbatools.Testing.ConfirmationHost
    foreach ($entry in $Program) {
        $confirmationHost.AddProgram($entry.FilePath, [string[]]@($entry.ArgumentList))
    }

    $libraryBase = (Get-Module dbatools.library | Select-Object -First 1).ModuleBase
    $modulePath = (Get-Module dbatools | Where-Object ModuleType -eq "Script" | Select-Object -First 1).Path
    $runspace = [runspacefactory]::CreateRunspace($confirmationHost)
    $runspace.Open()
    $powershell = [powershell]::Create()
    try {
        $powershell.Runspace = $runspace
        $importScript = {
            param ($LibraryBase, $ModulePath)
            Import-Module $LibraryBase
            Import-Module $ModulePath
        }
        $null = $powershell.AddScript($importScript.ToString()).AddArgument($libraryBase).AddArgument($modulePath)
        $null = $powershell.Invoke()
        if ($powershell.Streams.Error.Count -gt 0) {
            throw "Could not import dbatools into the confirmation runspace. $($powershell.Streams.Error[0])"
        }
        $powershell.Commands.Clear()
        $powershell.Streams.ClearStreams()

        $null = $powershell.AddScript($ScriptBlock.ToString()).AddParameters($Parameters)
        $output = $powershell.Invoke()
        [PSCustomObject]@{
            Output      = @($output)
            Warnings    = @($powershell.Streams.Warning | ForEach-Object { $PSItem.Message })
            Errors      = @($powershell.Streams.Error)
            PromptCount = $confirmationHost.PromptCount
        }
    } finally {
        $powershell.Dispose()
        $runspace.Dispose()
    }
}
