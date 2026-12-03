# Workout end evaluation (#112)

**Status: protocol frozen 2026-12-03, before any labels were collected or any candidate was written.** Changing a rule
below after labels exist needs a dated amendment that says why, and the holdout result must then be reported under both
the original and the amended rule.

Goal: end a detected activity closer to when the wearer actually stopped, without cutting real sessions short or
splitting/merging them. Evidence comes from the wearer's own labelled sessions, replayed on a local SQLite-backup copy.
No health data, labels or per-session output is committed; only aggregate numbers and synthetic fixtures.

## 1. What a workout end is

- **Reference end** = the moment the wearer stopped the planned exercise as performed. A cooldown that was part of the
  session (an easy jog or spin the wearer counted as the workout) is inside it. Walking home, showering, stretching
  afterwards and ordinary movement are outside it.
- **Reference start** = when the planned exercise began (warm-up included when it was part of the session).
- A session interrupted and resumed (stop-and-resume) is **one** reference when the wearer considers it one session,
  with the break inside it; otherwise two.
- The labels record whether a cooldown was included (`cooldown`: `included` / `none` / `unsure`).

## 2. Labels

Collected with the blind sheet (`Tools/strain_replay` → `workout_end sheet`), which lists only each detected session's
date and approximate start, never its end or duration. The wearer fills in the stop time **from a source**, before seeing
NOOP's end. Missed sessions are added as new rows.

| Confidence | Source | Used in |
| --- | --- | --- |
| `timestamped` | device/app log, route file, photo or message time stamp | primary analysis |
| `note` | contemporaneous note written within ~1 h | primary analysis |
| `recalled` | remembered later | reported separately, never used to choose a candidate |
| `proxy` | inferred from another signal (e.g. steps stop) | reported separately |
| `unlabelled` | no end given | excluded; counted |

Labels live only in `.local/workout-labels/` (ignored by git).

## 3. Matching and metrics

- One-to-one matching, highest overlap first. A detected session matches a reference when it covers **≥ 50 % of the
  reference** (coverage, not IoU, so a late end does not by itself prevent a match). Each side is used once.
- **Signed end error** = detected end − reference end (positive = late), seconds.
- Reported per split and per confidence group:
  - median signed end error and its 90th percentile (late tail);
  - **premature-cut rate**: matched sessions whose detected end is more than **120 s before** the reference end;
  - share within ±180 s of the reference end;
  - median absolute onset error;
  - precision, recall (matched / references), sessions detected without a reference;
  - **fragmented** references (≥ 2 detections overlap) and **merged** detections (overlap ≥ 2 references);
  - counts: references, matched, missed, plus every case listed as uncertain or insufficient.
- Gaps and dataset truncation are not stops: a reference whose end falls in unsynced time, or after the last synced
  sample, is reported as `truncated` and left out of the end-error metrics.

## 4. Split

- Confident references (`timestamped` + `note`), in chronological order of reference start: the first **60 %** is the
  tuning set, the last **40 %** the holdout. The split is fixed when the label file is first delivered, and new labels
  are appended to the holdout only.
- The holdout is scored once per candidate decision. Tuning-set runs may be repeated.
- Fewer than **10 confident holdout references** → the result is reported as **insufficient evidence** and nothing ships.

## 5. Release rule for a candidate (all must hold on the holdout)

1. 90th-percentile signed end error reduced by **≥ 5 min** versus the baseline (current detector).
2. Median signed end error closer to 0 than the baseline's.
3. Premature-cut rate **≤ baseline + 5 percentage points** and **≤ 15 %** absolute.
4. Fragmented + merged count not higher than the baseline's.
5. Recall not lower than the baseline's by more than one reference.

A candidate that fails any rule is not shipped; its numbers are still reported.

## 6. Strata reported (no thresholds; for understanding failures)

Activity type, intentional cooldown, rests/intervals inside the session, stop-and-resume, ordinary movement right after
the session, wear removal, missing samples, below-threshold continuous effort, and low-wrist-movement activities (cycling,
strength). 5.0 walking/running evidence is used only as corroboration.

## 7. Baseline and stage diagnostics

The baseline is the detector at `episode-detector-2026.11-trim`: 60-s trailing median, entry at 50 % HRmax with exit 5 bpm
below it, 5-min pause bridge, 25-min long-effort join, raw-HR edge trim. For each detected session the replay prints which
stage set the end (raw run exit, bridge, long join, edge trim) and the tail from the last sustained effort to the end, so
late ends can be attributed before any candidate is designed.

## 8. Implementation acceptance (after a candidate passes §5)

Version the detector in incremental scoring; after replay check no duplicate sessions, labels/RPE/strength rows stay
associated when boundaries move, session metrics are recomputed, post-activity HR stays in the day without double-counting,
and Mac workout detail plus daily summaries are correct.
