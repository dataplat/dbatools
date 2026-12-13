#!/usr/bin/env bash
# Run from the repo root with Bash, jq and Python 3 with PyYAML.
set -euo pipefail

cleanup=$(python3 - <<'PY'
import yaml
with open(".github/workflows/ps3-smoke.yml") as f:
    steps = yaml.safe_load(f)["jobs"]["ps3-smoke"]["steps"]
cleanup = next(step["run"] for step in steps if step["name"] == "Delete and verify smoke resources")
print(cleanup.replace("${{ github.run_number }}", "156"))
PY
)

# Exhaust the delete retries without touching Azure. Feed the inventory to the real step.
az() {
    [[ $1 == resource && $2 == list ]] || return 1
    cat
    return "$LIST_STATUS"
}
sleep() { :; }
export -f az sleep

check() {
    local output status=0
    output=$(RG=test LIST_STATUS=${4:-0} bash -c "$cleanup" <<< "$1" 2>&1) || status=$?
    if [[ $status != "$2" || $output != *"$3"* ]]; then
        printf 'Unexpected cleanup result for %s (exit %s)\n%s\n' "$1" "$status" "$output" >&2
        exit 1
    fi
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
