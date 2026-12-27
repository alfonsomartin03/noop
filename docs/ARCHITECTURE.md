# NOOP architecture

NOOP is a local companion for WHOOP 4.0/5.0 straps. The iPhone, once the strap is paired to it, is the only device that talks to the strap: it collects, scores, keeps 10 days, runs the alarms, holds the strap settings and hands its raw data to the Mac. The Mac archives all raw data and scores it with the same code ([contract](sprints/PHONE_FIRST_SCORING.md)). `project.yml` defines both app targets and hosted Mac tests.

## Data flow

```text
WHOOP strap ↔ BLEManager / Commands
                 ↓ FrameRouter → LiveState → LiveHeartRate / BatteryPresentation → UI
                 ↓ Collector / Backfiller (persist, then acknowledge)
            WhoopProtocol → WhoopStore (SQLite/GRDB, actor)
                                  ↕
                IntelligenceEngine → IncrementalScorer / AnalyticsEngine
                                  ↓
                Repository → SwiftUI screens / menu bar

WHOOP ZIP/folder → StrandImport → WhoopImporter → WhoopStore
iPhone collector → iPhone store (10 days) → DeviceScoring → iPhone screens
                        └→ StrandSync → Mac archive (all raw data) → DeviceScoring → Mac screens
Settings → Sync & data ↔ DataBackup ↔ user-selected database backup (restore = replacement + relaunch)
AlarmController → AlarmPlanner / SmartWakeDecider → AlarmDeliveryTransaction → strap + notification (on the device holding the strap link; `AlarmShare` copies the list and history to the Mac)
```

`AppModel` (one instance shared by the window and the menu bar) owns the BLE engine, live state, `Repository`, profile, scoring schedule, imports, battery alerts and alarms. At launch `Repository.prewarm()` opens the store and reads the dashboard rows on a detached task while the first window is built; every caller shares that single open. Scoring runs on a utility task, never in views, and is persisted under a separate `<device>-noop` identity.

## Packages

`Backend/` owns decoding, persistence, imports and scoring. Its packages can run without Xcode app targets. `Apps/` owns the app targets, their integration tests, shared UI and the sync transport. Dependencies point from Apps to Backend. Both apps score through `DeviceScoring` in the backend package. `DailySummary` and `DayArchive` in WhoopStore define what the Mac returns to the phone for days it can't compute itself.

| Package | Responsibility | Depends on |
| --- | --- | --- |
| `WhoopProtocol` | Frame verification/reassembly, 4.0/5.0 device families, packet/stream decoding, 5.0 messages, charging model, ops counters, bundled schema | — |
| `WhoopStore` | Actor over GRDB: migrations (schema v27), source streams, sync receipts, phone outbox and its 10-day retention (`PhoneDayStore`), returned score summaries, derived rows, provenance, training logs, alarm history, check-ins | WhoopProtocol, GRDB |
| `StrandAnalytics` | HRV, sleep staging/sessions, recovery, load/strain, workouts, causal baselines/replay, incremental scoring, alarms, health models | WhoopProtocol, WhoopStore |
| `StrandImport` | WHOOP CSV export (ZIP or folder) parsing | WhoopProtocol, WhoopStore, ZIPFoundation |
| `StrandDesign` | Palette, typography, motion, cards, charts, charging illustration, zone spectrum | — |
| `StrandSync` | Phone → Mac batch envelope (version, digest), Mac archive ingest and receipts, phone outbox sync pass with the archive check (#77), scoring handoff, encrypted local-network session with code-confirmed pairing and Keychain trust (#79) | WhoopProtocol, WhoopStore |

The phone's screens live in `Apps/StrandPhone`: `PhoneRoot` (the Today and Trends tabs, `PhoneNav` with the shared selected day and the pages open over Today), `PhoneToday` (one page, its order below; each number once, and status only a quiet line until something needs attention), `PhonePages` (Recovery, Sleep and Strain, pushed on Today by `PhoneNav.open`; each tells the answer, what shaped it, the evidence and one next step, with other numbers behind `PhoneMore`; Sleep holds Tonight and puts it first in the evening and at night, by `TodayOrder`'s moment), `PhoneTrends` (the last five days against the five before, bars that open a day, all workouts under Strain), `PhoneHealth` (pushed on Today too), `PhoneWorkouts` and `PhoneLive`. The rules behind the wording (`TrendShift`, `RecoveryGap`, `SleepBrief`) are in StrandSync's `DayStory`, tested by `DayStoryTests`. `PhoneSettings` lists Strap, Alarms, Profile, Your Mac, Notifications and Help, each with its state; storage, the Mac address and Diagnostics are under Help. `PhoneSetup` is the first run: `PhoneSetupGate` shows it in place of the tabs, only to someone with neither a strap choice nor scores, and resumes at the saved step (`noop.setup.step`, `noop.setup.done`). What these screens decide is in `StrandSync/PhoneSetupRules` with tests. `PhoneScoring` runs the scorer, `PhoneServices` connects strap, scoring, sync and alarms, and `PhoneDiagnostics` holds the event log and health checks. Pages read one prebuilt `ScoreIndex` from `PhoneScoreboard`; sync, strap and alarm status are observed only by the small views that show them, so a download doesn't redraw the scores.

Today's order comes from `TodayOrder` (StrandAnalytics, pure, `TodayOrderTests`, which also lists its constants), fed by `PhoneTodayWatcher`. The parts of the day follow the wearer's usual bed and wake times, tonight's recommended bedtime, this night's alarm and the sleep actually recorded; 23:00 to 07:00 stands in until 5 nights or an alarm are known.

| Moment | From | Under the scores |
| --- | --- | --- |
| Morning | 1 h before the alarm or usual wake time, until 3 h after waking | alarm (while one is ahead or was stopped within the hour), the night in one line, stress, heart rate, workouts, else the alarm card |
| Day | then | stress, heart rate, workouts, Tonight and alarm |
| Evening, night | 3 h before bedtime | Tonight and alarm, stress, heart rate, workouts |
| Past day | any time | health, stress, heart rate, workouts; no "now" cards |

A ringing alarm and a strap problem stand above the scores. High body stress, a workout without a type that ended within 4 hours, unusual vitals and a sync problem move up under them, in this order; without a reason to, Health and the Mac are quiet lines at the end. The order is decided when Today appears, NOOP returns to the screen, the day changes or one of these states changes, not on a timer, and on iOS 18 it waits for a scroll to end. A day picked before midnight gives way to today.

Manifests declare macOS 13 and iOS 17. The `StrandPhone` target shares the Mac’s Bluetooth and collection sources.

## App layers

| Folder | Responsibility |
| --- | --- |
| `Apps/Strand/App` | Entry (`AppEntry` test-host gate), `AppModel`, shell (`RootView`, floating nav, live sheet) |
| `Apps/Strand/BLE` | CoreBluetooth transport, allowed commands, routing, live state, reconnect |
| `Apps/Strand/Collect` | Ordered ingestion, clocks, history ack gate, raw/research archives, ops-counter files, store paths |
| `Apps/Strand/Data` | Read model (`Repository`), scoring coordination, WHOOP import mapping, backup, profile, check-in settings |
| `Apps/Strand/Device`, `Apps/Strand/Alarm` | Battery presentation/alerts, alarm runtime |
| `Apps/Strand/Screens`, `MenuBar`, `Onboarding` | Presentation only |

## Screens

Floating pill in two groups: **Today** ⌘1 (`TodayView`: week strip, status, Recovery/Sleep/Strain cards, HR day card, Tonight card beside check-ins), **Recovery** ⌘2, **Sleep** ⌘3, **Strain** ⌘4 (`DomainPage`: Day / Trends; Sleep Night / Tonight / Trends; Strain also Workouts. Day pages wrap `RecoveryDetailView` (vital tiles carry the Health Monitor as of that day), `SleepDetailView`, `StrainDetailView`; Sleep ▸ Tonight holds the clock-dated plan and recent sessions), then **Scores** ⌘5 (`TrendsView`: summary stats linking to domain Trends, recovery chart and calendar, recent cycles, NOOP vs WHOOP), **Health** ⌘6 (`HealthPageView`) and **Highlights** ⌘7. `AppRouter` holds the shared selected day, the trend window (`Location.range`) and a Back history: links (`open`) keep the page, day and window they came from (⌘[ returns), the pill (`select`) starts fresh and keeps the day. Settings (`SettingsHub`: Strap, Profile, Sync & data, Check-ins, Advanced, About) opens from the gear (⌘,) or the battery badge (Strap); the alarm manager (`AlarmsView` + history) is one sheet opened from the Tonight card on Today and Sleep ▸ Tonight; the live strap is a sheet. Onboarding overlays the shell on first launch; the menu-bar extra shares `AppModel`.

## Storage

`StorePaths` resolves `OpenWhoop/whoop.sqlite` under Application Support (inside the sandbox container). WAL/SHM accompany it; raw/research/live-rr archives, ops-counter files and UserDefaults are separate. Raw strap rows, imported WHOOP rows and NOOP-derived rows (`<device>-noop`) keep distinct identities; `Repository` merges them for display (imported field wins) and imported values never enter NOOP baselines. User labels, effort, strength sets, sleep corrections, alarm notes and check-ins are source records that rescoring preserves.

Rules: add migrations, never edit applied ones; keep missing, unknown, partial and zero distinct; never drop legacy tables just because a UI entry point went away (`appleDaily` stays in the schema, unused); tools that open a store can migrate it, so use a SQLite-backup copy.

## Analytics rules

- Days and past clock times come from `ZoneTimeline`, never from the current system zone. Days are back to back across a time-zone change. A paired iPhone's zone changes count too. `ZoneTimeline.didChange` moves alarms and re-scores the days it reached. [Rules and limits](sprints/TIME_ZONE_CHANGES.md)
- Imported WHOOP results and NOOP estimates are different sources; agreement is a compatibility check, not validation. Nothing is clinically validated.
- Missing observation is not zero, awake or sleep. Stage hypnograms come only from genuine timestamped stages.
- Baselines are causal (prior days, compatible metric identity). Load counts supported awake time only (scoring v5).
- Perceived effort, strength volume and HR load are separate quantities; activity detection does not establish a sport.
- Algorithm versions are part of the scoring key; changing one re-scores affected days.

Evidence and method notes: [MEASUREMENT_VALIDITY](MEASUREMENT_VALIDITY.md), [STRESS](STRESS.md), [SLEEP_SESSIONS](SLEEP_SESSIONS.md), [NAP_DETECTION](NAP_DETECTION.md), [HEALTH_MODELS](HEALTH_MODELS.md); protocol evidence in [reverse-engineering](reverse-engineering/README.md).
