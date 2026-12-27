# Sprint: iPhone collector and Mac analysis

> **Changed 2026-12-27:** the iPhone now scores by itself, keeps 10 days and shows full pages. [PHONE_FIRST_SCORING](PHONE_FIRST_SCORING.md) replaces the vision, the display rule and “What each device keeps” below. Pairing, transport, batches and receipts still apply.

**Vision (owner, 2026-11-27).** The iPhone is a collector and a display. It downloads data from the strap, keeps it only until the Mac has it, and shows the scores the Mac sends back. The Mac stores everything, runs the existing analytics and returns the scores. The phone never scores and never keeps a long-term history of raw data.

**Phone display rule (owner, 2026-11-27):** like WHOOP's phone app, the phone shows basic static summaries only: one row of numbers per day (recovery, strain, sleep and their few supporting values) and averages of them. No raw readings, live heart rate, heart-rate curves, hypnograms, trend charts or detail downloads go to or appear on the phone. The raw data the phone collects is never displayed; it waits for the Mac and is then deleted. Each card opens a detail page like WHOOP's (owner, 2026-11-27): Recovery vitals against a 30-day average, Sleep need / performance / times / stages, Strain calories / heart rate / zone minutes / activities. All are static per-day numbers computed on the Mac.

    Strap → iPhone outbox (temporary) → trusted Mac → WhoopStore → IncrementalScorer
                  ↑            │ deleted after the Mac's receipt          │
                  └──── daily scores and summaries, cached for display ───┘

**Roadmap:** [Sprint 2](DATA_FUNCTIONALITY.md) → [Sprint 3, first round trip](SPRINT_3_PHONE_MAC.md) → this plan. **Built and tested in software (2026-11-28), not yet run on a real iPhone or strap.** Current status lives in [AGENTS.md](../../AGENTS.md).

## GitHub tracking

- [Phone + Mac 1 - Collection and local sync](https://github.com/alfonsomartin03/noop/milestone/7): #76–#79
- [Phone + Mac 2 - Phone cleanup, score history and recovery](https://github.com/alfonsomartin03/noop/milestone/8): #80–#81

| Work | Issue |
| --- | --- |
| 1: Feasibility, install and outbox budget | [#76](https://github.com/alfonsomartin03/noop/issues/76) |
| 2: Durable outbox and Mac receipts | [#77](https://github.com/alfonsomartin03/noop/issues/77) |
| 3: iPhone collector and score display | [#78](https://github.com/alfonsomartin03/noop/issues/78) |
| 4: Trusted local sync and handoff | [#79](https://github.com/alfonsomartin03/noop/issues/79) |
| 5: Score history on the phone | [#80](https://github.com/alfonsomartin03/noop/issues/80) |
| 6: Delete phone data after Mac receipt, recovery and release gate | [#81](https://github.com/alfonsomartin03/noop/issues/81) |
| Future: read-only personal API gateways | [#82](https://github.com/alfonsomartin03/noop/issues/82) |

## Constraints

- One strap, one iPhone, one trusted Mac on the same local network. No hosted database, account, subscription or paid service. Installation uses a free Apple ID personal team (apps must be re-signed from the Mac every 7 days; owner choice 2026-11-27).
- The strap pairs with one device. After pairing with the phone, the Mac cannot collect without re-pairing. Never depend on two strap connections.
- Both apps open for reliable sync in the first release. iPhone background collection is an evidence gate, not a promise.
- Mac-only operation stays available for anyone who does not switch to phone collection. Existing Mac history is never touched by the switch.

## What each device keeps

| Data | iPhone | Mac |
| --- | --- | --- |
| Strap history (HR, R–R, temperature, gravity, steps, events) and mandatory undecoded history | Outbox only: kept until the Mac's receipt for that batch, then deleted | Everything, permanently (the archive) |
| Scores, sleep, recovery, strain, vitals, coverage | Cache of what the Mac returned, for display (small) | Computed and stored here only |
| Profile, sleep corrections, workout labels, check-ins | Not stored in the first release | Stays on the Mac |
| Alarms, HR broadcast, battery alerts | Runs and edits them (2026-12-24, see below) | Shows the phone's alarms and history; silent in companion mode |
| Research/debug captures | Off | Existing policies |

Rules:
- Never acknowledge strap data the phone could not save. Never delete outbox data without a durable Mac receipt for exactly that batch.
- If the Mac is away, the outbox grows. Show pending size and the last sync time; at low space, pause optional work and say collection is at risk. Never drop data silently.
- Scores shown on the phone carry date, revision, source, coverage and when the Mac computed them. Stale, partial and missing stay distinct from zero.

## Repository map

| Area | Planned work |
| --- | --- |
| `project.yml`, proposed `Apps/StrandPhone/` | Separate iOS target; the Mac target and test-host isolation unchanged. |
| `Apps/Strand/BLE/`, `Apps/Strand/Collect/` | Reuse decoding, persist-before-ack and command safeguards on the phone; add a phone lifecycle adapter and a Mac companion mode (no scanning, reconnects, clock or alarm writes). |
| `Backend/WhoopProtocol/` | Reused as is. |
| `Backend/WhoopStore/` | Phone outbox (batch identity, sequence, digest, receipt state); Mac receipt table; a small table for cached returned scores. |
| Proposed `Apps/StrandSync/` | Versioned batch envelopes, receipts, score-summary responses, replaceable transport for tests. |
| `Apps/Strand/Data/`, `Backend/StrandAnalytics/` | Unchanged scoring on the Mac; a summary builder for what the phone displays. |
| `Apps/StrandDesign/` | Reused for the phone screens. |

## Ordered work packages

### 1. Feasibility, install and outbox budget (#76)

- ~~Build the shared packages for iOS~~ (done 2026-11-27).
- Add a minimal iOS target (*done 2026-11-27: `StrandPhone`, runs in the simulator*) and install it on the owner's iPhone with a free personal team; record the 7-day re-signing and any capability limits (Bluetooth, local network).
- Measure outbox growth per day by data class on a SQLite-backup copy, including mandatory undecoded history, so we know how long the phone can hold data while the Mac is away.
- Inventory the macOS-only code (AppKit, menu bar, file panels, notifications, CoreBluetooth lifecycle) the phone must replace.
- Test foreground pairing and history download on hardware, plus lock and relaunch. Switching the strap to the phone is an explicit, owner-coordinated step.

Acceptance: working install, measured outbox budget, coupling list, recorded foreground/lock/relaunch behaviour.

**Measured outbox budget (2026-11-27).** One WHOOP 5.0 (fw 50.43.1.0), 7 complete local days 11-20 → 11-26 (≈ 84,000 history records/day, near-full wear), from a SQLite-backup copy and the archive folders. Bytes include each table's unique index.

| Data class | Rows/day | MB/day stored as rows |
| --- | --- | --- |
| Gravity (x, y, z) | 84,185 | 6.3 |
| Skin temperature | 84,346 | 5.5 |
| Heart rate | 84,343 | 4.2 |
| R–R intervals | 42,998 | 2.4 |
| Step counter + activity | 7,207 | 0.4 |
| Events, battery, alarm events | ~1,900 | 0.2 |
| **Decoded rows, total** | | **18.9** |
| Mandatory undecoded history (JSONL) | ~2,900 lines | 0.9 (0.2 compressed) |

The same day as raw history frames (124 bytes each) is 10.6 MB, or 3.5 MB compressed (zlib level 6).

What this means for the phone:

| Mac away for | Decoded rows + undecoded | Raw frames + undecoded |
| --- | --- | --- |
| 1 day | ~20 MB | ~11.5 MB |
| 7 days | ~140 MB | ~80 MB |
| 30 days | ~600 MB | ~350 MB |
| 90 days | ~1.8 GB | ~1.0 GB |

- Any modern iPhone can hold weeks of outbox; the budget is not a blocker. With daily syncs the outbox stays around one day (~20 MB) plus the batch in flight.
- A compressed daily transfer is ~3.5–4 MB, small for a local network.
- Design option for #77, not decided: keep the outbox as raw frames (about half the size, and the Mac re-decodes with its own decoder) rather than decoded rows. Persist-before-ack still applies either way.
- Not measured: WAL and temporary-transfer peaks on the phone, iOS file-system overhead, research capture (off on the phone; ~34 MB/day as JSONL on the Mac).

**macOS-only code inventory (2026-11-27).** Found by searching `Apps/Strand/` for AppKit, notification, file-panel and window APIs, then compiling `Apps/Strand/BLE` + `Apps/Strand/Collect` into a temporary copy of the `StrandPhone` target for the iOS Simulator (reverted afterwards).

*Collection path, reusable on the phone.* `Apps/Strand/BLE` and `Apps/Strand/Collect` compile for iOS except for three references:

| Blocker | Where | Fix when extracting |
| --- | --- | --- |
| `AlarmStrapLink`, `AlarmStrapCommand` | defined in `Apps/Strand/Alarm/AlarmController.swift` (imports AppKit), used by `BLEManager` | Move the two types into their own file under `Apps/Strand/BLE`, or leave the alarm link out of the phone build |
| `TodayDetail` | `StorePaths.fixtureDetail` (fixture launch option) | Move the fixture options next to the screens, or compile them only on macOS |

Compiling is not the same as working: on iOS the collector still needs a phone lifecycle (foreground only at first; suspension, relaunch and CoreBluetooth state restoration are untested), and the liveness/reconnect timers assume a Mac that stays running. `PowerOffClassifier`'s Mac-sleep classification has no phone meaning.

*Mac shell, to be replaced or left out on the phone.*

| Code | macOS dependency | On the phone |
| --- | --- | --- |
| `StrandApp.swift` (`AppEntry`), `ContentView.swift` | `NSApplication`, `NSApp`, `NSAppearance`, window and menu-bar scenes, commands | New `StrandPhone` entry (exists) |
| `AppModel.swift` | `NSWorkspace.open`; owns scoring, imports, alarms | New, smaller phone model: collector + outbox + sync + score cache |
| `RootView.swift` | `NSEvent` outside-click monitor, `NSHapticFeedbackManager`, `NSViewRepresentable`, hover/keyboard shortcuts | New phone screens; StrandDesign components reused |
| `MenuBar/MenuBarContent.swift` | `MenuBarExtra` | None |
| `Alarm/AlarmController.swift` | `NSWorkspace` sleep/wake notifications, UserNotifications | Not in the first release |
| `Data/DataBackup.swift`, `Screens/DataSourcesView.swift` | `NSOpenPanel`/`NSSavePanel`, file importer | None (backup and import stay on the Mac) |
| `Device/BatteryMonitor.swift`, `Data/CheckInSettings.swift` | UserNotifications (exists on iOS) | Battery alerts optional later; check-ins stay on the Mac |
| `Data/Repository.swift`, `IntelligenceEngine.swift`, `Profile.swift`, all of `Apps/Strand/Screens` | SwiftUI with Mac-only modifiers in places (hover, help, context menus, keyboard) | Stay on the Mac; scoring and history are the Mac's job |

The shared packages (WhoopProtocol, WhoopStore, StrandAnalytics, StrandImport, StrandDesign) already build for iOS (PR #92). The phone needs WhoopProtocol, WhoopStore and StrandDesign. It doesn't need StrandAnalytics or StrandImport.

### 2. Durable outbox and Mac receipts (#77)

- Phone: stable source identity, monotonic batch sequence, batch ID and digest. Save every collected record and mandatory undecoded history before acknowledging the strap.
- Mac: archive the batch (raw payloads first, then observations) and the receipt in one transaction; reply only after commit. Replays are idempotent, including same-second R–R and late history.
- Receipts are bound to the Mac's archive identity and generation, so a restored or replaced Mac cannot confirm data it no longer has.

Acceptance: tests for lost replies, duplicates, out-of-order and late batches, interrupted transactions, disk full, incompatible versions and archive-generation changes. Phone deletion stays disabled.

*2026-11-27, Mac side done:* the outbox holds decoded rows (owner choice). `StrandSync` defines the versioned, digested envelope and `MacArchiveIngestor`; `WhoopStore` v20 stores receipts with the archive identity and writes rows + receipt in one transaction. Covered by tests: lost reply, replay, digest mismatch, taken sequence, rollback before the receipt, raw-archive failure, out-of-order/late batches, version refusal, generation bump. *Phone side done the same day:* `OutboxStore` (v21) claims row ranges into numbered batches (sequence persisted, rebuilt identically after a crash) and `PhoneOutbox` sends pending batches oldest first and keeps each until a matching receipt; batches carry R–R within-second positions. Tested end to end over an in-memory transport (lost reply, Mac unreachable, foreign receipt, crash after cut). *2026-11-28:* disk-full on both sides is tested (whole insert refused, nothing stored lost, batch kept until the Mac has space); receipts and batch numbers are committed durably before they are sent.

### 3. iPhone collector and score display (#78)

- Phone screens: connection and collection status, pending outbox (count and size), last sync, and the latest daily scores returned by the Mac.
- Mac companion mode: no strap activity; keeps all current screens with "last received" status.
- No scoring or profile editing on the phone. (Alarms moved to the phone on 2026-12-24.)

Acceptance: collect with the Mac offline; reopen both apps; scores appear after sync; stale, partial and missing states are correct after relaunch.

*2026-11-27, built (not hardware-tested):* the phone compiles the Mac's `Apps/Strand/BLE` + `Apps/Strand/Collect` and collects into its own store (= outbox) after the user taps Collect, forwards undecoded history into the outbox, and syncs after each download; the Mac has a companion-mode switch that stops all strap activity. Foreground only. Left: the hardware trial (companion mode on, strap re-paired to the iPhone, collect with the Mac offline, sync, compare), lock/relaunch behaviour, background collection as a separate gate.

*2026-12-25, screens redone (not hardware-tested):* tabs for Today, Recovery, Sleep, Strain and History share one selected day. Each page leads with the score and one sentence, then the few numbers behind it. The display rule above is unchanged: static daily numbers only.

*2026-12-24, built (not hardware-tested):* the phone owns everything that talks to the strap.

- **Alarms:** `AlarmController` runs on the iPhone (`onDuty` = strap connected here). The strap stores the next deadline and rings by itself; NOOP repeats up to three times, about 3 min apart, until a double tap, "I'm up" or the wake notification is answered. A double tap counts even after the buzz ended.
- **Background:** `bluetooth-central` plus a CoreBluetooth restore identifier. A lost link is a pending connection, not a scan. The live stream is held from 12 min before the wake window until dismissal, so each reading keeps the suspended app running; the strap's 10-min report (events 29/110) wakes it to start. Notifications for the deadline and repeats are also left with iOS (`backupNotices`) in case it ended NOOP.
- **Mac:** `RecordType.alarms` (`AlarmShare`) carries the phone's whole list, slot ownership and history (deduplicated). First contact adopts the Mac's alarms once; an older Mac refuses the message after data and scores have synced.
- **Limits:** sleep-goal alarms ring at the latest time from the phone (progress needs Mac scoring). Smart wake needs the app alive in the background. Force-quitting NOOP or restarting the iPhone stops everything but the strap's stored alarm and the scheduled notifications until NOOP is opened.
- **Left (hardware):** overnight ring with the phone locked, repeat and double tap while suspended, relaunch by the strap, HR broadcast from the phone, battery cost.

### 4. Trusted local sync and handoff (#79)

- Native local-network transport, pairing confirmed with a code, trust in Keychain, unknown peers rejected; no unauthenticated health-data endpoint. Works without internet.
- Handoff: back up the Mac archive, switch the Mac to companion mode, then pair the strap with the phone. Reconcile any overlap with old Mac history.
- After each upload the Mac scores affected days and returns revisioned daily summaries.

Acceptance: pairing, wrong/revoked peer, denied local-network permission, interrupted upload and retry; new data appears once on the Mac; returned scores match the Mac's own screens.

*2026-11-27, transport done in `StrandSync` (not wired into the apps):* commit-first X25519 handshake and ChaChaPoly session; pairing by numeric comparison (both screens show a 6-digit code, both users confirm), single-attempt 120-s window on the Mac; Keychain trust; Mac TCP listener (port 47800, started explicitly) and phone client. Tested over an in-memory pipe and loopback TCP: refusals, revocation, tampering, one-copy upload. Left: app wiring and UI (Mac receiver toggle + pairing sheet, phone address entry), entitlements and local-network permission text, the handoff, and a two-device run on Wi-Fi.

*2026-11-27, wired into both apps:* Mac Settings ▸ iPhone sync (receiver switch, pairing sheet, paired phones) and the iPhone's pair / sync / scores screen; verified Simulator ↔ Mac on a database copy (40 days of scores matched). Not yet on a real iPhone.

*2026-11-27, scores back done in the packages:* the Mac gives each day's NOOP summary (values present that day, coverage, removed flag) a global revision when its content changes and serves "changes since R" in pages; the phone caches the newest revision per day and keeps showing it offline. Scoring stays on the Mac's schedule; the phone picks up results on its next refresh. This cache is also #80's history store.

### 5. Score history on the phone (#80)

- Cache every daily summary the Mac returns, so past scores can be browsed on the phone offline. Summaries only: no raw data, charts or detail downloads.
- When the Mac re-scores a day (late data, correction, algorithm change), it sends the new revision; the phone replaces the old one and shows when it changed.

Acceptance: months of scores browse offline; a late batch updates the right day without duplicates; DST and time-zone boundaries correct; cache size measured.

*2026-11-27, done in code:* History screen (1M / 3M / All averages and trend lines over days that have a value, month list opening a day); Mac day strings stay labels and day arithmetic is DST-tested (`ScoreHistory`); newest revision wins; a year of cached scores ≈ 150 KB. Checked in the simulator against a database copy (30-day averages matched). Not on a real iPhone yet.

### 6. Delete phone data after Mac receipt, recovery and release gate (#81)

- Turn on deletion: remove an outbox batch only after its durable, generation-matched receipt, in small recoverable transactions; reclaim disk space (WAL included) without disrupting collection.
- Show phone storage, pending bytes and last archive sync. Encourage a local Mac backup, since the Mac then holds the only copy.
- On a restored Mac archive (new generation), re-send anything still on the phone and report ranges lost on both devices.
- Document phone replacement, Mac replacement, trust reset and returning to Mac collection (needs re-pairing).

Acceptance: crash before/after commit, receipt and deletion; full disks; long Mac absence; restored older archive; phone reinstall. Demonstrate collect → upload → receipt → delete → scores still shown, on copies first.

*2026-11-27, done in code (not on hardware):* the phone deletes a batch's rows only when its receipt comes from the archive it trusts now (id and generation) and 48 h have passed since; one transaction per batch; each table keeps its newest row so rowids never restart below the outbox; freed pages are reused and the WAL truncated. Importing a backup on the Mac starts a new (time-based) generation at the next launch; the phone then re-sends every batch it still holds and flags already-deleted spans as "may be missing on your Mac". A replay to a restored Mac is re-stamped with the current generation. Phone Settings shows storage, waiting batches, last confirmation, free space and any possibly-missing spans; the home strip warns below 500 MB free.

*2026-11-28:* undecoded-history files are deleted from the phone once their lines are queued; the phone's data is excluded from iCloud/Finder backups; after importing a backup the Mac starts its new generation before it answers any phone; an interrupted or unanswered sync times out and resumes. Full disks, cut-off uploads and phone reinstall are tested. Left: the hardware cycle.

### Operating notes

- **Mac away for days:** the phone keeps everything unconfirmed (about 20 MB/day). Nothing is deleted without a current receipt. Below 500 MB free the phone warns that collection is at risk.
- **Back up the Mac:** two days after the Mac confirms data, the phone deletes its copy and the Mac holds the only one. Use Settings ▸ Data ▸ Back up regularly.
- **Restore a Mac backup:** import it in Settings ▸ Data and relaunch. NOOP starts a new sync generation; on the next sync the phone re-sends what it still has. Anything the phone had already deleted and the backup lacks is listed on the phone as "may be missing on your Mac". Restoring by copying files in Finder skips this: use the import.
- **Replace the Mac:** set up NOOP, restore your backup, turn on the receiver, and pair the phone again (forget the old Mac on the phone). The new archive counts as a different archive: the phone re-sends what it holds.
- **Restore the iPhone from a backup:** NOOP data is not in iCloud or Finder backups, so the app starts empty and fetches its scores again from the Mac. Pair again if asked.
- **Replace or reinstall the phone:** unsent data on the old phone is lost unless it syncs first. Sync, then pair the new phone (Forget the old one on the Mac). The strap must be paired to the new phone.
- **Reset trust:** forget the device on both sides (Mac: Settings ▸ iPhone sync ▸ Forget; phone: Settings ▸ Your Mac ▸ Forget this Mac), then pair again with the code.
- **Return to Mac collection:** sync the phone, stop collecting on it, turn off companion mode on the Mac, and pair the strap with the Mac again. Neither device takes over the strap on its own.

## Future extension: personal API gateways

The owner may later build API gateways so other apps can pull NOOP data. Preserve that option in this sprint without shipping a gateway, exposing an internet endpoint, or adding a hosted database. The Mac archive is the natural initial data source; it must be running and reachable to serve requests. A future remote-access design is separate work and must retain the owner's cost constraints.

- Define transport-independent, versioned read interfaces for daily summaries, sleep, workouts, and bounded measurement ranges. Share domain query logic between the app, sync detail retrieval and future adapters; keep external contracts independent of SQLite table layout and internal replication envelopes.
- Return stable IDs, revisions, units, timestamps/time-zone context, provenance, algorithm versions, coverage and available detail level. Support bounded pagination and incremental reads with explicit cursor expiry/reset semantics. Consumers must be able to distinguish unavailable data from an empty result and process corrections/deletions.
- Start future integrations read-only with explicit per-client, revocable access scoped by data category. An API client cannot acknowledge archival receipt, permit phone cleanup, change strap ownership or send strap commands. Sync-peer trust does not automatically grant third-party access.
- Keep access opt-in and credentials out of logs. Decide loopback versus authenticated local-network access when implementing the adapter; internet exposure and writes require their own design. Document that data pulled into another app is then subject to that app's storage and privacy behavior.
- Avoid tying journal retention to an external consumer indefinitely. A slow consumer gets an explicit resnapshot path; it must not grow the phone outbox or block phone cleanup. Add bounded query work so bulk reads do not starve collection or sync.

Within this sprint, package 2 defines reusable record/read contracts and package 5 uses them for the summaries sent to the phone. A later gateway sprint can add an HTTP/JSON adapter and contract tests without replacing the database or collection pipeline. Do not build speculative endpoints or another general-purpose framework now.

## Delivery and verification

Small PRs in package order. Packages 1–4 are the first release (deletion off); 5–6 complete it. For each implementation PR update AGENTS §§3/5/7/8/9, run affected package and hosted tests, build both targets, and record real results. Sync tests use fake transports and temporary databases; deletion and recovery need fault-injection tests. Never use the live health database as a fixture.

Done means: no paid service; owner-accepted install; Mac does no strap activity in phone mode; old history intact; phone data deleted only after verified receipt; scores from the Mac shown on the phone, offline included; measured phone storage; documented hardware and lifecycle limits.
