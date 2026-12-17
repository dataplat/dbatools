#!/usr/bin/env bash
# Execute both shipping lookup steps against local Actions responses.
set -euo pipefail
work="$(mktemp -d)"
trap 'rm -r "$work"' EXIT
python3 - "$work" <<'PYTHON'
import sys
import yaml
from pathlib import Path

def read_lookup(workflow, job):
    source = Path(".github/workflows", workflow + ".yml").read_text()
    steps = yaml.safe_load(source)["jobs"][job]["steps"]
    [step] = [s for s in steps if s.get("id") == "fleet"]
    if not step.get("continue-on-error"):
        raise ValueError("lookup must fail open to sponsorship")
    return step["run"]

for workflow, job in (("ci-azure", "authorize"), ("ps3-smoke", "ps3-smoke")):
    Path(sys.argv[1], workflow + ".sh").write_text(read_lookup(workflow, job))
PYTHON

# Several cases deliberately return nonzero.
set +e
mkdir "$work/fake"
cat > "$work/fake/gh" <<'EOF'
#!/usr/bin/env bash
# fake gh: answers the two API calls of the lookup from fixture files
filter=""; path=""
while [ $# -gt 0 ]; do
    case "$1" in
        --jq) filter="$2"; shift 2 ;;
        repos/*) path="$1"; shift ;;
        *) shift ;;
    esac
done
[ -n "${GH_FAIL:-}" ] && exit 1
case "$path" in
    */workflows/*) jq -r "$filter" "$RUNS" ;;
    */attempts/1/jobs) jq -r "$filter" "$JOBS" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$work/fake/gh"

now=$(date -u +%s)
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
runs() { # attempt, conclusion, event, head repository
    cat > "$work/runs.json" <<EOF
{"workflow_runs":[{"id":777,"run_attempt":${1:-1},"conclusion":"${2:-success}","head_branch":"development","event":"${3:-schedule}","repository":{"full_name":"dataplat/dbatools"},"head_repository":{"full_name":"${4:-dataplat/dbatools}"}}]}
EOF
}
jobs() { # name of the publish job, age of decide in seconds, extra job
    cat > "$work/jobs.json" <<EOF
{"jobs":[{"name":"decide","conclusion":"success","completed_at":"$(iso $((now - $2)))"},{"name":"$1","conclusion":"success","completed_at":"$(iso "$now")"}${3:-}]}
EOF
}
failed=0
check() { # case name, expected exit code, expected label, expected text in the last line, optional workflow
    local out rc got last workflow
    local workflows=(ci-azure ps3-smoke)
    if [ "$#" -eq 5 ]; then
        workflows=("$5")
    fi
    out="$work/output"
    for workflow in "${workflows[@]}"; do
        : > "$out"
        env -i PATH="$work/fake:$PATH" GITHUB_REPOSITORY=dataplat/dbatools GITHUB_OUTPUT="$out" \
            PARTNER_ENABLED="${ENABLED:-}" RUNS="$work/runs.json" JOBS="$work/jobs.json" REQUESTED_LABEL="${REQ:-}" GH_FAIL="${GH_FAIL:-}" \
            bash "$work/$workflow.sh" > "$work/stdout" 2>&1
        rc=$?
        got="$(cat "$out")"
        last="$(tail -1 "$work/stdout")"
        if [ "$rc" = "$2" ] && [ "$got" = "$3" ] && [[ "$last" == *"$4"* ]]; then
            echo "ok    $workflow: $1"
        else
            echo "FAIL  $workflow: $1: rc=$rc output='$got' last='$last'"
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

exit "$failed"
