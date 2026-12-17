# Fleet policy constants. This file is the single source of truth for the numbers that
# used to live in runner-reconcile.yml's env: block, and tests/runner-policy.Tests.ps1
# asserts the janitor stays aligned with it.
#
# Every key can be overridden by an app setting of the same name on the Function App,
# which is the emergency lever: change one number in the portal, no redeploy. The
# committed values here are what the fleet runs on normally.
@{
    # Base runner label of every fleet, by subscription id. The first is the primary:
    # read from this file only. An app setting cannot override it.
    FLEETS                  = "fda988ac-f308-440e-ad06-ad1c3f026218=dbatools-modern 65a430fb-5a9a-49ff-969e-05d1beaa88fb=dbatools-modern-msdn sha256:cf552c971a59d87d1eaac26657b9496f5942f4c931c2d241fff38523ad146694=dbatools-modern-partner"

    FLEET_NAME              = ""
    QUOTA_FALLBACK_CORES    = 65
    # Cores this fleet may use at most, whatever the subscription allows. 0 = no ceiling.
    QUOTA_CEILING_CORES     = 0

    # Hard VMSS ceiling. Get-DesiredRunnerPools throws rather than exceed it.
    MAX_RUNNERS             = 35

    # Shared lane for everyone who is not a maintainer.
    COMMUNITY_COUNT         = 5
    COMMUNITY_GRACE_MINUTES = 20

    # Space-separated lanes sized only from released ci-azure jobs. Empty keeps
    # every lane on the existing policy. This setting belongs to the Function.
    DEMAND_POOLS            = ""

    # Each maintainer gets an independent lane.
    BOOST_USERS             = "potatoqualitee andreasjordan niphlod"
    BOOST_COUNT             = 10
    BOOST_HOURS             = 1

    # A live ci-azure run that has no jobs and has not moved for this many minutes is a
    # ghost GitHub never started (2026-11-11: seven of them held 15 idle runners for days).
    # Ghosts stop heating lanes; see Get-GhostCiRunId in runner-policy.ps1. Zero disables.
    GHOST_RUN_MINUTES       = 30

    # Held by a lane that is hot but has nothing pending. Mirrored by $warmFloor in
    # janitor-runbook.ps1.
    WARM_FLOOR              = 3

    # Users whose pushes do NOT heat a lane unless the head commit carries CI_MARKER.
    OPT_IN_PUSH_USERS       = "potatoqualitee"
    CI_MARKER               = "[do ci]"

    # Base runner label. Pool labels are dbatools-pool-<lane> on top of it.
    RUNNER_LABEL            = "dbatools-modern"
    POOL_LABEL_PREFIX       = "dbatools-pool-"

    # Workflow the controller reads demand from and dispatches marked pushes to.
    CI_WORKFLOW             = "ci-azure.yml"

    # The GitHub login of the controller's App. The daily runner version check only
    # touches issues opened under this login, never one another bot or a person opened.
    BOT_LOGIN               = "dbatools-fleet-controller[bot]"

    # A queued nudge older than this is dropped unprocessed. Every pass re-reads all
    # of GitHub and Azure anyway, so a stale wake-up adds nothing -- and when a run
    # burst backs the queue up (2026-08-08: 3.3 hours behind), replaying old nudges
    # one serialized pass at a time is exactly what keeps it behind. The safety tick
    # enqueues a fresh nudge every five minutes, so dropping never strands the fleet.
    # Zero disables the drop.
    STALE_NUDGE_MINUTES     = 5
}
