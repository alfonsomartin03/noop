# NOOP architecture

NOOP is a local companion for WHOOP 4.0/5.0 straps. The Mac archives incoming data and runs scoring. The iPhone collects from the strap in the foreground, syncs to the Mac, and shows its returned daily summaries. `project.yml` defines both app targets and hosted Mac tests.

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
iPhone collector → StrandSync → Mac archive → daily summaries → iPhone display
Settings → Data ↔ DataBackup ↔ user-selected database backup (restore = replacement + relaunch)
AlarmController → AlarmPlanner / SmartWakeDecider → AlarmDeliveryTransaction → strap + Mac notification
```

`AppModel` (one instance shared by the window and the menu bar) owns the BLE engine, live state, `Repository`, profile, scoring schedule, imports, battery alerts and alarms. At launch `Repository.prewarm()` opens the store and reads the dashboard rows on a detached task while the first window is built; every caller shares that single open. Scoring runs on a utility task, never in views, and is persisted under a separate `<device>-noop` identity.

## Packages

`Backend/` owns decoding, persistence, imports and scoring. Its packages can run without Xcode app targets. `Apps/` owns the app targets, their integration tests, shared UI and the sync transport. Dependencies point from Apps to Backend. The Mac app coordinates scoring through the backend package, and `DailySummary` in WhoopStore defines the records returned to the phone.

| Package | Responsibility | Depends on |
| --- | --- | --- |
| `WhoopProtocol` | Frame verification/reassembly, 4.0/5.0 device families, packet/stream decoding, 5.0 messages, charging model, ops counters, bundled schema | — |
| `WhoopStore` | Actor over GRDB: migrations (schema v25), source streams, sync receipts, phone outbox, returned score summaries, derived rows, provenance, training logs, alarm history, check-ins | WhoopProtocol, GRDB |
| `StrandAnalytics` | HRV, sleep staging/sessions, recovery, load/strain, workouts, causal baselines/replay, incremental scoring, alarms, health models | WhoopProtocol, WhoopStore |
| `StrandImport` | WHOOP CSV export (ZIP or folder) parsing | WhoopProtocol, WhoopStore, ZIPFoundation |
| `StrandDesign` | Palette, typography, motion, cards, charts, charging illustration, zone spectrum | — |
| `StrandSync` | Phone → Mac batch envelope (version, digest), Mac archive ingest and receipts, phone outbox sync pass (#77), encrypted local-network session with code-confirmed pairing and Keychain trust (#79) | WhoopProtocol, WhoopStore |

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

Floating pill, ⌘1–⌘4: **Today** (`TodayView`: status, Tonight card, week strip, Recovery/Sleep/Strain cards, HR day card, check-ins, links to Health/Scores/Highlights), **Recovery**, **Sleep**, **Strain** (`DomainPage`: Day / Trends, Strain also Workouts; Day pages wrap `RecoveryDetailView`, `SleepDetailView` + Tonight + sessions, `StrainDetailView`). `AppRouter` holds the shared selected day and a Back history: links (`open`) keep the page and day they came from (⌘[ returns), the pill (`select`) starts fresh and keeps the day. Health (`HealthPageView`), Scores (`TrendsView`) and Highlights open from Today; Settings (`SettingsHub`) from the gear (⌘,) or the battery badge; the alarm manager (`AlarmsView` + history) is one sheet opened from Today's and Sleep's Tonight card; the live strap is a sheet. Onboarding overlays the shell on first launch; the menu-bar extra shares `AppModel`.

## Storage

`StorePaths` resolves `OpenWhoop/whoop.sqlite` under Application Support (inside the sandbox container). WAL/SHM accompany it; raw/research/live-rr archives, ops-counter files and UserDefaults are separate. Raw strap rows, imported WHOOP rows and NOOP-derived rows (`<device>-noop`) keep distinct identities; `Repository` merges them for display (imported field wins) and imported values never enter NOOP baselines. User labels, effort, strength sets, sleep corrections, alarm notes and check-ins are source records that rescoring preserves.

Rules: add migrations, never edit applied ones; keep missing, unknown, partial and zero distinct; never drop legacy tables just because a UI entry point went away (`appleDaily` stays in the schema, unused); tools that open a store can migrate it, so use a SQLite-backup copy.

## Analytics rules

- Imported WHOOP results and NOOP estimates are different sources; agreement is a compatibility check, not validation. Nothing is clinically validated.
- Missing observation is not zero, awake or sleep. Stage hypnograms come only from genuine timestamped stages.
- Baselines are causal (prior days, compatible metric identity). Load counts supported awake time only (scoring v5).
- Perceived effort, strength volume and HR load are separate quantities; activity detection does not establish a sport.
- Algorithm versions are part of the scoring key; changing one re-scores affected days.

Evidence and method notes: [MEASUREMENT_VALIDITY](MEASUREMENT_VALIDITY.md), [SLEEP_SESSIONS](SLEEP_SESSIONS.md), [NAP_DETECTION](NAP_DETECTION.md), [HEALTH_MODELS](HEALTH_MODELS.md); protocol evidence in [reverse-engineering](reverse-engineering/README.md).
