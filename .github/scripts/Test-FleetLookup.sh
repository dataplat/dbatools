#!/usr/bin/env bash
# Execute the shipping lookup and publication steps against local fixtures.
set -euo pipefail
work="$(mktemp -d)"
trap 'rm -r "$work"' EXIT
python3 - "$work" <<'PYTHON'
import sys
import yaml
from pathlib import Path

def workflow(name):
    return yaml.safe_load(Path(".github/workflows", name + ".yml").read_text())

chooser = workflow("ci-azure-environment")
assert set(chooser[True]) == {"schedule", "workflow_dispatch"}
assert chooser[True]["schedule"] == [{"cron": "7,37 * * * *"}]
decide = chooser["jobs"]["decide"]
assert decide["outputs"]["estimate-expires-at"] == "${{ steps.choose.outputs.estimate-expires-at }}"
[publish] = chooser["jobs"]["publish"]["steps"]
assert publish["env"]["ESTIMATE_EXPIRES_AT"] == "${{ needs.decide.outputs.estimate-expires-at }}"
Path(sys.argv[1], "publish.sh").write_text(publish["run"])
smoke = workflow("ps3-smoke")[True]
assert set(smoke) == {"schedule", "workflow_dispatch"}
assert smoke["schedule"] == [{"cron": "0 3 * * 0"}]
shared = workflow("ci-azure-fleet")
assert set(shared[True]) == {"workflow_call"}
assert shared[True]["workflow_call"]["inputs"]["allow_partner"]["default"] is False
lookup = shared["jobs"]["lookup"]
assert lookup["runs-on"] == "ubuntu-latest"
assert lookup["concurrency"]["queue"] == "max"
[step] = lookup["steps"]
assert step["continue-on-error"] and "uses" not in step
assert "inputs.allow_partner" in step["env"]["PARTNER_ENABLED"]
assert "github.event.pull_request.head.repo.full_name == github.repository" in step["env"]["CAN_REFRESH"]
for caller, consumer in (("ci-azure","test"), ("ps3-smoke","ps3-smoke")):
    jobs = workflow(caller)["jobs"]
    fleet = jobs["fleet"]
    assert fleet["uses"] == "./.github/workflows/ci-azure-fleet.yml"
    assert fleet["permissions"] == {"actions":"write"}
    assert "secrets" not in fleet
    assert fleet["with"].get("allow_partner", False) == (caller == "ci-azure")
    assert "fleet" in jobs[consumer]["needs"]
    if caller == "ci-azure":
        assert fleet["needs"] == "authorize" and fleet["if"] == jobs["test"]["if"]
        assert jobs["authorize"]["permissions"]["actions"] == "read"
        assert jobs["test"]["permissions"] == {"contents":"read"}
        assert "needs.fleet.outputs.runner-label" in jobs["test"]["runs-on"][1]
    else:
        assert "needs.fleet.outputs.runner-label" in jobs[consumer]["steps"][0]["env"]["LABEL"]
    Path(sys.argv[1], caller + ".sh").write_text(step["run"])
PYTHON

# Several cases deliberately return nonzero.
set +e
mkdir "$work/fake"
cat > "$work/fake/gh" <<'EOF'
#!/usr/bin/env bash
# Fake only the GitHub transport. Exercise the shipping jq filters.
filter=""; path=""; method=""; ref=""; status=""
while [ $# -gt 0 ]; do
    case "$1" in
        --jq) filter="$2"; shift 2 ;;
        -X) method="$2"; shift 2 ;;
        ref=*) ref="$1"; shift ;;
        status=*) status="$1"; shift ;;
        repos/*) path="$1"; shift ;;
        *) shift ;;
    esac
done
[ -n "${GH_FAIL:-}" ] && exit 1
case "$path" in
    */workflows/ci-azure-environment.yml/dispatches)
        echo "$method $ref" >> "$CALLS"
        [ "$method $ref" = "POST ref=development" ] && [ "$MODE" != deny ] ;;
    */workflows/ci-azure-environment.yml/runs)
        if [ "$status" = status=completed ]; then
            if [ "$MODE" = refreshing ]; then
                jq -r "$filter" "$RUNS"
            else
                printf '%s\n' '{"total_count":0,"workflow_runs":[]}' | jq -r "$filter"
            fi
        elif [ "$MODE" = refreshing ]; then
            jq -r "$filter" "$RUNS.active"
        elif [ -f "$CALLS" ] || [ "$MODE" = join ]; then
            if [ ! -f "$CALLS.waited" ]; then
                touch "$CALLS.waited"
                jq -r "$filter" "$RUNS"
            elif [ "$MODE" = fail ]; then
                jq '.workflow_runs[0].id=778 | .workflow_runs[0].conclusion="failure"' "$RUNS" | jq -r "$filter"
            else
                jq -r "$filter" "$RUNS.new"
            fi
        else
            jq -r "$filter" "$RUNS"
        fi ;;
    */runs/777/attempts/1/jobs) jq -r "$filter" "$JOBS" ;;
    */runs/778/attempts/1/jobs) jq -r "$filter" "$JOBS.new" ;;
    *) exit 1 ;;
esac
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$work/fake/sleep"
chmod +x "$work/fake/gh" "$work/fake/sleep"

now=$(date -u +%s)
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
runs() { # attempt, conclusion, event, head repository
    cat > "$work/runs.json" <<EOF
{"workflow_runs":[{"id":777,"status":"completed","run_attempt":${1:-1},"conclusion":"${2:-success}","head_branch":"development","event":"${3:-schedule}","repository":{"full_name":"dataplat/dbatools"},"head_repository":{"full_name":"${4:-dataplat/dbatools}"}}]}
EOF
}
jobs() { # name of the publish job, age of decide in seconds, extra job, publish conclusion
    cat > "$work/jobs.json" <<EOF
{"jobs":[{"name":"decide","conclusion":"success","completed_at":"$(iso $((now - $2)))"},{"name":"$1","conclusion":"${4:-success}","completed_at":"$(iso "$now")"}${3:-}]}
EOF
}
failed=0
check() { # case name, expected exit code, expected label, expected text in the last line, optional workflow
    local out rc got last workflow calls expected
    local workflows=(ci-azure ps3-smoke)
    if [ "$#" -eq 5 ]; then
        workflows=("$5")
    fi
    out="$work/output"
    for workflow in "${workflows[@]}"; do
        : > "$out"
        rm -f "$work/calls" "$work/calls.waited"
        local partner=""
        if [ "$workflow" = ci-azure ]; then partner="${ENABLED:-}"; fi
        env -i PATH="$work/fake:$PATH" GITHUB_REPOSITORY=dataplat/dbatools GITHUB_OUTPUT="$out" \
            CAN_REFRESH="${REFRESH:-false}" CALLS="$work/calls" MODE="${MODE:-ok}" \
            PARTNER_ENABLED="$partner" RUNS="$work/runs.json" JOBS="$work/jobs.json" REQUESTED_LABEL="${REQ:-}" GH_FAIL="${GH_FAIL:-}" \
            bash "$work/$workflow.sh" > "$work/stdout" 2>&1
        rc=$?
        got="$(cat "$out")"
        last="$(tail -1 "$work/stdout")"
        calls=$(cat "$work/calls" 2>/dev/null)
        expected=""
        if [ "${DISPATCH:-}" = yes ]; then expected="POST ref=development"; fi
        if [ "$calls" = "$expected" ] && [ "$rc" = "$2" ] && [ "$got" = "$3" ] && [[ "$last" == *"$4"* ]]; then
            echo "ok    $workflow: $1"
        else
            echo "FAIL  $workflow: $1: rc=$rc calls='$calls' output='$got' last='$last'"
            failed=1
        fi
    done
}
sponsorship="runner-label=dbatools-modern"
msdn="runner-label=dbatools-modern-msdn"

runs; jobs "route dbatools-modern-msdn" 600
check "fresh msdn decision" 0 "$msdn" "check run 777"
runs; jobs "route dbatools-modern-partner" 600
check "partner disabled" 0 "$sponsorship" "fallback"
ENABLED=true check "fresh partner decision" 0 "runner-label=dbatools-modern-partner" "check run 777" ci-azure
ENABLED=true check "fresh partner decision falls back to sponsorship" 0 "$sponsorship" "fallback" ps3-smoke
runs; jobs "route dbatools-modern-partner" 600 "" failure
ENABLED=true check "partner route with failed publication is never used" 0 "$sponsorship" "invalid decision" ci-azure
runs; jobs "route dbatools-modern-partner" 2200
ENABLED=true check "expired partner decision" 0 "$sponsorship" "fallback"
ENABLED=true REQ=dbatools-modern-partner check "no direct partner dispatch" 1 "" "Unknown runner_label"
runs; jobs "route dbatools-modern" 600
check "fresh sponsorship decision" 0 "$sponsorship" "check run 777"
runs; jobs "route dbatools-modern-msdn" 4600
check "decide older than 75 minutes, publish fresh" 0 "$sponsorship" "fallback"
runs 2; jobs "route dbatools-modern-msdn" 600
check "check was re-run (attempt 2)" 0 "$sponsorship" "fallback"
runs 1 failure; jobs "route dbatools-modern-msdn" 600
check "latest check failed" 0 "$sponsorship" "fallback"
runs 1 success pull_request; jobs "route dbatools-modern-msdn" 600
check "check started by a pull request" 0 "$sponsorship" "fallback"
runs 1 success schedule evil/dbatools; jobs "route dbatools-modern-msdn" 600
check "head repository is a fork" 0 "$sponsorship" "fallback"
runs; jobs "route dbatools-modern-msdn" 600 ',{"name":"route dbatools-modern","conclusion":"success","completed_at":"x"}'
check "three jobs" 0 "$sponsorship" "fallback"
runs; jobs "route dbatools-modern-typo" 600
check "unknown label published" 0 "$sponsorship" "fallback"
runs; jobs "route dbatools-modern dbatools-modern-msdn" 600
check "two labels in one job name" 0 "$sponsorship" "fallback"
runs; jobs "route dbatools-modern-msdn" -600
check "decide in the future" 0 "$sponsorship" "fallback"
runs; jobs "route dbatools-modern-msdn" 600
GH_FAIL=1 check "gh fails" 0 "$sponsorship" "fallback"
cat > "$work/jobs.json" <<EOF
{"jobs":[{"name":"route dbatools-modern","conclusion":"success","completed_at":"$(iso $((now - 600)))"},{"name":"route dbatools-modern-msdn","conclusion":"success","completed_at":"$(iso "$now")"}]}
EOF
runs
check "two route jobs and no decide job" 0 "$sponsorship" "fallback"
REQ="dbatools-modern-msdn" check "dispatch input msdn" 0 "$msdn" "dispatch input"
REQ="dbatools-modern dbatools-modern-msdn" check "dispatch input with two labels" 1 "" "Unknown runner_label"
REQ="modern" check "dispatch input that is part of a label" 1 "" "Unknown runner_label"

# On-demand checks are shared and fixed to the trusted branch.
runs 1 success workflow_dispatch
jq '.workflow_runs[0].id=778' "$work/runs.json" > "$work/runs.json.new"
jobs "route dbatools-modern-msdn" 2
cp "$work/jobs.json" "$work/jobs.json.new"
REFRESH=true check "fresh decision needs no dispatch" 0 "$msdn" "check run 777"
jobs "route dbatools-modern-partner" 2200
REFRESH=true DISPATCH=yes check "refresh expired partner once" 0 "$msdn" "check run 778"
jobs "route dbatools-modern-msdn" 4600
REFRESH=true DISPATCH=yes check "refresh expired MSDN once" 0 "$msdn" "check run 778"
REFRESH=true DISPATCH=yes MODE=deny check "dispatch rejected" 0 "$sponsorship" "refresh unavailable"
REFRESH=true DISPATCH=yes MODE=fail check "refresh failed" 0 "$sponsorship" "refresh failed"
REFRESH=true REQ=dbatools-modern check "explicit dispatch needs no refresh" 0 "$sponsorship" "dispatch input"
runs 2
REFRESH=true DISPATCH=yes check "replace a retry with a fresh decision" 0 "$msdn" "check run 778"
runs 1 failure
REFRESH=true DISPATCH=yes check "replace a failed decision" 0 "$msdn" "check run 778"
runs
sed -i 's/"status":"completed"/"status":"in_progress"/' "$work/runs.json"
REFRESH=true MODE=join check "join an existing check" 0 "$msdn" "check run 778"
runs 1 success workflow_dispatch
jq '.workflow_runs[0] |= (.id=778 | .status="in_progress" | .conclusion=null)' "$work/runs.json" > "$work/runs.json.active"
jobs "route dbatools-modern-msdn" 600
MODE=refreshing check "fork reuses a fresh completed decision during a refresh" 0 "$msdn" "check run 777" ci-azure
jobs "route dbatools-modern-msdn" 4600
MODE=refreshing check "fork ignores an expired completed decision during a refresh" 0 "$sponsorship" "no fresh decision" ci-azure
echo '{"total_count":0,"workflow_runs":[]}' > "$work/runs.json"
REFRESH=true DISPATCH=yes check "first use" 0 "$msdn" "check run 778"
check "fork cannot request a refresh" 0 "$sponsorship" "fallback"

# Advance the publisher's wall clock after the chooser emitted its decision.
cat > "$work/fake/date" <<'EOF'
#!/usr/bin/env bash
if [ "$*" = "-u +%s" ]; then
    exec "$REAL_DATE" -u -d "$FIXTURE_NOW" +%s
fi
exec "$REAL_DATE" "$@"
EOF
chmod +x "$work/fake/date"
check_publish() {
    local expiry="$1" now="$2" expected="$3" rc
    env -i PATH="$work/fake:$PATH" REAL_DATE="$(command -v date)" FIXTURE_NOW="$now" ESTIMATE_EXPIRES_AT="$expiry" \
        bash -e "$work/publish.sh" > "$work/stdout" 2>&1
    rc=$?
    if [ "$rc" = "$expected" ]; then
        echo "ok    publisher: expiry '$expiry' at $now"
    else
        echo "FAIL  publisher: expiry '$expiry' at $now: rc=$rc output='$(cat "$work/stdout")'"
        failed=1
    fi
}
check_publish "2026-12-19T19:00:00Z" "2026-12-19T18:59:59Z" 0
check_publish "2026-12-19T19:00:00Z" "2026-12-19T19:00:00Z" 1
check_publish "2026-12-19T19:00:00Z" "2026-12-19T19:00:01Z" 1
check_publish "" "2026-12-19T19:00:01Z" 0
exit "$failed"
