#!/bin/bash
# Rides real, running trips with simulated GPS through the app's own transit code
# (Motis.swift, TransitMatcher.swift, TransitFinder.swift, Estimates.swift), against live Transitous data.
# Linux only (a small shim stands in for CoreLocation); on a Mac, run it in Docker:
#
#   docker run --rm -v "$PWD":/src -w /src swift:6.1 ios/scripts/transit-sim/run.sh TRIP LAG [TRIP LAG ...]
#
# TRIP is a MOTIS trip id (from /api/v6/map/trips or the app's details sheet); LAG is how
# many seconds behind the vehicle you travel: 20 rides it, 150+ is a car following its route.
#   run.sh xfer TRIP_A TRIP_B "Stop name" MINUTES   rides A to that stop, waits, rides B.
# With no arguments, it picks a tram, a bus, an S-Bahn and a car-behind-a-bus in central Berlin.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
src="$here/../../Speedo"
build="$(mktemp -d)"
for f in Motis TransitMatcher TransitFinder DBTimetables; do
  sed -e '/^import Combine$/d' \
      -e 's/^import CoreLocation$/#if canImport(FoundationNetworking)\nimport FoundationNetworking\n#endif/' \
      "$src/$f.swift" > "$build/$f.swift"
done
cp "$src/Estimates.swift" "$build/"
sed -e '/^import ActivityKit$/d' "$src/../Shared/SpeedActivityAttributes.swift" > "$build/Attributes.swift"
swiftc -swift-version 5 -O "$here/Shim.swift" "$build"/*.swift "$here/main.swift" -o "$build/transit-sim"
if [ $# -eq 0 ]; then
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ); later=$(date -u -d '+2 min' +%Y-%m-%dT%H:%M:%SZ)
  set -- $(curl -s "https://api.transitous.org/api/v6/map/trips?min=52.54,13.35&max=52.49,13.45&startTime=$now&endTime=$later&zoom=15&precision=5" \
    | python3 -c '
import json, sys
d = json.load(sys.stdin)
pick = lambda m: next(s["trips"][0]["tripId"] for s in d if s["mode"] == m)
print(pick("TRAM"), 20, pick("BUS"), 20, pick("SUBURBAN"), 20, pick("BUS"), 180)')
fi
"$build/transit-sim" "$@"
