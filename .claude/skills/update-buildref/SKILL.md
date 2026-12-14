---
name: update-buildref
description: Bring bin/dbatools-buildref-index.json up to date with the SQL Server builds Microsoft published - cumulative updates (CU) and security updates (GDR) - verify it and open the pull request, or check and fix an open one of somebody else, then publish the index on the website after the merge. Use when Microsoft ships a new CU or a Patch Tuesday security update, when Get-DbaBuild or Test-DbaBuild does not know a build or calls it "Approximate", or when someone asks to "update the buildref", "add the new CU", "add the security updates of <month>".
argument-hint: "[optional: the SQL Server versions to check, e.g. 2022 2025]"
---

# Update the SQL Server Build Reference

`bin/dbatools-buildref-index.json` is the list of every SQL Server build that `Get-DbaBuild`, `Test-DbaBuild` and `Update-DbaBuildReference` know. When Microsoft ships a build that is not in it, `Get-DbaBuild` reports an approximate match and `Test-DbaBuild -Latest` measures every instance against an outdated target - it calls an instance compliant although a newer security update exists.

`.github/scripts/Sync-BuildReferenceIndex.ps1` does the mechanical part: it reads the build version pages of Microsoft, reports what the index lacks and, with `-Apply`, inserts it. **Do not type new entries by hand.** The script writes them in the exact shape the maintainers write them, and it was checked to reproduce the hand-made updates #10786 and #10808 byte for byte. What is left for you is the judgement: whether to open a PR at all, what the script cannot know, and the review.

## 1. Make sure nobody is already on it

Several maintainers add new builds within a day or two of a release. Look for an open pull request that changes the index before doing anything:

```powershell
$open = gh pr list --repo dataplat/dbatools --state open --limit 200 --json number,title,author,files | ConvertFrom-Json
$open | Where-Object { $PSItem.files.path -contains "bin/dbatools-buildref-index.json" } | ForEach-Object { "#$($PSItem.number) $($PSItem.title) ($($PSItem.author.login))" }
```

If one exists, do not open a second one. Check its values instead: CI does not, because the tests check the shape of the file, not whether a KB number or release date is right.

Run every check from your own checkout of `development`, and use the index of the pull request only as data. Never run the copy of the script in the pull request: its branch can change the script as well, and the script would run with your rights. For the same reason, a pull request that changes more files than `bin/dbatools-buildref-index.json` is no plain buildref pull request - review it like any other instead.

Run the script against the index of that pull request (the script needs `pwsh`, see step 3). The `+` updates the ref also when the contributor rebased the branch; without it git refuses the update, and the old commit would be checked. The block stops when the script of your checkout is not the one of `development`, when a git or gh command fails, or when the fetched commit is not the head of the pull request:

```powershell
$ErrorActionPreference = "Stop"
git fetch origin development +pull/<number>/head:refs/remotes/pr/<number>
if ($LASTEXITCODE) { throw "git fetch failed - the check needs the current head of the pull request" }
git diff --quiet origin/development -- .github/scripts/Sync-BuildReferenceIndex.ps1
if ($LASTEXITCODE) { throw "The script of this checkout is not the one of development - run the check from a checkout of development" }
$prHead = gh pr view <number> --repo dataplat/dbatools --json headRefOid --jq .headRefOid
if ($LASTEXITCODE -or $prHead -ne (git rev-parse refs/remotes/pr/<number>)) { throw "The fetched commit is not the head of the pull request - run this block again" }
$prIndex = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "buildref-pr-<number>.json"
git show refs/remotes/pr/<number>:bin/dbatools-buildref-index.json | Set-Content -Path $prIndex -Encoding utf8NoBOM
if ($LASTEXITCODE) { throw "git show failed - the pull request has no index to check" }
./.github/scripts/Sync-BuildReferenceIndex.ps1 -Path $prIndex | Format-Table -AutoSize
```

- **No output** - every build on the pages of Microsoft is in the index, and no value that the pages list for it is missing or different. That alone does not make the pull request right, see "Read the diff" below. Check its `LastUpdated` too, with the check of "Newer than development" in step 4. Report the pull request as right only when every change in the diff checks out and the check prints nothing; otherwise say so on the pull request.
- **Missing or Differs** - look up the rows on the page of Microsoft, then say so on the pull request, with the page as the source. Example: #10920 listed 15.0.4520 (2019 CU32 + GDR) with KB5136061, the KB of the GDR build 15.0.2220; Microsoft lists KB5136060.

**Read the diff.** The script looks into the index only for the builds on the pages of Microsoft, and only at the values that the page lists: it reports a KB number only when the index lacks it, and a CU only when the page names one. An extra number next to the right one, a CU on a security update, or an entry for a build that no page lists passes without a word, and `Get-DbaBuild` reports every number of a `KBList` as a KB of that build. So read every change that the pull request makes to the index, counted from where it left `development`, with both refs as the check above fetched them:

```powershell
git diff origin/development...refs/remotes/pr/<number> -- bin/dbatools-buildref-index.json
```

Each added or changed entry must be a build on the page of Microsoft with exactly the values that the page lists for it - KB numbers, CU and release date - or a hand change of step 5, such as `"Retired": true`. An entry that the diff removes needs a reason, because `Get-DbaBuild` no longer knows that build. No build may appear twice: `Get-DbaBuild` takes the first entry of a build and the script the last, and the tests only check the order. Example: had #10920 added KB5136060 to 15.0.4520 and kept KB5136061, the script would print nothing; the diff shows both numbers in its `KBList`.

A maintainer can push the fix to the branch of the contributor instead of waiting for it, when the pull request allows edits from maintainers. Make it in a worktree of exactly the commit that the check above checked, `$prHead`, with the script of your own `development` checkout against the index of the worktree. In a new session, run the check again first.

The worktree has no branch of its own (`--detach`), so it can be made again after a failed attempt, and the push goes from its `HEAD` to the branch of the pull request. The address of the push comes from the pull request: a fork can have another name than `dbatools`.

```powershell
$pr = gh pr view <number> --repo dataplat/dbatools --json headRepositoryOwner,headRepository,headRefName,maintainerCanModify,files | ConvertFrom-Json
if ($LASTEXITCODE) { throw "gh pr view failed" }
$pr | Select-Object -Property maintainerCanModify, headRefName, @{ Name = "files"; Expression = { $PSItem.files.path } }
$pushUrl = "https://github.com/$($pr.headRepositoryOwner.login)/$($pr.headRepository.name).git"
git worktree add --detach ../dbatools-pr-<number> $prHead
if ($LASTEXITCODE) { throw "git worktree add failed - remove the worktree of an earlier attempt with git worktree remove" }
$fixIndex = (Resolve-Path -Path ../dbatools-pr-<number>/bin/dbatools-buildref-index.json).Path
./.github/scripts/Sync-BuildReferenceIndex.ps1 -Path $fixIndex -Apply    # Missing rows; a wrong value is a hand edit of $fixIndex
./.github/scripts/Sync-BuildReferenceIndex.ps1 -Path $fixIndex           # must report nothing now
# Before the commit: the check of "Newer than development" in step 4 with $index = $fixIndex, and the LastUpdated it prints
git -C ../dbatools-pr-<number> commit -a    # message with the (do Build) marker, see step 7
# The pull request must still point at the commit that was checked and fixed
$currentHead = gh pr view <number> --repo dataplat/dbatools --json headRefOid --jq .headRefOid
if ($LASTEXITCODE -or $currentHead -ne $prHead) { throw "The pull request no longer points at $prHead - remove the worktree, then check the pull request again" }
git -C ../dbatools-pr-<number> push $pushUrl "HEAD:refs/heads/$($pr.headRefName)"
if ($LASTEXITCODE) { throw "git push failed - the worktree stays, nothing was pushed" }
git worktree remove ../dbatools-pr-<number>
```

A fix that only corrects values adds no build, so `LastUpdated` does not move by itself - that is what the check before the commit is for.

When the contributor pushed in the meantime, the check before the push stops, or the push is rejected. The check also catches a branch that the contributor moved back to an older commit: the push would not fail then, it would put the removed commits back. Remove the worktree (`git worktree remove ../dbatools-pr-<number>`, with `--force` when it still holds changes that were not committed), check the pull request again and fix it again; never force the push.

## 2. Branch from development

```
git fetch origin development
git checkout -b buildref-<month>-<year> origin/development
```

## 3. Report

The script needs PowerShell 7 (`pwsh`). learn.microsoft.com blocks most web requests of Windows PowerShell 5.1.

```powershell
./.github/scripts/Sync-BuildReferenceIndex.ps1 | Format-Table -AutoSize
```

Pass `-MajorVersion 2022, 2025` to check only some versions. Without it the script reads the pages of SQL Server 2017, 2019, 2022 and 2025.

- **No output** - the index is current. Stop and say so; there is nothing to commit.
- **Missing** - a build on the page of Microsoft that the index lacks. These are what `-Apply` adds.
- **Differs** - a build in both whose KB number, CU name or release date disagrees with Microsoft. The script never changes these. Check the row on the page; when Microsoft is right, fix the entry by hand in the same pull request, so that the next run starts clean. Example: Microsoft lists 14.0.3015.40 both as CU3 (KB4052987) and as "CU3 + GDR" (KB4058562), so that entry carries both numbers as a `KBList` array.

Show the report to the user before applying it.

## 4. Apply and look at the diff

```powershell
./.github/scripts/Sync-BuildReferenceIndex.ps1 -Apply
git diff --stat
git diff bin/dbatools-buildref-index.json
./.github/scripts/Sync-BuildReferenceIndex.ps1    # must report nothing now, except Differs you decided to leave
```

The diff must show only new entries and the moved `LastUpdated`. Each entry looks like this - a CU gets a `CU` property, a security update does not:

```json
        {
            "CU": "CU10",
            "Version": "17.0.5035",
            "KBList": "5125471",
            "ReleaseDate": "2026-10-22"
        },
        {
            "Version": "17.0.5045",
            "KBList": "5129299",
            "ReleaseDate": "2026-11-10"
        }
```

`LastUpdated` moves to the newest release date added, as the hand-made updates do. It must not be in the future, and `Get-DbaBuild.Tests.ps1` fails for everybody once it is older than 45 days.

**Newer than development.** `Update-DbaBuildReference` and `Get-DbaBuild -Update` replace their copy only with an index whose `LastUpdated` is newer. So every change to the index, whoever makes it, must leave `LastUpdated` newer than on `development`, or nobody gets the change. The script does not see to that in three cases: a correction that adds no build, new builds that are not newer than the current `LastUpdated`, and a `LastUpdated` with a time of day, which the script writes back as midnight. Check it after every `-Apply` or hand edit; the second line names the file you changed. The check also reports a `LastUpdated` in the future or older than 45 days:

```powershell
$ErrorActionPreference = "Stop"
$index = "bin/dbatools-buildref-index.json"    # $prIndex or $fixIndex for a pull request of somebody else
git fetch origin development
if ($LASTEXITCODE) { throw "git fetch failed - the check needs the current development" }
$developmentIndex = git show origin/development:bin/dbatools-buildref-index.json | Out-String
if ($LASTEXITCODE) { throw "git show failed - the check needs the index of development" }
$current = Get-Date -Date ($developmentIndex | ConvertFrom-Json).LastUpdated
$new = Get-Date -Date (Get-Content -Path $index -Raw | ConvertFrom-Json).LastUpdated
$wanted = $current.AddMinutes(1)
$yesterday = (Get-Date).Date.AddDays(-1)
if ($wanted -lt $yesterday) { $wanted = $yesterday }
if ($new -le $current -or $new -gt (Get-Date) -or $new -lt (Get-Date).AddDays(-45)) { "Set LastUpdated to $($wanted.ToString("yyyy-MM-ddTHH:mm:ss"))" }
```

When it prints a value, set `LastUpdated` to it by hand: the value of `development` plus one minute, or yesterday at midnight when that is later. That is newer than `development`, recent enough for the 45 days, and in the past for every runner. Never the time of day - "LastUpdated is not in the future" in `Get-DbaBuild.Tests.ps1` compares it with the local clock of whoever runs the test, so 14:30 written in Europe fails on a runner in UTC for an hour. A later `-Apply` moves it on to the next release date as usual.

## 5. What the script does not do

Handle these by hand and mention them in the pull request:

- **A retired update.** When Microsoft pulls an update, it disappears from the page. The script compares only the builds that are on the page, so it never notices. Add `"Retired": true` to that entry; see 16.0.4235 or 10.50.2874 in the index. `Get-DbaBuild` then warns that the build was retired.
- **A new major version.** The first entry of a new version carries `Name` (the year), and its RTM entry carries `SP` and `SupportedUntil`. Copy the shape of the 17.0 entries. Then add the year to the default of `-MajorVersion` in the script.
- **SQL Server 2016 and older.** Their pages moved to support.microsoft.com in another format, and 2016 left extended support in July 2026. The script does not read them.
- **A changed page layout.** The script throws when a page has no table with a build, KB and release date column. Fix the parser in `Get-MicrosoftBuild` of the script and say so in the pull request; do not fall back to typing entries.

## 6. Verify

Import the module from the repository and look up the new builds. Each must be an `Exact` match with the right CU and KB:

```powershell
Import-Module ./dbatools.psd1 -Force
Get-DbaBuild -Build "<new build>", "<new build>" | Format-Table Build, NameLevel, CULevel, KBLevel, MatchType, ReleaseDate
Test-DbaBuild -Build "<build before the update>" -Latest | Format-Table Build, Compliant, BuildTarget
```

`Get-DbaBuild` copies the repository index over the cached copy in `Path.DbatoolsData` when its `LastUpdated` is newer, so these lookups see the new entries.

The unit tests of `Get-DbaBuild`, `Test-DbaBuild` and `Update-DbaBuildReference` check the whole file: that it parses, that the versions are sorted, the shape of every property, and that `LastUpdated` is recent. They need no SQL Server instance. Run them with the test setup you use for dbatools, if you have one. CI runs them on the pull request either way: the changed files belong to no command, so CI picks the tests from the `(do Build)` marker of the commit message (step 7).

When the script itself changed, also run the repository-wide checks, which cover every PowerShell file including `.github/scripts`:

```powershell
Invoke-Pester -Path ./tests/dbatools.Tests.ps1 -TagFilter Compliance
```

## 7. Commit

Name the release the way Microsoft does, and keep the `(do Build)` marker. CI then runs the test files whose name contains "Build": the three above plus `New-DbaConnectionStringBuilder`:

```
Security updates for SQL 2025, 2022, 2019, 2017 - November 10, 2026

Adds the builds of the security updates of November 10, 2026 to the build
reference index with Sync-BuildReferenceIndex.ps1.

(do Build)
```

For a cumulative update: `SQL Server 2025 CU11`.

## 8. Pull request

```
gh pr create --base development --title "Security updates for SQL 2025, 2022, 2019, 2017 - November 10, 2026" --body "..."
```

- **No `(do ...)` in the title**, see the root `CLAUDE.md`.
- Body: a table of the added builds (version, build, KB, release date), the pages of Microsoft as the source, every hand-made change from step 5 or a Differs row with its reason, and the test result.
- Never merge it; a maintainer merges.

## After the merge

`Update-DbaBuildReference` and `Get-DbaBuild -Update` download the index from the website, `https://dataplat.github.io/assets/dbatools-buildref-index.json`, not from the repository. The workflow `updateassets.yml` in dataplat/dataplat.github.io copies `bin/dbatools-buildref-index.json` from `development` there. Its schedule says 09:00 UTC, but GitHub starts scheduled runs late - in the three weeks before December 9, 2026 most of them started between 16:30 and 22:30 UTC - so users would get the new builds up to a day after the merge.

Start the workflow by hand instead; that needs push rights on dataplat/dataplat.github.io. raw.githubusercontent.com caches the file for up to five minutes, so the run must wait until it serves the merged index, or it copies the old one and commits nothing. Compare the content, not only `LastUpdated`: a second change on the same day can leave the date as it was. The block starts the workflow only when the content matches, and stops when a fetch, a read or the comparison fails:

```powershell
$ErrorActionPreference = "Stop"
git fetch origin development
if ($LASTEXITCODE) { throw "git fetch failed - the comparison needs the merged index" }
$mergedText = git show origin/development:bin/dbatools-buildref-index.json
if ($LASTEXITCODE) { throw "git show failed - the comparison needs the merged index" }
$merged = $mergedText -join "`n" | ConvertFrom-Json | ConvertTo-Json -Depth 10 -Compress
$served = Invoke-RestMethod -Uri "https://raw.githubusercontent.com/dataplat/dbatools/development/bin/dbatools-buildref-index.json" | ConvertTo-Json -Depth 10 -Compress
if ($served -cne $merged) { throw "raw.githubusercontent.com does not serve the merged index yet - wait a few minutes and run this block again" }
gh workflow run updateassets.yml --repo dataplat/dataplat.github.io
if ($LASTEXITCODE) { throw "gh workflow run failed" }
gh run list --repo dataplat/dataplat.github.io --limit 3    # update-assets, then pages-build-deployment
```

When both runs are finished, the website must serve the merged index:

```powershell
(Invoke-RestMethod -Uri "https://dataplat.github.io/assets/dbatools-buildref-index.json?nocache=$(Get-Random)" | ConvertTo-Json -Depth 10 -Compress) -ceq $merged    # must be True
```

No dbatools release and no second pull request is needed.
