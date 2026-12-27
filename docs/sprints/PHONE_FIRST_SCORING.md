# iPhone scores, Mac archives

**Owner decision, 2026-12-27.** This replaces the 2026-11-27 rules in [PHONE_MAC_ARCHIVE](PHONE_MAC_ARCHIVE.md) that the iPhone never scores and only shows static numbers from the Mac. Pairing, transport, batches and receipts there still apply.

    Strap → iPhone raw rows → DeviceScoring → 10 days of scores, sleep, workouts, chart minutes → phone screens
                  │ handed off, deleted after 10 days   ↑ settled days, profile, corrections, baseline nights
                  └────────→ Mac archive (all raw, permanent) → the same DeviceScoring → Mac screens

## Rules

1. **The iPhone calculates everything as data arrives**, with or without a Mac, using the same `StrandAnalytics` code as the Mac. There is no second implementation of any number.
2. **The Mac keeps all raw data** and calculates the same results from it.
3. **Handoff.** The phone sends new raw rows at the first connection. It keeps 10 days of raw data itself (about 19 MB a day, so roughly 200 MB). Confirmed rows older than that are deleted; unconfirmed rows never are, however old.
4. **Check before sending.** Each connection starts with `ArchiveInventory`: which of this phone's batches the Mac holds, and its newest reading. A batch the phone thought confirmed but the Mac lacks is sent again; one the Mac has without the phone knowing is marked confirmed and not resent. A batch the Mac lacks whose rows are already deleted is reported as possibly missing. The Mac writes rows and receipt in one transaction and ignores rows it has, so nothing is stored twice.
5. **Ten days.** Raw data, scores, sleep stages, workouts, detail numbers and one heart-rate average per minute stay on the phone for 10 days. A score reads from 16 h before its day, so raw data reaches that much further back (`keepFrom`). Older nights shrink to baseline inputs (HRV, resting HR, night skin temperature, sleep times), at most 120 nights. Recovery compares against up to 60 earlier days, so without them the phone could not reproduce the Mac's score. They are not shown as days.
6. **Settled days.** Deleting raises `rawFloor`. A day whose scoring window starts below it is *settled*: the phone never recomputes, blanks or deletes it. The phone shows its own result for a day it can compute and the Mac's for a settled one (just after pairing, or late strap data).
7. **Shared inputs.** After data, scores and alarms, the devices exchange `ScoringHandoff`: profile (newest edit wins), sleep corrections, workout labels, imported workouts, changed days, baseline nights and the algorithm key. Corrections and labels are edited on the Mac.
8. **Missing stays missing**, never zero. Diagnostics never contain readings or scores.
