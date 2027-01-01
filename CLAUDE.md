# dbatools PowerShell Style Guide

This is the single source for repository-wide PowerShell style and workflow conventions. It applies to every PowerShell file under `public/`, `private/`, `tests/`, and the repository scripts, regardless of which agent or contributor makes the change.

## CRITICAL COMMAND SYNTAX RULES

### NO BACKTICKS - ALWAYS USE SPLATS

**ABSOLUTE RULE**: NEVER suggest or use backticks (`) for line continuation. Backticks are an anti-pattern in modern PowerShell development.

### PARAMETER ATTRIBUTES - NO `= $true` SYNTAX

**MODERN RULE**: Do NOT use `Mandatory = $true` or similar boolean attribute assignments.

```powershell
# CORRECT - Modern attribute syntax (no = $true)
param(
    [Parameter(Mandatory)]
    [string]$SqlInstance,
    [Parameter(ValueFromPipeline)]
    [object[]]$InputObject,
    [switch]$EnableException
)

# WRONG - Outdated PSv2 syntax
param(
    [Parameter(Mandatory = $true)]
    [string]$SqlInstance
)
```

**Guidelines:**
- Use `[Parameter(Mandatory)]` not `[Parameter(Mandatory = $true)]`
- Use `[switch]` for boolean flags, not `[bool]` parameters
- Avoid ParameterSets - use Test-Bound instead with useful error messages
- No extra line breaks between parameter declarations

### POWERSHELL v3 COMPATIBILITY

**CRITICAL RULE**: dbatools must support PowerShell v3. NEVER use `::new()` or other PowerShell v5+ syntax.

```powershell
# CORRECT - PowerShell v3 compatible
$object = New-Object -TypeName System.Collections.Hashtable

# WRONG - PowerShell v5+ only
$object = [System.Collections.Hashtable]::new()
```

### SPLAT USAGE REQUIREMENT

- **1-2 parameters**: Use direct parameter syntax
- **3+ parameters**: Use splatted hashtables with `$splat<Purpose>` naming
- **Exceptions**: `Stop-Function`, `Write-Message`, `Write-ProgressHelper` and `Add-Member` stay on one line, whatever the number of parameters. A splat is there to help readability, and these calls read best as one line.

```powershell
# CORRECT - 2 parameters, direct syntax
$database = Get-DbaDatabase -SqlInstance $instance -Name "master"

# CORRECT - 5 parameters, must use splat
$splatConnection = @{
    SqlInstance     = $instance
    SqlCredential   = $credential
    Database        = $dbName
    EnableException = $true
    Confirm         = $false
}
$result = New-DbaDatabase @splatConnection
```

## SQL SERVER VERSION SUPPORT

SQL Server 2008 is the oldest supported version. `Connect-DbaInstance` refuses SQL Server 2000 and 2005, because SMO 181 no longer supports them, and names dbatools 2.8.2 with dbatools.library 2025.12.28 as the last release that does. Skip gracefully when a feature requires a newer version. Never be dismissive about users running old versions.

**For detailed version patterns and examples**, read `.github/prompts/sql-version-support.md`.

Quick reference:
- SQL 2008 = Version 10, SQL 2012 = Version 11, SQL 2022 = Version 16, etc.
- Use `Connect-DbaInstance -MinimumVersion 11` (or higher) for requirements newer than SQL 2008
- Do not add SQL 2000 (8) or SQL 2005 (9) code paths; the existing ones are unreachable

## SMO vs T-SQL USAGE

**Default to SMO** for object manipulation, scripting, and property access. Use T-SQL for system views, DMVs, stored procedures, and version-specific logic.

**For detailed guidance and examples**, read `.github/prompts/smo-vs-tsql.md`.

## PIPELINE OUTPUT

**CRITICAL RULE**: Output objects immediately to the pipeline. Never collect in ArrayList or array.

**For detailed patterns**, read `.github/prompts/pipeline-output.md`.

```powershell
# CORRECT - Output immediately
foreach ($db in $server.Databases) {
    [PSCustomObject]@{
        ComputerName = $server.ComputerName
        Database     = $db.Name
    }
}

# WRONG - Collecting results
$results = New-Object System.Collections.ArrayList
# ... add to results ...
$results
```

## COMMAND INVARIANTS

Structural rules for every function in `public/` and `private/functions/`. Rules 1 and 3 are enforced by the "command structure" Describe in `tests/dbatools.Tests.ps1`, which reports file, function and line; the rest is guidance a reviewer checks.

**Stop-Function flow control, in short:** without EnableException, `-Continue` executes `continue` and every other call sets the caller's interrupt flag and returns. With EnableException, `-SilentlyContinue` executes `continue` and every other call sets the flag and throws. The flag is set in the scope that called Stop-Function.

1. **(enforced) A Stop-Function that can continue needs a local target, and so does a plain `continue` or `break`.** A call with `-Continue` or `-SilentlyContinue` must sit inside a loop or `switch` of the same function or scriptblock, and `-ContinueLabel` must name a label of one of them. A plain `continue` or `break` must sit inside a loop, `switch` or `trap` of the same function or scriptblock, and its label must name a loop or `switch` there; to leave the function, use `return`. Without a local target the `continue` leaves the command and silently skips an item of the caller's loop; with no loop in the caller, or a label that matches nothing, it ends the caller's whole script. A loop around a helper definition or a `ForEach-Object` callback is no target. Helpers that deliberately continue their caller's loop are listed as exceptions in the test, with the reason and the exact number of sites.
2. **Stop, then stop working.** When a Stop-Function call abandons the current operation, prevent further work against the invalid state explicitly, usually with `return` (or `continue` in a loop). Falling through is fine when it is the design and keeps the error and output contract: a failure row emitted after the warning, cleanup followed by flow control, a `$failed` flag that gates the rest.
3. **(enforced) A begin block that can stop guards process.** When `begin` can set the command's interrupt flag, the first statement of `process` is `if (Test-FunctionInterrupt) { return }`. A call counts when it runs in the command's own scope: directly in `begin`, or in a scriptblock that is dot-sourced or handed to `ForEach-Object`, `Where-Object`, `.ForEach()` or `.Where()`. `-SilentlyContinue` alone counts, because it sets the flag without EnableException. `-Continue` counts inside a `try` with a `catch` (or under a `trap`) in `begin`, because under EnableException it sets the flag and throws, and the catch lets `begin` go on. Calls in helper functions do not count - their flag lands in the helper.
4. **Guard the work in `end`, never the cleanup.** An `end` block that does the command's main work starts with the guard; one that disconnects or disposes runs unguarded so it also runs after a stop.
5. **Release the temporary connections you own, preserve the ones the caller owns or shares.** Cleanup must be reachable on error and early-exit paths, preferably in `finally` where the resource lifetime allows it. An unguarded `end` block alone is no cleanup guarantee.
6. **No `continue` semantics in handed-off scriptblocks.** A `-Continue` inside a scriptblock passed to `ForEach-Object` or `Invoke-Command` binds to whatever loop is running when it executes. Intentional dynamic binding needs a comment at the site, an entry in the rule 1 exceptions and a behavioral test; everything else gets restructured.

## COMMENT PRESERVATION REQUIREMENT

**ABSOLUTE MANDATE**: ALL COMMENTS MUST BE PRESERVED EXACTLY as they appear in the original code including:
- Development notes and temporary comments
- CI/CD system comments (especially AppVeyor)
- Do not delete anything that says `#$TestConfig.instance...` or similar metadata

## STRING AND QUOTE STANDARDS

- **Always use double quotes** for strings (SQL Server module standard)
- Properly escape quotes when needed

```powershell
# CORRECT
$database = "master"
$message = "Database `"$dbName`" created successfully"

# WRONG
$database = 'master'
```

### ARRAY FORMATTING

Format multi-line arrays with one value per line:

```powershell
$expectedParameters = @(
    "SqlInstance",
    "SqlCredential",
    "Database",
    "EnableException"
)
```

### MULTI-LINE STRINGS

Use here-strings for multi-line strings instead of concatenation:

```powershell
$query = @"
SELECT name, database_id
FROM sys.databases
WHERE name = 'master'
"@
```

## HASHTABLE ALIGNMENT (MANDATORY)

**CRITICAL FORMATTING REQUIREMENT**: ALL hashtable assignments must be perfectly aligned:

```powershell
# REQUIRED FORMAT - Aligned = signs
$splatConnection = @{
    SqlInstance     = $instance
    SqlCredential   = $credential
    Database        = $dbName
    EnableException = $true
}

# FORBIDDEN - Misaligned hashtables
$splat = @{
    SqlInstance = $instance
    Database = $db
}
```

## VARIABLE NAMING CONVENTIONS

- Use `$splat<Purpose>` for 3+ parameters (never plain `$splat`)
- Create unique variable names across all scopes to prevent collisions

## WHERE-OBJECT USAGE

Prefer direct property comparison for simple filters. Use a script block only for complex boolean logic, unsupported operators, or nested property and method access.

```powershell
$master = $databases | Where-Object Name -eq "master"
$systemDbs = $databases | Where-Object Name -in "master", "model", "msdb", "tempdb"
$hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
```

## FORMATTING RULES

- Apply OTBS (One True Brace Style) formatting to all code blocks
- No trailing spaces anywhere
- 4-space indentation for consistency

## DBATOOLS-SPECIFIC CONVENTIONS

### Command Naming and Creation

1. **Use singular nouns** - `Get-DbaDatabase`, not `Get-DbaDatabases`
2. **Use approved verbs** - Get, Set, New, Remove, Invoke, etc.
3. **Follow `<Verb>-Dba<Noun>` pattern**
4. **Include Claude as author** - List "the dbatools team + Claude" in .NOTES when creating commands

### Command Registration

When adding a new command, register it in **TWO places**:
1. **dbatools.psd1** - In the `FunctionsToExport` array
2. **dbatools.psm1** - In the explicit command export section

### Commit Messages

**CRITICAL: Always include the `(do ...)` pattern in the commit message** to limit CI test runs:

```
Get-DbaDatabase - Add support for filtering by recovery model

(do Get-DbaDatabase)
```

For multiple commands: `(do *Login*)` or `(do *Backup*, *Restore*)`

### Pull Request Naming

**Do NOT put the `(do ...)` pattern in pull request titles.** On a pull request, CI derives the tests to run from the files the branch changed, so the marker adds nothing and only makes the title hard to read. Keep the title plain and descriptive:

```
Sync-DbaAvailabilityGroup - Open one shared dedicated admin connection instead of three
```

### Pull Request Integration

**ABSOLUTE RULE: Always squash and merge pull requests that target `development`.**
Never use a merge commit or rebase merge when integrating a PR into `development`.

### .OUTPUTS Documentation

All commands should have proper `.OUTPUTS` documentation. **Use the prompt at `.github/prompts/typesncolumns.md`** to generate proper documentation.

### Pattern Parameter Convention

When adding a `-Pattern` parameter, it MUST use regular expressions (regex), not SQL LIKE or PowerShell wildcards.

### Build Reference Index

New SQL Server builds (cumulative and security updates) go into `bin/dbatools-buildref-index.json` through `.github/scripts/Sync-BuildReferenceIndex.ps1`, which reads the build version pages of Microsoft and writes the missing entries. Do not type them by hand. The whole workflow, including the cases the script leaves to a human, is in `.claude/skills/update-buildref/SKILL.md`.

## DBATOOLS.LIBRARY VERSION

The dbatools.library version used by CI and local development is pinned in **`.github/dbatools-library-version.json`** - a single JSON file with `version` and `notes` fields. Never hardcode a library version or release URL in a workflow; change this file instead.

```json
{
  "version": "2026.8.2-preview-main-20260802114210",
  "notes": "Version of dbatools.library to use for CI/CD and development"
}
```

`.github/scripts/install-dbatools-library.ps1` reads it and installs from PowerShell Gallery, falling back to GitHub releases at `https://github.com/dataplat/dbatools.library/releases/download/v{version}/dbatools.library.zip`. Preview versions (anything with a prerelease suffix) skip the Gallery and go straight to GitHub releases.

**This pin is repo-wide**, so verify the release exists before committing a change to it. It is consumed through `install-dbatools-library.ps1` by `gallery.yml`, `integration-tests.yml`, `integration-tests-external-table.yml`, `integration-tests-s3.yml`, `xplat-import.yml`, and `tests/appveyor.prep.ps1` (which the self-hosted Azure matrix runs). Pinning a preview build points all of these at that build; if the preview asset is later deleted, they all fail until the pin moves.

`tests/ps3-smoke.ps1` is a deliberate exception: it reads the same file for a version, but skips installing entirely if any dbatools.library is already present, and otherwise downloads from the PowerShell Gallery rather than the GitHub release. A preview pin therefore does **not** reach it, since previews are not published to the Gallery.

`xplat-import.yml` also compares the SMO enumeration floors of the pinned build with `.github/smo-resource-floors.json` and fails when one changed. After reviewing such a change, refresh the baseline with `./.github/scripts/Test-SmoResourceFloor.ps1 -UpdateBaseline` (dbatools imported) and commit it with the pin.

**For full details**, read `.github/DBATOOLS_LIBRARY_VERSION_MANAGEMENT.md`.

## TEST GUIDELINES

`tests/CLAUDE.md` is the single source for ongoing test policy, including Pester structure, real-boundary behavioral and integration coverage, regression tests, instance selection, fixtures, cleanup, and assertions. Read it before changing command behavior or any test file.

## VERIFICATION CHECKLIST

**Syntax and Style:**
- [ ] No backticks for line continuation
- [ ] No `= $true` in parameter attributes
- [ ] No `::new()` syntax (PowerShell v3 compatible)
- [ ] Splats for 3+ parameters with `$splat<Purpose>` naming
- [ ] Hashtables perfectly aligned
- [ ] Double quotes for strings
- [ ] All comments preserved

**dbatools Patterns:**
- [ ] SMO used first, T-SQL only when appropriate
- [ ] Pipeline output emitted immediately
- [ ] Command invariants kept (Stop-Function flow control, process guard, connection cleanup)
- [ ] No `-Detailed`/`-Simple` output mode switches
- [ ] Command names use singular nouns

**Command Registration (if adding new commands):**
- [ ] Added to dbatools.psd1 FunctionsToExport
- [ ] Added to dbatools.psm1 Export-ModuleMember
- [ ] Author includes "the dbatools team + Claude"

## SUMMARY - THE GOLDEN RULES

1. **NEVER use backticks** - Use splats for 3+ parameters
2. **NEVER use `= $true` in attributes** - Use `[Parameter(Mandatory)]`
3. **NEVER use `::new()`** - Use `New-Object` for PowerShell v3
4. **NEVER collect pipeline output** - Emit objects immediately
5. **ALWAYS prefer SMO first** - T-SQL only when needed
6. **ALWAYS align hashtables** - Equals signs line up vertically
7. **ALWAYS preserve comments** - Every comment stays exactly as written
8. **ALWAYS use double quotes** - SQL Server module standard
9. **ALWAYS register new commands** - Both dbatools.psd1 and dbatools.psm1
