# Libre 3 minute readings in Trio – test branch `libre-1min-display`

Fork: **DIAforMary/Trio** · Test branch: **`libre-1min-display`** · Base: **nightscout/Trio `main`**

> **Status: personal test version, not an upstream contribution.**
> The code in this branch was written with Claude (AI) and is marked as such in every
> commit (author "Claude", `Co-Authored-By` line). It is not meant for a pull request to
> nightscout/Trio, whose contribution guidelines exclude largely AI-generated code. Its
> purpose is to try minute readings in real life and to collect experience for the
> discussion in feature request [#1728](https://github.com/nightscout/Trio/issues/1728)
> and on the Trio Discord.

---

## Contents

1. [What the test branch does, in short](#1-what-the-test-branch-does-in-short)
2. [Branches and app versions](#2-branches-and-app-versions)
3. [The features in detail](#3-the-features-in-detail)
4. [How it works internally](#4-how-it-works-internally)
5. [What it does not touch (safety)](#5-what-it-does-not-touch-safety)
6. [Settings reference](#6-settings-reference)
7. [Effects on Nightscout and follower apps](#7-effects-on-nightscout-and-follower-apps)
8. [Building: first build and after Trio updates](#8-building-first-build-and-after-trio-updates)
9. [Installing and switching versions in TestFlight](#9-installing-and-switching-versions-in-testflight)
10. [Using the test branch for documentation](#10-using-the-test-branch-for-documentation)
11. [Troubleshooting](#11-troubleshooting)
12. [Limits and differences to the maintainers' proposal](#12-limits-and-differences-to-the-maintainers-proposal)
13. [Technical reference](#13-technical-reference)
14. [Change history](#14-change-history)
15. [Insulin suspend](#15-insulin-suspend)

---

## 1. What the test branch does, in short

The FreeStyle Libre 3 / 3+ sensor measures every minute. Trio's Libre 3 driver
(LibreLoop) receives every one of these readings, but passes only about every fifth one
(≥ 270 s apart) on to Trio. Trio stores, calculates with, displays and uploads only those
5-minute readings.

The test branch makes the four readings in between usable **for display and upload
only**:

| Feature | What you get | Default |
|---|---|---|
| **Upload to main Nightscout** (experimental) | The in-between minute readings are added to your main Nightscout, so Nightscout shows a reading every minute | Off |
| **Chart dots** | Small faded dots for the minute readings behind the normal 5-minute dots on Trio's home screen chart | Off |
| **Glucose bubble** | Optionally a small line with the newest minute reading, or the minute reading as the big number | Off ("5-minute value only") |
| **Insulin suspend** | Suspends the pump for 15–120 min (Settings → Algorithm → Insulin Suspend, or remotely from the LoopFollow test branch) and resumes it automatically. See [section 15](#15-insulin-suspend) | Not running |
| **Automatic insulin suspend** | Insulin suspend when two minute readings in a row are ≤ 80 mg/dL (optional IOB minimum, default off), until the first reading ≥ 80 mg/dL. Red bar in Trio and LoopFollow. Switchable in Trio and from LoopFollow. See [15.5](#155-automatic-insulin-suspend) | Off |

The algorithm, the bolus calculator, alarms, statistics, Apple Watch, Live Activity,
HealthKit, Tidepool and Trio's own Nightscout upload **keep using only the 5-minute
readings**, exactly as in original Trio. With all options off, the app behaves like
original Trio.

---

## 2. Branches and app versions

| Branch | Content | Built how |
|---|---|---|
| `main` | Unchanged nightscout/Trio | Automatically every Sunday (scheduled build), synced from nightscout/Trio first |
| `libre-1min-display` | `main` + the minute-reading features described here | Only manually ("4. Build Trio" → branch `libre-1min-display`) |
| `dev` | Copy of nightscout/Trio `dev` (kept from the fork) | Not used for this |

All versions use the **same App ID** and the **same database model** (Core Data). That
means a TestFlight build of either branch can replace the other at any time without
losing settings, history, pump or sensor pairing (see [section 9](#9-installing-and-switching-versions-in-testflight)).

Earlier there was a second test branch (`libre-1min-export`) and an option to send minute
readings to a separate server (e.g. Nocturne). Both were merged into this branch and
removed on 11 Nov 2026.

---

## 3. The features in detail

### 3.1 Upload to main Nightscout (experimental)

- **What is sent:** only the minute readings that LibreLoop held back, i.e. the readings
  Trio does **not** upload itself. Trio's own 5-minute entries stay exactly as they are,
  and nothing is uploaded twice.
- **Where to and how:** with Trio's own Nightscout upload (`NightscoutManager.uploadMinuteGlucose`
  → `NightscoutAPI.uploadGlucose`), i.e. the URL and API secret under *Settings → Nightscout*.
  It only sends while Trio's **"Allow Uploading to Nightscout"** and **"Upload Glucose"** are on;
  otherwise the readings wait and the status shows "Upload Glucose: Off".
- **Only with Libre 3 / 3+:** of Trio's CGMs only LibreLoop gives access to the minute readings
  it does not forward (Dexcom, Eversense, Accu-Chek deliver 5-minute data; Syai Ultra measures
  every minute but offers no access to the held-back readings; Libre 1/2's own "1-minute
  forwarding" writes into Trio's glucose data and is a different mechanism). The settings
  screen only appears while Libre 3 / 3+ is the active CGM.
- **Format:** Trio's glucose model `BloodGlucose`, encoded like Trio's own entries
  (`type: "sgv"`, `sgv`, `date` in ms, `dateString`, `direction` via Trio's
  `Direction(trendType:)`), plus
  **`device: "Trio-LibreLoop-1min"`** as marker. Trio's own 5-minute entries have no
  `device` field, so follower apps can tell the two kinds apart (the
  DIAforMary/LoopFollow test branch uses this, see section 7).
- **When:** immediately after each new minute reading. If Nightscout is unreachable,
  readings wait in a queue (up to 24 h) and are sent later in batches of up to 100.
- **Example:** Trio uploads 10:00 and 10:05 as usual; the test branch adds 10:01, 10:02,
  10:03 and 10:04.

### 3.2 Chart dots

- Small (symbol size 7), faded (45 % opacity) dots for every minute reading of the last
  24 h, drawn **behind** Trio's normal 5-minute dots, in the same colour rules.
- You see the curve between the 5-minute dots, e.g. how fast a drop started.
- The selection/tap info, the forecast lines and everything else on the chart still use
  the 5-minute readings.

### 3.3 Glucose bubble (top of the home screen)

Three choices under **Glucose bubble**:

1. **5-minute value only** – original Trio, nothing changes.
2. **Minute value with 5-min footnote** (replaces the former "Small line" mode; a stored
   "Small line" choice carries over to this mode):

   ```
        118            ← newest minute reading (big, 40 pt)
      #3 (+2)          ← position in the 5-minute cycle, change from the previous minute reading
   5-min 112 (+6)      ← last 5-minute value (smaller), total change since it
   ```

   - **#1 … #4**: the minute readings after a 5-minute reading; **#5**: the 5-minute reading
     itself (then the last line shows `(±0)`). If a minute is missing, the number follows
     the minutes elapsed (e.g. #6 after a late 5-minute reading).
   - **(+2)**: newest minute reading minus the reading before it, if that one is 30 s …
     3 min older; otherwise `(--)`.
   - **5-min 112 (+6)**: the last 5-minute value and the total change from it to the newest
     minute reading.
   - The arrow ring around the bubble stays the arrow of the last 5-minute reading.
3. **Minute reading as main value** – the big number is the newest minute reading, with a
   small `1-min` label above it:

   ```
       1-min
        118            ← newest minute reading
     0 min  +6         ← minutes since that reading, change over the last 5 minutes
   ```

   - The **delta** is *newest minute reading − minute reading about 5 minutes earlier*
     (± 90 s), so it keeps the familiar "change over 5 minutes" meaning instead of
     shrinking to a 1-minute change. If no reading exists 5 minutes earlier, it shows `--`.
   - The **arrow** still comes from the last 5-minute reading.
   - **Important:** the bolus calculator still uses the last 5-minute value, which can be
     up to 4 minutes older than the big number.

**Fallbacks:** the bubble automatically shows plain 5-minute data whenever
- no minute reading is younger than 3 minutes (e.g. Bluetooth gap),
- the 5-minute reading itself is not fresh (Trio's stale/"no data" handling stays in charge),
- the CGM is not LibreLoop (Libre 3 / 3+).

---

## 4. How it works internally

### 4.1 Data flow

```mermaid
flowchart LR
    S[Libre 3 sensor<br/>every minute] --> L[LibreLoop driver]
    L -->|every ~5 min<br/>270 s throttle| T[Trio: GlucoseStored<br/>Core Data]
    T --> A[Algorithm, bolus calculator,<br/>alarms, stats, Watch,<br/>Live Activity, HealthKit,<br/>Tidepool, Trio NS upload]
    L -.->|every minute<br/>LibreLoopStateObserver| E[MinuteGlucoseExporter]
    E --> Q[Upload queue<br/>queue.json]
    Q -->|only readings Trio<br/>does not upload| N[Main Nightscout]
    E --> M[MinuteGlucoseStore<br/>chart-readings.json]
    M --> C[Chart dots]
    M --> B[Glucose bubble]
```

Solid lines are original Trio. Dotted lines are the test branch. There is **no arrow from
the test branch into `GlucoseStored`**.

### 4.2 Step by step

1. **Hook.** LibreLoop has a public observer interface, `LibreLoopStateObserver`. It is
   called on the main thread after every state change of the driver, including every new
   minute reading, independent of the 270 s throttle.
2. **Attach.** When Trio sets up its CGM (`PluginSource`), it calls
   `MinuteGlucoseExporter.shared.attach(to:)`. If the CGM is LibreLoop, the exporter
   registers as observer; for any other CGM it does nothing.
3. **Filter.** For each notification the exporter takes the driver's newest reading and
   keeps it only if it is a live reading (`source == .realtime`) without a sensor error
   that blocks it (`hasBlockingIssue`). LibreLoop does not pass blocked readings to Trio
   either.
4. **Display store.** If chart dots or a bubble mode are on, the reading goes into
   `MinuteGlucoseStore`: a separate JSON file holding the last 24 h (max. 1,600 readings),
   duplicates ignored. The store publishes the readings to the home screen.
5. **Upload decision.** If the upload is on, the exporter waits until LibreLoop has
   decided whether it forwards the reading to Trio:
   - forwarded (`wasForwarded`) → skip, Trio uploads it itself;
   - held back (a `forwardSkipReason` is set) → queue it;
   - not decided yet → wait; LibreLoop notifies again once the outcome is set.
6. **Queue and upload.** Queued readings are stored in `queue.json` (max. 1,440 = 24 h),
   duplicates suppressed by `libreloop-<sensor serial>-<life count>`. Upload is a `POST`
   to `<main Nightscout>/api/v1/entries.json` with the SHA-1 hashed API secret, exactly as
   Trio's own uploader does.
7. **Errors.** On failure the next attempt waits 1, 2, 4, 8, then 15 minutes. HTTP
   400/413/422 (server will never accept it) drops that batch instead of blocking the
   queue. 401/403 shows "check the API secret".
8. **Nightscout side.** Nightscout stores each entry by time and type, so a repeated upload
   of the same reading overwrites instead of duplicating.

### 4.3 Why a separate store instead of Trio's database

Trio's glucose table (`GlucoseStored`) is read by about 46 places in the app, including
everything the algorithm uses. Putting minute readings there would require changing all
of them. Keeping them in a separate file:

- guarantees the algorithm and alarms never see them,
- needs **no change to the database model**, so switching back to original Trio (or an
  older build) in TestFlight stays safe.

---

## 5. What it does not touch (safety)

### 5.1 Unchanged

These keep reading only Trio's 5-minute data, and **none of their source files were
changed**: oref/determination, autosens, carbs on board, glucose smoothing, bolus calculator, glucose alarms, freshness/stale checks,
statistics (time in range, averages, GMI), Apple Watch, Live Activity, Garmin, calendar,
contact image, Shortcuts, HealthKit, Tidepool and Trio's own Nightscout upload.

### 5.2 Changes to existing Trio files (all of them)

| File | Change | Effect |
|---|---|---|
| `APS/CGM/PluginSource.swift`, `APS/FetchGlucoseManager.swift` | `NightscoutManager` passed in; 2 calls to `MinuteGlucoseExporter.shared.attach(to:nightscoutManager:)` | Starts/stops listening to LibreLoop |
| `Models/BloodGlucose.swift` | Optional `device` field (Nightscout's uploader name); Trio's own entries leave it empty | Minute readings use Trio's glucose model; readings from Nightscout keep their `device` |
| `Services/Network/Nightscout/NightscoutManager.swift` | `uploadMinuteGlucose(_:)`: Trio's glucose upload path (same API, settings, batches of 100) | No upload code of its own |
| `Services/Network/Nightscout/NightscoutAPI.swift` | `fetchLastGlucose` leaves out entries with `device: "Trio-LibreLoop-1min"` | Minute readings never come back into Trio (backfill, Nightscout as CGM, watch-reading check) |
| `Modules/Home/View/Chart/ChartElements/GlucoseChartView.swift` | Point color as a static function | Minute dots use the same colors |
| `Modules/NightscoutConfig/View/NightscoutConfigRootView.swift` | 1 navigation link, only while Libre 3 / 3+ is active | Opens the settings screen |
| `Modules/Home/HomeStateModel.swift` | 3 display-only properties, filled from `MinuteGlucoseStore` | Feeds chart and bubble |
| `Modules/Home/View/Chart/MainChartView.swift` | 1 extra chart layer, drawn first | Chart dots |
| `Modules/Home/View/Header/CurrentGlucoseView.swift`, `HomeRootView+Header.swift` | Optional minute display | With "5-minute value only" the original code path runs |
| `.github/workflows/build_trio.yml` | Branch builds sync from upstream `main` | Needed because nightscout/Trio has no branch with this name |
| `APS/DeviceDataManager.swift` | 1 line at the start of `heartbeat(date:)`: `InsulinPauseManager.heartbeat(…)` | Checks whether an insulin suspend has to end; the heartbeat itself is unchanged |
| `Models/CommandPayload.swift`, `Services/RemoteControl/TrioRemoteControl.swift` | 3 remote command types (`insulin_pause`, `cancel_insulin_pause`, `set_auto_insulin_pause`) | Remote insulin suspend from LoopFollow |
| `Modules/Settings/View/Subviews/AlgorithmSettings.swift` | 1 menu row "Insulin Suspend" below "Additionals" | Insulin suspend UI (moved from Adjustments → Overrides on 2 Dec 2026) |
| `Modules/Home/View/HomeRootView+BottomControls.swift` | 1 line: `AutoInsulinSuspendBanner { adjustmentView() }` | Red panel instead of the override panel while an automatic suspend runs; otherwise the original panel |
| `Services/Network/Nightscout/MinuteGlucoseExporter.swift` (fork file) | 1 call per live minute reading: `InsulinPauseManager.minuteReading(…)` | Automatic insulin suspend (start at ≤ limit, end at the first reading ≥ limit) |
| `Trio.xcodeproj/project.pbxproj` | Registers the new files | Build only |

New files: `MinuteGlucoseExport.swift`, `MinuteGlucoseExporter.swift`,
`MinuteGlucoseStore.swift`, `MinuteExportView.swift` (all in
`Services/Network/Nightscout/`), `MinuteGlucoseChartView.swift`
(`Modules/Home/View/Chart/ChartElements/`), `TrioTests/MinuteGlucoseExportTests.swift`,
`.github/workflows/check_1min_export.yml`, this document.

### 5.3 Built-in safeguards

- Everything is **off by default**.
- The upload sends only readings Trio did not upload, in Trio's own format, so Trio's
  entries are never overwritten.
- Minute readings on Nightscout are left out whenever Trio reads glucose from Nightscout
  ("Backfill Glucose", Nightscout as CGM, the check for watch readings), so they can never
  reach Trio's own glucose data.
- The upload follows Trio's own "Allow Uploading to Nightscout" / "Upload Glucose" switches.
- Bubble fallbacks to 5-minute data (section 3.3).

### 5.4 What has been verified, and what not

- ✅ Compiles in GitHub Actions (iOS Simulator).
- ✅ 21 unit tests in 3 groups (queue, upload format, URL handling, display store, bubble
  logic) passed on the current version (commit `da16ef5`).
- ✅ Built and uploaded to TestFlight: **Trio 1.0.2 (69)**, 12 Nov 2026 (68: 11 Nov).
- ❌ **Not yet tested on a real phone with a sensor.** Test during the day first, with the
  phone at hand.

---

## 6. Settings reference

Path in the app: **Settings → Nightscout → 1-Minute Readings (Libre 3)**

The screen appears only while Libre 3 / 3+ is the active CGM. Connection test and API secret
are Trio's own (Settings → Nightscout → Connect).

### Section "Upload"

| Element | Meaning |
|---|---|
| **Upload minute readings** | Switch, takes effect immediately. Turning it off drops readings still waiting. Footer: effects on follower apps (section 7) |

### Section "Appearance"

| Element | Meaning |
|---|---|
| **Show minute readings in chart** | Chart dots on/off, takes effect immediately |
| **Glucose bubble** | "5-minute value only" / "Minute value with 5-min footnote" / "Minute reading as main value", takes effect immediately |

When chart dots **and** bubble are both off, the stored minute readings are deleted.
Both work without the upload.

### Section "Status"

Shown while the upload is on.

| Row | Meaning |
|---|---|
| Upload Glucose: Off | Only shown when Trio's own glucose upload is off: nothing is sent |
| Waiting to upload | Readings in the queue (normally 0–1) |
| Last upload | Time of the last successful upload |
| Orange text | Last error from Trio's Nightscout upload |

---

## 7. Effects on Nightscout and follower apps

Only relevant when **Upload minute readings** is on.

| App | Behaviour with minute readings | Rating |
|---|---|---|
| **Nightscout web page / app** | Shows every minute point, updates live; delta calculated from 5-minute blocks, so it stays correct | ✅ works |
| **Nightscout alarms** (high/low, stale) | Based on the newest value; unaffected | ✅ works |
| **LoopFollow (original)** | Draws the extra points. In theory its delta (last − second-to-last reading) shrinks and its fast-drop alarm (drop per reading) may react differently; in practice (user report, 12 Nov 2026) display and alarms worked well with minute data | ⚠️ check |
| **LoopFollow test branch** (DIAforMary/LoopFollow `libre-1min-display`) | Recognises the minute entries by `device: "Trio-LibreLoop-1min"`: big value = last 5-minute reading with its 5-minute delta and "min ago", below it the newest minute reading with its deviation and "1st … 4th minute". Without minute entries it behaves exactly like original LoopFollow | ✅ designed for it |
| **Trio reading from Nightscout** (Backfill Glucose, Nightscout as CGM) | Minute readings are left out (section 5.2) | ✅ safe |
| **Other follower apps** (xDrip+ follower, watch faces, Sugarmate, …) | Not checked; many assume 5-minute data | ⚠️ unknown |

**Rule:** only switch the upload on while nobody relies on LoopFollow's (or another
follower app's) alarms. Chart dots and bubble have no effect on followers.

---

## 8. Building: first build and after Trio updates

### 8.1 How updates flow

- **`main`** is synced from nightscout/Trio automatically before every scheduled Sunday
  build. You don't need to do anything for `main`.
- **`libre-1min-display` is not updated by itself.** It receives the newest Trio code at
  the moment you build it: the build workflow's first step merges nightscout/Trio `main`
  into the branch, then builds everything together.
- The app installed on the iPhone never changes by itself. A TestFlight build is a fixed
  version that runs until it expires after 90 days.

### 8.2 Building the test branch (first time or after updates)

1. Open **github.com/DIAforMary/Trio → Actions**.
2. Choose **"4. Build Trio"** on the left.
3. Click **Run workflow**, set **"Use workflow from"** to **Branch: `libre-1min-display`**,
   then **Run workflow**.
4. Wait for all jobs to be green (about 30–60 minutes). The build is uploaded to
   TestFlight automatically; Apple needs another 10–30 minutes to process it.
5. In TestFlight the build's notes ("What to Test") start with `libre-1min-display` and
   the commit, e.g. `libre-1min-display 0be80af`.

Optional, before building: **Actions → "zz Check 1-min export (compile + tests)" → Run
workflow → Branch `libre-1min-display`** compiles the app and runs the 21 tests without
uploading anything. Useful after larger Trio updates.

### 8.3 When to rebuild the test branch

- When a Trio update brings fixes or features you want in the test version.
- **Before switching back to the test version after you installed a newer original-Trio
  build.** If a Trio update changed the database, an older test build might not be able
  to read it. Rule: if `main` was updated, rebuild `libre-1min-display` first, then switch.
- Before the 90-day TestFlight expiry.

### 8.4 If the build stops at the sync step (conflict)

If nightscout/Trio changed one of the files listed in section 5.2, the automatic merge can
fail. The workflow then stops at the sync step, **before anything reaches TestFlight**, so
nothing breaks on the phone. Send the error message to Claude (or a developer) to update
the branch; `main` is unaffected and keeps working.

### 8.5 Things in the build log that look alarming but aren't

- Lines like *"Unable to connect to GitHub using the GH_PAT secret…"* or *"Match-Secrets
  repository … public"* appear because the log prints the script source of the
  validation step. They are only errors if the step **"Validate / Access"** is red.
- *"The job was not acquired by Runner of type hosted even after multiple attempts"* plus
  *"Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer
  queue times"* means GitHub had no free Mac. Nothing is wrong with your setup; start the
  workflow again later (mornings usually work best).

---

## 9. Installing and switching versions in TestFlight

1. In the TestFlight app open **Trio** and switch **Automatic Updates off**. Otherwise the
   next Sunday build of `main` replaces the test version.
2. Install the wanted build (TestFlight → Trio → build list / "Previous Builds").
3. A test build shows a warning at every launch that it was not built from `main`. That is
   expected and tells you which version is running.
4. Switching keeps settings, history, pump and sensor pairing (same app, same database).
   Looping pauses briefly, so don't switch right after a bolus or during a falling trend.
5. Original Trio simply ignores the test branch's files and settings
   (`MinuteGlucoseExport/*.json`, `MinuteGlucoseExport.*` keys).

---

## 10. Using the test branch for documentation

The test branch is meant to produce real-world observations that help the discussion
with the Trio maintainers (feature request #1728, Discord). Suggested procedure:

### 10.1 Before starting

- Note the build: TestFlight build number and the commit from "What to Test".
- Note the setup: iPhone model and iOS version, sensor (Libre 3 or 3+), pump, Nightscout
  version/host, follower apps in use (LoopFollow version, others).
- Decide what is on: upload, chart dots, bubble mode.

### 10.2 Test steps (one per day or session)

| # | Test | What to check / record |
|---|---|---|
| 1 | Display only (upload off), bubble "Minute value with 5-min footnote" | Dots appear every minute; bubble counts #1 … #5; (+x) and 5-min total plausible against the Libre app if available |
| 2 | Bubble "Main value" | Big number changes every minute; delta behaves like a 5-minute delta; compare with the bolus calculator's value |
| 3 | Bluetooth gap (walk away from the phone for 5 min) | Bubble falls back to 5-minute display; dots resume afterwards |
| 4 | Upload on, LoopFollow alarms not relied on | Nightscout shows a point every minute; "Waiting to upload" stays at 0–1 |
| 5 | Nightscout vs LoopFollow during a rise/fall | Screenshot both at the same moment: delta values, chart, alarms |
| 6 | Offline (flight mode 15 min), then online | Queue grows, then empties; Nightscout fills the gap |
| 7 | "Backfill Glucose" with upload on | Trio's chart/history keeps 5-minute spacing (no extra points in Trio's own data) |
| 8 | Switch back to original Trio and forward again | Settings, history and pairing kept |

### 10.3 What to capture

- **Screenshots** of the home screen (chart + bubble), the settings status section,
  Nightscout and LoopFollow, always with the time visible.
- **Timestamps** of anything unexpected (wrong value, missing dots, crash, error text).
- **Trio log:** *Settings → Share Logs* after an incident; entries of this feature
  start with `1-min export` or `1-min display`.
- **Battery:** iOS Settings → Battery, Trio's share per day, with and without upload.

### 10.4 Log template

| Date / time | Build | Settings (upload / dots / bubble) | Observation | Screenshot | Follow-up |
|---|---|---|---|---|---|
| 2026-11-12 09:30 | 68 / 0be80af | off / on / small line | Dots every minute, line +1…+4 OK | IMG_0001 | – |
| | | | | | |

### 10.5 Sharing results

- Post a short summary with screenshots in the Discord thread *"1-min Libre 3 export –
  technical details & discussion"* in **#feature-requests**, and link it in issue #1728.
- Say openly that the prototype was AI-assisted and is not offered as a pull request;
  offer the observations and the "separate, display-only store" idea as input for a
  proper implementation by the Trio developers.

---

## 11. Troubleshooting

| Symptom | Likely cause | What to do |
|---|---|---|
| "1-Minute Readings (Libre 3)" missing in Settings → Nightscout | Active CGM is not Libre 3 / 3+ | The feature needs LibreLoop |
| No chart dots | Switch off, or readings older than the chart window | Turn on "Show minute readings in chart", wait 2–3 minutes |
| Bubble shows only the 5-minute value | Mode "5-minute value only"; no minute reading younger than 3 min; 5-minute reading stale | Check mode; wait a minute; check Bluetooth |
| Status "Upload Glucose: Off" | Trio's Nightscout upload or glucose upload is off, or no Nightscout set up | Settings → Nightscout → Upload |
| Orange error text in Status | Trio's Nightscout upload failed (no internet, wrong API secret) | Check with Settings → Nightscout → Connect; retries automatically |
| "Waiting to upload" keeps growing | No internet or Nightscout down | Uploads resume automatically (backoff up to 15 min) |
| LoopFollow deltas tiny / no fast-drop alarm | Expected with upload on (section 7) | Switch the upload off |
| Build: "job was not acquired by Runner" | GitHub has no free Mac | Retry later |
| Build stops at sync step | Conflict with a Trio update (section 8.4) | Send the error to Claude/a developer |
| Test build won't start after a newer `main` build | Trio update changed the database | Rebuild `libre-1min-display`, then install it |

---

## 12. Limits and differences to the maintainers' proposal

The Trio maintainers (Dan, issue #1728) are open to *"1-min display-only glucose readings
in Trio"*, done properly across the app, with LoopFollow involved. This branch is a
shortcut that keeps all critical paths untouched. Differences:

1. **No driver capability signal.** It listens to LibreLoop directly instead of the driver
   reporting "I deliver every minute", so it works only for Libre 3 / 3+.
2. **Separate store** instead of Trio's database (on purpose, for switching safety).
3. **Own small uploader** instead of Trio's Nightscout pipeline; it does not follow Trio's
   "upload glucose" setting.
4. **No coordination with LoopFollow**; its deltas and fast-drop alarm are wrong with
   minute data.
5. **HealthKit, Tidepool, Watch, Live Activity, Garmin** stay at 5 minutes (implicit
   decision "no minute data").
6. **Bubble arrow** stays the 5-minute arrow; the minute store does not keep the trend.
7. **BLE backfill** readings (after a Bluetooth gap) are not exported or shown as minute
   readings; only live readings are.
8. **Not reviewed by a Trio developer** and AI-generated, so not suitable as a pull request.

---

## 13. Technical reference

### 13.1 Components

| Type | File | Role |
|---|---|---|
| `MinuteGlucoseExporter` | `MinuteGlucoseExporter.swift` | LibreLoop observer, upload queue handling (upload via `NightscoutManager`), settings |
| `MinuteGlucoseExport`, `MinuteExportQueue` | `MinuteGlucoseExport.swift` | Marker, minute reading as `BloodGlucose`, queue logic, backoff |
| `MinuteGlucoseStore`, `MinuteReadingBuffer`, `MinuteBubbleInfo`, `MinuteBubbleMode` | `MinuteGlucoseStore.swift` | Separate display store, bubble logic and modes |
| `MinuteGlucoseChartView` | `MinuteGlucoseChartView.swift` | Chart layer |
| `MinuteExportView` | `MinuteExportView.swift` | Settings screen |

### 13.2 Stored data

| What | Where |
|---|---|
| Upload switch | UserDefaults `MinuteGlucoseExport.enabled` |
| Chart dots switch | UserDefaults `MinuteGlucoseExport.showInChart` |
| Bubble mode | UserDefaults `MinuteGlucoseExport.bubbleMode` (`off`, `minuteWithFootnote`, `mainValue`) |
| Upload queue | `Application Support/MinuteGlucoseExport/queue.json` |
| Display readings | `Application Support/MinuteGlucoseExport/chart-readings.json` |
The branch stores no credentials and does no networking of its own; uploads go through
Trio's `NightscoutManager`.

### 13.3 Constants

| Constant | Value |
|---|---|
| Upload queue size | 1,440 readings (24 h) |
| Upload batch size | 100 |
| Duplicate memory | 300 identifiers |
| Backoff after failures | 1, 2, 4, 8, 15 min (cap) |
| Display store | 24 h, max. 1,600 readings |
| Bubble: max. age of minute reading | 3 min |
| Bubble: 5-minute delta reference window | 5 min ± 90 s |

### 13.4 Tests

`TrioTests/MinuteGlucoseExportTests.swift`, run by the workflow
"zz Check 1-min export (compile + tests)":

- `MinuteGlucoseExportTests`: minute reading as `BloodGlucose` (fields, marker, Trio's
  millisecond rounding and direction mapping), upload encoding with Trio's encoder, Trio's own
  entries without `device`, `device` decoded from Nightscout for the filter, queue (dedup,
  order, cap, upload, persistence), backoff.
- `MinuteReadingBufferTests`: display store dedup, order, retention, cap, persistence.
- `MinuteBubbleInfoTests`: newest reading, "+n min", 5-minute delta, fallbacks.

---

## 14. Change history

| Date | Commit | Change |
|---|---|---|
| 11 Nov 2026 | `2f82dba`, `4d3442a`, `ca0bf29` | First version (in the former `libre-1min-export` branch): upload, settings, tests, "main Nightscout" option, backfill protection |
| 11 Nov 2026 | `6a7c95d` | Chart dots with separate store |
| 11 Nov 2026 | `8cb44e5` | Glucose bubble modes |
| 11 Nov 2026 | `3283e36` | First fork notes |
| 11 Nov 2026 | `b13b951` | Single test branch, "second server" removed, main Nightscout only |
| 11 Nov 2026 | `0be80af` | Detailed documentation |
| 12 Nov 2026 | `ee1f700` | Bubble "Small line": smaller 5-minute value, two larger minute lines |
| 12 Nov 2026 | `4b35360` | Bubble mode "Minute value with 5-min footnote" replaces "Small line" |
| 20 Dec 2026 | – | Review: upload through Trio's own `NightscoutManager`/`NightscoutAPI` and `BloodGlucose` model (own requests, URL handling, connection test and keychain access removed); minute readings filtered out when Trio reads from Nightscout; settings only with Libre 3 / 3+; second-server leftovers removed; new strings reduced from about 37 to 12 and added to `Localizable.xcstrings`; logging per CONTRIBUTING.md |
| 1 Dec 2026 | `5a02c8f` | Renamed to "insulin suspend". Automatic suspend without fixed time: ends at ≥ 70 mg/dL or after 30 min without readings; re-arm above the limit instead of the 30-min cooldown; red home-screen panel; Nightscout start/end notes for LoopFollow's red bar (with retry) (TestFlight 1.0.2 (72)) |
| 2 Dec 2026 | – | Automatic suspend starts after two readings **≤** the limit and ends at the first reading **≥** the same limit (default 80 mg/dL instead of 70); insulin suspend settings moved from Adjustments → Overrides to **Settings → Algorithm → Insulin Suspend**. IOB condition now optional, default 0 U (= two readings ≤ the limit are enough; existing settings moved to 0 U once, can be set again in the GUI). Red home panel also for a manual suspend ("Manual insulin suspend" with end time and countdown); the reading that ends an automatic suspend now re-arms it (before, a second reading ≥ the limit was needed); "Insulin suspend changed" note now includes the minutes |
| 4 Dec 2026 | – | Manual bolus: a manual bolus ends a running automatic suspend and pauses the automatic suspend for a set time (default 60 min, 0–180, off possible); no automatic start while the pump delivers a bolus; pause taken back if the bolus fails; Nightscout notes; 5 new tests |
| 4 Dec 2026 | – | Manual suspend notes (started/changed/ended) are retried like the automatic ones (max. 6 h, in order), so LoopFollow's red "Manual insulin suspend" bar also appears after a short loss of internet |
| 4 Dec 2026 | – | Revised: bolus hook moved before the "pump suspended" check (bolus during an automatic suspend now goes through); 60-min pause after a bolus and its note removed; readings up to 5.5 min apart count as in a row; stays armed after 30 min without readings and after a timed suspend on top; last reading kept across restarts; "Last low reading" diagnostics in the settings; 37 suspend tests |
| 6 Dec 2026 | – | Basal rate change / temp basal / bolus during an automatic suspend: if glucose is still ≤ the limit, insulin is suspended again **at once** (until ≥ the limit). Before, a pump that delivered again counted as "resumed outside" and locked the automatic suspend until glucose was ≥ the limit. Pump state now checked with every minute reading; Trio decides with the readings it already has right after the suspend ended or the bolus was delivered; 11 new tests |
| 8 Dec 2026 | – | Basal rates from LoopFollow (`set_basal_schedule`): off by default, fingerprint check, editor rules + Max Basal, pump first, notification; 17 tests |
| 8 Dec 2026 | – | Algorithm settings from LoopFollow (`set_algorithm_settings`): 39 settings, Trio's ranges/steps, off by default, fingerprint via Nightscout profile, DIA to pump first, notification; tests |
| 9 Dec 2026 | – | Insulin sensitivities, carb ratios and glucose targets from LoopFollow (`set_therapy_schedule`): editor rules, fingerprint via Nightscout profile, shared "basic therapy" switch; tests |
| 30 Nov 2026 | `19461c9` | Automatic insulin pause (15.5), remote on/off command, `AutoInsulinPauseTests` |
| 30 Nov 2026 | `4514b34` | Fix: project file entry for `TrioRemoteControl+InsulinPause.swift` quoted (Xcode could not open the project) |
| 30 Nov 2026 | `36e489f`, `c8786f5` | Insulin pause (section 15), remote commands for LoopFollow, 2-min grace period for stale pump status, `InsulinPauseTests` |
| 12 Nov 2026 | `da16ef5` | Minute entries marked with `device: "Trio-LibreLoop-1min"` (for the LoopFollow test branch); TestFlight build 69 |

All commits are authored by Claude (AI) on behalf of DIAforMary.

---

## 15. Insulin suspend

(Called "insulin pause" until 1 Dec 2026. Internal names in the code and the remote
command names `insulin_pause` / `cancel_insulin_pause` / `set_auto_insulin_pause` stay
unchanged for compatibility; everything the user sees says "insulin suspend".)

**Why:** overrides can lower insulin only to 40 %. The override percentage scales basal
and divides ISF and carb ratio, so 0 % would mean "ISF ÷ 0" and would also switch off the
algorithm's own low-glucose safety checks. The insulin suspend therefore does not touch the
algorithm at all: it **suspends the pump**, the same as "Suspend delivery" in the pump
settings, and resumes it automatically.

### 15.1 Use (manual, timed)

| Where | How |
|---|---|
| Trio | **Settings → Algorithm → "Insulin Suspend"** (last row). Choose 15/30/45/60/90/120 min → "Insulin suspend" → confirm. While running: countdown, end time, "Resume insulin now" |
| LoopFollow (test branch) | **Remote → Insulin Suspend** → duration → "Insulin Suspend", or "Resume Insulin Now". Trio confirms with a notification |

Starting a timed suspend while one is running only moves the end time (no new pump
command). If an automatic suspend is running, it becomes a timed one.

### 15.2 What happens

1. Trio sends the pump manager's own suspend command. The pump delivers **nothing**:
   no basal, no SMB, no bolus (the pump rejects boluses while suspended).
2. Trio already skips enacting doses while the pump is suspended; the suspend is in pump
   history, so IOB counts the missing basal correctly.
3. Trio writes a Nightscout note ("Insulin suspend started … until 21:40"); followers see
   the suspend in the basal line.
4. **Automatic resume** when the time is up. Checked on every CGM reading (also in the
   background), every 15 s while Trio is open and when Trio becomes active. The suspend
   survives an app restart.
5. A notification "Insulin suspend ended" is scheduled for the end time as a backup, and
   "Insulin delivery resumed" is shown after a successful automatic resume.

### 15.3 Safeguards

| Case | Behaviour |
|---|---|
| Duration (manual) | 5–120 min only (UI offers 15–120); never more than 2 h from now |
| Pump already suspended by something else | Start refused ("The pump is already suspended") |
| Automatic resume fails (pump out of range, Bluetooth off, pod error) | Retried on every check; time-sensitive notification **"Insulin is still suspended!"** at once and every 5 min until the pump delivers again |
| Pump resumed elsewhere (pump settings) | Suspend cleared (after a 2-min grace period for a stale status right after the suspend) |
| No pump connected | Start refused; at the end the failure notification is shown |
| Original Trio receives the remote command | Unknown command type → rejected, nothing happens |

**Limits:** the resume needs the pump in Bluetooth range and Trio running. If iOS does not
wake Trio (no CGM readings, phone off), the pump stays suspended until Trio runs again;
Omnipod beeps regularly while suspended, and the notifications remind you. Please agree
on the limits with your diabetes team: a pump user has no long-acting insulin, so a long
stop raises the risk of ketones.

### 15.4 Files

| File | Content |
|---|---|
| `Services/RemoteControl/InsulinPause.swift` | Rules (durations, end time, resume decisions incl. glucose and "no readings", re-arm, storage) |
| `Services/RemoteControl/InsulinPauseManager.swift` | Pump suspend/resume, checks, timer, notifications, Nightscout notes (with retry for the automatic-suspend notes) |
| `Services/RemoteControl/TrioRemoteControl+InsulinPause.swift` | Remote commands from LoopFollow |
| `Modules/Adjustments/View/InsulinPauseSection.swift` | Settings UI (`InsulinPauseSection`, shown by `InsulinSuspendSettingsView` in Settings → Algorithm) |
| `Modules/Home/View/AutoInsulinSuspendBanner.swift` | Red home-screen panel during every insulin suspend ("Automatic insulin suspend" / "Manual insulin suspend") |
| `TrioTests/InsulinPauseTests.swift` | `InsulinPauseTests` (14) and `AutoInsulinPauseTests` (14) |

Stored: UserDefaults `InsulinPause.state` (start, end or "until ≥ limit", source, last
reading, failed resume attempts), `InsulinPause.pendingNotes` (notes still to upload).
No database change.

### 15.5 Automatic insulin suspend

**Off by default.** Settings → Algorithm → Insulin Suspend → **"Automatic Insulin Suspend"**.

| Setting | Default | Range |
|---|---|---|
| Automatic insulin suspend | Off | On/Off (also from LoopFollow) |
| Minute reading at or below | 80 mg/dL | 60–100 mg/dL, steps of 5 |
| and IOB at least | 0 U = not required | 0–3 U, steps of 0.5 |
| Ends at | first reading ≥ the same limit (80 mg/dL) | follows the limit, **no fixed duration** |

**Start (all must be true):**

1. The newest **live** Libre 3 minute reading is **at or below the limit** (≤ 80), and so is the reading
   before it (two in a row, ≤ 150 s apart; the newest ≤ 150 s old). One noisy reading or a
   short compression low does not trigger it.
2. Only if an IOB minimum is set (> 0 U; default 0 U = not required): **IOB ≥ the minimum**,
   taken from the last loop result (`monitor/iob.json`); if that is older than 15 min or
   missing, nothing happens. Settings saved before 2 Dec 2026 (old default 1 U) are moved
   once to 0 U.
3. No insulin suspend is running and the pump is not suspended.
4. **Armed:** after an automatic suspend has ended or was cancelled, a new one starts only
   after a minute reading was **at or above the limit** (e.g. 80) again. This replaces the
   former 30-min cooldown. Since a suspend ends at a reading ≥ the limit, it is armed again
   right after a normal end; after a cancel while low it waits for a reading ≥ the limit.
   After a manual (timed) suspend the automatic one stays armed.
5. **No bolus being delivered:** no manual bolus on its way to the pump, and the pump reports
   no bolus in progress (any bolus, also an SMB), because suspending would cancel it.

Two readings count as "in a row" if they are at most **5.5 min** apart (Bluetooth often drops
a minute or two; until 4 Dec it was 2.5 min, which could keep it from starting with a weak
connection). The newest reading must be at most 2.5 min old. The last reading is stored, so
the first reading after a Trio restart can already be the second in a row.

**Armed again:** only after "Resume insulin" (insulin suspend menu, red panel or LoopFollow)
does it wait for a reading ≥ the limit (6 Dec 2026: a basal rate change, temp basal or resume in
the pump settings keeps it ready). After all
other ends (glucose recovered, 30 min without readings, manual bolus, replaced by a timed
suspend) the next two low readings start it again. Until 4 Dec "30 min without readings" and
"replaced by a timed suspend" also locked it, which could explain a missed start.

**Last low reading** in the settings shows the last decision, e.g. "12:01 · 78 mg/dL · not
started: waiting for a second low reading", to explain a missed start.

**Manual bolus (4 Dec 2026, revised).** Every manual bolus (Trio bolus screen, quick picks,
Apple Watch, Shortcuts, remote bolus from LoopFollow) goes through `APSManager.enactBolus`,
which calls `InsulinPauseManager.prepareForManualBolus` **before** Trio's own "pump
suspended" check (in build 75 the hook came after that check, so a bolus during an automatic
suspend was still refused):

- a **running automatic suspend is ended** (pump resumed, end note "…ended: manual bolus
  4.50 U – insulin delivery resumed", LoopFollow's red bar goes);
- no automatic suspend starts until the bolus has been handed to the pump
  (`manualBolusFinished`, + 20 s) and while the pump reports the bolus in progress;
- **no pause afterwards**: if glucose is still at or below the limit, the next two readings
  start a new automatic suspend (build 75's 60-min pause and its Nightscout note are removed);
- a running **manual (timed) suspend is not touched**: the bolus fails as before ("pump
  suspended"), resume first.

**End (whichever comes first):**

| End | What happens |
|---|---|
| The first minute reading **≥ the limit (80 mg/dL)** | Trio resumes the pump, notification "Insulin delivery resumed (glucose 81 mg/dL)" |
| **No glucose reading for 30 min** (sensor/Bluetooth lost) | Notification after 10 min ("No glucose readings – insulin suspended"), at 30 min Trio resumes insulin. Both notifications are scheduled in advance and moved with every reading, so they come even if iOS does not wake Trio |
| "Resume insulin" in Trio (red panel or Settings → Algorithm → Insulin Suspend) or "Resume Insulin Now" in LoopFollow | Resumed at once |
| Pump resumed in the pump settings | Suspend cleared |
| A timed suspend is started on top | Becomes a timed suspend |
| A **manual bolus** | Trio resumes the pump before the bolus; afterwards the normal start rules apply |

**Display:**

- **Trio home screen:** a **red panel "Automatic insulin suspend"** in the place of the
  override / temp target panel, with "until ≥ 80 mg/dL · since 14:05 · now 64" and a ✕ to
  resume insulin (with confirmation). The override panel comes back when it ends.
  A **manual** (timed) suspend, started in Trio or from LoopFollow, shows the same red
  panel as **"Manual insulin suspend"** with "since 14:05 · until 14:35 · 12:40" (countdown).
- **Nightscout:** note `Automatic insulin suspend started: 76 mg/dL, IOB 1.4 U – until
  glucose ≥ 80 mg/dL` and at the end `Automatic insulin suspend ended: glucose 81 mg/dL –
  insulin delivery resumed`. These fixed prefixes are what the LoopFollow test branch reads.
  If an upload fails, the note is retried on the next CGM readings (max. 6 h).
- **LoopFollow (test branch):** red bar "Automatic insulin suspend · since 14:05" on the main
  screen and a red band in the chart for as long as it runs. A manual suspend shows a red bar
  "Manual insulin suspend · since 14:05 · until 14:35" (from Trio's notes `Insulin suspend
  started (…): 30 min, until …` / `Insulin suspend changed (…): 45 min, until …`, or from the
  pump's `PumpSuspend` note).
- Notification at the start: **"Automatic insulin suspend – 76 mg/dL, IOB 1.4 U. No insulin
  until glucose is back at ≥ 80 mg/dL. Treat the low as usual."**

**Switching:**

| What | Trio | LoopFollow (test branch) |
|---|---|---|
| End a running automatic suspend | ✕ on the red panel, or "Resume insulin now" | Remote → Insulin Suspend → "Resume Insulin Now" |
| Switch the automatic suspend off | Toggle off | Remote → Insulin Suspend → "Turn Automatic Suspend Off" (Trio confirms "Automatic insulin suspend OFF") |
| Switch it on again | Toggle on | "Turn Automatic Suspend On" |

Switching off does not end a suspend that is already running; use "Resume" for that.

**Limits:** needs Libre 3 / 3+ through LibreLoop (minute readings). A suspend only stops
further insulin; insulin on board keeps working, so lows must still be treated with carbs.
Trio's algorithm already sets 0 U/h when it predicts a low; the automatic suspend adds a
guaranteed full stop (no bolus either) based on the minute value. Agree on the limits with
the diabetes team.

Stored: UserDefaults `AutoInsulinPause.settings`, `AutoInsulinPause.armed`. Remote command:
`set_auto_insulin_pause` with `enabled` (true/false).


## Basal rates from LoopFollow (8 Dec 2026)

LoopFollow (test branch) can replace Trio's basal rates (Settings → Therapy → Basal Rates)
with the remote command `set_basal_schedule` (Remote → Basal Rates in LoopFollow).

| Check | Rule |
|---|---|
| Switch | "Allow basal rate changes from LoopFollow" in Settings → Services → Remote Control, **off by default** (UserDefaults `TrioRemoteControl.allowRemoteBasalSchedule`) |
| Security | Same as every remote command: shared secret, AES-GCM, max. 10 min old |
| Up to date | LoopFollow sends a fingerprint (SHA-256 of `minutes:milliunits;…`, 16 hex) of the rates it started from. Trio refuses if its stored rates differ, so an old command never overwrites newer rates |
| Rules | Like Trio's basal editor: 1–48 entries, first at 00:00, half-hour steps, in order, > 0 U/h (oref refuses 0), a rate the pump supports, **never above Max Basal** |
| Apply | Sent to the pump first (`syncBasalRateSchedule`); saved, Nightscout profile and Tidepool updated only if the pump accepted it |
| Feedback | Notification on the Trio phone "Basal rates changed from LoopFollow"; confirmation to LoopFollow ("Basal rates saved: 4 rates, 22.20 U/day") or the reason for refusing |

Payload: `basal_schedule: [{"minutes": 0, "milliunits": 850}, …]` (0.85 U/h = 850, no decimal
rounding on the way), `basal_fingerprint`.

Code: `Services/RemoteControl/TrioRemoteControl+BasalSchedule.swift` (rules, handler, switch);
small additions in `CommandPayload.swift`, `TrioRemoteControl.swift` (dispatch) and
`RemoteControlConfig.swift` (one line for the switch). Tests: `RemoteBasalScheduleTests`
(in `TrioTests/InsulinPauseTests.swift`, shared fingerprint test vectors with LoopFollow).


## Algorithm settings from LoopFollow (8 Dec 2026)

LoopFollow (Remote → Therapy Settings → Autosens / SMB / Dynamic Settings / Target Behavior /
Additionals) can change the settings of Settings → Algorithm with `set_algorithm_settings`.

| Check | Rule |
|---|---|
| Switch | "Allow algorithm setting changes from LoopFollow" (Settings → Services → Remote Control), **off by default** |
| Settings | Only the 39 listed in `RemoteAlgorithmSettings.all` (38 `Preferences` + DIA); anything else is refused (e.g. Max IOB, Max Bolus) |
| Values | Within the ranges and steps of Trio's own screens (`PickerSettingsProvider`); one invalid value refuses the whole command |
| Up to date | Trio uploads all current values and a fingerprint with its Nightscout profile (`trioAlgorithmSettings`, `trioAlgorithmFingerprint`; re-uploaded on the heartbeat when a value changed in Trio). LoopFollow sends that fingerprint back; Trio refuses if its settings changed since |
| DIA | Like the Additionals screen: delivery limits synced with the pump, then saved with the pump settings; if the pump refuses, nothing is changed |
| Feedback | Notification on the Trio phone "Algorithm settings changed from LoopFollow"; confirmation to LoopFollow |

Payload: `algorithm_settings: {"autosensMax": "1.3", "enableUAM": "true"}` (only changed values,
canonical text), `algorithm_fingerprint`.

Code: `Services/RemoteControl/TrioRemoteControl+AlgorithmSettings.swift`; small additions in
`CommandPayload.swift`, `TrioRemoteControl.swift`, `NightscoutStatus.swift` (two optional fields),
`NightscoutManager.uploadProfiles` (fills them), `InsulinPauseManager.heartbeat` (re-upload on change).
Tests: `RemoteAlgorithmSettingsTests`.


## Insulin sensitivities, carb ratios and glucose targets from LoopFollow (9 Dec 2026)

LoopFollow (Remote → Therapy Settings → Basic Therapy) can also replace Trio's Insulin
Sensitivities, Carb Ratios and Glucose Targets (Settings → Therapy; Units and Limits stay local)
with `set_therapy_schedule` (`therapy_schedule_kind`: `isf`, `carbRatio`, `target`).

| Check | Rule |
|---|---|
| Switch | Same as the basal rates, now called "Allow basic therapy changes from LoopFollow" (off by default) |
| Rules | Like Trio's editors: 1–48 entries, first at 00:00, half-hour steps; ISF 9–540 mg/dL/U (step 1), carb ratio 1.0–50.0 g/U (step 0.1), target 72–180 mg/dL (step 1, one target: low = high) |
| Up to date | Trio uploads the three schedules (always mg/dL) and per-schedule fingerprints with its Nightscout profile (`trioTherapySchedules`, `trioTherapyFingerprints`); LoopFollow sends the fingerprint back; Trio refuses if the schedule changed since |
| Apply | Saved like the editors (mg/dL), observers notified, Nightscout profile and Tidepool updated; notification on the Trio phone |

Code: `Services/RemoteControl/TrioRemoteControl+TherapySchedules.swift`; small additions in
`CommandPayload.swift`, `TrioRemoteControl.swift`, `NightscoutStatus.swift`, `NightscoutManager.uploadProfiles`.
Tests: `RemoteTherapyScheduleTests`.

## Omnipod pod change: "Pump site change" instead of a manual insulin suspend (11 Dec 2026)

Deactivating a pod suspends it. That suspend reached Nightscout as a `PumpSuspend` note without a resume, so LoopFollow showed a red "Manual insulin suspend" for the whole pod change.

- `PumpSiteChange` (`Trio/Sources/Services/RemoteControl/PumpSiteChange.swift`) reads the Omnipod pump manager on every pump status update and when a new pod is paired (`DeviceDataManager`):
  - no pod in use (no pod state, or `basalDeliveryState == .active(.distantPast)`: deactivated, faulted or not set up) → note `Pump site change started`, yellow "Pump site change · since …" panel on the home screen;
  - pod in use again → note `Pump site change ended: new pod active`; switched to another pump → `Pump site change ended: other pump in use`.
- The start time is stored, so a restart during the change keeps it.
- During the change:
  - a running insulin suspend ends (end kind `pumpSiteChange`, note `… ended: pump site change`);
  - the automatic insulin suspend does not start (skip reason "pump site change");
  - a manual suspend is refused ("No pod in use (pump site change).");
  - the suspend check does nothing (there is no pod to resume).
- Notes go through the same retried note queue as the suspend notes.
- Tests: `PumpSiteChangeTests`, `PumpSiteChangeEdgeTests`.

## Meal name with the carb entry (11 Dec 2026)

Trio already uploads a carb entry's note to Nightscout (`notes` and `foodType`).

- The note field in the meal screen is now "Meal name / note…", up to 50 characters (upstream 25).
- If nothing is typed, the picked meal presets become the name, in the order they were picked, with counts (e.g. `2× Pizza, Apple`).
- A remote meal from LoopFollow may carry `meal_name`; Trio stores `📡 <name>` (only `📡` without a name, as upstream).
- `MealName` is in `PumpSiteChange.swift`.
- Tests: `MealNameTests`, `PumpSiteChangeEdgeTests`.

### Meal presets fill the meal name field (11 Dec 2026, evening)

Build 80 used the presets only when saving, but the preset sheet clears its list when it closes, so no name arrived. Now "Add to Treatments" in Meal Presets writes the presets into the meal name field (`MealName.fieldAfterAddingPresets`), where they can still be edited:
- empty field → "2× Pizza, Apple";
- typed name → "Dinner, Pizza";
- the same presets again → not repeated;
- max. 50 characters.

Tests: `MealPresetFieldTests`.

## Automatic insulin suspend: limit from LoopFollow and limit by time of day (12 Dec 2026)

- Settings → Algorithm → Insulin Suspend → "Limit by time of day": rows in half-hour steps, each 60–140 mg/dL (until 12 Dec morning 60–100), like basal rates (`AutoInsulinPause.Settings.thresholdSchedule`).
  - Each reading is judged with the limit of its time (`Settings.at(date)`).
  - A running suspend keeps the limit it started with (`resumeAtMgdl`).
  - "Use one limit all day" removes the schedule.
- `set_auto_insulin_pause` now also takes:
  - `auto_threshold` (fixed limit, mg/dL);
  - `auto_threshold_schedule` (`[{minutes, mgdl}]`; `[]` removes it).
- `enabled` is optional now (older LoopFollow builds still work).
- Anything outside Trio's rules is refused, never clamped.
- Nightscout notes for limit changes: "Automatic insulin suspend limit 80 → 72 mg/dL (LoopFollow)" and "… limit by time of day: 00:00 75 · 06:00 85 mg/dL (…)".
- The profile upload carries `trioAutoInsulinSuspend` ({enabled, thresholdMgdl}) and `trioAutoInsulinSuspendSchedule`. A change uploads the profile again (`RemoteAlgorithmSettings.uploadKey`).
- Tests: `AutoSuspendRemoteLimitTests`, `AutoSuspendScheduleTests`.

### Fix: limit by time of day could not be saved (12 Dec 2026)

The editor was a second NavigationLink inside the router-based settings navigation, so the screen (and its rows) could be reset before "Save". It is now a sheet with its own NavigationStack and Cancel/Save buttons. The edit logic is in `AutoInsulinPause.ScheduleEditor` (pure, tested: `AutoSuspendScheduleEditorTests`).

## "Basal rate change" note (13 Dec 2026)

When basal rates are saved in Trio (Settings → Therapy → Basal Rates) or from LoopFollow, Trio uploads a note such as "Basal rate change (Trio): 00:00 0.80 · 06:00 1.00 U/h · 22.80 U/day" (`RemoteBasalSchedule.changeNote`, max. 6 rows).

Background: the pod suspends for a few seconds to take the new rates. Trio uploads the "PumpSuspend" note at once but the "PumpResume" note only after the pod confirmed it. In between, LoopFollow showed a red "Manual insulin suspend" bar. With this note, LoopFollow treats the pump notes around it as a basal change.

Tests: `BasalChangeNoteTests`.

## Update to Trio 1.1.0 (20 Dec 2026)

nightscout/Trio `main` 1.1.0 (1010 commits) merged into the test branch via fork PR. Conflicts were resolved by keeping both sides:

| File | Trio 1.1.0 | Fork, kept |
|---|---|---|
| `CommandPayload.swift` | meal edit/delete, profile commands, `command_id`/`meal_id`, `unknown` command type | fork commands and payload fields; they are in `CommandType.supported`, so they are advertised in `remoteCommands` |
| `TrioRemoteControl.swift` | dispatch of the new commands, replay guard | dispatch of the fork commands |
| `TrioRemoteControl+Meal.swift` | non-optional fat/protein | `📡 <meal name>` note |
| `TreatmentsStateModel.swift` | meal-time reminder in the note | meal name (typed or presets) inside that note |
| `NightscoutStatus.swift` / `NightscoutManager.swift` | `remoteCommands`, profile edit limits, scheduled switches; `markProfilesUploaded` | fork profile fields and `didUpload` |
| `BasalProfileEditorStateModel.swift` | saving through `TherapyProfileManager.saveLiveSettings` | "Basal rate change" note after a live save |
| `APSManager.swift` | new bolus logging and `completion` | `manualBolusFinished()` on every end of a manual bolus |
| `DeviceDataManager.swift` | `pumpStatusStorage`, new logging | pump site change hooks |
| `build_trio.yml` | new single-runner workflow, **no schedule any more** | `UPSTREAM_BRANCH: main` (test branch syncs from upstream main); the scheduled `fork_tests` job is dropped (Trio no longer builds on a schedule) |
| `project.pbxproj` | folder-synced groups (`Trio`, `TrioTests`) | taken from 1.1.0; the fork's files are picked up automatically, no entries needed |

Adaptations to 1.1.0:
- Remote basal rates and ISF / carb ratio / target changes from LoopFollow are written through `TherapyProfileManager.saveLiveSettings` (`TrioRemoteControl.saveLiveTherapySettings`), like Trio's own editors. The active therapy profile keeps the same values, so a profile switch does not undo them.
- Log categories `.apsManager` → `.loop` and `.remoteControl` → `.remote`.
- `check_1min_export.yml` runs on Xcode 27 (`xcode-27` runner), like 1.1.0.

## Rebase workflow and branch structure: one commit per feature (since 20 Dec 2026)

**Working instruction for all changes on `libre-1min-display` (Trio and LoopFollow).**

### Structure

```
original main (nightscout/Trio or loopandlearn/LoopFollow, unchanged)
 └─ Fork CI: check workflow and build settings for the test branch   (.github only)
 └─ Fork docs: docs/FORK-libre-1min.md                               (docs only)
 └─ Feature: <feature 1>                                             (code + tests)
 └─ Feature: <feature 2>
 └─ …                                                                (oldest feature first)
```

- **Exactly one commit per feature**, title `Feature: <name>`. It contains the feature's code and
  its tests. Its message has a short summary and a "Squashed from" list of the development commits.
- Workflow changes go **only** into "Fork CI", documentation **only** into "Fork docs".
- **No merge commits, no separate fix or adaptation commits** on the test branch.
- `main` is never changed (it stays identical to the original). Old states are kept as branches
  `backup/libre-1min-display-<date>`.

### Working steps

1. **Develop:** branch `feature/<name>` or `fix/<name>` from `libre-1min-display`. Any number of
   commits while trying things out.
2. **PR** into `libre-1min-display`; the check workflow must pass (compile + all fork tests).
3. **Integrate** (instead of a normal merge):
   - **new feature:** all its commits are squashed into one new commit `Feature: <name>` at the end;
   - **change to an existing feature** (fix, extension, limit, text): squashed **into that
     feature's commit** (fixup + autosquash);
   - parts in `.github/` go into "Fork CI", parts in `docs/` into "Fork docs".
   The rewritten branch is pushed as `rebase/libre-1min-display`. The check workflow runs there.
   The code must be identical to the tested PR state.
4. **Switch:** backup branch of the old state, then the test branch is moved to the rewritten
   state (forced update of **this branch only**). The PR is closed with a link to the feature
   commit.
5. **Build** "4. Build …" on `libre-1min-display` → TestFlight.

### New original release

1. "Sync fork" on `main`.
2. Rebase the CI, docs and feature commits onto the new original `main`, commit by commit.
   Changes needed for the new version (renamed APIs, new parameters, new runner) go **into the
   feature commit they belong to** (no separate adaptation commit).
3. Steps 3–5 above: check, backup, switch, build.

A build of the test branch never merges the original `main` in. Its summary shows how many
original commits are waiting for a rebase.

### Features on the test branch

| # | Feature commit | What |
|---|---|---|
| 1 | Feature: Libre 3 minute readings (Nightscout upload, chart dots, glucose bubble) | Minute readings uploaded with marker, chart dots, bubble modes (Nightscout > 1-Minute Readings) |
| 2 | Feature: Insulin suspend, manual and automatic | 15–120 min suspend, automatic suspend ≤ limit until ≥ limit, red panel, remote commands |
| 3 | Feature: Therapy settings from LoopFollow | Basal rates, ISF, carb ratios, targets, algorithm settings via remote commands (off by default) |
| 4 | Feature: Omnipod pump site change | Yellow panel and notes instead of a manual suspend during a pod change |
| 5 | Feature: Meal name with carb entries | Meal name / note field, presets fill it, meal_name from LoopFollow |
| 6 | Feature: Automatic insulin suspend limit by time of day and from LoopFollow | 60–140 mg/dL, schedule editor, remote limit |
| 7 | Feature: 'Basal rate change' note | Note when basal rates are saved, for LoopFollow |

Keep this list current: a new feature adds a row, a removed feature removes its row.
