# dbatools self-hosted CI on Azure VM Scale Sets

Every CI job gets a fresh Windows VM from a golden image with SQL Server
preinstalled. An ephemeral runner takes one job and the controller deletes the VM.
Four isolated pools share one Flexible scale set in East US. The maintainer pools
are `potatoqualitee`, `andreasjordan` and `niphlod`. Other contributors share
`community`. Each VM keeps its assigned pool tag and matching runner label.

The GitHub App sends events to the Azure Function in `controller/`. A five-minute
safety timer also wakes the serialized reconcile queue. FleetCore reads GitHub and
Azure, then manages the `dbatools-runners` VMSS (Standard_D4ds_v5) in `dbatools-ci`.
The GitHub workflows `runner-reconcile.yml` and `runner-boost.yml` are disabled.
Keep the legacy manual scaler off while the Function owns the fleet.

## Two Azure environments and an optional partner

The sponsorship fleet uses `dbatools-modern`. MSDN uses `dbatools-modern-msdn`.
The optional partner uses `dbatools-modern-partner`. All use the same pool labels. A job asks for exactly one base label and one pool.
Each controller ignores jobs with other known base labels. A job with multiple
labels or an unknown self-hosted label holds capacity until the ambiguity clears.
The first entry in `controller/fleet-config.psd1` owns marked push dispatch,
runner version checks and cost tracker creation. All controllers can comment
on an existing tracker. The GitHub App sends events to the primary. A separate
repository webhook sends the same three events to MSDN.

The scripts default to `-Environment sponsorship`. Select `-Environment msdn` for
the second fleet. Explicit resource parameters override `azure-environments.json`.
Run `infra.ps1 -Environment msdn -SkipVmss` before the gallery is ready, then
supply `-ImageId` and `-OutageAlert` instead of `-SkipVmss`. The budget and outage
alerts go to the Azure Owner role. The image builder deletes its scratch group,
which must be separate from both permanent groups. The hourly MSDN janitor
expires even active runners older than four hours. The sponsorship retains its
six-hour schedule and no hard cap.

### On-demand runner selection

CI checks the fleet once per build after test planning and cache lookup.
Skipped builds, empty matrices and cache hits never request a spending
check. The weekly PS3 smoke test (Sunday at 03:00 UTC or manual dispatch)
uses the same lookup. An explicit MSDN or
sponsorship dispatch uses that fleet immediately.

The shared `ci-azure-fleet.yml` job reuses a successful decision for up to
35 minutes for the partner and 75 minutes for MSDN or sponsorship. When
a fresh decision is needed, it requests `ci-azure-environment.yml` on
`development`. A timer also runs that workflow at 7 and 37 minutes past
each hour. Nearby builds queue their lookups and can reuse the result. A
running check is allowed about four minutes to finish. Failed lookups and
timeouts use sponsorship.

Only the separate chooser uses Azure credentials for the spending check.
The hosted lookup job can dispatch it without checking out PR code. Fork
PRs cannot request a check. They read the timer's decision and use
sponsorship only when none is fresh.
The self-hosted test jobs keep read-only access. The Azure controller's
five-minute safety timer and hourly cleanup still run independently.

The spending check normally evaluates MSDN first. Its subscription
period starts on the 21st UTC. At $125 projected spend it tries the partner
group if enabled, otherwise it selects sponsorship. It returns to MSDN below
$110. The partner uses UTC calendar months and switches to sponsorship at
$140 projected spend. After sponsorship it waits for a projection below $125
or a new month. Missing readings, disabled subscriptions and unexpected
currencies send new jobs to sponsorship. The two thresholds total $265 when
both periods line up. Each resets independently.

For a temporary partner-first trial, set `CI_AZURE_PARTNER_ENABLED` to `true`,
leave `CI_AZURE_ENVIRONMENT_PIN` empty and set the repository variable
`CI_AZURE_PARTNER_FIRST_UNTIL` to a UTC timestamp in `yyyy-MM-ddTHH:mm:ssZ`
format. The chooser then tries the partner, MSDN and sponsorship in that
order. It skips the partner if the budget, billing, identity or VM checks
fail or the spending limit is reached. The controller still checks costs
before scaling. A missing, invalid or expired timestamp restores the normal
order on the next decision. Existing jobs keep their selected fleet.

To verify a change before a test build, dispatch the chooser and
confirm a successful `route dbatools-modern-partner` before merging a test PR.
Merging the chooser itself does not publish a new route. To end the trial
early, delete the timestamp and dispatch the chooser again.

### Partner spending protection

**Leave `CI_AZURE_PARTNER_ENABLED` unset while a guaranteed $150 ceiling is required.**
Azure [spending limits](https://learn.microsoft.com/azure/cost-management-billing/manage/spending-limit)
follow eligible subscription credits. A [resource group budget](https://learn.microsoft.com/azure/cost-management-billing/costs/tutorial-acm-create-budgets)
only sends alerts. The partner Azure Function independently refuses VMSS growth
at $140 projected spend, if the projection plus five hours per live and requested VM would
reach $150, or when the cost request fails or returns invalid data.
The weekly PS3 smoke
VM uses the MSDN or sponsorship fleet. Partner decisions expire after 35
minutes, so delayed checks can temporarily send jobs to sponsorship. A refused
scale-out can strand queued work. Withdraw the route and re-run all jobs if needed.
Cleanup continues. Cost data can lag by a day or more. Existing VMs, storage,
other services, retries and already authorized jobs can still incur charges.
The $10 margin cannot guarantee a cap. The partner projection adds recent VM
time at $0.45 per VM-hour to all reported group charges. This can temporarily
count posted compute twice while protecting the estimate from other group
charges arriving before compute. Validate the rate against North Europe pricing.

During the initial trial, a successful cost query with zero rows can use
VM time alone. Both the chooser and controller verify the active USD budget,
all four alert thresholds, zero budget spend and the first smoke VM's creation
and deletion in Resource Graph. The history window covers the entire trial.
The projection includes $10 for supporting services and five hours for at
least five VMs ($11.25 for five at $0.45 per VM-hour). The total must stay below $140.
The chooser stops publishing estimates at 19:00 UTC on December 19, 2026.
The controller stops accepting them at 20:00 UTC so cached choices can drain.
Changing the priority date cannot extend this exception. A current bill
restores the normal calculation. A failed or malformed query blocks the fleet.

Microsoft [lists Azure Sponsorship as unsupported for Cost Management](https://learn.microsoft.com/azure/cost-management-billing/costs/understand-cost-mgt-data).
Even with an active budget and Cost Management Reader access, check that
charges actually appear before relying on alerts. The chooser reports the
read status and whether it used a temporary VM estimate without printing
group names or costs.

Before considering activation, verify all of the following with the subscription owner.

1. Use a dedicated North Europe group for the gallery, scale set, controller,
   storage, vault and janitor. Set `AZURE_SUBSCRIPTION_ID_PARTNER` and
   `CI_AZURE_RG_PARTNER` in the operator shell. The subscription must match
   the committed SHA-256 digest of its lowercase ID. Verify USD Cost Management
   queries and monthly budgets work for this offer and group.
2. Use `-Environment partner` with the provisioning scripts. Import the modern
   image into `dbatoolsGallery` in that group. Build it elsewhere to avoid an
   unmetered scratch group. Run `infra.ps1` with the
   modern image ID and outage alerts. Provisioning and runtime checks require
   an existing unfiltered monthly USD budget named `dbatools-ci-spending-alerts`.
   Maintain actual-cost notifications `actual100`, `actual125`, `actual140` and
   `actual150` separately in Azure, with two recipients at $150. Use the
   greater-than-or-equal operator. Renew the budget before it expires. The
   subscription administrator may need to provision the custom roles and
   assignments. The federated Actions identity gets
   `Microsoft.Resources/subscriptions/read` at subscription scope through
   `dbatools-ci-partner-subscription-state-reader`. Cost Management Reader
   stays scoped to the dedicated group. Rerun `infra.ps1 -Environment partner`
   with the existing provisioning options to add the state role to an existing setup.
3. Deploy the hourly janitor and controller with the same lease checks as MSDN.
   The subscription administrators control these hosts and can inspect jobs
   and influence results. Require explicit trust approval before deployment.
   Use a separately approved GitHub App identity for this tenant. Verify the
   webhook, all pool labels, cleanup and scale-in. Confirm that existing
   controllers recognize the third label before routing any jobs.
4. Configure repository secrets `AZURE_CLIENT_ID_PARTNER`,
   `AZURE_TENANT_ID_PARTNER`, `AZURE_SUBSCRIPTION_ID_PARTNER` and
   `CI_AZURE_RG_PARTNER`. Use the federated Actions identity to verify that ARM
   subscription GET returns `Enabled`, and that group cost, budget and VM-change
   queries succeed. The partner stays ineligible until the first charges of
   the month appear.
5. Only after resolving the spending requirement, set `CI_AZURE_PARTNER_ENABLED`
   to `true` and dispatch the chooser. Direct partner dispatch and pins are
   unsupported. To withdraw, remove the switch and publish a fresh decision.
   Check already queued jobs and let cleanup finish before retiring the fleet.

The lookup accepts only a successful first attempt on `development` in
this repository with one successful `decide` and one successful `route <label>`
job. Freshness is measured from the time `decide` finished. A failed or
retried check can be replaced by a new dispatch.

| Operation | Command |
|---|---|
| Pin sponsorship | `gh variable set CI_AZURE_ENVIRONMENT_PIN -R dataplat/dbatools --body sponsorship` |
| Restore automatic decisions | `gh variable delete CI_AZURE_ENVIRONMENT_PIN -R dataplat/dbatools` |
| Publish a fresh decision | `gh workflow run ci-azure-environment.yml -R dataplat/dbatools` |
| Dispatch one MSDN build after rollout | `gh workflow run ci-azure.yml -R dataplat/dbatools -f runner_label=dbatools-modern-msdn` |

An MSDN pin bypasses the spend threshold. Keep automatic routing enabled for
normal service. After changing a pin, start a fresh check and verify the route
job. Re-running an old check invalidates it. Authorized builds keep their fleet,
including retries of failed jobs. Re-running all jobs chooses again unless a
dispatch supplied an explicit label. Start a new dispatch to clear that input.

### Deployment and recovery

Deploy the sponsorship **only from `ci/fleet-filter-live`** until the lease
migration is verified. That branch carries the live package plus job filtering.
Before upgrading it to the development controller, prove lease renewal on MSDN
during passes longer than 60 seconds, then provision the sponsorship lease with
`controller-infra.ps1 -Environment sponsorship -LeaseOnly`. The sponsorship
fallback allows 16 runners. To lift it, add `"quotaReader": true` to that entry
and run `controller-infra.ps1 -Environment sponsorship` after migration. This
raises the spending ceiling too.

Deploy every bootstrap update to both environments, MSDN first. Carry the
matching runner pin in `image-scripts/step1-tools.ps1` to the live branch too.
The version check reads only the sponsorship package. Verify both deployed
commits in the `fleets:` traces before treating a deprecation issue as resolved.

* Use a clean checkout, including ignored files under `.github/runners`.
  Rehearse on MSDN with `deploy-controller.ps1 -Environment msdn -DryRun true`,
  verify all four targets and the heartbeat decision, then arm the same commit
  with `-DryRun false`. Check lease acquisition, heartbeat and release.
* Replace the live sponsorship package when the scale set is empty and settled
  and no CI runs are active or waiting. Omit `-DryRun` to preserve its live state.
  Verify the new build, four pool targets, no uncertainty or errors and a
  heartbeat within 12 minutes. Otherwise restore the last good package.
* To withdraw MSDN, pin sponsorship and confirm a fresh `route dbatools-modern`.
  Cancel stranded MSDN runs, check again five minutes later and restart them
  without an explicit label. Leave the controller armed to drain VMs, orphaned
  networking and runner registrations before disarming. Keep the filter on
  sponsorship while older runs can still be retried on MSDN. Revert the routing
  change if routing itself fails.

## Key facts

| Thing | Value |
|---|---|
| Runner labels | Base `dbatools-modern` plus exactly one pool label: `dbatools-pool-potatoqualitee`, `dbatools-pool-andreasjordan`, `dbatools-pool-niphlod`, or `dbatools-pool-community` |
| Golden image | `dbatoolsGallery/dbatools-modern-image` — Server 2022, SQL 2017/2019/2022 Developer (instances `SQL2017/SQL2019/SQL2022`, ports 14334/14335/14336, Manual start, mixed auth sa=AppVeyor convention) |
| Legacy image | `dbatoolsGallery/dbatools-golden-image` v1.0.0 — Server 2012, PS 3.0, SQL 2008R2/2012/2014/2016/2017 (used by weekly `ps3-smoke.yml`, runnerless); v2.0.0 adds WMF 5.1 (PS 5.1) for a future legacy runner pool |
| Runner version | `$runnerVersion` and `$runnerSha256` in `bootstrap-runner.ps1`, installed at boot because `--disableupdate` stops the runner from updating itself; `image-scripts/step1-tools.ps1` stages the same pair in the image (a test fails when they differ). GitHub refuses a version once its deprecation date passes, so the controller's daily `RunnerVersionCheck` reads that schedule and opens a "CI runner deprecation" issue with the next version and hash as soon as GitHub sets a date. Bump both files, deploy the controller, then rebuild the image |
| Runner execution | **Windows service as LocalSystem** (`config.cmd --runasservice --windowslogonaccount "NT AUTHORITY\SYSTEM"`). BITS works because LocalSystem is always logged on; no autologon, no plaintext password in the registry, no logon task, no second boot — the service starts during bootstrap and the VM takes its job on its first boot |
| Instance parity knobs | firewall off, `LocalAccountTokenFilterPolicy=1`, `@@SERVERNAME` repaired per job (all NSG-shielded) |
| Harness | the same `tests/appveyor.*.ps1` AppVeyor runs, not a fork, via `tests/gha.shim.ps1` (`APPVEYOR=True` drives Get-TestConfig). Changes to them must keep working on AppVeyor |
| Scaling controls | `controller/fleet-config.psd1` supplies defaults. Function app settings override them. The VMSS ceiling is 35. |
| CI markers | `(do <cmd>)` selects CI tests. `[do ci]` requests CI for opt-in branch pushes. They are compatible and unrelated. |
| Build queue | Workflow concurrency uses `queue: max`: one matrix build per lane consumes that lane's workers while later builds wait FIFO, matching AppVeyor account concurrency |
| Pool sizes | Up to ten dedicated workers per maintainer and five shared community workers. See the allocation policies below. |
| Outbound | Instance public IPs are the fleet's egress -- the subnet has no NAT gateway, no load balancer and no route table, and `defaultOutboundAccess` is unset, so implicit egress is not something to rely on. ~$8.31/mo and scales to zero with the fleet; a NAT gateway bills 24/7 against a fleet that is at zero capacity most of the day. Do not remove the IPs as a cost measure. |
| Azure auth | The Function uses managed identity for Azure operations. Legacy GitHub-hosted management workflows use OIDC. |
| Runner registration | The controller uses its GitHub App installation to mint short-lived registration tokens. |

## Selecting tests before allocating runners

After GitHub grants any required approval, the hosted `authorize` job in
`ci-azure.yml` checks for superseded builds before planning the matrix. Development pushes
and full dispatches get the full file plan. A dispatch with an explicit
`(do ...)` filter keeps the ten legacy jobs and worker-side command selection.
A marker in a merge commit cannot narrow development coverage.
GitHub still marks a superseded development build successful without releasing
any self-hosted jobs.

For a pull request, the hosted job and each Windows worker check out the same
GitHub merge commit. The planner compares it with its first parent. It
includes changed tests, tests for changed commands and their transitive callers,
and the general dbatools tests. This also applies to helpers in subdirectories
of `private/functions/`. A nested helper referenced by the module entry point
or other private scripts outside the command tree retains full coverage.
The general test runs the command structure analyzer
in `tests/dbatools.CommandStructure.ps1`. Editing a test alone does not select
callers of the command it tests. Updating a PR branch from development keeps the diff
limited to the PR while using the merged checkout to discover new callers.
The PR title does not narrow coverage.

The Windows runner fleet workflow covers controller, runner policy, janitor,
fleet tests and the provisioning tools listed in `Get-AzureUnreadScope`.
The same function lists what no Azure job reads at all: the other workflows,
the scripts and images of the other suites under `.github/scripts/` and
`.github/docker/`, `.claude/`, editor and repository settings, and Markdown
outside the folders of the module.
For a PowerShell file among all of these, the Azure matrix keeps one worker
running `dbatools.Tests.ps1`.
That check scans PowerShell files for byte order marks, tabs and trailing spaces.
Any other file among them selects nothing, whether it is added, edited or,
outside the fleet, deleted.
A mixed PR also runs the tests selected by its other files.
A PR that changes nothing else plans no job: `authorize` ends green with a
notice and `test` is skipped, so no VM starts.
`ci-azure.yml`, `install-dbatools-library.ps1` and the library pin reach the
worker and keep the full suite, like every path under `.github/` that the
function does not list.
The image build driver is a provisioning tool. The scripts it installs, the
bootstrap and the matrix planner still run all scenarios. Deletions and renames
also keep the full suite, even for fleet files. Unmapped shared changes, unknown
sources and unavailable diffs retain full coverage. Check the hosted planning
log for the path or command that caused a fallback.
Dynamic invocation can escape static caller discovery.

A PR run also starts no test job when the same plan already passed on the
same files in that PR. `Get-AzureTestInputKey` hashes the plan together with
the mode, content and path of every file in the merge checkout that a test can
read. It leaves out what `Get-AzureUnreadScope` calls unread. After every test
job of a PR run succeeded, the hosted `record` job stores an Actions cache
entry named after that key. `authorize` looks the key up before it releases
the matrix, without downloading anything. GitHub scopes an entry written by a
PR run to the merge ref of that PR, so another PR or branch cannot supply one.

A push that only touches another workflow, a script of another suite or a
document keeps the key and reuses the result of the push before it. The key
describes the merge commit, not the PR head. It therefore changes when
development changes a file a test reads, when a push takes a file back to its
state on development, and when the selection or the split of the tests
changes. A failed, cancelled or superseded run records nothing. A re-run, a
failed lookup and an evicted entry run the tests. GitHub evicts an entry that
nobody read for seven days.

Only nonempty scenarios request VMs on a planned run. The planner uses
`Get-TestsForScenario` from `tests/appveyor.common.ps1` and the instance markers
in `tests/pester.groups.ps1`. Only SINGLE (SQL 2022) can split. HADR and RESTART
always get separate SQL 2019 machines. RESTART changes service and machine state,
including certificates, accounts, ports and FILESTREAM.
Never fill spare time there with unrelated files.

For PRs selecting fewer than all enabled tests, aim for eight minutes of test
time per VM plus about two minutes of setup. An unsplit SINGLE, MULTI, COPY and
default can share a worker when their combined estimate fits. The job label
lists the scenarios together. The harness starts each distinct engine once,
mapping MULTI to SQL 2022 and 2017, and COPY to 2017 and 2022 respectively.
The target only controls scheduling and never truncates the file list.
Full plans keep their separate workers.

Prep and Pester consume the same explicit filenames on each job and retry.
Pester still sorts by name and invokes one file at a time with its own fixtures,
cleanup and retry budget. The PowerShell 7 SSPI check follows its file onto one
SINGLE worker. No pool routing or capacity policy is part of this plan.

### Balancing SINGLE

Use the median file seconds in `azure-test-seconds.csv`, six seconds for an
unknown file (about the SINGLE mean) and another 18 seconds for the separate
SSPI steps. Group by noun within the selection. Split families over 120 seconds
at file boundaries. Place the longest groups first on the least loaded job,
breaking ties by name and worker number.

A SINGLE worker repeats about 120 seconds of setup and harness overhead.
Start with one worker. For n workers, the ideal parallel time is at least the
larger of total file seconds divided by n and the longest indivisible group. Stop adding
workers when the next one would improve this bound by less than 60 seconds.
That threshold trades a minute of potential build time for two worker-minutes.
Keep the previous ceiling of one per five files rounded up, at most five.
For scoped PRs, also cap the worker count at the estimated SINGLE seconds
divided by 480, rounded up. Split SINGLE workers take no other scenarios.
The full suite currently uses five SINGLE workers and ten jobs overall.

### Refreshing timings

Use existing successful full runs with all ten jobs and no job reruns.
In PowerShell 7.4 or newer with authenticated `gh`, list recent candidates,
then supply their database IDs. Replace expired runs with recent full runs.
The initial sample used the following runs.

```powershell
gh run list -R dataplat/dbatools -w ci-azure.yml --status success -L 50 --json number,databaseId,event,attempt
$ids = @(
    49022388039
    49024548250
    49028691965
    49037612307
    49052900343
    49053640730
    49095260413
    49097844624
)
./.github/runners/Update-AzureTestTiming.ps1 -RunId $ids
git diff -- .github/runners/azure-test-seconds.csv
Invoke-Pester -Path .github/runners/tests/azure-test-matrix.Tests.ps1
```

When a file has changed substantially, an older median can be misleading.
For this snapshot only, replace the Remove-DbaDatabase row with the median
after #10917. Use the same approach with recent IDs for future changes.

```powershell
$recent = New-TemporaryFile
try {
    $changedRuns = @(
        49126178517
        49129560542
        49131679715
    )
    ./.github/runners/Update-AzureTestTiming.ps1 -RunId $changedRuns -Path $recent.FullName
    Import-Csv $recent.FullName | Where-Object File -eq "Remove-DbaDatabase.Tests.ps1"
} finally {
    Remove-Item -LiteralPath $recent.FullName
}
```

The script downloads one log archive per run, reads only combined job logs
and deletes the temporary archive. Each file contributes one observation
per run from first Running to final Completed. The retry loop in
`appveyor.pester.ps1` completes before the next file starts, so this includes
recurring retries and their wait time.
The median reduces the influence of occasional slow downloads and retries.
Review file counts and large changes before committing. Keep newer runs out
of the sample to check the plan. CI reads the committed CSV offline. Missing
data affects weights only. No workflow dispatch or Azure access is needed.

## Allocation policies

By default, qualifying maintainer activity or a live build requests ten VMs.
The maintainer window is one hour (`BOOST_HOURS`), including after eligible CI
completes. A hot community pool follows pending demand up to five. It keeps
three warm when empty during its 20-minute grace period. Both policies can
replace spent machines to keep a hot pool ready for another build.

The Function setting `DEMAND_POOLS` opts individual pools into sizing from
released jobs. Its default is empty. For example, `potatoqualitee` selects a
single pool and `potatoqualitee community` selects two. Other pools keep their
existing policies. This setting does not change the legacy CLI or the janitor.

* Count unique queued and in-progress jobs in the current attempt of
  `ci-azure.yml`, using the actual self-hosted runner and pool labels. A queued
  retry with nine copied successes needs one VM. Ten released maintainer jobs
  can request all ten at once. Community can run five at a time.
* Hosted authorization, pending approvals, waiting workflows, green skips and
  completed jobs contribute zero. A selected pool has no warm floor or idle
  grace. It may pay a cold-start delay on the next release.
* Match assignments against busy runners. Hold a pool at its observed size
  when those records disagree. Preserve unallocated machines until a reliable
  inventory and job snapshot identify them as surplus. A run can change status
  during the scan. If a workflow page fails validation, discard all four status
  listings. Repeat the full scan after one second and, if necessary, again
  after three more seconds. Three failed scans or an incomplete job or runner
  page stop the pass. The next event or safety timer retries with fresh state.
* When Azure lists no VMs but still reports a positive scale set capacity,
  wait three seconds before increasing it. Verify the inventory is still
  empty with no online runners. If nominal capacity fell to zero, request
  only the quota-limited increase. Keep the original target for unchanged
  drift and defer on other changes.
* Check `MAX_RUNNERS` against the combined targets for selected and legacy pools.
  Before cleanup, count each pool’s busy, idle and starting machines. Credit
  an unassigned VM to at most one deficit. A surplus in a different pool
  cannot take the job. A completed assignment from this VM’s lifetime can
  release its slot when its runner has disappeared from GitHub. Missing
  registration alone is insufficient evidence.
* For example, a community target of five with one busy VM and two spent VMs
  needs four fresh machines. Start them before waiting for cleanup when the
  scale set is settled and both nominal and physical capacity allow it.
  Spent VMs still count toward the physical `MAX_RUNNERS` limit until Azure
  removes them. An early scale request uses the pass’s only attempt, even if
  it times out. Continue cleanup on quota errors and refresh demand after
  trimming before making any remaining scale decision.
* Flexible VMSS can retain a higher nominal capacity after individual deletes.
  The nominal ceiling stays at 35 even if the physical limit is lowered. When
  nominal capacity reaches 35, growth waits for the fleet to empty. If the
  remaining slots cannot cover the full target and all current VMs could be
  removed, defer early growth. Keep counting VMs awaiting registration, but
  let bootstrap check whether they already ran a job. If a runner is online
  or a VM is still being created, use the remaining slots. An inconclusive
  check waits for the next pass. Azure also reports `Updating` during a
  probe of a spent VM. After verifying the fleet is empty, reset nominal
  capacity so the next pass can request the full target.
* Protect busy runners and trim spent members before usable idle runners.
  With demand sizing enabled, submit Azure
  removals in groups of up to ten. Wait for completion before recording each
  removal and reading inventory for the next stage. Reclaim nominal capacity
  downward only on a verified empty fleet.

### East US core quota

For the `dbatools-ci/dbatools-runners` scale set in East US, each
`Standard_D4ds_v5` VM consumes four cores against both the regional
`cores` limit and `standardDDSv5Family`. Before growing, FleetCore takes
the smaller whole-VM allowance across those two limits. It uses at least
four cores per actual instance even if the usage response lags. This clips
only the increase in nominal capacity. Pool demand, cleanup, registration
and the verified empty-fleet reclaim stay independent of quota.

The resource-group role alone cannot read subscription compute usage.
The controller backs off for an hour per worker after a 403. For an
unavailable limit it estimates from the 65 cores verified on December 13,
2026 and actual runner count. With 16 VMs and 33 nominal slots it requests
nothing. After one removal it can request 34 nominal, restoring 16 VMs.
The log distinguishes `source=fleet-estimate` from `source=subscription`.

The fallback cannot see other consumers such as the image builder. Azure
can also reject a request after a successful read. A synchronous quota
rejection ends that purchase attempt. Subsequent passes recompute room.
When quotas change, verify both rows with `az vm list-usage --location eastus`
and update `$fallbackLimit` in `Get-FleetQuotaSlots` to the smaller confirmed
limit if the controller still lacks access. Update the quota tests with it.
Other SKUs and regions keep the existing policy until explicitly mapped.

### Rollout and rollback

While two fleets exist, keep **all four lanes** in `DEMAND_POOLS` on both
controllers. The single-fleet pilot and rollback steps below apply only when
one environment exists.

Merging code does not deploy the Function. Before a pilot, verify the deployed
source and preserve the current package and settings for rollback. Deploy via
`deploy-controller.ps1` with the opt-in list empty. Keep a single capacity writer.
When a pool has drained and scaling has settled, opt it in via the Function app
setting. Compare the `released pool=` decisions, job start delays, matrix finish
times and billed hours on machines that never served a job. Check cold retries
separately. Watch the other pools for queue delays.

To restore the previous policy, remove the pool from the setting after it drains.
Remove the setting entirely to restore all default policies. A Function app
settings change can restart the worker. Use the saved package for a code rollback.

### Reconciliation across hosts

Two hosts have run the same queue concurrently
even at one configured instance and one message per batch. A live pass takes
a 60-second lease on the empty `fleet-reconcile` container before reading
demand. It renews every 15 seconds and releases on exit. If another host holds
the lease for 30 seconds the invocation fails so the queue can retry its hint.
If renewal fails, the pass stops issuing new operations. Requests already
accepted by Azure can still finish. Deletions submitted in this pass also
stay out of allocation, trimming and registration while Azure catches up.
They still count against physical headroom.

Before deploying this controller, provision the private container under the
existing storage account, scope Storage Blob Data Contributor to that container
for the Function identity, and set `FLEET_LOCK_ACCOUNT` to the account name.
`controller-infra.ps1` includes those steps. Preserve the current dry-run
setting and existing app configuration. A live pass fails closed if it cannot
acquire the lease. Dry runs do not take a lease. For local verification, run
`tests/Test-ReconcileLease.ps1` against Azurite as described in its header.

## Security model (public repo + self-hosted)

1. The workflow retains its existing contributor approval and authorization gates.
2. Runner VMs have no Azure identity or controller credentials.
3. NSG default-denies inbound. `debug.ps1 -Action open-rdp` opens 3389 to your current
   IP only and `close-rdp` removes it.

## Operations

```bash
# fleet state at a glance (instances + registered runners)
pwsh .github/runners/debug.ps1 -Environment sponsorship -Action list

# logs from a specific instance (no RDP, works with deny-all NSG)
pwsh .github/runners/debug.ps1 -Environment sponsorship -Action tail-runner -InstanceName dbatools-runners_xxxxxx
pwsh .github/runners/debug.ps1 -Environment sponsorship -Action tail-sql    -InstanceName dbatools-runners_xxxxxx
pwsh .github/runners/debug.ps1 -Environment sponsorship -Action run -InstanceName dbatools-runners_xxxxxx -Script "Get-Service MSSQL*"

# rebuild the modern golden image (new SQL CU, new tooling, or adding sql2025); run it
# from the repository root while the fleet is quiet: the 4-core build VM shares the
# eastus core quota with the runners, and the build stops when they hold every core
pwsh .github/runners/build-modern-image.ps1 -Environment sponsorship -ImageVersion 1.0.2 -Branch development
# then point the VMSS at the new version:
az vmss update --subscription <sponsorship id> -g dbatools-ci -n dbatools-runners --set virtualMachineProfile.storageProfile.imageReference.id=<new image version id>

# provision/repair all infrastructure (idempotent)
pwsh .github/runners/infra.ps1 -Environment sponsorship -ImageId <gallery image id>
```

## How a CI run flows

1. `ci-azure.yml` serializes builds per pool. Its hosted authorization job can
   skip a development build covered by a newer run without cancelling it.
   Authorized matrix jobs queue on the pool-specific label.
2. FleetCore tags each new VM and registers a single-use runner through Azure
   Run Command and `bootstrap-runner.ps1`. The LocalSystem Windows service starts
   on first boot.
3. Each job: sync repo at `C:\github\dbatools` → CRLF tests → one PowerShell session
   runs prep → instance setup (`appveyor.SQL*.ps1` set static ports, start services,
   EKM/HADR/master key) → `@@SERVERNAME` repair → Pester 6 → finalize → post.
4. The runner unregisters after one job. The controller removes the spent VM
   and checks the pool target before requesting more machines.

## Cost guardrails

- Budget `dbatools-ci-budget` covers the resource group with monthly spend alerts.
- Reconcile removes stale offline and never-registered instances. Inspect
  `FLEETSTAT` for VM age, boot and first observed online time. Observations
  are sampled by the controller and can lag actual startup.
- FleetCore reports `servedJob=True` for a completed assignment matched to the
  VM's lifetime during the pass. It also infers usage when a tagged runner has
  disappeared. It reports `False` for a tagged, online, idle runner it successfully
  deregistered. Other cases are `Unknown`. A spent bootstrap probe alone can
  mean setup failed. The legacy CLI still reports `False` when the registration
  timestamp is missing. Treat legacy `False` with `bootMin=unknown` as unknown.
  Cross-check GitHub assignments against the VM lifetime before counting waste.
- Reconcile reaps orphaned NICs and instance public IPs every pass (snapshot at the start,
  delete only what was orphaned then and still is), so IP-hours track VM-hours instead of
  outliving them.
- Weekly month-to-date spend lands on the "CI cost tracker" issue (Mondays).
- Ephemeral OS disks cost nothing; the only storage bill is the gallery replicas.
- Dead man's switch (last ditch): Azure Automation account `dbatools-ci-janitor`
  runs the `Remove-RunawayRunner` runbook every 6 hours, entirely independent
  of GitHub Actions (source: `janitor-runbook.ps1`, deployed manually). It preserves ten
  runners for each active maintainer CI lane and keeps that ten-runner pool for 20 minutes
  after completion, then stops protecting the expired lane; the five-minute controller
  performs exact scale-to-zero. For community, the janitor protects five runners while CI
  is live and the warm floor during grace, while the controller performs demand sizing.
  On sponsorship only, the existing manual `fleetCircuitOpenAt` scale set tag
  overrides this protection. A nonempty value tells the janitor to remove all
  runner VMs, including busy ones, and request zero capacity. The controller
  does not check this tag and may provision again if there is demand.
  Excess runners older than 4h are deleted -- VM age runs from
  creation, and 45m to register plus 20m completion grace plus a 90m job timeout is ~2.6h
  of legitimate life, so a tighter cap would kill busy VMs.
  If GitHub is unreachable, conservative age caps apply to all capacity.
  Smoke VMs have a two-hour limit. The smoke workflow tags the VM, NIC and
  public IP with `smokeRunId`, `smokeRunNumber` and `smokeExpiresAt` (UTC).
  A known VM creation time takes precedence over tags. Without one, the
  janitor accepts a valid expiry at most two hours ahead. Only matching,
  expired smoke tags can substitute for missing creation times on unattached
  smoke networking. The janitor preserves networking with unexpired or
  inconsistent tags for inspection, even with a known creation time.
  Known creation times retain the 15-minute provisioning grace period.
  The managed identity holds
  only the `dbatools-ci-operator` role on RG `dbatools-ci` -- no storage, no
  other resource groups. There is no all-day baseline; the switch caps runaway cost.

## Phase 0 gate results (2026-07-10)

- Azure guest agent answers run-command on the legacy image (the entire debug story).
- The .NET 8 runner 2.335.1 **works on Server 2012**: registered ephemeral, ran a job
  under PS 3.0, self-unregistered (see `phase0/README.md`).
- dbatools imports on PS 3.0 (718 commands) and the core battery passed 15/15 against
  SQL 2008 R2 and SQL 2017 via the runnerless pattern.
