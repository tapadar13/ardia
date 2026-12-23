set -euo pipefail
repo=$PWD; out="$repo/popover-probe/out/${LABEL:-nightly}"; mkdir -p "$out"
work=$(mktemp -d "$HOME/p15121.XXXX"); mkdir -m 700 "$work/d"; mkdir "$work/x" "$work/dl"
sw_vers -productVersion
if [ -n "${APP_DIR:-}" ]; then ditto "$APP_DIR" "$work/x/$(basename "$APP_DIR")"; else
  curl -fsSL -o "$work/a.zip" https://github.com/ardia-browser/ardia/releases/download/v0.2.53-nightly.9/Ardia-0.2.53-nightly.9.zip; ditto -xk "$work/a.zip" "$work/x"; fi
app=$(ls -d "$work"/x/*.app | head -1)
clang -fobjc-arc -O1 -dynamiclib -framework AppKit -framework QuartzCore -o "$work/probe.dylib" "$repo/popover-probe/probe.m"
cat > "$work/ent.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>com.apple.security.cs.disable-library-validation</key><true/><key>com.apple.security.cs.allow-dyld-environment-variables</key><true/><key>com.apple.security.cs.allow-jit</key><true/><key>com.apple.security.cs.allow-unsigned-executable-memory</key><true/></dict></plist>
P
codesign --force --deep --sign - --options runtime --entitlements "$work/ent.plist" "$app" 2>&1 | tail -1
codesign --force --sign - "$work/probe.dylib"
python3 "$repo/popover-probe/server.py" "$work/port" & server=$!
app_pid=""; trap 'kill $server $app_pid 2>/dev/null || true' EXIT
for _ in $(seq 50); do [ -s "$work/port" ] && break; sleep 0.1; done
PORT=$(cat "$work/port") DATA="$work/d" DL="$work/dl" node --input-type=module -e '
import { session } from "./scripts/lib/instance.mjs"; import fs from "fs";
const d = process.env.DATA, put = (n, v) => fs.writeFileSync(d + "/" + n, JSON.stringify(v));
put("session.json", session({ windows: [{ frame: [60, 60, 900, 600] }], tabs: [{ id: "t1", url: `http://127.0.0.1:${process.env.PORT}/`, title: "Download" }] }));
put("onboarding.json", { version: 1, completedAt: 1 });
put("telemetry.json", { sharing: false, installId: null, decidedAt: 1, askDoneAt: 1 });
fs.mkdirSync(d + "/Chromium/Default", { recursive: true });
put("Chromium/Default/Preferences", { download: { default_directory: process.env.DL, prompt_for_download: false } });'
exe="$app/Contents/MacOS/$(/usr/libexec/PlistBuddy -c "Print CFBundleExecutable" "$app/Contents/Info.plist")"
ARDIA_DATA_DIR="$work/d" PROBE_LOG="$out/log.txt" PROBE_OUT="$out" DYLD_INSERT_LIBRARIES="$work/probe.dylib" "$exe" --data-dir "$work/d" --use-mock-keychain >"$out/app.txt" 2>&1 & app_pid=$!
for _ in $(seq 110); do grep -q '^END' "$out/log.txt" 2>/dev/null && break; kill -0 $app_pid 2>/dev/null || { echo app exited; tail -30 "$out/app.txt"; break; }; sleep 1; done
screencapture -x "$out/last.png" || true
ls -la "$work/dl"; cat "$out/log.txt"
