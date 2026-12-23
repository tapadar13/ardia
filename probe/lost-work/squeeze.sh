#!/usr/bin/env bash
set -euo pipefail
version=0.2.53-nightly.9
out=target/graphics
swap_mib() { awk '/^SwapTotal/ {print int($2 / 1024)}' /proc/meminfo; }
echo "machine $(nproc) cores, $(awk '/^MemTotal/ {print int($2 / 1024)}' /proc/meminfo) MiB, swap $(swap_mib) MiB, kernel $(uname -r), started $(date -u +%T)"
if [ "$(swap_mib)" -lt 4000 ]; then
  swap=/ardia-test-swap
  sudo fallocate -l 4G "$swap"
  sudo chmod 600 "$swap"
  sudo mkswap "$swap" > /dev/null
  sudo swapon "$swap"
fi
[ "$(swap_mib)" -ge 4000 ] || { echo "NO RESULT  this machine has only $(swap_mib) MiB of swap"; exit 3; }
echo "swap now $(swap_mib) MiB; compressed in memory first: $(cat /sys/module/zswap/parameters/enabled 2>/dev/null || echo unknown)"
export SCRIPT=graphics-run.mjs EXTRA_PACKAGES="sway xwayland grim bpftrace fonts-noto-core fonts-noto-extra fonts-noto-ui-core fonts-noto-ui-extra fonts-noto-cjk fonts-noto-color-emoji"
round() {
  local name=$1 minutes=$2 status=0
  echo "== $name, $minutes minutes, started $(date -u +%T)"
  bash probe/lost-work/run.sh "nightly:$version" "$out/$name" --squeeze yes --minutes "$minutes" || status=$?
  echo "== $name exit $status, finished $(date -u +%T)"
  return "$status"
}
round rehearsal 5 || { echo "STOPPED  the rehearsal gave no result, so the long run doesn't start"; exit 3; }
for proof in "PROVEN   the trace" "PROVEN   stopping Ardia"; do
  grep -q "^$proof" "$out/rehearsal/report.txt" || { echo "STOPPED  the rehearsal didn't show \"$proof\", so the long run doesn't start"; exit 3; }
done
round full "${MINUTES:-60}"
