# Runtime reference at v1.3.0

Historical observations and diagnostic instructions from e22ef12. For current build commands use [BUILD](../BUILD.md).



- `BLEManager`: scan → connect → discover → bond → subscribe → per-characteristic reassembly → decode/route/store/sync; `DeviceFamily` picks 4.0 vs 5.0 GATT/framing. Strap alarm commands go only through `AlarmStrapLink` (the old direct arm/disable/test-buzz helpers were removed).
- `BluetoothChoice` (`noop.bluetoothChoice`): no `CBCentralManager` at launch while declined unless macOS reports allowedAlways. Ad-hoc rebuilds re-prompt; stable signing needs `Local.xcconfig`.
- Liveness: keep-alive 30 s; bounce only after 120 s silence while realtime is wanted, > 20 min when idle. Reconnect: 3 s rescan after an unintended disconnect + 15-min watchdog (not hardware-tested).
- Realtime stream owners (`live-sheet`, `menu`, `alarm`, `ui`); stops when the last owner releases. `LiveHeartRate`: ~10 s median, 30–220 bpm.
- **Charging** (`ChargingModel`): attachment and activity are separate facts with source/time/connection. 5.0 event 3 byte 9 bit 0 = charging (fw 50.43.1.0, every ~30 s while charging); event 29 u16 @6 = soc × 10; 21 = attached, 22 = detached; event 117 byte 1 = 4 → full. Pack info 151 sent with `[01]`: presence 1 → attached, revision + zeros → absent (layout CONFIRMED C06b); a reply never overrides a newer event or one < 60 s before its request. Facts carry over a reconnect as "last reported", expire after 3 h; "Charging likely" (≥ 3 pt rise over ≥ 10 min) never alerts. Battery poll on connect then ≤ every 15 min, skipped when a live soc arrived.
- `Collector` flushes at 64 frames / 30 s (pre-clock cap 4096). `Backfiller` persists decoded history (+ optional raw/research) and cursor **before** ack; every saved chunk is acked. `HistoryAckGate`: a repeat END while saving is never acked; nothing after a refused chunk. Undecodable 5.0 history → `RawHistoryArchive` (`OpenWhoop/undecoded-history`, fsync, never pruned on the Mac; failure blocks ack; an append after a cut-short one starts a new line). Raw outbox `rawBatch` is append-only (the server-sync pruning/cursors were dead code, removed 2026-11-20).
- Research capture (`ResearchCapture`, user-started, ≤ 7 days / 400 MB): full decoded type-47 frames → `OpenWhoop/research-history`, byte-identical repeats dropped, write failure blocks ack. Live acceptance A01 passed.
- Clocks: `DeviceClock`/`ClockCorrelation`/`ClockPolicy`. 5.0 strap clock drifts ~+1.4 s/day; `ClockResyncPolicy` re-sets it after a pull when ≥ 1 s off (≤ 1/24 h; 1 h when ≥ 30 s off) via a token-gated SET_CLOCK + read-back (observed live). Stored 5.0 timestamps stay strap time (data before 2026-11-18 14:05 keeps a ~40 s offset).
- Ops counters (`OpsCounterBook` + `OpsCounterStore`): per-day command/link/pull counts in `OpenWhoop/ops-counters/yyyy-MM-dd.json`, running since 2026-11-19. A poweredOff is classified at the next poweredOn (`PowerOffClassifier`): `systemSleep` if the Mac slept in between, else `bluetoothOff` (R86; older files count sleeps as `bluetoothOff`).
- `Whoop5RealtimeTally` + `OpenWhoop/live-rr` archive keep live packet-40 evidence; live R–R = ms (CONFIRMED). The app does not use live R–R.
- Hardware work: read `docs/reverse-engineering/SAFETY_MATRIX.md` and `COMMAND_REGISTRY.md` first. Evidence is scoped to WHOOP 5.0 fw 50.43.1.0 / hw WG50_r52. Firmware: **no-go** (#47).



- iPhone collection is foreground only and untested on hardware: no `bluetooth-central` background mode or state restoration, so collection stops when iOS suspends the app (nothing unsaved is acknowledged). Liveness/reconnect timers were written for an always-on Mac.
- On battery the Mac dark-wakes ~every 36 s while asleep: the strap re-sends an LE connection-parameter request that macOS leaves pending during dark wake, and each repeat wakes the Mac (R86). Each sleep/wake gave a CoreBluetooth poweredOff/poweredOn + NOOP reconnect, which builds before R86 counted as `bluetoothOff` (~1,100–1,800/day since 11-22, when the Mac began sleeping 15–21 h/day). Counting fixed (`systemSleep`); the wakes themselves are not (releasing the link at sleep needs a hardware trial).
- Lost-record holes: whole seconds missing from every history stream in 30–61 s runs (264 since 11-17, R85); not removals, cause unknown.
- No CI; local test evidence only (see the historical verification record). `BLEManager` CoreBluetooth paths (ack wiring, stream ownership, counters) are code-reviewed, not unit-tested. Alarm delivery is tested against a fake link.
- Experimental, unvalidated: walking/running time, skin-temperature change (no reference thermometer), VO₂max, functional age/pace, nap detection, smart-wake thresholds, health-monitor and check-in thresholds.
- Not visually checked: several Settings/Health/Overview states in dark mode, VoiceOver, keyboard, Reduce Motion (owner deferred). The window's minimum is 1000 pt, so 760/420 pt exist only in test renders. Seen, not changed: scrolled content passes under the floating battery badge (it can cover the zone bar's right end) and the window buttons.
- Stage source label shows the current scoring version; rows don't store their own.
- `Tools/whoop_re/fixtures/whoop5_frames.json` is untracked (`.gitignore` `Fixtures/` matches case-insensitively on macOS), so `test_whoop5_decode.py` fails in fresh clones.
- Older dated reports live in `docs/archive/` and describe superseded behavior. `ALARM_CAPABILITIES.md` rows predating H02b/H04/H07 are stale.
- A stash `stash@{0}` (issue/46 docs backup) exists in the original checkout; contents not reviewed.

## 5 · Build, configuration, runtime switches

- v1.3.0 build 6 sets both app versions in `project.yml`. Sleep need v3 uses the existing profile and stored session load; no runtime switch.

- Sync: Mac entitlement `com.apple.security.network.server` (listener only while the user turns it on); phone `NSLocalNetworkUsageDescription`; Keychain service `com.noopapp.noop.sync` (fixture launches use `…sync.fixture`).
- `StrandPhone` (iOS 17, `com.noopapp.noop.phone`) uses Bluetooth and local-network usage descriptions and stores its outbox at `OpenWhoop/whoop.sqlite` in its own container. See BUILD.md for development signing and installation.

- XcodeGen loads packages from `Backend/` and `Apps/`, with both app targets under `Apps/`. GitHub routes work through `area:backend` and `area:app-device`.
- `project.yml` (XcodeGen) is canonical and regenerates `Info.plist` (version from `MARKETING_VERSION`/`CURRENT_PROJECT_VERSION`); `Strand.xcodeproj` is generated and ignored. macOS 13+, Swift 5 mode, minimal strict concurrency. BLEManager's main-actor delegate warnings are expected.
- Entitlements: sandbox, Bluetooth, user-selected read/write. `Signing.xcconfig` optionally includes ignored `Local.xcconfig` (template `Local.xcconfig.example`).
- GitHub `main` protection: PR required, resolved conversations, linear history, admins included, no force-push/deletion; no required checks.

```sh
xcodegen generate
swift test --package-path Backend/StrandAnalytics   # package commands in docs/BUILD.md
(cd Apps/StrandSync && xcodebuild -scheme StrandSync -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/noop-ios-StrandSync build)
python3 -m unittest discover -s Tools/whoop_re -p 'test_*.py'
python3 -m unittest discover -s Tools/reverse_engineer -p 'test_*.py'
xcodebuild -project Strand.xcodeproj -scheme Strand -destination 'platform=macOS' -derivedDataPath /tmp/noop-derived CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Strand.xcodeproj -scheme StrandPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath /tmp/noop-phone build   # iPhone companion
xcodebuild -project Strand.xcodeproj -scheme Strand -destination 'platform=macOS' -derivedDataPath /tmp/noop-derived CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO test
NOOP_FIXTURE_STORE=<db copy> /tmp/noop-derived/Build/Products/Debug/NOOP.app/Contents/MacOS/NOOP   # prints [perf] store open / launch-to-content / refresh
```

StrandAnalytics tests take ~3.5 min. Tools that open `WhoopStore` can migrate the DB: use a SQLite-backup copy (`sqlite3 src ".backup dst"`), never the live file.

| Switch / key | Meaning |
| --- | --- |
| `LaunchMode.diagnostics` / `NOOP_DIAGNOSTICS` | True in Debug; Release opts in only with `SWIFT_ACTIVE_COMPILATION_CONDITIONS=NOOP_DIAGNOSTICS` (fixture timing). Gates every row below that is test/diagnostic |
| env `NOOP_TEST_HOST` | Isolated test host (set by scheme; diagnostic builds) |
| env `NOOP_FIXTURE_STORE` | DB **copy** path; CoreBluetooth off; prints launch timings (diagnostic builds) |
| `-noop.fixture.tab trends\|health\|alarms\|settings`, `-noop.fixture.live YES`, `-noop.fixture.battery cycle\|charging`, `-noop.fixture.alarmHistory YES`, `-noop.fixture.alarmDetail YES`, `-noop.fixture.detail strain\|sleep\|recovery`, `-noop.fixture.day yyyy-MM-dd`, `-noop.fixture.scrollTo <view id>` (e.g. `strain-tiles`), `-noop.fixture.width <pt>` (≥ 1000, the window minimum), `-noop.fixture.appearance dark\|light`, `-noop.fixture.syncPair YES` (receiver on, 1-h pairing window, codes auto-accepted and printed as `[sync]` lines) | Fixture-only launch options |
| `noop.onboarded`, `scoringVersionApplied` (6) | First-run done; applied scoring migration |
| `noop.bluetoothChoice` | `undecided`/`allowed`/`declined` |
| `noop.clock.autoResync`, `noop.clock.lastResyncAt` | Daily 5.0 strap-clock re-sync (default on); last attempt |
| `noop.research.fullHistoryCapture` | Active/ended research capture (JSON) |
| `enableRawCapture`, `listenToHRBroadcast` | Raw capture (off); standard HR subscription (off). `noop.keepDataOnStrap` was removed; a stored value is ignored |
| `noop.deviceInfo`, `lastSyncedAt`, `backfillLastAt`, `hrBroadcastLastSet` | Cached DIS info; sync timestamps |
| `alarm.specs`, `alarm.capabilities`, `alarm.fired`, `alarm.earlyAttempted`, `alarm.armedTargets`, `alarm.ownsStrapAlarm`, `alarm.followUp` | Alarm state |
| `profile.age/sex/heightCm/weightKg/hrMaxOverride` (+ `<key>.updatedAt` per save; a missing key = never entered, #115), `profile.hrZoneCutoffs` (five whole-BPM cutoffs; invalid/missing = automatic), `profile.birthDate`, `profile.vo2max/vo2maxMethod/vo2maxDate` | `ProfileStore` |
| `notify.batteryLow/batteryFull/batteryAlertState` | `BatteryMonitor` |
| `noop.trends.segment`, `noop.settings.segment`, `noop.live.detailsOpen`, `noop.highlights.range`, `noop.highlights.source` | UI state |
| `checkin.morning.enabled/prompts/reminder`, `checkin.evening.*`, `checkin.inviteDismissed` | Check-ins |
| `noop.sync.receiving`, `noop.companionMode`, `noop.sync.archiveRestored`, `noop.sync.zoneScheme` (display-zone identity the phone summaries were built with) (Mac); `noop.sync.macHost`, `noop.sync.macPort`, `noop.sync.lastSyncAt` (iPhone) | iPhone sync receiver switch; companion mode; restore pending; the phone's Mac address; last complete sync |


[Original verification record](https://github.com/alfonsomartin03/noop/blob/e22ef12f335a7243f0a4126af75bc9af08404f9c/AGENTS.md#8--verification-record)
