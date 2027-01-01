# dbatools design rules

These rules make every dbatools command behave the same way: a user who knows one command knows how the others connect, select, fail and report, and a reviewer can check a change against one short list. Every rule comes from a defect that reached users.

**Who it is for.** People who write or review a command, and anyone who wants to know how dbatools keeps 730 commands consistent. [CLAUDE.md](CLAUDE.md) and [tests/CLAUDE.md](tests/CLAUDE.md) say the same for AI agents, in more detail.

**How to read it.** Each section answers one question you have while writing a command: the rule, why it exists, and an example in today's PowerShell. The rules describe behavior first, so they still hold if dbatools 3.0 becomes a C# module ([RFC #10103](https://github.com/dataplat/dbatools/issues/10103)).

**Status.** A first version. Not all of the code follows these rules yet.

## How do I connect to an instance?

**Rule.** Connect once per instance inside try/catch, so a failure skips only that instance. Hand the server object, not the name, to every inner command.

```powershell
foreach ($instance in $SqlInstance) {
    try {
        $server = Connect-DbaInstance -SqlInstance $instance -SqlCredential $SqlCredential
    } catch {
        Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $instance -Continue
    }

    $jobs = Get-DbaAgentJob -SqlInstance $server -Job $Job
}
```

**Why.** Connect-DbaInstance always throws. Without the try, one unreachable instance ends the command, also for every instance after it, whatever -EnableException says. An inner command that gets the name instead of `$server` opens a second connection.

**Versions and features.** SQL Server 2008 is the floor: Connect-DbaInstance refuses 2000 and 2005 ([#10813](https://github.com/dataplat/dbatools/issues/10813)), so -MinimumVersion makes sense only from 11 on, and code for 2000 and 2005 is dead. To ask whether a feature exists, ask for the feature, not for the version: Azure SQL Database reports version 18.

```powershell
if (-not (Test-DbaFeatureSupport -Server $server -Feature QueryStore)) {
    Stop-Function -Message "Query Store is not supported on $instance" -Target $instance -Continue
}
```

## How do I take SqlInstance and pipeline input together?

**Rule.** Accept both. In process, refuse a call with neither, fold -SqlInstance into `$InputObject`, then work on one object at a time.

```powershell
process {
    if (Test-Bound -Not SqlInstance, InputObject) {
        Stop-Function -Message "You must pipe in a database or specify a SqlInstance"
        return
    }
    if ($SqlInstance) {
        $splatGetDatabase = @{
            SqlInstance     = $SqlInstance
            SqlCredential   = $SqlCredential
            Database        = $Database
            ExcludeDatabase = $ExcludeDatabase
            EnableException = $EnableException
        }
        $InputObject += Get-DbaDatabase @splatGetDatabase
        $SqlInstance = $null
    }
    foreach ($db in $InputObject) {
        # the work, one object at a time
    }
}
```

**Why.** `+=` keeps what came through the pipeline; `=` drops it silently when both are given. The guard sits in process, because piped input is not bound yet in begin. Without a guard, a call with neither returns nothing and says nothing. Process runs once per piped object, but PowerShell sets a -SqlInstance given by name only once, so the `$null` after the lookup keeps it to one lookup per call. Without it, two piped databases would have the databases of -SqlInstance processed twice.

**EnableException.** The fold-in passes the caller's choice on and does not force it. Get-DbaDatabase gets the whole -SqlInstance list and handles each instance itself: without -EnableException it warns about an unreachable instance and goes on with the next one, with it it throws at the first failure, just as the command's own Stop-Function would. Forced to `$true`, the first unreachable instance would end Get-DbaDatabase and lose the databases of every following instance, and a catch in process has no loop to continue with (see [How do I report an error and stop?](#how-do-i-report-an-error-and-stop)).

## How do I select databases?

**Rule.** Let Get-DbaDatabase select them. Do not filter `$server.Databases` yourself.

```powershell
$splatUserDatabase = @{
    SqlInstance     = $server
    Database        = $Database
    ExcludeDatabase = $ExcludeDatabase
    ExcludeSystem   = $true
    OnlyAccessible  = $true
}
$databases = Get-DbaDatabase @splatUserDatabase
```

**Why.** Get-DbaDatabase is the one implementation of -Database, -ExcludeDatabase, system databases, accessibility and name comparison. A fix there reaches every command that delegates: since [#10964](https://github.com/dataplat/dbatools/issues/10964) it compares names as the server does, and the 84 commands that delegate got that fix for free.

**Names of new parameters.** Use the names Get-DbaDatabase uses: -ExcludeSystem and -ExcludeUser, not a ninth spelling. A -Pattern parameter is a regular expression, not SQL LIKE and not a wildcard.

## When do I use Test-Bound?

**Rule.** Use `Test-Bound` to decide whether to apply a setting. Check the value to decide what to set, whether a switch allows an action or which objects to change. `Test-Bound` checks for the parameter name in `$PSBoundParameters`. It returns true even when the value is `$false`, `0`, `$null` or an empty list.

In Set-DbaDbFileGroup, omitting -ReadOnly leaves the setting alone. Passing `-ReadOnly:$false` makes the filegroup writable. Both give `$ReadOnly` a false value, so the command checks whether the parameter was bound.

```powershell
if (Test-Bound ReadOnly) {
    $fgToModify.ReadOnly = $ReadOnly
}
```

**Why.** In Remove-DbaEndpoint, `-AllEndpoints:$false` is also bound, but only a true `$AllEndpoints` allows the command to act on every endpoint. Otherwise, when using -SqlInstance, require an endpoint name. With `-Endpoint $null`, the old check accepted the bound parameter and Get-DbaEndpoint returned every endpoint ([#11022](https://github.com/dataplat/dbatools/pull/11022)).

## How do I handle a filter that names nothing?

**Rule.** A filter the caller gave limits the work, whatever its value. For an optional filter, use both checks. Use `Test-Bound` to distinguish an omitted filter from an empty one, then check whether the filter contains a usable name. When a given filter names nothing, a command that changes something changes nothing and warns.

```powershell
begin {
    if ((Test-Bound -ParameterName ServerRole) -and -not ($ServerRole | Where-Object { $PSItem })) {
        Stop-Function -Message "-ServerRole names no server role, so no membership is changed"
        return
    }
}
process {
    if (Test-FunctionInterrupt) { return }
    # the work
}
```

**Why.** `if ($ServerRole)` is false for `$null`, an empty string, an empty list, a list with a single `$null` and the number 0 in an `[object[]]` parameter. An array with two or more elements evaluates to true even if every element is empty. That is why the example checks the individual names.

Get-DbaLogin, Get-DbaServerRole, Get-DbaAgentJob and Get-DbaDatabase can return every object when passed an empty filter. A variable that a lookup left empty is the usual way in. Add-DbaServerRoleMember and Remove-DbaServerRoleMember with an empty -ServerRole changed the membership of every server role, sysadmin included ([#10997](https://github.com/dataplat/dbatools/issues/10997)). Copy-DbaLogin -OutFile with -Login 0, or with a login that does not exist, wrote every other login with its password hash to the file ([#10994](https://github.com/dataplat/dbatools/issues/10994)). A first version of the Stop-DbaProcess fix killed every other user session for an empty -ExcludeSpid ([#10986](https://github.com/dataplat/dbatools/issues/10986)).

## How do I compare names?

**Rule.** Compare names of SQL Server objects the way the server compares them: with the comparer of the server, and for the objects inside a database with the comparer of that database. Filter the enumerated collection, and skip the instance when there is no comparer.

```powershell
try {
    $nameComparer = $server.GetStringComparer()
} catch {
    Stop-Function -Message "Could not get the string comparer of $instance to match the names of the logins" -ErrorRecord $_ -Target $instance -Continue
}

if ($Login) {
    $splatLoginFilter = @{
        Property = "Name"
        In       = $true
        Value    = $Login
        Comparer = $nameComparer
    }
    $serverLogins = $server.Logins | Compare-DbaCollationSensitiveObject @splatLoginFilter
}
```

**Why.** On a server with a case sensitive collation, Sales and sales are two databases. PowerShell's -eq, -in, -contains and hashtables ignore case, so a command matched both, or the wrong one: Get-DbaLogin returned dbatoolsci_CaseOps and dbatoolsci_caseops for one name ([#10982](https://github.com/dataplat/dbatools/issues/10982)). -ceq is no fix either: on a case-insensitive server it misses names the server finds. The SMO indexer finds the right object but keeps the caller's spelling, so `$server.Databases["MASTER"].Name` is MASTER ([#10964](https://github.com/dataplat/dbatools/issues/10964)).

**Fail closed.** Without a comparer the command cannot know which object was meant, so it skips the instance with a warning rather than act on objects nobody asked for.

**Names inside a database.** Schemas, tables, users and the other objects of a database follow the collation of the database, which can differ from the collation of the server. `$db.GetStringComparer()` compares as the database does: on a server that ignores case, a database with a case sensitive collation holds the schemas Sales and sales side by side.

**Not every name.** Names that SQL Server does not own, such as computer names and file paths, keep PowerShell's comparison.

## How do I run T-SQL in a database?

**Rule.** Name the database in the call. Never move the caller's connection with USE, and when SMO moves it, put it back in a finally.

Three calls leave the caller's connection where it was:

```powershell
$rows = $db.Query("SELECT name FROM sys.objects WHERE is_ms_shipped = 0")
$rows = $server.Query($sql, $db.Name)

$splatQuery = @{
    SqlInstance = $server
    Database    = $db.Name
    Query       = $sql
}
$rows = Invoke-DbaQuery @splatQuery
```

When the result is not needed, assign it to `$null`. For a statement without a result set, Query() returns null, and 45 commands passed that null on into their output ([#10798](https://github.com/dataplat/dbatools/issues/10798), now checked by a test):

```powershell
$null = $db.Query("ALTER DATABASE CURRENT SET AUTO_CLOSE OFF")
```

Enumerating database-level collections such as Views, Tables or Users moves the connection of the server object. Read the current database first and restore it in a finally:

```powershell
$callerDatabase = $server.ConnectionContext.CurrentDatabase
try {
    foreach ($db in $databases) {
        $views = $db.Views
    }
} finally {
    Restore-DatabaseContext -Server $server -Database $callerDatabase
}
```

**Why.** The server object belongs to the caller. SMO's database-scoped calls issue a USE on its connection and never move back, so the caller's next statement ran in the wrong database ([#10555](https://github.com/dataplat/dbatools/issues/10555)). Azure SQL Database refuses USE altogether.

## How do I put names and values into T-SQL?

**Rule.** Let SMO build the statement where it can. Where you build T-SQL yourself, put names in brackets with every `]` doubled, and pass values as parameters. Where a parameter is impossible, as in DDL, write the value as `N'...'` with every apostrophe doubled.

```powershell
$escapedDatabase = $db.Name.Replace("]", "]]")
$sql = "ALTER DATABASE [$escapedDatabase] SET READ_ONLY WITH NO_WAIT"

$splatJobQuery = @{
    SqlInstance  = $server
    Database     = "msdb"
    Query        = "SELECT job_id FROM dbo.sysjobs WHERE name = @jobName"
    SqlParameter = @{ jobName = $jobName }
}
$jobRow = Invoke-DbaQuery @splatJobQuery

$escapedCredential = $credentialName.Replace("]", "]]")
$escapedIdentity = $identity.Replace("'", "''")
$sql = "CREATE CREDENTIAL [$escapedCredential] WITH IDENTITY = N'$escapedIdentity'"
```

Inside T-SQL, QUOTENAME() does the same for names.

**Why.** An apostrophe in a login name broke the script that Export-DbaLogin wrote, because the name went into string literals without doubling ([#10990](https://github.com/dataplat/dbatools/issues/10990)). A `]` does the same to a name in brackets; both are open doors for injection. Without the N, a varchar literal maps characters outside the code page of the server to other characters, and the statement acts on another object.

**Secrets.** A password never goes into Write-Message, a log file, a command line or a temporary file ([#10992](https://github.com/dataplat/dbatools/issues/10992)).

## How do I report an error and stop?

**Rule.** Fail with Stop-Function, then stop working. A command never lets a `throw`, `Write-Error` or `Write-Warning` escape; a warning that is no failure goes through `Write-Message -Level Warning`.

Stop-Function behaves in two ways. Without -EnableException it warns: with -Continue it runs `continue`, otherwise it sets the interrupt flag and returns. With -EnableException it throws. The six command invariants ([CLAUDE.md](CLAUDE.md)) follow from that:

1. A -Continue, and a plain `continue` or `break`, needs a loop in the same function; to leave the function, use `return`. Checked by a test.
2. After a Stop-Function that does not continue, stop working, usually with `return`.
3. A begin block that can stop means process starts with `if (Test-FunctionInterrupt) { return }`. Checked by a test.
4. Guard the work in end, never the cleanup.
5. Release the connections you opened, keep the caller's (see [How do I handle connections I open?](#how-do-i-handle-connections-i-open)).
6. No -Continue inside a scriptblock handed to ForEach-Object or Invoke-Command.

**Inner commands.** Decide for every inner call what its failure means for your command:

1. **Pass the caller's choice on** with `-EnableException:$EnableException` when the inner command's own warning is enough and a partial result is acceptable. Examples: the fold-in of SqlInstance into InputObject, or a call that hands the whole job over, such as Copy-DbaLogin passing -OutFile to Export-DbaLogin.
2. **Force -EnableException inside a try**, in your loop over the instances, when your command cannot go on safely without the result or wants its own message. Example: a command that needs the existing objects before it creates, changes or drops anything. The catch ends the work for this instance with Stop-Function -Continue.
3. **Never pass nothing.** The inner command then always just warns, even when the caller asked for exceptions, and your command goes on with objects missing.

The second case looks like this:

```powershell
try {
    $logins = Get-DbaLogin -SqlInstance $server -Login $Login -EnableException
} catch {
    Stop-Function -Message "Failed to read the logins of $instance" -ErrorRecord $_ -Target $instance -Continue
}
```

**Why.** A -Continue without a loop of its own skipped an item of the caller's loop, or ended the caller's whole script ([#10638](https://github.com/dataplat/dbatools/issues/10638)): 91 such sites were fixed, then [#10755](https://github.com/dataplat/dbatools/issues/10755) made it a check.

## How do I output results?

**Rule.** Emit each object as soon as it is ready, with the same three identity properties taken from the server object. No collecting for the end, and no -Detailed or -Simple switches.

```powershell
[PSCustomObject]@{
    ComputerName = $server.ComputerName
    InstanceName = $server.ServiceName
    SqlInstance  = $server.DomainInstanceName
    Database     = $db.Name
    Status       = "Success"
}
```

SMO objects get the same three properties with `Add-Member -Force` and are shown through Select-DefaultView:

```powershell
Add-Member -Force -InputObject $job -MemberType NoteProperty -Name ComputerName -Value $server.ComputerName
Add-Member -Force -InputObject $job -MemberType NoteProperty -Name InstanceName -Value $server.ServiceName
Add-Member -Force -InputObject $job -MemberType NoteProperty -Name SqlInstance -Value $server.DomainInstanceName
Select-DefaultView -InputObject $job -Property ComputerName, InstanceName, SqlInstance, Name, Category, OwnerLoginName
```

**Why.** Objects that flow at once let the next command in the pipeline start, and the user sees results while a long run goes on. The three properties let the output of every command be joined and grouped the same way. Every command documents its output in `.OUTPUTS`.

## How do I change something safely?

**Rule.** A command that changes something declares SupportsShouldProcess and asks before each change, so -WhatIf and -Confirm work. Remove commands use ConfirmImpact High. Housekeeping that is no change of the user's, such as closing your own connection, runs with `-WhatIf:$false`.

```powershell
function Remove-DbaExample {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = "High")]
    param (
        [Parameter(Mandatory, ValueFromPipeline)]
        [Microsoft.SqlServer.Management.Smo.Agent.Job[]]$InputObject,
        [switch]$EnableException
    )
    process {
        foreach ($agentJob in $InputObject) {
            $server = $agentJob.Parent.Parent
            if ($Pscmdlet.ShouldProcess($server.Name, "Dropping job $($agentJob.Name)")) {
                try {
                    $agentJob.Drop()
                } catch {
                    Stop-Function -Message "Failed to drop job $($agentJob.Name) on $($server.Name)" -ErrorRecord $_ -Target $agentJob -Continue
                }
            }
        }
    }
}
```

**Why.** A user tries -WhatIf before a change on production. A command that ignores it acts for real. The prompt names the server of the object itself, so it cannot name another server than the one that is changed. And under -WhatIf, a housekeeping disconnect without `-WhatIf:$false` is skipped, so the connection leaks.

**Invoke-DbaQuery.** It is the exception and has no -WhatIf. A command that changes something through Invoke-DbaQuery asks before the call.

## What does -Force mean when replacing an object?

**Rule.** When -Force replaces an existing object by dropping and recreating it, the user accepts that the original object may be lost if the creation fails. The help of -Force names the order of the operations, their destructive effects and what may stay changed after a failure.

Do reasonable checks before the first destructive change. If the command already knows that the replacement cannot succeed, it leaves the existing object alone. -WhatIf changes nothing, and a failure is reported the way the command reports every other failure. When the command knows that the original object is already gone, the message says so.

A replacement does not have to be atomic. Automatic rollback is part of the contract only when the command explicitly guarantees it.

```powershell
$splatLogin = @{
    SqlInstance     = $server
    Login           = "ApplicationLogin"
    SecurePassword  = $securePassword
    DefaultDatabase = "ApplicationDatabase"
    Force           = $true
}
New-DbaLogin @splatLogin
```

If ApplicationLogin already exists, New-DbaLogin removes it before it creates the replacement. If SQL Server then rejects the new login, the original login may be lost.

**Why.** Dropping and recreating an object has the same risks whether the user runs two commands or asks one command to do both steps. Some commands also change owners, end connections or modify other objects along the way, and these changes may survive a failure. Users need to know that before they run the command. Copy-DbaLogin -Force, for example, gave the databases and jobs of a login to sa before it found out that the login was still connected and could not be dropped ([#11032](https://github.com/dataplat/dbatools/pull/11032)).

**Other uses of -Force.** Some commands use -Force only to suppress the confirmation, to end connections or to override a restriction. The help says what -Force does in this command. A command that does not replace an object needs no replacement behavior.

**Existing guarantees.** Keep a rollback that is documented, and a transaction that serves another consistency requirement, such as the one around the in-place update of Copy-DbaLogin -UpdateExisting. This rule is no reason to remove them.

**In a review.** Ask what -Force does, whether the help says so with its side effects, whether the command stops before the first destructive change when it already knows that it cannot succeed, whether -WhatIf changes nothing, and whether failures are reported truthfully. That a dropped object is not restored is no defect by itself. And no test requires that the original object is lost after a failure: the loss is an accepted risk, not a required outcome.

## How do I handle connections I open?

**Rule.** A connection you open yourself is yours: a dedicated admin connection, a non-pooled connection, a copy, a SqlConnection object. Close it in a finally. A server object the caller passed in belongs to the caller: never close it, and never leave it in another database.

```powershell
$splatDac = @{
    SqlInstance              = $instance
    SqlCredential            = $SqlCredential
    DedicatedAdminConnection = $true
}
$serverDac = Connect-DbaInstance @splatDac
try {
    $credentials = Get-DecryptedObject -SqlInstance $serverDac -Type Credential
} finally {
    $null = $serverDac | Disconnect-DbaInstance -WhatIf:$false
}
```

When a command must clean up and may get either a name or a server object, Connect-DbaInstance tells it which one it got, in a flag named `$isNewConnection`:

```powershell
$isNewConnection = $false
try {
    $splatConnect = @{
        SqlInstance              = $instance
        SqlCredential            = $SqlCredential
        IsNewConnectionReference = [ref]$isNewConnection
    }
    $server = Connect-DbaInstance @splatConnect
} catch {
    Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $instance -Continue
}
try {
    # the work
} finally {
    if ($isNewConnection) {
        $null = $server | Disconnect-DbaInstance -WhatIf:$false
    }
}
```

**Why.** Closing the caller's connection takes their session, their temporary tables and their database context with it ([#10564](https://github.com/dataplat/dbatools/issues/10564)). A connection left open on an error path stays until the process ends; SQL Server allows only one dedicated admin connection per instance, so open one and pass it down to every step.

## How do I test it?

**Rule.** Every changed behavior gets a test against a real SQL Server. The test fails on development and passes with the change.

```powershell
It "Returns one row for the database and does not warn" {
    $results = Get-DbaExample -SqlInstance $TestConfig.InstanceSingle -Database $dbName
    $WarnVar | Should -BeNullOrEmpty
    @($results).Count | Should -Be 1
}
```

- **Real boundaries.** Mocks, fabricated SMO objects and text assertions do not count as coverage, and a skipped placeholder is no test.
- **The lightest instance.** InstanceSingle unless the behavior needs more: InstanceMulti for two instances, InstanceCopy for copies, InstanceHadr for availability groups, InstanceRestart for service restarts.
- **No warnings.** `$WarnVar` holds every warning of a dbatools command; assert it is empty, or that it holds the expected one.
- **Count the output itself.** `@($results).Count` also counts a null that leaked into the output.
- **Leave the instance as you found it.** Clean up in AfterAll, and restore machine state in a finally inside the It when AfterAll cannot.
- **Both editions.** The main CI suite on Windows runs Pester on Windows PowerShell 5.1. Only a few tests run on PowerShell 7 in CI, so for any other test that run is the author's job. The same holds for case sensitive instances and Azure SQL Database: name the lab run in the pull request.

**Why.** Tests that cannot fail are worse than none: the help tests ran 0 assertions over 720 commands until [#10519](https://github.com/dataplat/dbatools/issues/10519), and mocks hid a real bug until [#10455](https://github.com/dataplat/dbatools/issues/10455).

[tests/CLAUDE.md](tests/CLAUDE.md) is the full guide, and the structure of a test file is checked since [#10518](https://github.com/dataplat/dbatools/issues/10518).

## Where these rules come from

The rules collect what is spread over the repository today, written mostly for AI agents. This file is the one place a person reads first.

| Source | What it holds | Written for |
| --- | --- | --- |
| [CLAUDE.md](CLAUDE.md) | Style, SMO first, pipeline output, the six command invariants | AI agents and reviewers |
| [tests/CLAUDE.md](tests/CLAUDE.md) | How to write and run tests | AI agents and reviewers |
| [.github/prompts/*.md](.github/prompts) | SMO or T-SQL, pipeline output, SQL Server versions, .OUTPUTS | AI agents |
| [tests/dbatools.Tests.ps1](tests/dbatools.Tests.ps1), "command structure" | Checks for invariants 1 and 3, `$null` in front of Query(), progress bars in a finally | CI |
| [CONTRIBUTING.md](CONTRIBUTING.md), [.github/CONTRIBUTING-TESTING.md](.github/CONTRIBUTING-TESTING.md) | How to contribute, older standards | People |
| The pull requests named in each section | The defect behind each rule | Everyone |
