#!/usr/bin/env bash
set -uo pipefail
[ -n "${GITHUB_ACTIONS:-}" ] || { echo "CI only"; exit 64; }
. scripts/lib/runtime-shaders.sh 2>/dev/null || true
bad=0
run() { echo "== $1"; shift; "$@" > "$RUNNER_TEMP/part.log" 2>&1; local s=$?; grep -E "^test result|^test .*(drain|quit|store|storage|unsaved)|FAILED|panicked|^error" -A5 "$RUNNER_TEMP/part.log" | head -70; [ "$s" = 0 ] || { bad=1; echo "FAILED with $s"; tail -30 "$RUNNER_TEMP/part.log"; }; }
run "ardia-webkit" cargo test --locked -p ardia-webkit --lib site_data
run "ardia-app webkit" cargo test --locked -p ardia-app --lib webkit::
run "the real quit" cargo test --locked -p ardia-app --test integration drain
run "clippy" cargo clippy --locked -p ardia-webkit -p ardia-app --all-targets -- -D warnings
echo "TESTS bad=$bad"
exit "$bad"
