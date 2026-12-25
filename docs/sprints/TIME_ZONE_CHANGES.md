# Plan: processing data across a time zone change

**Status (2026-12-23): steps A–F built and covered by automated tests. Not yet tried on a real trip, a real strap or two physical devices.**

Strap data is UTC seconds and never needs converting. What a zone change affects is which **day** a reading belongs to, which **clock** a night is judged against, and **when** NOOP notices the move. `ZoneTimeline` (StrandAnalytics) already logs zone changes; this plan makes every step after it consistent.

## Problems found

| # | Problem | Effect |
| --- | --- | --- |
| 1 | `dayRange` used one zone (at 12:00 UTC) for both ends of a day, while `dayString` used the zone at each instant | Flying east, hours counted in two days' strain. Flying west, hours counted in no day |
| 2 | Flying west can turn the date back, so a finished day reopened after the next one had started | A day's readings were not one continuous span |
| 3 | Usual sleep time, night/nap labels and grouping used the Mac's current zone for every past night | After a long trip, normal nights looked like daytime sleep |
| 4 | A zone change started nothing: scores waited up to 15 minutes, alarms kept the old zone's instant, some screens kept the launch zone until restart | Alarm at the wrong time; wrong "today" |
| 5 | Only the Mac's zone was known | With the Mac at home and the iPhone collecting, the whole trip was filed on home time |
| 6 | A date that stops existing (crossing the date line east) kept its stored score | Stale row on a day that never happened |

## Rules

1. **A day starts the first time the wearer's clock reaches that date, and lasts until the next date starts.** Days are back to back: every second is in exactly one day. Flying east shortens the travel day; flying west lengthens it (hours lived twice stay in the later date). A date skipped at the date line has no range and no score.
2. **A night is judged on the clock it was slept on**, including the usual sleep time learned from past nights.
3. **The most recent zone change wins, whichever device saw it.** The iPhone travels with the wearer, so its changes count even when the Mac stays home. A Mac that never moves logs nothing, so it cannot override the phone.
4. **A zone left again within an hour for the previous one is ignored** (a wrong automatic guess, or a zone changed to check something).
5. **A change re-scores only the days whose boundaries moved**, through the scorer's existing `range` reason, plus days whose baselines depend on them.
6. **Alarms and check-in reminders keep their wall-clock time** in the new zone.

7. **Each day is shown on one clock: the last one the wearer was on that day** (`ZoneTimeline.displayZone`). After landing, the whole current day reads in the new local time, including the sleep and workouts before the change. Earlier days keep their clock. This is display only; rule 2 still decides labels and habit.

## Work

| Step | Where | Proof |
| --- | --- | --- |
| A. Back-to-back days, ignored brief zones, merged phone changes, change notice | `ZoneTimeline` | `ZoneTimelineTests` |
| B. Per-night clocks for usual sleep time and labels | `SleepSessions`, `AnalyticsEngine` | `SleepSessionClassifierTests` |
| C. Remove dates that no longer exist; find short days; read limits for long days | `IncrementalScorer` | `IncrementalScorerTravelTests` |
| D. iPhone logs its zone and sends it with the score request (optional field, older apps ignore it) | `StrandSync`, `StrandPhone`, `MacSyncService` | `TransportTests` |
| E. React at once: alarms, reminders, scores, screens | `AppModel`, `AlarmController` | `AlarmControllerTests` |
| F. Day labels, chart ticks and past clock times independent of the launch zone | `DayKey`, `DayTimeAxis`, screens | `DayTimeAxisTests`, `NavigationTests` |
| G. One display clock per day | `ZoneTimeline.displayZone`, screens, `SummaryDetailBuilder` | `ZoneTimelineTests`, `DayTimeAxisTests` |

## Limits

- A change is stamped when a device notices it, not when the plane lands. Until the Mac or iPhone app is open in the new zone, readings stay on the old clock.
- A long westward day can hold two nights that end on the same date. One is the main sleep; the other is labelled a nap and still counts toward 24-hour sleep.
- Travel days older than the 21-day scoring window keep their stored scores until a full re-score.
- The zone log is in app preferences, not in the database backup.
- Alarm history shows past alarms in the current zone.
- With the Mac at home and the iPhone away, the Mac's own alarms still follow the Mac's zone.
