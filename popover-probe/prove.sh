set -euo pipefail
mkdir -p popover-probe/out
build() { scripts/build-gpui-macos.sh --out "$RUNNER_TEMP/$1" > "$RUNNER_TEMP/$1.txt" 2>&1 || { tail -60 "$RUNNER_TEMP/$1.txt"; exit 1; }; }
date; build after; date
git apply -R popover-probe/fix.patch
build before; date
git apply popover-probe/fix.patch
for side in before after; do
  echo "=== $side"
  LABEL=$side APP_DIR=$(ls -d "$RUNNER_TEMP/$side"/*.app) bash popover-probe/run.sh
done
date
grep -E "^(COUNT|SWEEP|DOCK|END)" popover-probe/out/*/log.txt
