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
| `Speedo/Estimates.swift` | Speed without GPS: from the timetable of the vehicle you're on, or the accelerometer (see below) |
| `Speedo/MotionFeed.swift` | Device motion at 25 Hz for those estimates |
| `Speedo/DemoDrive.swift` | Debug builds only: a made-up drive for checking the screen in the Simulator |
| `Speedo/IslandGallery.swift` | Debug builds only: pictures of the Live Activity in every state (see below) |
| `SpeedoWidgets/SpeedLiveActivity.swift` | Puts the island views into the Dynamic Island (compact, minimal, expanded) and on the Lock Screen |
| `Shared/IslandViews.swift` | The Live Activity's look: colours, gauge, g readout, 0–60 readout, speed bar |
| `Shared/SpeedActivityAttributes.swift` | Data passed to the Live Activity, unit conversions, gauge levels |
| `Config/*.plist` | Location permission text, background location mode, Live Activities support, widget extension point |

- With **Precise Location** off for Lancetta (Settings › Lancetta › Location), iOS gives
  positions only to within kilometres, so the fix is always "Weak". Lancetta says so on
  Start and asks for precise location for the trip.
- A GPS speed counts on its own accuracy (±4 m/s), not the position's: in a train the
  position is often ±100 m or worse while the Doppler speed is fine.
- Location keeps running in the background (blue location pill in the status bar)
  until you tap **Stop**. That is what keeps the island updating.
- The Live Activity updates at most once a second, when a shown number changes, and
  every 10 seconds otherwise so it doesn't go stale while you're stopped.
- If the app is killed, the island shows `--` after 30 seconds instead of a stale speed,
  and the next launch cleans it up.

## Speed without GPS: estimates

In a tunnel, an underground station or a train whose roof blocks the sky, GPS often has no
speed to give. After 3 seconds without a usable GPS speed (no fix, a fix worse than 100 m,
or a Doppler speed GPS itself rates worse than ±4 m/s), Lancetta shows an **estimate**
instead of `--`, from one of two sources (`Estimates.swift`):

- **Timetable** (Pro, once the train, tram or bus you're on has been identified): its stop
  times, shifted by the delay measured from your GPS before the signal went, say where it
  should be now. Between two stops the speed follows a trapezoid: speeding up at the usual
  rate for the mode (0.5 m/s² for trains, 0.7 S-Bahn, 0.9 metro, 1.0 bus and tram), cruising,
  braking, leaving and arriving on schedule. At a stop it's 0. The position comes from the
  route's shape, so the recording carries on along the line.
- **Motion sensors**: while GPS is good, the accelerometer is fitted against how GPS speed
  changes (least squares over the last ~3 minutes, which finds the direction of travel in the
  phone, the scale and the sensor's bias; it needs some speeding up or slowing down to learn
  from). When GPS goes, acceleration is added up from the last GPS speed. It drifts, so it's
  trusted for 3 minutes (9 at most, when stops reset it), its stated uncertainty grows every
  second, and it stops as soon as the phone is picked up or turned (the fit no longer
  applies). A phone that goes quiet below 3 m/s means the vehicle has stopped: 0.

Motion covers the first 30 s of an outage when it's calibrated (it starts from the speed GPS
last measured, so there's no jump), then the timetable takes over. A held train the timetable
thinks is moving reads 0 once the phone has been still for 10 s. With neither source, the
speed is `--` as before. The status dot still says what GPS is doing ("Weak fix", "Searching").

**The subway.** Underground there's no GPS at all, often not even on the platform, so
nothing can tell which train you boarded. After 10 s with no usable GPS (or none since
Start), the screen offers **No GPS · Underground? Pick your train**, even when your speed
reads as walking. The list is the trains and buses leaving near your last fix from then until
10 minutes from now, metro and S-Bahn first, timed from now ("Leaves in 3 min"). It needs
the network (most metros have it; otherwise pick before you go down). Once picked:
- the speed is the timetable estimate, and the next stop, progress bar and stop reminder
  move along by the timetable, as GPS would move them;
- a position without a GPS speed (station Wi-Fi, a cell fix) re-times the train when it puts
  you at one of its stations: the train is there now, so its delay lies between now minus
  its departure and now minus its arrival. Such fixes never move or drop the trip, and no
  "Calculated" speed is made from fixes more than 5 s apart (that's an average over minutes);
- motion sensors can't help: they learn from GPS, and down there there's never been any.
  Start Lancetta on the street and they'll carry the first 30 s below.

**How estimates look.** Never like GPS, and not by colour alone:
- the number has **≈** in front and italic digits (app, Dynamic Island, Lock Screen, watch
  and its complications);
- the gauge arc and speed bar are **dashed**;
- a badge with a dashed outline names the source: "Estimate · timetable" or "Estimate ·
  motion" (above the gauge in the app, under the speed bar in the expanded island and on the
  Lock Screen, "≈ Timetable" on the watch and in the compact speed strip);
- the Source cell reads "≈ Timetable" or "≈ Motion"; Distance and Average get "≈" once any
  of the distance is estimated, and the Distance label says how much ("Distance · 1.2 est.");
- landmarks ahead are hidden (they depend on where you are), and live g says "g needs GPS".

On foot there are no estimates (steps aren't a vehicle's acceleration).

Estimates never set the top speed, the g-meter or the 0–60 timer. They do add to distance
(kept separately, so it can be shown).

**In trips.** Recorded points carry `e` (`timetable` or `motion`); a leg stores its estimated
time, distance and sources. Timetable points lie on the route; motion points have no position
of their own, so they're placed along the straight line from the last fix to the next one,
spaced by the estimated distance (or, if the leg ends in the tunnel, along the last direction of
travel). The jump back to GPS isn't counted as distance twice. On the trip screen estimated
stretches are **dashed** in the mode's colour (over a faint solid line), with a legend under the
map; the replay shows "≈54 mph" in italics with the source's symbol; the stats say how long and
how far was estimated and label the top speed "(GPS)"; timeline rows say "≈ 4 min estimated
without GPS"; the list marks such legs "≈ est." and their distance "≈". The video dashes
estimated stretches, puts "≈" and "ESTIMATE · TIMETABLE" on the speed, and the share picture and
the video's end card add a line saying how much was estimated.

`scripts/estimate-test/run.sh` tests the timetable profile, the accelerometer's calibration and
dead reckoning on a simulated train (phone at an angle, sensor bias and noise, a 200 s tunnel
with a stop in it), and which estimate is shown when. The Debug island gallery has two
estimated states.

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

## Pro: 7-day free trial, then $2.99

| Free forever | Pro (trial or purchased) |
| --- | --- |
| On-screen speed, units, accuracy, heading, source, g-meter, 0-60 | Dynamic Island and Lock Screen Live Activity |
| | Background tracking (keeps counting outside the app) |
| | Trip stats: max, average, distance |
| | Landmarks ahead, with spoken alerts |
| | Flight identification (ADS-B) |

`Speedo/Store.swift` handles it with StoreKit 2; `Speedo/PaywallView.swift` is the sheet.
No server and no subscription: the trial is a free in-app purchase whose purchase date
the App Store keeps per Apple ID, so reinstalling doesn't restart it, and nothing is ever
charged automatically. If the trial ends mid-trip, the island closes and background
tracking stops; the on-screen speedometer keeps running.

### Testing in Xcode (no App Store Connect needed)

The Speedo scheme runs against `Lancetta.storekit`, a local test store with both products.
Purchases are fake and free.

- **Start over:** Debug › StoreKit › Manage Transactions, delete the transactions, relaunch.
- **Short trial:** Edit Scheme › Run › Arguments, add `-trialSeconds 120` (Debug builds only).
- **Jump to a state:** set the environment variable `SPEEDO_ACCESS` to `available`, `trial`,
  `ended` or `pro` (Debug builds only). The simulator demo drive gets `pro` by default.
- If the scheme ever loses the StoreKit file: Edit Scheme › Run › Options ›
  StoreKit Configuration › `Lancetta.storekit`.

### App Store Connect setup (before TestFlight or release)

1. Agreements, Tax, and Banking: accept the **Paid Apps** agreement and add bank and tax
   details. In-app purchases don't load until this is active.
2. Your app › Monetization › In-App Purchases › create two **Non-Consumable** items.
   The IDs must match exactly:

   | Reference name | Product ID | Price |
   | --- | --- | --- |
   | Lancetta Pro | `lancetta.pro` | $2.99 |
   | 7-Day Trial | `lancetta.trial.7day` | Free ($0.00) |

   Apple requires the trial's display name to state its length ("7-Day Trial"), and
   the app to say, before it starts, what locks afterwards and what the unlock costs.
   The paywall does both.
3. Give each a display name, a description and a review screenshot (the paywall works),
   then attach both to the app version you submit for review.
4. Set the app's price to **Free**.
5. Optional: join the App Store Small Business Program so Apple's cut is 15% rather
   than 30% (about $2.54 per sale).

## Landmarks ahead (Pro)

`Speedo/Landmarks.swift`. While you're moving faster than about 10 km/h, the app shows the
most notable places coming up on your left and right, from Wikipedia: the Ahead panel lists
two (one in landscape), and the expanded Dynamic Island and Lock Screen show the next one.

- **Lookup:** articles with coordinates within 10 km of a point a few kilometres ahead,
  repeated every 3 km or 5 minutes, never more than once every 30 s. The position is
  rounded to about 1 km before it's sent. No key needed.
- **Geometry:** relative to the GPS course (not the compass, which is useless in a car
  or train): how far ahead the closest point is, and how far off your line. It looks
  about 5 minutes ahead (1.5 to 8 km); mountains are allowed further off to the side.
- **Ranking:** article length as a rough measure of notability, plus a bonus for
  landmarks, mountains, stations, rivers and lakes; nearer your line ranks higher. Shown
  items get a bonus so the list doesn't flicker. Regions (countries, counties) are skipped,
  since their coordinates are just their middle.
- **Spoken alerts:** each place once, about 45 s before you pass it: "Coming up on your
  right: Ely Cathedral. Cathedral in Ely, England." Music and podcasts duck while it
  speaks, and it works with the app in the background (`UIBackgroundModes: audio`).
  The speaker button in the Ahead panel turns it off; the switch turns landmarks off.
- Tapping a landmark opens its Wikipedia article.

### Trips: recording and replay

Every Start → Stop is recorded as a **leg** (`Recording.swift`): the GPS track, thinned to
a point every 2 s / 5 m (at least every 15 s), and **spans**, one per way of travelling,
split automatically as `Travel` changes (walking → S1 → Herrenberg → walking). Standing
still joins the span around it; spans under 45 s (detection flicker) fold into their
neighbour; a vehicle named partway through names its whole span. Legs under a minute and
100 m are dropped. The leg in progress is written every minute, so a crash or force-quit
keeps it (recovered at the next launch).

**Trips** (the button between Start/Stop and Reset; also the red REC badge in the header
while recording) opens the list. Stop, or Reset, saves the leg ("Saved to Trips: 12.3 km,
25 min."); Reset also starts a new leg along with the zeroed counters. Trips shows recordings, and
trips made from them. Edit, select legs (or trips), Combine: one trip, legs in time order,
the time between them a **gap** (dashed on the map, "Gap · 25 min · 1.2 km · not
recorded" in the timeline). A trip or leg shows the route coloured by mode, start and end
flags, distance, recorded time, door-to-door time, top speed, time per mode, and the
timeline; **Replay** moves a marker along it at 10–1000× with speed, mode and vehicle,
gaps marked on the scrubber and skipped. Trips can be renamed, ungrouped, or have a leg
taken out. "Record trips" turns it off. Everything stays in Application Support/Recordings.

**Correcting modes.** Tap a timeline line to change how you were travelling (walking,
cycling, driving, bus, tram, metro, train, ferry, flight); matching neighbours join, and the
line shows "corrected". Checks when a leg is saved (and once for older legs, when opened):
a bike, car or unconfirmed-vehicle span beside a walk whose speed stayed at walking pace
(80% of fixes under 2.5 m/s) becomes walking; named vehicles and corrected lines are left
alone. Top speed needs two fixes in a row to agree, so a one-fix GPS spike doesn't count.
Live, an unconfirmed transit guess only sets the mode after 6 m/s in the last 2 minutes and
not on foot (no matching at all on foot), and the motion chip's "cycling" needs 4 m/s in the
last 90 s or 2.5 m/s now.

**Export.** The share button on a trip or leg → **Export JSON** writes
`Lancetta <date> <name>.json` (format `lancetta.trip`, version 1, `TripExport` in
`Recording.swift`) and shares just that file, with no message text (`FileShare`, like the
picture and video):
- the summary: distance, recorded and door-to-door time, top speed;
- time per mode;
- the gaps between legs;
- per leg, its segments (mode, vehicle, times, `corrected` if set by hand) and every
  recorded point (`t`, `lat`, `lon`, `speed_mps`, `mode`);
- where GPS had no speed: `estimated` (`timetable` or `motion`) on those points, and
  `estimated_s`, `estimated_m` and `estimate_sources` on the leg (`estimated_s` and
  `estimated_m` on the whole export too). These keys are left out when nothing was
  estimated, so version 1 readers are unaffected.
- `gps` per leg (legs from build 39 on): every fix iOS delivered while recording, weak
  ones included though they aren't points: `fixes`, `without_speed`, and `accuracy`
  counts for `<20m`, `<50m`, `<100m`, `<300m` and `>=300m`. The trip view shows it as
  "GPS: 82% of 1,204 fixes within 50 m".

Times are ISO 8601 UTC, with `time_zone` for local display; distances in m, speeds in m/s.

**Share picture** (same menu) makes a 1080×1350 PNG card for the share sheet (`TripVideo.picture`):
the Lancetta logo, the trip's name and date, the whole route on a dark map coloured by mode
with start and finish marked, distance, door-to-door time and top speed, a bar of time per mode
in the order travelled with the four biggest listed, and the average speed while recording.
It is made when the trip opens (the menu says "Preparing picture…" until then) and shared as
the PNG file `Lancetta <date> <name>.png` through `UIActivityViewController` (`FileShare`, same as
the video): only the file goes, with no text, subject or link, so Messages sends just the image.
The file name is for Files, Mail and AirDrop. (SwiftUI `ShareLink` typed its preview title into
the message as text.) Saving to Photos uses `NSPhotoLibraryAddUsageDescription`.

**Make a video** (same menu) renders a 1080×1920, 30 fps MP4 of about 26 s (`TripVideo.swift`):
a muted dark map framing the route, the route drawn on in each mode's colour as the replay
plays, a marker with the mode's symbol, and a panel with speed (in your unit), mode and
vehicle, time of day, distance so far and a progress bar coloured by mode. The trip is squeezed
into 20 s but every mode run gets at least 8% of it (`TripTimeline.clock`), so a 6-minute train
ride between long walks doesn't flash by; gaps between legs are skipped. Then the share
video's own overlay (marker, title, speed panel) fades out in 0.4 s, and the share picture's
stats card (`statsCard`: logo, title, date, distance, door to door, top speed, time per mode,
average) fades in over the bare route in 0.6 s and stays for 5 s, drawn on the video's own map
so the route doesn't move. The card is also the MP4's cover art (iTunes `covr`), which Finder
and Quick Look show. Messages and Photos ignore that and use the first frame, so the video
opens with one hidden frame (1/30 s) of the card. It renders off the main thread with a progress bar, then plays in the sheet
with a share button. It's shared as the file itself, `Lancetta <date> <name>.mp4`, through
`UIActivityViewController` (`FileShare`), with the stats card as the sheet's preview: Messages
sends it as a playable video with no text, and the sheet offers Save Video. (A SwiftUI `ShareLink`
with an empty-title preview sent it as an extension-less "Video" file that Quick Look wouldn't play.)
The MP4 is H.264, tagged Rec. 709, with its index at the front of the file.

Files made for sharing live in `tmp/Lancetta/<picture|video|json>/` (`ShareFiles`): each new one
replaces the last of its kind, the video goes when its sheet closes, and the folder is cleared
at launch, along with every other `Lancetta…` item older builds left in tmp's top level. The picture is kept in memory and written only when shared.

`scripts/recording-test/run.sh` tests the recorder and store on Linux, estimated points included.

### Travel modes: theme, gauge and panels

`Travel` (Travel.swift) is how you're moving: a flight or the identified vehicle's mode
(train, metro, tram, bus, ferry), else the motion coprocessor (walking, cycling,
driving; `WalkTracker`, Motion & Fitness permission), else driving above 20 km/h. Without
motion permission, walking is 0.5–2.5 m/s for 90 s.

- **Speed gauge**: the app draws the same shared views as the Dynamic Island and Lock
  Screen (`SpeedArc`, `SpeedBar`, `GGlyph`, `IslandColor`) from the same state
  (`SpeedTracker.islandModel`), on a black card tinted like the Lock Screen banner. The
  gauge's full scale follows the mode, in the app and on the island alike: ~16 km/h on
  foot, ~50 cycling, ~160 driving, bus and tram, ~320 on a train, ~960 flying.
- **Background** (`TravelBackground.swift`): drifting clouds flying; speed lines with
  rails and sleepers on a train; tunnel lights on the metro; the overhead wire on a tram;
  lane markings on a bus; waves on a ferry; a dotted footpath walking. Faint, drawn in
  code, dark-mode aware, still with Reduce Motion. Cards are translucent material.
  Driving keeps the plain background. The header shows the mode ("Flying", "Walking").
- **Walking**: the speed shrinks to a strip with your pace (min/km or min/mi); steps,
  distance and time for this walk replace the g-meter; the stats drop max and average.
  A walk ends after 5 minutes standing or 30 s faster than 20 km/h.
- Debug builds: launch with `-travelPreview flight` (or any mode) to see a theme.

### Your stop

In the trip's stop list (tap the transit card), tap the stop where you're getting off. A
flag marks it on the progress bar, in the card ("⚑ Südstern · 19:59 · 3 stops"), and on
the Dynamic Island's bar. When it's the next stop, or under 3 minutes or 1.5 km away, you
get a notification (shown in the app too), a haptic, and, if landmark speech is on, a
spoken reminder: "Your stop, U Südstern, is coming up. About 3 min. Platform 1." Tap the
stop again to clear it; it clears itself once you've passed it. Works for every mode
TransitFinder identifies (train, tram, bus, ferry…), not flights. The first pick asks for
permission to send notifications. Simulated with `DEST="Stop name" run.sh TRIP 20`.

### Changing vehicles

While a trip is followed, three things end it so the next vehicle can be found:
moving against its route for 45 s (same line, other direction); running more than
5 minutes (8 without live data) off its timetable for a minute between stops (another
train on the same tracks; loops like the Ring compare with the nearest lap); and a vehicle
check 25 s after leaving each stop where you stood 20 s or more: if your trip no longer
fits and another vehicle does, twice running, matching restarts from those two checks.
Simulated: S1 → S2 at Stuttgart Hbf (shared tunnel) switches 100 s after departure, S1 →
S1 the other way in 4 minutes; 12-minute rides on S1, S41, S42, S7, U2 and M10 never
reset. `run.sh xfer TRIP_A TRIP_B "Stop name" MINUTES` replays a change.

### Speed size

In portrait, the speed shrinks to a strip when you're a passenger (a flight, train, tram
or bus has been found), and the Ahead panel shows up to five landmarks in the space it
frees. Driving, it stays large. Tap the number to switch sizes (kept until changed);
long-press it for Automatic, Always large or Always compact (`speedSize` in UserDefaults).
Landscape is unchanged.

### Facing backwards: the dual pointer

Each landmark has a small dial. The red arrow points at the landmark from where the phone
is facing (the compass), and the grey notch on the rim is your direction of travel (GPS).
Facing forward the notch is at the top; sitting backwards on a train it's at the bottom,
the panel header says "facing backwards", and spoken alerts swap left and right ("Coming
up on your left"). The compass is often upset inside a train (steel, motors): when iOS
rates it worse than ±30°, the dial falls back to the travel direction (notch at the top),
as before. The Dynamic Island and Lock Screen stay relative to the direction of travel.

Tap the Ahead title to choose where the arrows point from ("Arrows point from"):
**Compass (automatic)**, the default, as above; **Facing forward**, the old behaviour with
no compass; or **Facing backwards**, which assumes you sit against the direction of travel
(notch at the bottom, left and right swapped) for trains where the compass is unreliable.
The choice is remembered (`arrowMode` in UserDefaults).

### Flight mode

Wikipedia can only search 10 km around a point, and a plane usually has no connection,
so in flight the app switches to a built-in atlas, `Speedo/Atlas.json` (about 950 KB):
mountain ranges, deserts, plateaus, islands, capes, waterfalls, lakes, seas, bays,
straits, major rivers, and cities of 150,000 people or more.

- **When:** Automatic switches to flight above about 380 km/h (faster than any train), or
  above 2,500 m while doing more than 160 km/h, and back once you're down to taxiing speed.
  Tap the panel's title to pin it to Ground or Flight instead.
- **How far:** 70% of the distance to the horizon from your GPS altitude, 40 to 250 km
  (about 250 km at cruising height). Bigger features count from further away: a city of
  150,000 from about half that.
- **Geometry:** distances are to the nearest part of an area or river, not its middle,
  so "Sierra Nevada, 32 km left" means its edge. Over an area, or a river or city within
  about the plane's altitude, it says **below you**.
- **Spoken:** up to 2 minutes before the closest point, with the distance ("On your left,
  about 20 miles away: Lake Tahoe. Lake."), at most one a minute.
- GPS needs a window seat. It works in airplane mode, and so does the Live Activity.

Regenerate the atlas with `scripts/build-atlas.py` (instructions inside). Sources:
[Natural Earth](https://www.naturalearthdata.com) (public domain) and
[GeoNames](https://www.geonames.org) cities (CC BY 4.0: the app credits it under the
list in flight mode; keep that credit). There are no individual mountain peaks in these
sources, so ranges stand in for them.

**Before release:**
- Add a contact (website or email) to `Wikipedia.userAgent` in `Landmarks.swift`, as
  [Wikimedia's User-Agent policy](https://meta.wikimedia.org/wiki/User-Agent_policy) asks.
- App Store Connect › App Privacy: declare **Coarse Location**, used for **App
  Functionality**, **not linked** to the user, **not used for tracking**. The privacy
  manifest already says this.
- If App Review asks about the audio background mode: it's for spoken landmark
  alerts while the app runs in the background for location.

## Flight identification (Pro)

`Speedo/FlightFinder.swift` and `Speedo/FlightViews.swift`. In the air (the same rule as
flight mode) and online (the plane's Wi-Fi), it works out which aircraft you're on:

1. Every 45 s it asks [adsb.lol](https://adsb.lol) for aircraft within 30 nautical miles
   of your position, rounded to 0.1° (about 11 km) before it's sent.
2. On the phone, each aircraft's reported position is moved forward to the time of
   your GPS fix, then compared on position, GPS altitude, ground speed and track.
   The best must be clearly better than the runner-up, and win twice in a row.
3. Then: airline and flight number from the callsign (`Airlines.json`, OpenFlights),
   type and registration from the feed, origin and destination from adsb.lol's route
   database, a photo from Planespotters.net, and progress and arrival time (local to
   the destination) from `Airports.json` and your ground speed. It re-checks every 5 minutes.

In the app, the flight card takes the g-meter's place while flying; tap it for details
and **Not my flight**. In the Dynamic Island and on the Lock Screen, a flight line
(flight, route, time to go, progress bar) replaces the trip stats.

Not included: scheduled and actual times, gates and delays. Those need a paid service
(FlightAware AeroAPI, AeroDataBox, AviationStack). Routes are crowd-sourced and can be
wrong; the details sheet says so when adsb.lol hasn't confirmed one for this position.
Without a connection the card says so, and landmarks carry on offline.

Licences: adsb.lol data is ODbL (credited in the details sheet); OpenFlights airlines
ODbL; airportsdata MIT; Planespotters photos need the photographer credit and link, which
the sheet shows. OpenSky Network and airplanes.live are free but non-commercial only, so
they aren't used. `scripts/build-flightdata.py` rebuilds the two tables.

**App Privacy:** the coarse location already declared covers this (rounded positions to
adsb.lol); Planespotters only receives the aircraft's ICAO address.

## Train, tram, bus and ferry identification (Pro)

`Speedo/Motis.swift`, `Speedo/TransitMatcher.swift`, `Speedo/TransitFinder.swift` and
`Speedo/TransitViews.swift`. On the ground, it works out which vehicle you're on
("S3 → Spandau") wherever operators publish open timetable data (GTFS, with live
GTFS-RT where available): most of Europe, North America and a growing list elsewhere.
One API covers every mode: rail, S-Bahn, metro, tram, bus, ferry, cable car.

**Data:** [MOTIS](https://github.com/motis-project/motis), the open-source engine that
[Transitous](https://transitous.org) runs over its worldwide set of feeds. Its
`/map/trips` endpoint returns every vehicle near a point and where it should be at a
given moment, from the timetable and live delays. That lets matching work the way
flight identification does, with no need to wait at a station.

**How it matches** (`TransitMatcher`):

1. While you move (over 3 m/s), every 30 s, the vehicles within about 1.3 km of your
   position rounded to 0.01° are fetched for ±90 s around the fix. Each is scored on
   distance from its route (50 m tolerance, 250 m where the feed only has straight lines
   between stops), how far ahead or behind where it should be you are in seconds (90 s
   tolerance with live data, 180 s without), and heading. Over 100 km/h, buses, trams and
   ferries drop out.
2. Scores add up as evidence, decaying each poll. When you stand still for 10 s, vehicles
   due to stand at a stop here gain and those due to pass straight through lose most of
   theirs. That's what separates an S-Bahn from the regional train on the next track.
3. **Probably S3 → Spandau** shows once one stands out. It's confirmed after 3 consistent
   polls over a minute plus a matching stop, or 5 over 2½ minutes, and well ahead of any
   other line (two M10s in convoy count as the same answer).
4. Some live feeds add a vehicle as a separate unnamed trip ("?"). Those are resolved to
   the named trip calling at the same next stop at the same time, with the same
   destination.
5. Then the whole trip is fetched and followed on the phone: next stop with live time,
   delay and platform, progress, refreshed every 2 minutes. 90 s off its route while
   moving, 2 minutes stopped after the last stop, or 10 minutes stopped ends it.

In a car nothing matches, so polling backs off to every 2 and then 5 minutes. A query is
about 30 KB (gzip) in central Berlin, less elsewhere.

**First real ride** (Stuttgart S1, build 4) stayed at "Probably S1 → Herrenberg": real trains
accelerate, brake and run early or late, so per-poll scores sat just under the bar.
Build 5 widens the time tolerance and lowers the bar; replaying that S1 now confirms it
in 2½ minutes, and realistic (accelerating, ±45 s) rides on S1, S2, S3, S4, M8 and M29
all confirm, with no more false matches on roads than before.

**Tested** against live Transitous data in Berlin (Dec 2026), with simulated riders on
real running trips, using the app's own Swift code compiled on Linux: U2, RE2, tram 18,
S26 and bus M29 were identified correctly in 2½–6 minutes, then followed stop by stop.
Cars driving the same streets 2½–4 minutes behind a bus or tram were never confirmed. The
prototype also identified S3, S41, S42, S85, M8, M10, 245 and RE7. Two lines sharing a
track and stops a minute apart (S8 and S41 on the Ring) stay at "Probably" until they
diverge. That's the honest answer.

While it says "Probably …", the card has **Yes** and **No** buttons: Yes follows that trip
straight away; No drops that line (and duplicates of it) and keeps looking.

In the app, the transit card takes the g-meter's place; tap it for every stop with live
times and platforms, and **Not this one**. In the Dynamic Island and on the Lock Screen,
the flight line shows the line, direction, next stop with its time, and progress, with
a train, tram, bus or ferry symbol (`tripIcon` in the activity state).

**Testing on a ride:** start the app with Pro (or the trial) on and keep it running (or
the Live Activity going). It needs GPS, so underground metro sections won't work;
everything above ground should. Expect "Probably…" within a minute or two of moving,
and confirmation after the next stop.

**Before release, this matters:** Transitous's
[usage policy](https://transitous.org/api/) doesn't allow commercial use, which a paid
app is. Testing and development against it are fine (and they ask heavy users to say
hello in their Matrix channel first). For release, run your own MOTIS with the feeds
whose licences allow commercial use (most government open-data licences do; check each
one in Transitous's feed list), and change `Motis.base`. Credit the operators as their
licences require; the details sheet credits Transitous and the operator.

**App Privacy:** the coarse location already declared covers this. Positions are
rounded to 0.01° (about 1 km) before they're sent, and matching happens on the phone. To
follow a trip, the app fetches it by id, so the server can tell which trip you're
following.

### On rails, picking by hand, and real delays

- **On rails** (`RailTrack`): a track that follows a railway reads as a train before the
  train is identified. The railway geometry and stations come with the vehicle lookups. It
  takes about 85% of ~2 minutes of moving fixes within ~30 m of a railway; fixes worse than
  40 m count neither way. Stops of 15 s or more help tell a train from a car:
  - one at a station lowers the bar to 75%;
  - two away from any station within 10 minutes (lights, junctions) raise it to 97% within
    ~15 m, which drops a car on a road beside the tracks.

  A road beside the railway with no stops can still pass, so the picker has **"I'm not on a
  train"**, which ignores the rails for 30 minutes.
- **Pick your train**: lists every vehicle whose route passes within ~1 km in the last and
  next 20 minutes, one row per line and direction, ranked by:
  1. GPS fit;
  2. rail before road above 50 km/h;
  3. the way you're heading;
  4. time.

  A picked (or Yes-confirmed) train is pinned. Lateness doesn't drop it, and off-route or
  wrong-way take longer. The pick button says why a train was let go.
- **Real delays**: while following, the delay measured from GPS (smoothed; and standing at a
  station past its departure) shifts the stops ahead, shown as `~15:47 (+16)`.

## Deutsche Bahn live data

For German trains the app also asks Deutsche Bahn's **Timetables** API (DB API Marketplace,
developers.deutschebahn.com; free plan, 60 calls a minute) for the stop before, the next
four and yours: changed times, platform changes and cancellations, as on the departure
boards. The train is matched by its number (Transitous's `tripShortName`, "019453" → 19453),
the station by name, accepting only a station whose plan has that train ("Lorch" is
also on the Rhine). DB's times replace the feed's, the GPS delay estimate works on top of
them, and the trip sheet says "Live times and platforms: Deutsche Bahn". Checked every
minute; changes cached 45 s, plans 30 min, stations for the session.

Keys: create an application on the DB API Marketplace, subscribe it to Timetables, and put
its Client ID and API key in `ios/Config/Secrets.xcconfig` (git-ignored):

    DB_CLIENT_ID = ...
    DB_API_KEY = ...

They reach the app as the Info.plist keys DBClientId and DBApiKey. Without them, nothing
changes. DB's API terms apply; check them before a commercial release, as with Transitous.

## Apple Watch

`LancettaWatch` is a watchOS 10 companion app, embedded in the iPhone app (it installs with
it, or from the Watch app's Available Apps list). Turn the Digital Crown to move between three
pages:

- **Gauge:** the Dynamic Island's arc, colours and g chevrons, with the travel mode above the
  speed, plus max and distance. Tap the unit to change it; that changes it on the iPhone too.
- **Trip** (only while one is identified): the train, tram, bus or flight, the time to your
  stop (⚑), a progress bar with the stop's red flag, and the next landmark ahead with an arrow.
- **Controls:** Start/Stop, Reset trip, the trip clock, and **Speed from: iPhone / Watch GPS**.

**Speed from iPhone** (the default) mirrors Lancetta on the phone over WatchConnectivity
(`Speedo/WatchLink.swift`, payload `Shared/WatchSnapshot.swift`, which is the Live Activity's
`ContentState` plus the travel mode). While the watch app is open it updates about once a
second; otherwise the latest state waits in the application context for the next time it
opens. Start on the watch asks the iPhone to start. iOS may not start location in the background,
so if nothing happens within 6 s the watch says to open Lancetta on the phone. Stop, Reset and
the unit always work.

**Watch GPS** times a trip with the watch alone: speed, max, distance and clock. There's no
transit, flight or landmark matching, and the gauge's scale is guessed from your top speed (walk,
run, cycle, drive). It keeps running with the wrist down (`UIBackgroundModes: location`; `WKBackgroundModes` only takes session types and App Store validation rejects `location` there).
If the iPhone starts a trip, the watch shows the phone's.

Without opening the app:
- **Smart Stack:** on watchOS 11 or later, the iPhone's Live Activity appears in the watch's
  Smart Stack automatically (the island's compact view).
- **Stop reminders:** notifications go to the watch when the iPhone is locked.
- **Complication:** `LancettaWatchWidgets` (circular, corner, inline or rectangular). While a
  trip runs, the watch app writes its state into the App Group `group.<prefix>.lancetta`
  (`WatchShared/ComplicationStore.swift`). The complication then draws the same gauge as the
  island: speed, travel mode, and the train and its next stop, or max and distance. watchOS
  rations reloads, so reloads happen straight away for start, stop, a new vehicle or stop, or
  a unit change, and otherwise at most once a minute. A speed goes to "--" after 2 minutes
  without news, and the face goes back to the Lancetta shortcut after 10. Updates arrive while
  the watch app runs, including Watch GPS with the wrist down; a phone trip with the watch app
  closed reaches the face only when watchOS delivers the iPhone's context.

Bundle IDs: `<prefix>.lancetta.watchkitapp` and `<prefix>.lancetta.watchkitapp.widgets`.
Automatic signing registers both, and the App Group (`Config/LancettaWatch*.entitlements`),
the first time you archive with `-allowProvisioningUpdates`.

## App icon

A compass that is also a speedometer: a compass bezel with N E S W, the speed gauge
inside it in the Dynamic Island's cool-to-hot colours (its gap at the bottom where S
sits), and a compass needle pointing north-east, two-thirds up the gauge.
`scripts/make-icon.py` draws it and writes the iOS icon, the paywall image and the
web app icons.

## Adding files

The project file is generated by `scripts/generate-project.rb` (needs
`gem install xcodeproj`). You can add files in Xcode as usual; just don't re-run the
script afterwards without adding them there too, since it rebuilds the project from
the folders `Shared/`, `Speedo/` and `SpeedoWidgets/`. (It picks up every `.swift` file
in them, so re-running it after dropping a new file in a folder also works.)
