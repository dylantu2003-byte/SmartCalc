#!/bin/bash
# Boots an Apple Watch simulator, installs SmartCalc, and screenshots each page.
# Launch arguments (-startPage, -demoKeys, -demoQuery, -tip...) set up each screen.
set -euo pipefail

APP="build/DerivedData/Build/Products/Debug-watchsimulator/SmartCalc.app"
BUNDLE_ID="com.smartcalcwatch.k7q2.watchkitapp"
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

# In -demoKeys, "/" is the a/b key, "^" the exponent key and ">" moves to the next box.
shot 01-calculator-typing 12 -startPage calculator -demoKeys "2^3>+1/2>"
shot 02-calculator-inside-box 6 -startPage calculator -demoKeys "3/4"
shot 03-calculator-answer 6 -startPage calculator -demoKeys "1/2>+1/3>="
shot 03b-calculator-letters 6 -startPage calculator -demoKeys "2x+3@"
shot 03c-calculator-equation 6 -startPage calculator -demoKeys "2x+3~11"
shot 03d-calculator-equation-answer 6 -startPage calculator -demoKeys "2x+3~11="
shot 04-calculator-steps 8 -startPage calculator -demoKeys "1/2>+1/3>=" -demoShowSteps YES
shot 05-solve-linear 6 -startPage solve -demoProblem "3(x − 2) = 2x + 5"
shot 06-solve-quadratic 6 -startPage solve -demoProblem "x² − 5x + 6 = 0"
shot 07-solve-fractions 6 -startPage solve -demoProblem "2³ + (2/3)²"
shot 07b-solve-derivative 6 -startPage solve -demoProblem "d/dx x³ − 3x"
shot 07c-solve-minimum 6 -startPage solve -demoProblem "minimum of x² − 4x + 1"
shot 07d-solve-cubic 6 -startPage solve -demoProblem "x³ − 6x² + 11x − 6 = 0"
shot 07e-calculator-integral 6 -startPage calculator -demoKeys "I2x="
shot 07f-solve-system 6 -startPage solve -demoProblem "2x + y = 5, x − y = 1"
shot 07g-solve-inequality 6 -startPage solve -demoProblem "x² − 5x + 6 < 0"
shot 07h-solve-trig 6 -startPage solve -demoProblem "2sin(x) + 1 = 0"
shot 07i-solve-minimum-fits 6 -startPage solve -demoProblem "minimum of x² − 4x + 1"
shot 07j-solve-factor-expression 6 -startPage solve -demoProblem "2x² + 3x − 2"
shot 07k-calculator-factor 6 -startPage calculator -demoKeys "x^2>+5x+6="
shot 07l-solve-ac-steps 8 -startPage solve -demoProblem "6x² − x − 2 = 0" -demoShowSteps YES
shot 07m-calculator-cubes 6 -startPage calculator -demoKeys "125x^3>+8="
shot 07n-solve-radical 6 -startPage solve -demoProblem "x² + 6x + 3 = 0"
shot 07o-solve-square-root 6 -startPage solve -demoProblem "3(x − 15)² = 6"
shot 07p-calculator-radical 6 -startPage calculator -demoKeys "2x^2>−2x−1~0="
shot 07q-calculator-functions-keys 6 -startPage calculator -demoKeys "F"
shot 07r-calculator-nth-root 6 -startPage calculator -demoKeys "R3>168"
shot 07s-calculator-nth-root-answer 6 -startPage calculator -demoKeys "R3>168>="
shot 07t-solve-roots 6 -startPage solve -demoProblem "∛(−(y − 9)⁹)"
shot 07u-solve-inverse 6 -startPage solve -demoProblem "inverse of f(x) = ½x² − 1"
shot 07v-calculator-inverse 6 -startPage calculator -demoKeys "Qx)~3x+1V="
shot 07w-calculator-fraction-power 6 -startPage calculator -demoKeys "343^-4/3>>="
shot 07x-solve-exponent-form 6 -startPage solve -demoProblem "1/(√(3k))⁵ in exponential form"
shot 08-ask-tip 6 -startPage ask -demoQuery "15% tip on 84.50 split 3 ways"
shot 09-tip 6 -startPage tip -tipBill 84.5 -tipPercent 18 -tipPeople 3
shot 10-history 6 -startPage history
