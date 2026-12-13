#!/usr/bin/env bash
# Run from the repo root with Bash, jq and Python 3 with PyYAML.
set -euo pipefail

workflow=$(python3 - <<'PY'
import json, yaml
with open(".github/workflows/ps3-smoke.yml") as f:
    job = yaml.safe_load(f)["jobs"]["ps3-smoke"]
steps = {step.get("name"): step for step in job["steps"]}
smoke = steps["Boot legacy VM and run smoke"]
cleanup = steps["Delete and verify smoke resources"]
print(json.dumps({
    "job": job["timeout-minutes"],
    "smoke": smoke["timeout-minutes"],
    "cleanup": cleanup["timeout-minutes"],
    "run": cleanup["run"].replace("${{ github.run_number }}", "156"),
}))
PY
)
cleanup=$(jq -r .run <<< "$workflow")
limit=$(jq .cleanup <<< "$workflow")

# The smoke and the cleanup fit the job, with three minutes for setup and both logins.
if [[ $(jq '.smoke + .cleanup + 3 <= .job' <<< "$workflow") != true ]]; then
    printf 'The step timeouts no longer fit the job timeout: %s\n' "$(jq -c 'del(.run)' <<< "$workflow")" >&2
    exit 1
fi

# Exhaust the delete retries without touching Azure. Feed the inventory to the real step.
# The step reads its clock with date, which reads the file CLOCK here. sleep and the fake
# az move that clock instead of waiting, so the retries reach their deadline at once.
# timeout hands the fake az, by its full path, the time limit it would enforce. The fake
# refuses to run without one, so every az call in the step stays bounded. Each delete
# fails DELETE_FAILURES times with DELETE_ERROR, taking FAIL_SECONDS, then succeeds. From
# attempt HANG_FROM on, a delete hangs until it is killed at its limit. With SLOW_LIST
# the inventory takes its whole limit before it answers.
fake=$(mktemp -d)
trap 'rm -rf "$fake"' EXIT
cat > "$fake/az" <<'SH'
#!/usr/bin/env bash
spend() { echo $(($(cat "$CLOCK") + $1)) > "$CLOCK"; }
if [[ $* == fake-probe ]]; then
    echo "fake az"
    exit 0
fi
if [[ -z ${TIME_LIMIT:-} ]]; then
    printf 'az ran without a time limit: %s\n' "$*" >&2
    exit 1
fi
if [[ $1 == resource && $2 == list ]]; then
    if [[ -n $SLOW_LIST ]]; then
        spend "$TIME_LIMIT"
    fi
    printf '%s' "$INVENTORY"
    exit "$LIST_STATUS"
fi
printf '%s\n' "$*" >> "$CALLS"
attempt=$(grep -c "^$1 $2 " "$CALLS")
if (( HANG_FROM > 0 && attempt >= HANG_FROM )) || (( attempt <= DELETE_FAILURES && FAIL_SECONDS >= TIME_LIMIT )); then
    spend "$TIME_LIMIT"
    exit 124
fi
if (( attempt <= DELETE_FAILURES )); then
    spend "$FAIL_SECONDS"
    printf '%s\n' "$DELETE_ERROR" >&2
    exit 1
fi
SH
chmod +x "$fake/az"
date() {
    [[ $* == +%s ]] || return 1
    cat "$CLOCK"
}
sleep() {
    echo $(($(cat "$CLOCK") + $1)) > "$CLOCK"
}
timeout() {
    if [[ ! $1 =~ ^[1-9][0-9]*$ || $2 != az ]]; then
        printf 'unexpected timeout call: %s\n' "$*" >&2
        return 125
    fi
    TIME_LIMIT=$1 "$FAKE/az" "${@:3}"
}
unset -f az
unset BASH_ENV
export -f date sleep timeout
export PATH="$fake:$PATH" FAKE="$fake" CALLS="$fake/calls" CLOCK="$fake/clock" RG=test

# Stop before any delete unless the step, run the same way, gets the fakes: an az function
# from the environment or a temporary folder that cannot run programs would bypass them.
probe=$(bash -c '
    printf "%s %s %s " "$(type -t timeout)" "$(type -t date)" "$(type -P az)"
    if [[ $(type -t az) == file && $(type -P az) == "$FAKE/az" ]]; then
        az fake-probe
    fi
' 2>&1 || true)
if [[ $probe != "function function $fake/az fake az" ]]; then
    printf 'The cleanup would not run against the fakes, stopping: %s\n' "$probe" >&2
    exit 1
fi

start=1000000
check() {
    local output status=0
    : > "$CALLS"
    echo "$start" > "$CLOCK"
    output=$(
        export INVENTORY="$1" LIST_STATUS="${4:-0}" SLOW_LIST="${SLOW_LIST:-}" HANG_FROM="${HANG_FROM:-0}"
        export DELETE_FAILURES="${DELETE_FAILURES:-1000}" DELETE_ERROR="${DELETE_ERROR:-Code: Conflict}"
        export FAIL_SECONDS="${FAIL_SECONDS:-0}"
        bash -c "$cleanup" 2>&1
    ) || status=$?
    if [[ $status != "$2" || $output != *"$3"* ]]; then
        printf 'Unexpected cleanup result for %s (exit %s)\n%s\n' "$1" "$status" "$output" >&2
        exit 1
    fi
}

attempts() {
    grep -c "^$1 " "$CALLS" || true
}

expect_attempts() {
    local counts
    counts="$(attempts "vm delete") $(attempts "network nic") $(attempts "network public-ip")"
    if [[ $counts != "$*" ]]; then
        printf 'Expected delete attempts (vm nic ip) %s, got %s\n' "$*" "$counts" >&2
        cat "$CALLS" >&2
        exit 1
    fi
}

elapsed() {
    echo $(($(cat "$CLOCK") - start))
}

check '[{"name":"ps3smoke-156publicip"}]' 1 $'\nps3smoke-156publicip'
check '[{"name":"PS3Smoke-156vmnic"}]' 1 $'\nPS3Smoke-156vmnic'
check '[{"name":"PS3SMOKE-156"}]' 1 $'\nPS3SMOKE-156'
check '[{"name":"ps3smoke-1560PublicIP"}]' 0 ''
check '[]' 0 ''
check '[]' 1 'Could not verify' 1
check 'invalid' 1 'Could not verify'
check '' 1 'Could not verify'
check '{}' 1 'Could not verify'

# A VM delete refused for as long as a stray Run Command lasts is retried well past the
# three attempts it once had, once every 30 seconds from second 0 to second 810, and stops
# at the 14-minute deadline. The network deletes after it still get one attempt each.
check '[]' 0 'giving up: az vm delete'
expect_attempts 28 1 1

# A delete that hangs is cut off at the time left, the network deletes after it still get
# their attempt, and the inventory still reports.
HANG_FROM=1 check '[{"name":"ps3smoke-156"}]' 1 $'\nps3smoke-156'
expect_attempts 1 1 1

# The longest cleanup: the first VM delete fails after 809 seconds, just early enough for
# one more attempt a second before the deadline. That attempt hangs for the 60 seconds
# every last attempt gets, so do the network deletes, and the inventory takes its whole
# limit. The step must still end a minute or more before its own limit.
FAIL_SECONDS=809 HANG_FROM=2 SLOW_LIST=1 check '[{"name":"ps3smoke-156"}]' 1 $'\nps3smoke-156'
expect_attempts 2 1 1
spent=$(elapsed)
if (( spent != 14 * 60 - 1 + 60 * 3 + 120 || spent + 60 > limit * 60 )); then
    printf 'The longest cleanup takes %s seconds, with %s minutes for the step\n' "$spent" "$limit" >&2
    exit 1
fi

# A delete that recovers is not repeated, and the next delete still runs.
DELETE_FAILURES=2 check '[]' 0 'delete attempt 2 failed, retrying'
expect_attempts 3 3 3

# A resource that was never created, or is already gone, ends its retries at once.
DELETE_ERROR="Code: ResourceNotFound" check '[]' 0 ''
expect_attempts 1 1 1
DELETE_ERROR="Code: NotFound" check '[]' 0 ''
expect_attempts 1 1 1
