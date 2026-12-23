#!/bin/bash
set -uo pipefail
out=pending-stop-out
mkdir -p "$out"
bad=0
note() { echo "RESULT $*"; }
build() { cargo test --locked -p ardia-app --test macos_harnesses --no-run --message-format=json-render-diagnostics > "$RUNNER_TEMP/built.json"; }
whole() { cargo test --locked -p ardia-app --test macos_harnesses -- webkit_native > "$out/$1.log" 2>&1; }
sw_vers
node --test scripts/gpui-invariants.test.mjs > "$out/invariants.log" 2>&1
note "invariants: $(grep -E '^(ℹ|#) (pass|fail)' "$out/invariants.log" | tr '\n' ' ')"
grep -E "^(✖|not ok)" "$out/invariants.log"
note "kani inventory: $(node scripts/ci/kani.mjs check 2>&1 | tail -1)"
build || { note "BUILD failed"; exit 1; }
exe=$(python3 -I -c 'import json, sys
for line in open(sys.argv[1]):
    if line.startswith("{"):
        m = json.loads(line)
        if m.get("executable") and m.get("target", {}).get("name") == "macos_harnesses":
            print(m["executable"])' "$RUNNER_TEMP/built.json" | tail -1)
cp "$exe" "$out/pending-stop-harness" && strip -S -x "$out/pending-stop-harness" && codesign --force --sign - "$out/pending-stop-harness" || { note "PACKAGE failed"; exit 1; }
cp scripts/agent/pending-stop-package.sh "$out/run.sh"
note "package $(($(wc -c < "$out/pending-stop-harness") >> 20)) MB"
"$out/run.sh" --checks 10 --fresh 2 || note "run.sh ended with $?"
grep -h -A26 -m2 "^EXAMPLE" "$out"/results-*/check-held-1.log | head -60
grep -hE -A22 "^(STUCK [A-IK-M]|CAME BACK)" "$out"/results-*/*.log | head -200
exit "$bad"
