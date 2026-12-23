#!/usr/bin/env bash
set -uo pipefail
export OMP_THREAD_LIMIT=1
only=${1:-loaded,onscreen,different}; root=$PWD; out=$root/target/group; mkdir -p "$out" "$HOME/group"; w=$(mktemp -d "$HOME/group/XXXXXX")
say() { echo "$*" | tee -a "$out/results.txt"; }
stop() { say "VERDICT $1"; exit 0; }
say "BUILDING $(git cat-file -p HEAD | sed -n 's/^parent /on top of /p' | tr '\n' ' ')"
say "CHANGED against the stable 661f67b838: $(git fetch -q --depth 1 origin 661f67b83886cb5c3740c2d1ede2c940f5c71d68 && git diff --name-only 661f67b83886cb5c3740c2d1ede2c940f5c71d68 HEAD | grep -v '^ci-group/' | tr '\n' ' ')"
v=0.2.53-nightly.9
(curl -fsSL --retry 3 -o "$w/n9.tar.xz" "https://github.com/ardia-browser/ardia/releases/download/v$v/Ardia-$v-linux-x64.tar.xz" && [ "$(sha256sum "$w/n9.tar.xz" | cut -c1-64)" = 34ca4eae8cce8b99908d9bba37d853e22612f46e73ecb866ed5bb552f0a3ba00 ] && mkdir "$w/$v" && tar -xf "$w/n9.tar.xz" -C "$w/$v") > "$out/get-n9.txt" 2>&1 & a=$!
sudo apt-get update -q > /dev/null 2>&1; sudo apt-get install -y -q xvfb dbus-x11 mold libxtst6 mesa-vulkan-drivers imagemagick tesseract-ocr x11-utils openbox xdotool > "$out/apt.log" 2>&1 || { tail -5 "$out/apt.log"; stop "FAILED: apt"; }
sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 > /dev/null 2>&1 || true
scripts/linux/fetch-engine.sh --nearest --deepen > "$w/pinned" 2> "$out/fetch.log" || { tail -20 "$out/fetch.log"; stop "FAILED: the pinned engine"; }
engine=$(tail -1 "$w/pinned"); [ -f "$engine/manifest.json" ] || stop "FAILED: no engine at '$engine'"
lib=$(scripts/linux/build-gpui.sh app-lib --cpu x64 --native 2> "$out/build.log" | tail -1); [ -f "$lib" ] || { tail -60 "$out/build.log"; stop "FAILED: build"; }
say "BUILT after $((SECONDS / 60)) min, app $(sha256sum "$lib" | cut -c1-16)"
python3 scripts/linux/package.py --out "$engine" --app-lib "$lib" --stage-only "$w/with-the-fixes" --no-ubo-seed --allow-host-glibc > "$out/package.log" 2>&1 || { tail -20 "$out/package.log"; stop "FAILED: package"; }
wait $a || stop "FAILED: nightly.9 not fetched or wrong checksum"
one() {
  launcher=$(find "$w/$1" -path '*bin/ardia' -type f -perm -u+x | head -1); [ -n "$launcher" ] || { say "$1 has no launcher"; return; }
  timeout 1500 xvfb-run -n "$2" -s "-screen 0 1600x1000x24" dbus-run-session -- bash ci-group/with-wm.sh node ci-group/check.mjs "$launcher" "$1" "$out" "$only" > "$out/$1.txt" 2>&1; echo "exit $?" >> "$out/$1.txt"
}
one $v 151 & one with-the-fixes 101 & wait
for n in $v with-the-fixes; do say "=== $n"; tee -a "$out/results.txt" < "$out/$n.txt"; done
stop "done after $((SECONDS / 60)) min"
