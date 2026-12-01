#!/bin/bash
# Boots an Apple Watch simulator, installs SmartCalc, and screenshots each page.
# Launch arguments (-startPage, -demoKeys, -demoQuery, -tip...) set up each screen.
set -euo pipefail

APP="build/DerivedData/Build/Products/Debug-watchsimulator/SmartCalc.app"
BUNDLE_ID="com.example.smartcalc"
OUT="screenshots"
mkdir -p "$OUT"

if [ ! -d "$APP" ]; then
  echo "::error::The app wasn't built, so there's nothing to run."
  exit 1
fi

# Pick an existing Apple Watch simulator on the newest watchOS, or create one.
DEVICE=$(python3 - <<'PY'
import json, re, subprocess

def simctl(*args):
    return json.loads(subprocess.check_output(["xcrun", "simctl", *args]))

def version(text):
    return tuple(int(n) for n in re.findall(r"\d+", text))

devices = simctl("list", "devices", "available", "-j")["devices"]
for runtime in sorted((k for k in devices if "watchOS" in k), key=version, reverse=True):
    candidates = sorted(devices[runtime], key=lambda d: ("Series" not in d["name"], d["name"]))
    if candidates:
        print(candidates[0]["udid"])
        break
else:
    runtimes = [r for r in simctl("list", "runtimes", "-j")["runtimes"]
                if r.get("platform") == "watchOS" and r.get("isAvailable")]
    if runtimes:
        runtime = max(runtimes, key=lambda r: version(r["version"]))
        types = runtime.get("supportedDeviceTypes", [])
        if types:
            udid = subprocess.check_output(
                ["xcrun", "simctl", "create", "SmartCalc Watch", types[-1]["identifier"], runtime["identifier"]]
            ).decode().strip()
            print(udid)
PY
)

if [ -z "$DEVICE" ]; then
  echo "::error::No Apple Watch simulator is available on this machine."
  xcrun simctl list runtimes
  exit 1
fi

echo "Using simulator: $(xcrun simctl list devices | grep "$DEVICE" || echo "$DEVICE")"
xcrun simctl bootstatus "$DEVICE" -b
xcrun simctl install "$DEVICE" "$APP"

shot() {
  local name="$1"
  local wait="$2"
  shift 2
  xcrun simctl terminate "$DEVICE" "$BUNDLE_ID" >/dev/null 2>&1 || true
  xcrun simctl launch "$DEVICE" "$BUNDLE_ID" "$@"
  sleep "$wait"
  xcrun simctl io "$DEVICE" screenshot "$OUT/$name.png"
  echo "Saved $OUT/$name.png"
}

shot 1-calculator 12 -startPage calculator -demoKeys "12×(3+4)="
shot 2-calculator-preview 6 -startPage calculator -demoKeys "80+15%"
shot 3-ask-tip 6 -startPage ask -demoQuery "15% tip on 84.50 split 3 ways"
shot 4-ask-units 6 -startPage ask -demoQuery "5 miles in km"
shot 5-tip 6 -startPage tip -tipBill 84.5 -tipPercent 18 -tipPeople 3
shot 6-history 6 -startPage history
