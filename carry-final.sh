#!/usr/bin/env bash
set -euo pipefail
[ -n "${GITHUB_ACTIONS:-}" ] || { echo "CI only"; exit 64; }
out="$PWD/target/carry"; mkdir -p "$out"; lab="$(mktemp -d "$HOME/c.XXXX")"
echo "127.0.0.1 video.test www.video.test" | sudo tee -a /etc/hosts >/dev/null
mkdir -p "$lab/n9"; curl -fsSL --retry 3 -o "$lab/n9.zip" "https://github.com/ardia-browser/ardia/releases/download/v0.2.53-nightly.9/Ardia-0.2.53-nightly.9.zip"; ditto -xk "$lab/n9.zip" "$lab/n9"
swiftc -O .agents/skills/release/scripts/quit.swift -o "$lab/quit"
swiftc -O ax.swift -o "$lab/ax"
cat > "$lab/copy.entitlements" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.cs.disable-library-validation</key><true/><key>com.apple.security.cs.allow-jit</key><true/><key>com.apple.security.cs.allow-unsigned-executable-memory</key><true/></dict></plist>
P
rm -f "${lab:?}/n9/Ardia.app/Contents/embedded.provisionprofile"
codesign --force --deep --sign - --entitlements "$lab/copy.entitlements" "$lab/n9/Ardia.app" 2>/dev/null
codesign --verify --deep "$lab/n9/Ardia.app"
defaults write com.ardia.browser SUEnableAutomaticChecks -bool NO
status=0
FINAL_PLAN=n9:loss:2,n9:quitout:3 node carry-final.mjs "$lab" "$out" 2>&1 | tee "$out/final-n9.txt" || status=$?
grep -q 'RESULT n9 loss: {"rounds":[1-9]' "$out/final-n9.txt" && ! grep -q '"webkitKept":2' "$out/final-n9.txt" || { echo "nightly.9 doesn't show the fault, so a comparison would say nothing"; exit 1; }
echo "== building the PR's app"
scripts/build-gpui-macos.sh --dev-fast --out target/pr-app > "$out/build.log" 2>&1 || { tail -40 "$out/build.log"; exit 1; }
mkdir -p "$lab/pr"; app="$(ls -d target/pr-app/*.app | head -1)"; ditto "$app" "$lab/pr/Ardia.app"
FINAL_PLAN=pr:loss:5,pr:quitout:5,pr:crash:3,pr:signout:2 node carry-final.mjs "$lab" "$out" 2>&1 | tee "$out/final-pr.txt" || status=$?
echo "ended with $status"
