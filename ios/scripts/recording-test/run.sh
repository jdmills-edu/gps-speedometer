#!/bin/bash
# Tests the trip recorder and store (Recording.swift) on Linux: spans across mode changes,
# flicker smoothing, combining legs into trips, gaps, persistence and crash recovery.
#   docker run --rm -v "$PWD":/src -w /src swift:6.1 ios/scripts/recording-test/run.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
build="$(mktemp -d)"
sed -e '/^import Combine$/d' -e '/^import CoreLocation$/d' "$here/../../Speedo/Recording.swift" > "$build/Recording.swift"
sed -e '/^import ActivityKit$/d' "$here/../../Shared/SpeedActivityAttributes.swift" > "$build/Attributes.swift"
swiftc -swift-version 5 "$here/../transit-sim/Shim.swift" "$build/Attributes.swift" "$build/Recording.swift" "$here/main.swift" -o "$build/rt"
"$build/rt"
