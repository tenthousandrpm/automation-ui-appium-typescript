#!/usr/bin/env bash
# Prepares a fresh clone to run the tests, and lists everything that has to be fixed by hand.
#
# Safe to run again: it keeps an existing .env and APK. It's a script rather than an npm
# command so that it can also tell people who don't have Node.js yet.
# Not `set -e`: a failed step is reported at the end, so one run shows every problem.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

# Same default as src/config/environment.ts
DEFAULT_APK=app/chefplanner-debug.apk
problems=0
report=''

ok() { report+="  ✓ $1"$'\n'; }
# $1: what's wrong, $2: how to fix it
problem() {
  problems=$((problems + 1))
  report+="  ✗ $1"$'\n'"      → $2"$'\n'
}

# --- Node.js and dependencies ---

wanted_node=$(tr -dc '0-9' < .nvmrc)
node_version=$(node --version 2>/dev/null)
node_major=${node_version#v}
node_major=${node_major%%.*}
node_fix="Install Node.js $wanted_node (with nvm: nvm install), then run this again to install the dependencies"

if [ -z "$node_version" ]; then
  problem "Node.js isn't installed" \
    "$node_fix"
elif [ "$node_major" -lt "$wanted_node" ]; then
  problem "Node.js $node_version is too old" \
    "$node_fix"
else
  if [ "$node_major" -eq "$wanted_node" ]; then
    ok "Node.js $node_version"
  else
    ok "Node.js $node_version (CI uses $wanted_node; if something odd happens, try that)"
  fi

  # npm writes this file when it finishes installing. Without the check, running setup again
  # just to look for a device would delete node_modules, even under a running test.
  if [ node_modules/.package-lock.json -nt package-lock.json ]; then
    ok "Dependencies already installed"
  elif echo "Installing dependencies..." && npm ci --no-audit --no-fund; then
    ok "Dependencies installed"
  else
    problem "npm ci failed" "See its output above, then run this again"
  fi
fi

# --- .env and APK ---

if [ -e .env ]; then
  ok ".env (kept yours)"
elif cp .env.example .env; then
  ok ".env created from .env.example"
else
  problem "Couldn't create .env" "Copy .env.example to .env"
fi

# Prints a setting as the tests will see it: environment, then .env, then the default.
# Needs the dependencies; without them it ignores .env.
setting() {
  node -e '
    const [name, fallback] = process.argv.slice(1);
    try { require("dotenv").config({ quiet: true }); } catch {}
    process.stdout.write(process.env[name] ?? fallback);
  ' "$1" "$2" 2>/dev/null || printf '%s' "${!1-$2}"
}

mkdir -p app
apk=$(setting APP_PATH "./$DEFAULT_APK")
if [ -f "$apk" ]; then
  ok "APK at $apk (kept yours)"
elif [ "${apk#./}" != "$DEFAULT_APK" ] && [ "$apk" != "$PWD/$DEFAULT_APK" ]; then
  problem "There's no APK at $apk, which is your APP_PATH" \
    "Put a debug build there, or remove APP_PATH from .env and run this again to download the public APK"
else
  echo "Downloading the APK..."
  if ./scripts/download-apk.sh; then
    ok "APK downloaded to $DEFAULT_APK"
  else
    problem "Couldn't download the APK" "See the output above, then run: npm run apk:download"
  fi
fi

# --- Java and the Android SDK ---

# Appium runs apksigner, a Java program from build-tools, before it installs the APK.
# Running java, not just finding it, because macOS has a placeholder /usr/bin/java.
if { [ -n "${JAVA_HOME:-}" ] && "$JAVA_HOME/bin/java" -version >/dev/null 2>&1; } ||
  java -version >/dev/null 2>&1; then
  ok "Java"
else
  problem "Java isn't installed" "Install a Java runtime, and make sure 'java -version' works"
fi

# Same default as wdio.conf.ts
sdk=$(setting ANDROID_HOME "$HOME/Android/Sdk")
adb="$sdk/platform-tools/adb"

if [ ! -d "$sdk" ]; then
  problem "There's no Android SDK at $sdk" \
    "Install Android Studio, or set ANDROID_HOME if your SDK is elsewhere (on macOS it's usually $HOME/Library/Android/sdk)"
else
  ok "Android SDK at $sdk"
  if [ ! -x "$adb" ]; then
    problem "The Android SDK has no platform-tools" \
      "In Android Studio's SDK Manager, SDK Tools tab, install Android SDK Platform-Tools"
  fi
  if ! compgen -G "$sdk/build-tools/*/lib/apksigner.jar" >/dev/null; then
    problem "The Android SDK has no build-tools" \
      "In Android Studio's SDK Manager, SDK Tools tab, install Android SDK Build-Tools"
  fi
fi

# --- Device or emulator ---

# Same default as src/config/environment.ts
device=$(setting DEVICE_NAME emulator-5554)
min_api=33 # the app's minSdk

if [ ! -x "$adb" ]; then
  problem "Couldn't check for a device or emulator, because adb is missing" \
    "Fix the Android SDK, start an emulator, then run this again"
else
  devices=$("$adb" devices | awk 'NR > 1 && NF >= 2 { print $1, $2 }')
  state=$(awk -v d="$device" '$1 == d { print $2 }' <<< "$devices")
  first=$(awk '$2 == "device" { print $1; exit }' <<< "$devices")

  if [ "$state" = unauthorized ]; then
    problem "$device hasn't authorized this computer" "Unlock it and accept the USB debugging prompt"
  elif [ "$state" = device ] &&
    [ "$("$adb" -s "$device" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; then
    api=$("$adb" -s "$device" shell getprop ro.build.version.sdk 2>/dev/null | tr -dc '0-9')
    if [ "${api:-0}" -lt "$min_api" ]; then
      problem "$device has Android API ${api:-unknown}, and the app needs $min_api or newer" \
        "Use a newer emulator or device"
    elif [ "$first" != "$device" ]; then
      # Appium takes the first device adb lists; DEVICE_NAME only decides where data is cleared.
      problem "$first is connected too, and Appium would use it instead of $device" \
        "Disconnect or close $first"
    else
      ok "$device is running (API $api)"
    fi
  elif [ "$state" = no ]; then # "no permissions (...)"
    problem "adb has no permission to use $device" \
      "Set up its udev rules: https://developer.android.com/studio/run/device#setting-up"
  elif [ "$state" = offline ]; then
    problem "$device is offline" "If it's booting, wait. Otherwise restart it, or reconnect its cable"
  elif [ -n "$state" ]; then
    problem "$device is connected but not ready" "Wait until it finishes booting"
  elif [ -n "$first" ]; then
    problem "$device isn't running, but $first is" "To use $first, set DEVICE_NAME=$first in .env"
  else
    avd=$("$sdk/emulator/emulator" -list-avds 2>/dev/null | grep -v '^INFO' | head -n 1)
    if [ -n "$avd" ]; then
      problem "No device or emulator is running" \
        "Start one: $sdk/emulator/emulator -avd $avd -no-snapshot-save &"
    else
      problem "No device or emulator is running" \
        "Create an emulator with API $min_api or newer in Android Studio's Device Manager, and start it"
    fi
  fi
fi

echo
echo "Setup:"
printf '%s' "$report"
echo
if [ "$problems" -gt 0 ]; then
  echo "Not ready yet: fix the ✗ items above."
  exit 1
fi
echo "Ready. Run the smoke tests with: npm run test:smoke"
