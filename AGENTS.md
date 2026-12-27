# Working on NOOP

Start with `git status --short`. Preserve unrelated work. Pick the row for the product request, open the owning symbol and its test, then follow consumers only if their contract changes.

| Product request | First production symbol | Focused test and route |
| --- | --- | --- |
| HRV source label, recovery baseline or score | `RecoveryDetailView.hrvCaption`, `Repository.fieldReading`, `RecoveryScorer` | `FieldProvenanceTests` · [Recovery](docs/owners/Recovery.md) |
| Sleep detail copy, tonight’s target or wake time | `SleepDetailView`, `SleepTargetCard`, `SleepNeed.estimate`, `SleepSchedule.recommend` | `SleepNeedTests` · [Sleep](docs/owners/Sleep.md) |
| Navigation, links, Back, shortcuts, selected day | `AppRouter`, `RootView`, `DomainPage` | `NavigationTests` · [Architecture](docs/ARCHITECTURE.md) |
| iPhone screens, tabs, selected day | `PhoneRootView`, `PhoneNav`, `ScoreIndex` | `ScoreIndexTests`, then build StrandPhone · [Phone contract](docs/sprints/PHONE_FIRST_SCORING.md) |
| Scoring on the iPhone, 10-day retention, handoff to the Mac | `PhoneScoringModel`, `DeviceScoring.runOnPhone`, `PhoneOutbox.sync`, `ScoringHandoff` | `DeviceScoringTests`, `PhoneDayStoreTests`, `ScoringHandoffTests` · [Phone contract](docs/sprints/PHONE_FIRST_SCORING.md) |
| Custom zones, steps, walking, workout load | `StrainDetailView.zoneCard`, `ActivityCoverage`, `HRZoneScheme` | `CustomZonesTests` · [Strain](docs/owners/Strain.md) |

## System map

- Mac composition lives in `Apps/Strand/Screens`: Today, the Recovery / Sleep / Strain pages (`DomainPages`), Health, Scores, Highlights, Settings. `App/AppRouter.swift` owns the selected day, Back history, the trend window, ⌘1–7 / ⌘, / ⌘[ and the alarm and live sheets; check `NavigationTests` when changing a link. Feature views and domain reads live in `Apps/Strand/Features`. `Data/Repository.swift` coordinates store access, launch prewarming and refresh. Shared UI primitives live in `Apps/StrandDesign`.
- Strap → `Apps/Strand/BLE` and `Collect` (both app targets) → `Backend/WhoopProtocol` → `Backend/WhoopStore`. Backfiller persists history and cursor before acknowledging. Check HistoryAckGateTests and RawHistoryArchiveTests for delivery changes. See [protocol](docs/PROTOCOL.md), [hardware evidence](docs/reverse-engineering/EVIDENCE_MATRIX.md) and [command safety](docs/reverse-engineering/SAFETY_MATRIX.md).
- Imports use `Backend/StrandImport`. Backup/restore uses Mac `Data`. Run ImportCoordinatorTests for mapping and MigrationTests for new migrations. Preserve previously stored rows. Run tools on a SQLite backup copy.
- Both devices score with the same `Backend/StrandAnalytics` code (`DeviceScoring`). The phone holds the strap link (also in the background), scores as data arrives, keeps 10 days, runs the alarms and controls strap settings. The Mac archives all raw data and scores it too. The phone hands raw batches over through `Apps/StrandSync` (`PhoneOutbox`), then trades profile, corrections and settled days (`ScoringHandoff`). Raw rows leave the phone only once the Mac confirmed them and no kept day needs them. Check SummaryStoreTests and ScoreHistoryTests when changing optional keys, missing values or day labels, and PhoneOutboxTests for replay. [Phone contract](docs/sprints/PHONE_FIRST_SCORING.md)
- Sleep owns the sleep-goal target. `Apps/Strand/Alarm/AlarmController.swift` owns delivery. It runs on the device with the strap link (`onDuty`): the iPhone while it collects, otherwise the Mac. The other one mirrors the list. Test delivery with `AlarmControllerTests`; build StrandPhone too. [Historical hardware limits and diagnostic switches](docs/archive/2026-12-03-runtime-reference.md)

## Verify the change

Use `swift test --package-path Backend/StrandAnalytics --filter SleepNeedTests` (substitute the owning package and suite). For app changes run `xcodegen generate`, then `xcodebuild -scheme Strand -destination platform=macOS -only-testing:StrandTests/SleepNeedIntegrationTests test`. Build shared collection changes in StrandPhone too. [Build, signing and test instructions](docs/BUILD.md)

The target map is [project.yml](project.yml). Package dependencies live in each Package.swift. List the current file inventory with `git ls-files -co --exclude-standard | sort -u`. Probe tools live in Tools. Python fixture checks use `python3 -m unittest discover -s Tools/whoop_re` or `Tools/reverse_engineer`.

Update only the guide affected by a change to ownership, a contract, routing or verification. Report what ran, fixture results, and any outstanding device checks. Source and tests take precedence. After a confirmed merge, remove its clean worktree and local branch. Check the host’s merged PR state before removing the remote branch.

## Push early

Name branches for the work, such as `fix/sleep-target` or `workflow/task-routing`. Never create or push a branch whose name contains `codex` (case-insensitive) or references any AI system, model or assistant. Check the local branch and remote destination before pushing. If a generated name violates this rule, rename your own topic branch and set an explicit compliant upstream.

Commit and push each coherent, verified change to its relevant branch as soon as is reasonable; don't let finished work pile up locally. Push work that is unfinished or not yet verified to its topic branch, not to `main`. Stage only your own changes and check them for personal data first.

## Release

Publish a GitHub release without being asked once a verified change that users of either app would notice is on `main`. Group related changes that land together. Docs, tests, tools and refactors alone get none.

Count up from the highest existing `v*` tag (`git fetch --tags`, then `git tag --sort=-v:refname | head -1`), never from memory. Raise one part by one and reset the parts after it:

| Part | When | Example |
| --- | --- | --- |
| Patch | Fixes only | 3.1.0 → 3.1.1 |
| Minor | New or changed features | 3.1.1 → 3.2.0 |
| Major | A change in what the apps are for, or one that breaks existing data or setups | 3.2.0 → 4.0.0 |

1. Set `MARKETING_VERSION` and raise `CURRENT_PROJECT_VERSION` by exactly one in [project.yml](project.yml), in the release's pull request. Both apps share them.
2. After the merge, build and package from `main` as in [Release build](docs/BUILD.md#release-build): ad-hoc signed, no personal data.
3. Create tag `vX.Y.Z` on that commit with `NOOP-X.Y.Z.dmg`, titled like the last release. The notes say what changed, how to install, what wasn't checked on hardware, and the disk image's SHA-256. Check the published checksum.

Never reuse or move a published tag, or replace its disk image: fix a bad release with the next patch. If tests fail or a migration wasn't tried on a database copy, don't release; say what is missing.
