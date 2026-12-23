#!/usr/bin/env bash
set -uo pipefail
only=${1:-}; root=$PWD; out=$root/target/group; mkdir -p "$out" "$HOME/group"; w=$(mktemp -d "$HOME/group/XXXXXX")
say() { echo "$*" | tee -a "$out/results.txt"; }
stop() { say "VERDICT $1"; exit 0; }
get() { url=https://github.com/ardia-browser/ardia/releases/download/v$1/Ardia-$1-linux-x64.tar.xz; curl -fsSL --retry 3 -o "$w/$1.tar.xz" "$url" && [ "$(sha256sum "$w/$1.tar.xz" | cut -c1-64)" = "$2" ] && mkdir "$w/$1" && tar -xf "$w/$1.tar.xz" -C "$w/$1"; }
get 0.2.52 e0cd7236df2c0fb97c758a1a8fb88cbef0be6418cd801cb9b13492346a9b4414 > "$out/get-52.txt" 2>&1 & a=$!
get 0.2.53-nightly.9 34ca4eae8cce8b99908d9bba37d853e22612f46e73ecb866ed5bb552f0a3ba00 > "$out/get-n9.txt" 2>&1 & b=$!
sudo apt-get update -q > /dev/null 2>&1; sudo apt-get install -y -q xvfb dbus-x11 libxtst6 mesa-vulkan-drivers imagemagick tesseract-ocr x11-utils openbox xdotool > "$out/apt.log" 2>&1 || { tail -5 "$out/apt.log"; stop "FAILED: apt"; }
sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 > /dev/null 2>&1 || true
wait $a || stop "FAILED: 0.2.52 not fetched or wrong checksum"; wait $b || stop "FAILED: nightly.9 not fetched or wrong checksum"
say "published packages fetched, checksums right, $SECONDS s"
one() {
  launcher=$(find "$w/$1" -path '*bin/ardia' -type f -perm -u+x | head -1); [ -n "$launcher" ] || launcher=$(find "$w/$1" \( -name ardia-launch -o -name AppRun -o -name ardia \) -perm -u+x ! -type d | head -1); say "$1 starts from ${launcher#"$w"/}"
  timeout 1500 xvfb-run -n "$2" -s "-screen 0 1600x1000x24" dbus-run-session -- bash ci-group/with-wm.sh node ci-group/check.mjs "$launcher" "$1" "$out" ${only:+"$only"} > "$out/$1.txt" 2>&1; echo "exit $?" >> "$out/$1.txt"
}
one 0.2.52 101 & one 0.2.53-nightly.9 151 & wait
for v in 0.2.52 0.2.53-nightly.3 0.2.53-nightly.5 0.2.53-nightly.6 0.2.53-nightly.9; do [ -f "$out/$v.txt" ] || continue; say "=== $v"; tee -a "$out/results.txt" < "$out/$v.txt"; done
stop "done after $SECONDS s"
