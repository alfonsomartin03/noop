# NOOP

NOOP is a local macOS companion for WHOOP straps. It collects data over Bluetooth, imports WHOOP exports, and computes its own sleep, recovery, and cardiovascular strain estimates on your Mac. No account, cloud service, or subscription is required by NOOP.

The app is named **NOOP**. `Strand` remains the internal app target, Xcode scheme, and Swift package prefix.

## What is in the app

- **Today** — week strip, status and sync, Recovery, Sleep and Strain cards for the picked day, heart-rate day card with activation timeline and coverage, then tonight's bed/wake plan with the next alarm beside optional check-ins.
- **Recovery** — the day's score, HRV, nightly maximum HRV, resting HR, respiratory rate, SpO₂ and skin temperature with baselines and source, each vital placed against your personal range as of that day (click for its history), a link to that night's sleep; Trends for vitals history.
- **Sleep** — the night's duration, stages, timeline, efficiency, consistency and performance against its target (Night); Tonight, dated by the clock (target, estimated seven-night debt, bed/wake recommendation, next alarm, recent session corrections); Trends.
- **Strain** — the day's load with its coverage, zone time (custom display zones or the calibrated bands, with a link to zone settings), active time, energy, steps, walking/running, workouts; Trends; Workouts (every session, labels, effort, strength sets).
- **Scores**, **Health** and **Highlights** (the pill's second group) — recovery and strain over time with NOOP vs WHOOP agreement; Fitness Scale (no number until validated), VO₂max estimate, health monitor, activation timeline (not a stress score); records and streaks.
- **Alarms** (from Today or Sleep ▸ Tonight) — strap alarms with an optional experimental smart-wake window and per-occurrence history. Editing a repeating alarm can change just its next ring; the schedule carries on after it.
- **Settings** (gear, ⌘,) — Strap (connection, Bluetooth, battery alerts); Profile (with heart-rate zones); Sync & data (iPhone sync, WHOOP ZIP/folder import, backup/restore, recalculation, research capture); Check-ins; Advanced (recovery diagnostics, data explorer, live strap); About.
- **Bluetooth collection** — WHOOP 4.0/5.0 protocol paths, live readings, battery status, and historical downloads. Support varies by hardware, firmware, and verified protocol capability; see the [protocol evidence](docs/reverse-engineering/README.md).
- **Menu-bar companion** and first-run pairing/onboarding.

Primary navigation is a floating pill with Today, Recovery, Sleep and Strain (⌘1–⌘4), then Scores, Health and Highlights (⌘5–⌘7); Settings sits behind the gear (⌘,) and links return with Back (⌘[). See [architecture](docs/ARCHITECTURE.md).

For a plain-language overview of completed work, hardware evidence, and open research, see [project progress](docs/PROJECT_PROGRESS.md).

GitHub releases include a Mac disk image. The iPhone companion, first released with 3.0.0, is installed from source with Xcode ([steps](docs/BUILD.md#iphone-companion)). It holds the strap link, calculates recovery, sleep and strain itself as data arrives, keeps the last 10 days, runs the alarms and hands all raw data to a paired Mac over the local network. Its tabs are Today, Recovery, Sleep, Strain and Trends.

## Build and run

Requires macOS 13+, Xcode with Swift 5.9 or newer, and XcodeGen. Swift package dependencies need to be resolved for the initial build.

```sh
git clone https://github.com/alfonsomartin03/noop.git
cd noop
xcodegen generate
open Strand.xcodeproj
```

Select the **Strand** scheme and run on **My Mac**; the product is `NOOP.app`. For a stable development signature, copy `Local.xcconfig.example` to `Local.xcconfig` and enter your development team. Allow Bluetooth access when pairing your strap.

See [build and test instructions](docs/BUILD.md) for command-line checks and signing details.

## Data and measurement

Data is stored in SQLite at `OpenWhoop/whoop.sqlite` beneath the app's Application Support directory (inside its container for sandboxed builds). Settings → Sync & data exports/restores database backups; restoring replaces local database contents and requires relaunch. Preferences stored in UserDefaults are separate from that database.

NOOP estimates and imported WHOOP scores have separate provenance. Imported scores are not validation of NOOP's algorithms. Missing observations must remain distinguishable from zero; sleep stages and derived scores are estimates, not clinical measurements. See [architecture](docs/ARCHITECTURE.md#analytics-rules), [measurement validity](docs/MEASUREMENT_VALIDITY.md), and [privacy](docs/PRIVACY_SECURITY.md).

## Repository

| Workstream | Code | GitHub |
| --- | --- | --- |
| Backend algorithms and data | [Backend](Backend) contains decoding, storage, import parsing and scoring | [Backend issues](https://github.com/alfonsomartin03/noop/issues?q=is%3Aissue+is%3Aopen+label%3Aarea%3Abackend) |
| Apps and device communication | [Apps](Apps) contains macOS, iPhone, shared UI, Bluetooth collection and local sync | [App and device issues](https://github.com/alfonsomartin03/noop/issues?q=is%3Aissue+is%3Aopen+label%3Aarea%3Aapp-device) |

Both workstreams use the same repository. Shared models and storage live in Backend, and Apps depends on those packages. Both apps score with the same Backend code; the Mac keeps the full raw archive. `Tools/` contains diagnostics and replay tools, and `project.yml` defines both Xcode app targets.

Start with [contributing](docs/CONTRIBUTING.md), [architecture](docs/ARCHITECTURE.md), and the [documentation index](docs/README.md).

NOOP is independent of WHOOP and is not a medical device. See [DISCLAIMER.md](DISCLAIMER.md) and [ATTRIBUTION.md](ATTRIBUTION.md) for limitations and upstream credits.
