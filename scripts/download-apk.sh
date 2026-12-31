#!/usr/bin/env bash
# Puts the ChefPlanner debug APK at app/chefplanner-debug.apk.
#
# With CHEFPLANNER_ARTIFACTS_TOKEN set (CI: fine-grained token, Actions: read on chefplanner)
# it takes the newest build from chefplanner's main. Without it, or when no build can be
# fetched, it takes the public APK, so expired artifacts and PRs from forks don't stop the
# tests. It ignores GH_TOKEN, which developers may have set for other reasons.
set -euo pipefail

# The public APK. To publish another one, see "Publishing a new public APK" in CONTRIBUTING.md.
PUBLIC_TAG=chefplanner-v1.0-9266f3e
PUBLIC_SHA256=41ce69c343be6bfea574c9bbae1fa4a366d68443f2762c6031d885916db8878b

APP_REPO=tenthousandrpm/chefplanner
APK=chefplanner-debug.apk
PUBLIC_URL="https://github.com/tenthousandrpm/automation-ui-appium-typescript/releases/download/$PUBLIC_TAG/$APK"

cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Called from an `if`, where bash ignores `set -e`, so each step needs its own check.
download_newest() {
  local run_id
  export GH_TOKEN="$CHEFPLANNER_ARTIFACTS_TOKEN"
  # Artifacts expire after 7 days, so look for the newest unexpired one rather than the newest run.
  run_id=$(gh api "repos/$APP_REPO/actions/artifacts?name=$APK&per_page=100" \
    --jq '[.artifacts[] | select(.expired == false and .workflow_run.head_branch == "main")][0].workflow_run.id // empty') || return 1
  if [ -z "$run_id" ]; then
    echo "No unexpired $APK artifact on $APP_REPO main."
    return 1
  fi
  gh run download "$run_id" -R "$APP_REPO" -n "$APK" -D "$tmp" || return 1
  echo "Using the newest APK, from chefplanner run $run_id"
}

download_public() {
  curl -fsSL --retry 3 -o "$tmp/$APK" "$PUBLIC_URL"
  local actual
  # macOS has shasum instead of sha256sum
  actual=$( (sha256sum "$tmp/$APK" 2>/dev/null || shasum -a 256 "$tmp/$APK") | cut -d' ' -f1)
  if [ "$actual" != "$PUBLIC_SHA256" ]; then
    echo "Checksum mismatch for $PUBLIC_URL: expected $PUBLIC_SHA256, got $actual" >&2
    exit 1
  fi
  echo "Using the public APK, $PUBLIC_TAG"
}

if [ -z "${CHEFPLANNER_ARTIFACTS_TOKEN:-}" ]; then
  download_public
elif ! download_newest; then
  # Shown on the workflow run's page, so a green run doesn't hide that it tested an older build.
  echo "::warning::Couldn't get the newest ChefPlanner build, so this run tests the public APK $PUBLIC_TAG. For the newest, run build-apk in chefplanner and retry; if that doesn't help, check CHEFPLANNER_ARTIFACTS_TOKEN."
  download_public
fi

mkdir -p app
mv -f "$tmp/$APK" "app/$APK"
ls -l "app/$APK"
