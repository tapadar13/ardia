#!/bin/bash
set -euo pipefail
if [ -z "${CI:-}" ]; then echo "only on a CI Mac"; exit 1; fi
version="${F6_VERSION:-0.2.53-nightly.9}"
repo=$PWD; out="$repo/target/f6-asks"; mkdir -p "$out"
work=$(mktemp -d "$HOME/f6a.XXXX"); pid=""
cleanup() { [ -n "$pid" ] && kill "$pid" 2>/dev/null || true; sleep 1; . "$repo/scripts/lib/launchservices.sh"; ardia_ls_forget "$work" || true; rm -rf "$work"; }
trap cleanup EXIT
sw_vers
clang++ -std=c++20 -fobjc-arc -O1 -w -dynamiclib tools/f6-asks/probe.mm -framework AppKit -o "$work/probe.dylib" &
curl -fsSL -o "$work/a.zip" "https://github.com/ardia-browser/ardia/releases/download/v$version/Ardia-$version.zip" &
wait
mkdir "$work/x" && ditto -xk "$work/a.zip" "$work/x" && rm "$work/a.zip"
app=$(ls -d "$work"/x/*.app | head -1)
cat > "$work/ent.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>com.apple.security.cs.disable-library-validation</key><true/><key>com.apple.security.cs.allow-dyld-environment-variables</key><true/><key>com.apple.security.cs.allow-jit</key><true/><key>com.apple.security.cs.allow-unsigned-executable-memory</key><true/></dict></plist>
P
codesign --force --deep --sign - --options runtime --entitlements "$work/ent.plist" "$app" 2>&1 | tail -1
codesign --force --sign - "$work/probe.dylib"
mkdir -m 700 "$work/d"
exe="$app/Contents/MacOS/$(/usr/libexec/PlistBuddy -c "Print CFBundleExecutable" "$app/Contents/Info.plist")"
ARDIA_BACKGROUND=1 ARDIA_DATA_DIR="$work/d" PROBE_LOG="$work/log" DYLD_INSERT_LIBRARIES="$work/probe.dylib" "$exe" --background --data-dir "$work/d" --disable-features=MediaRouter --use-mock-keychain >"$work/app.out" 2>&1 &
pid=$!
for _ in $(seq 240); do grep -q '^END' "$work/log" 2>/dev/null && break; kill -0 "$pid" 2>/dev/null || { echo "app exited"; tail -30 "$work/app.out"; break; }; sleep 1; done
cp "$work/log" "$out/log.tsv"; grep -E "^(ROUND|NO|IMAGE.*(Ardia|Chromium Framework))" "$out/log.tsv"; grep -q '^END' "$out/log.tsv"
