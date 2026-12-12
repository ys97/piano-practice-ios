#!/bin/sh
# Removes what a CI job leaves on the runner: its simulators, its derived data and its test results.
# The runner outlives the job and has little free disk, so the workflow runs this before the
# tests (a cancelled job may have left things behind) and after them, also when they fail.
set -eu

xcrun simctl list devices -j | python3 -c '
import json, sys
for devices in json.load(sys.stdin)["devices"].values():
    for device in devices:
        if device["name"].startswith("PianoPractice CI"):
            print(device["udid"])' | while read -r udid; do
    xcrun simctl shutdown "$udid" 2>/dev/null || true
    xcrun simctl delete "$udid"
done

rm -rf "$RUNNER_TEMP/DerivedData" "$RUNNER_TEMP/Results"
