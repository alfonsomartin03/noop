# Build and test NOOP

The Xcode schemes are `Strand` for macOS 13+ and `StrandPhone` for iOS 17+. The built product is `NOOP.app`. Package manifests use Swift tools 5.9. Use Xcode with a compatible Swift compiler and install XcodeGen before generating the project.

## Local development

From the repository root:

```sh
xcodegen generate
open Strand.xcodeproj
```

Choose **Strand → My Mac**. `project.yml` is the project definition. `Strand.xcodeproj` is generated and Git-ignored; regenerate after adding app sources or changing configuration.

For development signing, copy `Local.xcconfig.example` to `Local.xcconfig` and replace its example team ID. `Signing.xcconfig` includes this ignored local file. A stable development signature helps preserve Bluetooth permission across builds. Keep personal signing details out of commits.

The initial dependency resolution requires access to GRDB.swift and ZIPFoundation. Runtime app data processing is local. Hardware pairing/collection requires Bluetooth permission and a compatible strap; builds and pure package tests do not require a strap.

## Verification commands

```sh
swift test --package-path Backend/WhoopProtocol
swift test --package-path Backend/WhoopStore
swift test --package-path Backend/StrandAnalytics
swift test --package-path Backend/StrandImport
swift test --package-path Apps/StrandDesign
swift test --package-path Apps/StrandSync
python3 -m unittest discover -s Tools/whoop_re -p 'test_*.py'
```

Unsigned local build check:

```sh
xcodebuild -project Strand.xcodeproj -scheme Strand \
  -destination 'platform=macOS' -derivedDataPath /tmp/noop-derived \
  CODE_SIGNING_ALLOWED=NO build
```

Hosted app tests (with local signing configured as needed):

```sh
xcodebuild -project Strand.xcodeproj -scheme Strand \
  -destination 'platform=macOS' -derivedDataPath /tmp/noop-derived test
```

The generated test action sets `NOOP_TEST_HOST=1`; `AppEntry` uses a bare process so tests do not start normal BLE collection or open the live store. Do not remove that isolation. It builds the `Debug-Test` configuration, whose bundle ID `com.noopapp.noop.tests` gives the tests their own settings and container instead of the installed app's. The Keychain isn't separated by bundle ID: tests use an in-memory `TrustStore` or a service name of their own. Without a development team, `CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO` runs the hosted tests ad-hoc signed.

`StrandDesign` snapshot tests render PNGs for visual review when `STRAND_SNAPSHOT_DIR` is set (otherwise they skip):

```sh
STRAND_SNAPSHOT_DIR=/tmp/noop-snapshots swift test --package-path Apps/StrandDesign
```

## iPhone companion

`StrandPhone` is an iOS 17 app target (bundle `com.noopapp.noop.phone`). It pairs with the Mac (Mac: Settings ▸ Sync & data ▸ iPhone sync ▸ Receive from iPhone, then Pair iPhone; phone: tap Pair with Mac, then confirm the same code on both), finds the Mac on the local network by itself (Bonjour, `_noop-sync._tcp`; allow Local Network on both devices), sends its raw data and shares profile, corrections and older days (a sync starts right after pairing). It calculates its own scores, with or without a Mac, and keeps 10 days. It uses the strap only after you tap Strap ▸ Connect strap (turn on companion mode on the Mac first and pair the strap with the iPhone). From then on alarms, heart-rate broadcast and battery alerts are on the iPhone; it takes over the Mac's alarms at the first sync. The `bluetooth-central` background mode keeps the link while the app is not on screen. It syncs by itself when NOOP opens, when the iPhone joins Wi-Fi (if iOS has suspended NOOP, at the strap's next report, about every 10 minutes), during and after each strap download, and at a later strap report after a failed try (`AutoSync`). While it is on screen it retries within seconds. One connection serves a whole strap download, and the last sync stays connected until the Mac has scored what it got. The iPhone also sends a log of its sync attempts; the Mac keeps it as `iphone-sync.log` next to its store. After an iPhone restart, or after swiping NOOP away in the app switcher, open it once.

Simulator check without a second device: run the Debug Mac app on a database copy with `NOOP_FIXTURE_STORE=<copy> … -noop.fixture.syncPair YES` (receiver on, pairing auto-accepted), then in the simulator app enter `127.0.0.1` under Settings ▸ Help ▸ Mac address and pair. A phone launched with its own `NOOP_FIXTURE_STORE` never syncs unless you add `-noop.fixture.sync YES`, and then only with the address you typed, so test rows can't reach your real Mac archive; `-noop.demo YES` shows made-up pages without network, Bluetooth or a store (`-noop.demo.setup welcome` for the first run, `-noop.demo.settings mac` for a Settings page, `-noop.demo.strap ready|low|charging|downloading|away|finding|pairing|denied|lost|stuck`, `-noop.demo.sync 0…1` and `-noop.demo.notices ask|denied` for states). While the installed app is running, add `-noop.fixture.syncPort 47801` and enter that port too.

```sh
xcodegen generate
xcodebuild -project Strand.xcodeproj -scheme StrandPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath /tmp/noop-phone build
```

On your iPhone with a free Apple ID: connect the phone, turn on Developer Mode (Settings ▸ Privacy & Security), open `Strand.xcodeproj`, pick the `StrandPhone` scheme and your phone, and Run. Signing uses the team in `Local.xcconfig`. If Xcode says the bundle identifier is not available, set a unique `NOOP_PHONE_BUNDLE_ID` there and keep it: iOS treats another ID as a new app. Then trust the developer profile on the phone (Settings ▸ General ▸ VPN & Device Management). A free team's install expires after 7 days; run again from Xcode to renew.

## Fixture launch

To inspect or time the real app against a **copy** of a database, without Bluetooth:

```sh
sqlite3 "file:<path to whoop.sqlite>?mode=ro" ".backup /tmp/noop-copy.sqlite"
xcodebuild -project Strand.xcodeproj -scheme Strand -configuration Release -destination 'platform=macOS' \
  -derivedDataPath /tmp/noop-derived CODE_SIGNING_ALLOWED=NO SWIFT_ACTIVE_COMPILATION_CONDITIONS=NOOP_DIAGNOSTICS build
NOOP_FIXTURE_STORE=/tmp/noop-copy.sqlite /tmp/noop-derived/Build/Products/Release/NOOP.app/Contents/MacOS/NOOP \
  -noop.onboarded YES -scoringVersionApplied 5
```

Fixture launches need a diagnostic build: Debug, or Release with `NOOP_DIAGNOSTICS` as above (a plain Release build ignores `NOOP_FIXTURE_STORE`).

With `NOOP_FIXTURE_STORE` set, `StorePaths` returns that file, no CoreBluetooth manager is created (nothing scans, connects or sends a command), and the app prints `[perf] launch-to-content` and `[perf] repository refresh` timings to stderr. Fixture-only arguments: `-noop.fixture.tab trends|settings` opens on a destination; `-noop.fixture.live YES` opens the live-strap sheet; `-noop.fixture.battery cycle` plays synthetic idle → charging → full → disconnected battery states (8 s each) through the real battery surfaces, and `-noop.fixture.battery charging` holds a charging reading. The copy is opened read-write and can be migrated or re-scored; discard it afterwards. Companion mode and iPhone sync start with empty settings of their own (add `-noop.companionMode YES` to see companion mode); other preferences, such as profile and alarms, are still those of a signed app with the same bundle ID. An unsigned build is not sandboxed, so it keeps its preferences in `~/Library/Preferences/com.noopapp.noop.plist`, apart from the sandboxed app's container.

## Release build

`LaunchMode.diagnostics` is true only in Debug (or with `NOOP_DIAGNOSTICS`). A plain Release build compiles out the
test host (`NOOP_TEST_HOST`), fixture launches and `[perf]` timings, the connection log and its unified-log lines,
sync-processing log lines, ops-counter files, live R–R evidence archiving, raw capture and research capture (its
Settings row is hidden). Undecodable history is still archived (`OpenWhoop/undecoded-history`): it protects data.

```sh
xcodegen generate
xcodebuild -project Strand.xcodeproj -scheme Strand -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath /tmp/noop-release ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
strip -S /tmp/noop-release/Build/Products/Release/NOOP.app/Contents/MacOS/NOOP   # local file paths
codesign --force --sign - --entitlements Apps/Strand/Resources/Strand.entitlements /tmp/noop-release/Build/Products/Release/NOOP.app
Tools/release/make_dmg.sh /tmp/noop-release/Build/Products/Release/NOOP.app <version>   # NOOP-<version>.dmg
```

The disk image holds `NOOP.app` and an Applications shortcut: users open it and drag NOOP onto Applications.

Published builds are ad-hoc signed: an Apple Development signature would put the developer's Apple ID email in the app. After an update macOS may therefore ask again for Bluetooth, app data or keychain access (until it is allowed, Settings ▸ Sync & data says the paired iPhones can't be read; the pairings are kept), and Gatekeeper may require approval in System Settings ▸ Privacy & Security. GitHub distributes the Mac DMG. The companion iPhone target builds from the same source and uses Xcode for development installation. The 1.0 maintenance branch is `release/1.0`.

## Diagnostic tools

| Tool | Purpose |
| --- | --- |
| `Tools/perf_probe` | Release-mode timings of store reads and scoring |
| `Tools/strain_replay` | Compare current scoring against stored NOOP results |
| `Tools/whoop_re` | Python decoder and protocol fixture tests |
| `Tools/ble_probe` | macOS BLE investigation; read the protocol safety docs first |
| `Tools/reverse_engineer` | Analysis of user-provided WHOOP export summaries |

Read each tool's source header for its actual arguments. `perf_probe` and `strain_replay` must use a **database copy**, because store initialization can migrate it. Use an exported database backup, and keep any WAL sidecars supplied by the export. Never benchmark or experiment against the user's live store.
