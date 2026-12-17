#!/bin/bash
# Tests speed estimates without GPS (Speedo/Estimates.swift) on Linux: the timetable speed
# profile, accelerometer calibration and dead reckoning on a simulated train, and which
# estimate is shown when.
#   docker run --rm -v "$PWD":/src -w /src swift:6.1 ios/scripts/estimate-test/run.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
build="$(mktemp -d)"
sed -e '/^import ActivityKit$/d' "$here/../../Shared/SpeedActivityAttributes.swift" > "$build/Attributes.swift"
swiftc -swift-version 5 -O "$build/Attributes.swift" "$here/../../Speedo/Estimates.swift" "$here/main.swift" -o "$build/et"
"$build/et"
