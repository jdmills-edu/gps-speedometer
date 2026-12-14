# Lancetta for iOS

The app is called Lancetta (Italian for a gauge's needle); the Xcode project and targets
are still named Speedo internally.

Native version of the GPS speedometer, with a **Live Activity**: current speed in the
Dynamic Island and on the Lock Screen, which keeps updating while you use other apps.

Needs Xcode 15 or newer, and an iPhone on iOS 17 or newer. The Dynamic Island needs
an iPhone 14 Pro or later; other iPhones show the Live Activity on the Lock Screen only.

## First build

1. Open `ios/Speedo.xcodeproj` in Xcode.
2. Edit `ios/Config/Signing.xcconfig`:
   - `BUNDLE_ID_PREFIX`: something unique to you, e.g. `com.yourname`.
   - `DEVELOPMENT_TEAM`: your Team ID, or leave it empty and pick your team on the
     **Signing & Capabilities** tab of *both* targets (Speedo and SpeedoWidgets).
     A free Apple ID works (add it in Xcode › Settings › Accounts).
3. Plug in the iPhone, choose it as the run destination, and press **Run** (⌘R).
4. On the phone, the first time only:
   - Settings › General › VPN & Device Management: trust your developer certificate
     (free accounts only).
   - Settings › Privacy & Security › Developer Mode: turn it on if iOS asks.
5. Open Lancetta, tap **Start**, allow location. Swipe home: the speed is in the
   Dynamic Island. Long-press the island to expand it.

With a free Apple ID the app stops launching after 7 days; press Run again to
re-sign it. A paid developer account ($99/year) makes it last a year.

## How it works

| File | What it does |
| --- | --- |
| `Speedo/SpeedTracker.swift` | Core Location, trip stats (same rules as the web app), starts, updates and ends the Live Activity |
| `Speedo/ContentView.swift` | The app screen |
| `Speedo/Acceleration.swift` | Live g-meter and 0–60 timer (same rules as `accel.js` in the web app) |
| `Speedo/DemoDrive.swift` | Debug builds only: a made-up drive for checking the screen in the Simulator |
| `Speedo/IslandGallery.swift` | Debug builds only: pictures of the Live Activity in every state (see below) |
| `SpeedoWidgets/SpeedLiveActivity.swift` | Puts the island views into the Dynamic Island (compact, minimal, expanded) and on the Lock Screen |
| `Shared/IslandViews.swift` | The Live Activity's look: colours, gauge, g readout, 0–60 readout, speed bar |
| `Shared/SpeedActivityAttributes.swift` | Data passed to the Live Activity, unit conversions, gauge levels |
| `Config/*.plist` | Location permission text, background location mode, Live Activities support, widget extension point |

- Location keeps running in the background (blue location pill in the status bar)
  until you tap **Stop**. That is what keeps the island updating.
- The Live Activity updates at most once a second, when a shown number changes, and
  every 10 seconds otherwise so it doesn't go stale while you're stopped.
- If the app is killed, the island shows `--` after 30 seconds instead of a stale speed,
  and the next launch cleans it up.

## The Dynamic Island

Speed and acceleration each have their own part of the island, so they never get mixed up:

- **Speed** colours the gauge arc, the unit, the speed bar, the island's outline and the
  Lock Screen banner, running cool to hot: cyan when slow, then green, yellow, orange,
  red, and magenta past 90 mph. The gauge's full scale is 100 mph (160 km/h, 45 m/s).
  The speed number itself stays white.
- **Acceleration** shows as chevrons and the g reading: green and pointing up when
  speeding up, red and pointing down when braking, two chevrons past 0.4 g, a dot when
  steady. Shapes as well as colours, so it reads without colour vision.
- **Compact** (the usual pill): the gauge arc with the chevrons in it, and the speed.
- **Expanded** (long-press): speed, live g (or the 0–60 timer), a speed bar with a tick
  at the trip's top speed, and max speed, distance and a trip clock.
- **0–60**, when the app's panel is on 0–60: a checkered flag when armed, a stopwatch
  and a running clock during the run, and when you hit 60 the island expands with the
  time and a chime, gold with a trophy for a new best.
- No GPS, or no update for 30 seconds: everything goes grey and shows `--`.

The island only redraws when the app sends an update (about once a second), so it
can't animate between updates; the run clock and trip clock are the exception, as iOS
counts those itself. Speed and g are sent as whole-number levels (a 20-step gauge and
0.05 g steps, reading 0 within ±0.05 g) so GPS noise doesn't trigger an update every
second while parked.

The Simulator can't screenshot the Dynamic Island, so a Debug build can draw every
state in island-shaped mock-ups and save them as PNGs:

```sh
SIMCTL_CHILD_SPEEDO_ISLAND_GALLERY=1 xcrun simctl launch booted <bundle id>
open "$(xcrun simctl get_app_container booted <bundle id> data)/Documents/island-gallery"
```

The mock-ups use the real views but only approximate the system's spacing; check the
real thing on a phone.

## Acceleration

The panel under the speed switches between two views (the choice is remembered):

- **Live g** (the default): how hard you're speeding up or braking, in g, with peak
  acceleration and peak braking for the trip. It's the slope of GPS speed over the last
  2.5 seconds, so it lags about a second and doesn't care how the phone is mounted.
- **0–60** (0–100 km/h in km/h or m/s): come to a stop to arm it, then drive off. It
  shows the last and best times. The launch and the 60 mph crossing are interpolated
  between fixes, but with one GPS fix a second expect the time to be good to a few
  tenths, not to a drag strip's hundredths. A run is dropped if you slow down, take
  more than 30 seconds, or GPS weakens.

Both work from the GPS's own speed reading, and ignore any jump no car could make
(more than 1.5 g between fixes). **Reset trip** clears the peaks and times.

To see it without driving, run a Debug build in the Simulator with the demo drive:

```sh
xcrun simctl privacy booted grant location-always <bundle id>
xcrun simctl location booted clear
SIMCTL_CHILD_SPEEDO_DEMO=1 SIMCTL_CHILD_SPEEDO_ACCEL=t xcrun simctl launch booted <bundle id>
```

`SPEEDO_ACCEL` is `g` for Live g or `t` for the timer.

## Adding files

The project file is generated by `scripts/generate-project.rb` (needs
`gem install xcodeproj`). You can add files in Xcode as usual; just don't re-run the
script afterwards without adding them there too, since it rebuilds the project from
the folders `Shared/`, `Speedo/` and `SpeedoWidgets/`. (It picks up every `.swift` file
in them, so re-running it after dropping a new file in a folder also works.)
