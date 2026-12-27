# Privacy and data handling

NOOP processes strap data and imported files locally. The app has no account, cloud sync, telemetry, or WHOOP API integration. Package downloads during development are separate from runtime data processing.

## Data paths

- Bluetooth is **bidirectional**: observations arrive from the strap; the app sends connection, stream, clock and history-control commands. Hardware commands can change device state. See the [command registry](reverse-engineering/COMMAND_REGISTRY.md) and [safety matrix](reverse-engineering/SAFETY_MATRIX.md).
- Settings → Data imports user-selected WHOOP ZIP/folder exports and exports/restores database backups. User-directed exports can leave the app's container; NOOP does not upload them.
- NOOP imports only WHOOP exports; there is no Apple Health import.

## Local storage

`Apps/Strand/Collect/StorePaths.swift` resolves `OpenWhoop/whoop.sqlite` beneath Application Support. Sandboxed builds resolve that location inside the app container. SQLite may use WAL/SHM sidecars. Preferences/profile settings also use UserDefaults, and raw historical archives have their own collection code; the database is not the only local artifact.

The database is not application-encrypted. Backups, captures, and exports may contain sensitive biometric data and identifiers. Keep them out of commits and shared diagnostic reports unless sanitized: `.gitignore` blocks databases, WHOOP exports, new Bluetooth captures, signing files and crash reports. In tests, docs and comments use invented dates and places, never when the wearer slept, trained or travelled. Database restore replaces the local database and requires relaunch; it is not a merge or a complete backup of all app preferences.

## App configuration

The checked-in entitlements enable the App Sandbox, Bluetooth, and user-selected file read/write access. Since #79 they also grant `com.apple.security.network.server`: NOOP listens on the local network (TCP 47800) only while the user has turned on Settings ▸ iPhone sync ▸ Receive from iPhone, and only paired iPhones get past the first message. There is no network client entitlement and nothing is sent to the internet.

The iPhone keeps 10 days of raw data and scores, out of iCloud and Finder backups; the Mac keeps everything. Its Diagnostics log and exported report hold no readings or scores.

The iPhone's sync log (times, triggers, the Mac's network names and addresses, error texts; no strap data or scores) goes only to the paired Mac, over the same encrypted session.

iPhone sync security (#79, `StrandSync`; tested on loopback and between the iOS Simulator and this Mac, not yet between two devices over Wi-Fi): each device keeps a long-term X25519 key in its Keychain (this device only, not iCloud). Phones pair only while the user has opened a short, single-attempt pairing window on the Mac; both screens show a 6-digit code derived from the connection, and both users must confirm it matches before either device pins the other. The handshake commits to its random key first, so a device in the middle cannot steer the codes to match. Sessions use fresh keys and authenticated encryption (ChaChaPoly) with per-direction counters; unknown or revoked devices are refused at the first message, and an altered or replayed record ends the session. While Receive from iPhone is on, the Mac answers Bonjour queries for `_noop-sync._tcp`, so other devices on that network can see that it runs NOOP and its host name, but no health data. The phone asks for that service before each sync, then tries the address the user entered, the Mac's `.local` name (sent by the Mac over the encrypted session, or derived from the computer name exchanged at pairing) and the private addresses the Mac last sent. For syncing, only the paired Mac's key is accepted, whatever the address. Pairing uses the entered address, or a Mac that answers when none is entered; the code check is what proves it is the right one. The phone also sends its time-zone history (zone names and when they changed, no location) so the Mac dates travel days correctly. The phone deletes its copy of strap data two days after the Mac confirms it (#81), so the Mac then holds the only copy: keep a local backup. `project.yml` currently disables Hardened Runtime; the development configuration is not evidence of release notarization or a completed security audit.

## Contributor requirements

Validate packet checksums, lengths, and field bounds before using decoded values. Preserve archive/XML/CSV size checks and error handling. Keep history acknowledgements consistent with persisted data and the user's strap-retention setting. Do not treat a successful hardware response as proof of a command's safety.

See [CONTRIBUTING.md](CONTRIBUTING.md) for review expectations. NOOP is independent of WHOOP and not a medical device; see [DISCLAIMER.md](../DISCLAIMER.md).
