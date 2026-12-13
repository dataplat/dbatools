# dbatools Claude Code hooks

Quality and safety gates that run automatically during Claude Code sessions.
They work identically on **Windows and Linux**: Claude Code executes hook
commands through Git Bash on Windows and bash on Linux, so every hook here is
a bash script. No WSL required.

**Every hook fails open.** A missing tool never breaks a session — it just
silently removes that one protection. Run the doctor to see what's active on
your machine:

```bash
bash .claude/hooks/hooks-doctor.sh
```

## What runs when

| Event | Hook | What it does | Needs |
|---|---|---|---|
| Before Write/Edit | `pre-write-style.sh` → `validate-style.ps1` | dbatools style rules on `*.ps1` content (no backticks, double quotes, splats, hashtable alignment, PS v3 compat...) | any PowerShell |
| Before Write/Edit | `pre-edit-read-check.sh` | blocks editing a file that wasn't Read this session | JSON tool* |
| Before Write/Edit | `pre-write-snapshot-baseline.sh` | snapshots a file's pre-write content on first touch, so codex reviews THIS session's authored delta, not a sibling session's edits | md5sum |
| Before Bash | `pre-bash-guard.sh` | blocks destructive commands (force push, reset --hard, clean -f, --no-verify, catastrophic rm...) | JSON tool* |
| Before Bash | `pre-bash-commit-do.sh` | commit messages must carry the `(do CommandName)` CI targeting pattern | JSON tool* |
| Before Bash | `pre-bash-pwsh-script.sh` | long/multi-line inline `-Command` PowerShell must be a `.ps1` run with `-File` (powershell.exe itself is allowed and supported) | JSON tool* |
| After Read | `post-read-track.sh` | records Reads for the read-before-edit gate | JSON tool* |
| After Write/Edit | `post-write-track-session-files.sh` | records this session's writes (scopes the review gates) and snapshots the just-written content (the "current" side of the isolated diff) | JSON tool* |
| Session start (compact/resume) | `session-compact-reset-reads.sh` | resets the Read tracker after compaction | JSON tool* |
| Stop (turn end) | `stop-registration-check.sh` | new `public/*.ps1` must be registered in dbatools.psd1 AND dbatools.psm1 | git |
| Stop | `stop-todo-report.sh` | `TODO:`/`FIXME:`/`HACK:` in lines added to changed files must be resolved or explained | git |
| Stop | `stop-no-deflection.sh` | blocks blame-dodging language ("out of scope", "not my responsibility"...) | JSON tool* |
| Stop | `stop-verify.sh` | one self-verification checklist round per session when `.ps1` changed | git |
| Stop | `stop-codex-review.sh` | external codex review of this session's diff; blocks until `VERDICT: CLEAN` | codex CLI |

\* *JSON tool = first working one of jq, python, python3, py, node. Without
any, parsing-dependent hooks pass silently.*

## The codex auto-review gate

When the turn ends and this session wrote code files, the diff is sent to the
`codex` CLI (read-only sandbox) with a strict reviewer prompt. A
`CHANGES_REQUESTED` verdict blocks the turn so the findings get fixed;
`CLEAN` lets it finish. Cost/loop controls:

- a per-diff **clean cache** — an approved diff is never re-reviewed
- a per-diff **blocked cache** — an *unchanged* diff that was already blocked
  re-blocks from the saved findings without re-running codex, so an unresolved
  diff costs one review, not one xhigh run every turn until the budget
- a per-diff **strike budget** (`STOP_GUARD_MAX_BLOCKS`, default 3) — after
  that the gate loudly stands down instead of trapping the session
- **authored-delta isolation** — the reviewed diff is `pre-write baseline ->
  what this session last wrote` (from the snapshot hooks), not the shared
  working tree, so a parallel session's edits to the same file (e.g. both
  registering a command in `dbatools.psd1`) are neither reviewed here nor
  churn this session's clean cache. For a Write/Edit'd file that has no
  snapshot (`md5sum` absent, or a first touch predating these hooks) the review
  falls back to a git working-tree diff. Files changed **only** via Bash
  (`sed -i`, generators) are never tracked as session writes at all, so they
  are never auto-reviewed — use `/codex` or review them manually
- **prior-round memory** — the next round verifies fixes instead of
  re-reviewing blind
- a **dispositions ledger** (`.claude/codex-review-dispositions.jsonl`,
  committed and therefore audited) — findings ruled false-positive are
  suppressed in future reviews; ledger edits are themselves reviewed

Watch it live (Stop-hook output is otherwise invisible):

```bash
tail -f ~/.codex-review.live.log
```

No codex installed? The gate silently skips. Install: `npm install -g @openai/codex` (on Windows without Node.js: `winget install OpenAI.Codex`, plus `winget install jqlang.jq` when no JSON tool is present), then `codex login`. Restart VS Code or the terminal afterwards, so the hooks find `codex` on the PATH.

### The codex sandbox on Windows

Unless a Windows sandbox mode is usable, `codex exec` rejects every command
the reviewer runs, even a read of `CLAUDE.md`. The review then sees nothing but
the diff and still ends with a verdict. The gate runs codex with
`--ignore-user-config`, so a mode in your own codex config does not count:
choose it with the user environment variable `CLAUDE_CODEX_REVIEW_WINDOWS_SANDBOX`
(restart VS Code afterwards). The `/codex` skill uses the same variable.

| Value | Needs | Network isolation |
|---|---|---|
| `mxc` | a recent Windows 11 build with MXC; no setup (test: `codex -c windows.sandbox=mxc sandbox --include-managed-config --permission-profile :workspace -- cmd.exe /d /c echo MXC_OK`) | OpenAI's recommended mode; services on loopback stay reachable |
| `elevated` | a one-time setup from an elevated prompt: `codex sandbox setup --elevated --current-user`. It creates two local accounts (CodexSandboxOffline, CodexSandboxOnline), a local group and firewall rules; `codex sandbox uninstall` removes them | dedicated offline user with firewall rules; they only work while Windows Firewall is on (with it off, a sandboxed `curl http://...` gets through, direct DNS queries do not) |

Without the variable the gate keeps codex's default, which on most machines
is the blind review described above. Any other value skips the review with a
message. That includes codex's third mode, `unelevated`: it needs no setup,
but it isolates the network less well, and the reviewer reads untrusted
diffs. Details:
[Windows sandbox](https://learn.chatgpt.com/docs/windows/windows-sandbox).

## Per-developer opt-outs

| Scope | How |
|---|---|
| one review round | fix the findings (the point) |
| codex review, this session | `CLAUDE_CODEX_REVIEW=off` |
| verify checklist, this session | `CLAUDE_STOP_VERIFY=off` |
| smaller block budgets | `STOP_GUARD_MAX_BLOCKS=1` |
| everything, permanently, just you | `.claude/settings.local.json` → `{"disableAllHooks": true}` |

`settings.local.json` is gitignored — never edit the checked-in
`settings.json` to opt yourself out.

## Conventions for adding hooks

- Bash only, LF line endings (enforced via `.gitattributes`).
- Source `lib-hook-common.sh`; parse hook JSON with `hook_field`, never raw
  grep. Emit JSON with `emit_deny` / `emit_stop_block` / `emit_system_message`.
- Blocking Stop gates go through `stop_guard_emit` (bounded budget) so they
  can never loop forever.
- Wire commands in `settings.json` as
  `bash "$CLAUDE_PROJECT_DIR"/.claude/hooks/<name>.sh` — hooks run in the
  session cwd, so relative paths break.
- Fail open on missing tools; a hook that errors on a clean machine is a bug.
