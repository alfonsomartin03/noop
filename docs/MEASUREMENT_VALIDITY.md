# Measurement validity: specification and change report (October 2026)

Implements the first phases of [`SLEEP_RECOVERY_RESEARCH_2026-10-27.md`](archive/SLEEP_RECOVERY_RESEARCH_2026-10-27.md). Scope: make NOOP's numbers **traceable, causal, honest about missing data, and separately interpretable**. Nothing here makes any estimate more accurate against a reference. No reference data (PSG, ECG, respiratory belt, outcome measures) was used, so the right summary is **"implemented and tested," not "validated."**

Evidence labels used below:
- **Definition**: an established mathematical or measurement definition.
- **Research**: an empirical finding from cited literature.
- **NOOP choice**: a provisional engineering decision. It is configurable and unvalidated.
- **Experimental**: shown with a label and kept out of composite claims.

---

Workout detection and strain are covered separately in [WORKOUT_STRAIN_REPORT.md](archive/WORKOUT_STRAIN_REPORT.md).

## Sleep need and debt, version 3

NOOP starts with a 450-minute adult planning baseline. The profile age establishes adult eligibility. Unknown age uses the labeled adult default. [Adult sleep consensus](https://aasm.org/resources/pdf/adultsleepdurationconsensus.pdf) supplies population guidance. The 450-minute choice, debt window, and credit caps are provisional NOOP settings.

Each observation spans consecutive main wakes on the wearer's local calendar. The model requires both main sleep periods to have at least 90% known stage time and an hour of elapsed time after wake covered by the synced data frontier. Wake-to-wake spans must be 12–36 elapsed hours. It totals known sleep seconds and counts overlapping confirmed naps only once. Missed naps and gaps outside the main sleep periods can still bias the estimate.

The seven-night ledger includes the selected date when its wake is eligible. Each night's need is 450 minutes plus that day's exertion. A shortfall adds to the balance, a longer night repays up to 90 minutes, and the balance never goes below zero. Missing nights change nothing. Debt and catch-up need five covered nights. The next target adds half of the balance, at most 90 minutes, so meeting a target repays exactly the catch-up it showed. The card states the balance that would remain (`debtAfterTargetMin`, which also lets the oldest night leave the window).

Exertion uses the zone load stored for completed NOOP workouts between two main sleeps: the summed load becomes the 0–21 strain index, and minutes = 0.167 × strain², at most 70. Duration alone adds nothing. Overlapping time counts once. When less than 80 % of the workout time has heart rate, the value is a lower bound and is shown with "≥". After midnight and before sleep, the day just lived still counts, and so does a workout that ends after midnight. Sleep-goal alarms measure the night against the target set that evening and still ring by the latest time.

**The reported sequence (#107), replayed on a SQLite-backup copy on 2026-12-01.** The short night is stored under its wake date and its sleep was credited; the next day's workouts were recorded with heart-rate coverage well above the threshold. The 7 h 41 min was not the sleep target. It was the sleep-performance denominator on the following wake date's page, max(450, mean of the 14 earlier nights), which the short night had lowered and which never reads strain. The page called it a percentage "of your sleep need". Version 2 would have capped exertion and catch-up at 50 min together; version 3 asks for over two hours more than the denominator did and reports debt left afterwards. A synthetic sequence of the same shape is the regression fixture (`testShortNightThenVeryHardDay`). The denominator keeps its calculation; the app no longer shows it as a need (the Sleep detail uses the evening's target, and "usual" only without one).

**Held-out check** (`Tools/reverse_engineer/sleep_need_eval.py`, one person's WHOOP export, 371 days split by time: 222 to choose the constants, 149 held out). The reference is WHOOP's reported need, minutes: version 1 MAE 73.0 (bias −63), version 3 MAE 45.7 (bias +17), version 3 without exertion 53.8, version 3 with the old catch-up rule 54.4. Other candidates' held-out scores were seen while choosing, so this is weaker than a single blind test. The reference is another vendor's estimate and its strain index, not a health outcome. Against measured next-day values on the same export (380 days, same kind of split), prior-day strain improved held-out prediction of HRV (8.81 → 7.97 ms MAE) and resting HR (2.86 → 2.80 bpm); it did not predict next-night sleep length, and the previous night's shortfall improved none of them. So exertion has associational support, the catch-up size has only vendor agreement, and no result shows that sleeping the target improves anything.

## Recommended bedtime and wake time (`sleep-schedule-v1`)

Today and Sleep ▸ Tonight show a bedtime and wake time for the coming night. Regular timing comes first: the wake time is the anchor, either an alarm due within 24 h or the median wake time of the last 14 days' main sleeps (circular median, so times around midnight average correctly). Tonight's target (the sleep-need result above; 9 h under 18) plus expected awake time in bed (target ÷ median recent efficiency − target, bounded 10–90 min, 30 min without efficiency) gives the ideal time in bed. Bedtime then moves at most 60 min earlier than the usual bedtime in one night, and what does not fit is shown as "Short …" for later nights. A smaller target keeps the usual bedtime (up to 90 min extra in bed). Times are wall-clock minutes, so DST does not shift them. A usual time needs ≥ 5 main sleeps in the window; without them and without an alarm nothing is shown. Spread (median absolute deviation) of wake times is shown as "±".

Rationale: regular sleep timing is associated with better outcomes than irregular timing at similar duration ([Phillips et al., 2017](https://pubmed.ncbi.nlm.nih.gov/28607474/); [Windred et al., 2024](https://pubmed.ncbi.nlm.nih.gov/37738616/)), and a fixed wake time is the usual behavioural anchor for a stable rhythm. The 60-min shift cap, the 90-min extra and the efficiency bounds are provisional NOOP settings with no outcome validation.

The Mac sends these versioned optional values in the daily summary. Existing sleep-performance comparisons use their historical denominator, and WHOOP imports retain their source. Personal calibration with adequate sleep opportunity and evaluation against independent sleep outcomes remain tracked in [issue #107](https://github.com/alfonsomartin03/noop/issues/107).

## 1. Defects found and fixed

| # | Defect (verified in code) | Fix | Where |
|---|---|---|---|
| 1 | Every historical day was scored against **one baseline folded from all history**: it included the day itself and every later night. The walk ran newest→oldest. | Days are scored **oldest→newest**. Each day uses only NOOP nights dated **strictly before** it, and its own result joins the history afterwards. | `IntelligenceEngine.analyzeRecent`, `CausalBaselines`, `Baselines.causalState`, `CausalReference` |
| 2 | Baselines mixed **imported WHOOP values** (vendor aggregation) with **NOOP median-window RMSSD** through the merged dashboard rows. | A typed `MetricIdentity` (definition, unit, source, hardware, algorithm version, context, aggregation). References accept only identical identities, so WHOOP nights start no NOOP baseline. | `MetricProvenance.swift` |
| 3 | Sparse valid rows were folded as consecutive nights, so staleness never saw calendar gaps. | `causalState` inserts a missing night for every calendar day without one. `CausalReference` works in calendar days (`CalendarDay.index`, no DST dependence). | `CausalReference.swift` |
| 4 | Missing-gravity epochs were labelled **`wake`**. A session with no motion data was labelled entirely **`light`**. | `SleepState`: `wake`, `asleep` (unstaged), `light`, `deep`, `rem`, `unknown`, with a `reason`. Missing data is `unknown`. Sleep epochs without HR are `asleep` (abstention), not a default `light`. | `SleepState.swift`, `SleepStager.stageSession`, `classifyEpochs` |
| 5 | Efficiency treated unscored time as sleep, then (after #4) would have treated it as wake. | Efficiency is sleep ÷ **observed** period time, with unknown time in neither term. TST includes unstaged sleep. Stage percentages are of all sleep and don't sum to 100 when part of it is unstaged. | `SleepStager.efficiency`, `hypnogramMetrics` |
| 6 | Raw R-R table key `(deviceId, ts, rrMs)` silently **dropped a genuine second beat with the same ms value** in the same second. Reads used `ORDER BY ts, rrMs`, which **reordered same-second beats by value** and corrupted successive differences. | Migration **v10** adds `seq` (position within the second, acquisition order) with key `(deviceId, ts, seq, rrMs)`. Existing rows keep insertion order. Reads order by `ts, seq, rowid`. Duplicate records within a batch are dropped only when they physically can't fit in one second. | `WhoopStore` `Database.swift`, `StreamStore.swift`, `Reads.swift` |
| 7 | `analyzeTimed` relied on an unspecified sort for same-second beats. | Stable sort by (ts, input position). `nPairs` (RMSSD/pNN50 denominator) is reported separately from `nClean`. | `HRVAnalyzer.swift` |
| 8 | HR coverage counted **rows** as seconds, so duplicate rows inflated it. Nothing caught **duplicated or overlapping beat streams** (the standard-BLE channel and the history offload write the same device). | Coverage counts **distinct seconds**. A window is rejected when summed R-R exceeds elapsed time by > 15 % ("excess beats"). Windows mostly in `unknown` state are excluded. | `SleepVitals.swift` |
| 9 | Respiration built its time axis from R-R lengths alone, so a dropped packet was **spliced out of time**. | `RespiratoryRate.estimate(beats:)` splits the series where stamped time and summed R-R time disagree (> 2 s) or stamps jump > 3 s, and analyses one continuous run. | `RespiratoryRate.swift` |
| 10 | Inferred respiration was being fed into the legacy recovery term. That weight was fitted to WHOOP's *measured* rate. | Not passed to the legacy model. Still stored in `respRateBpm` and labelled experimental. | `RecoveryAssessor` |
| 11 | Apple Health SDNN was flattened under the generic `"hrv"` key that means RMSSD for WHOOP. It had no persisting caller, so this was latent. | Key renamed to `hrv_sdnn`, with a test that `"hrv"` is absent. | `AppleHealthAggregator.metricPoints` |
| 12 | A rule-version re-score destroyed previous algorithm outputs. | Superseded by review fix R3 below. | — |

### Review fixes (second pass)

| # | Defect in the first pass | Fix | Where |
|---|---|---|---|
| R1 | `seq` restarted at 0 in every insert batch. A second split across batches collided, and a re-save with a shifted boundary (`[a,b]`, then `[b]`) **stored `b` twice**. | Each second's incoming beats are aligned against the beats already stored for that second: an exact re-delivery adds nothing, a re-pulled overlap is trimmed, and genuine continuation beats get `seq` after the stored ones. The physical one-second rule still drops in-batch retransmissions. One ambiguity remains and is resolved toward never duplicating: an incoming group identical to stored beats counts as a re-delivery, even though at > ~120 bpm it could be a new beat of the same length. | `StreamStore.newBeats`, `insert` |
| R2 | Partial replay was not equivalent to a full re-score. A replayed day kept stale `noop.*` keys and workouts from the earlier run, and seeding trusted every stored row whatever version produced it. | `CausalReplay` is the single scoring loop. Every planned day is **replaced**: by its new result, or removed when it no longer has data. Seed rows count only through their persisted provenance. Tested: a 10-day partial replay equals the same days of a full replay. | `CausalReplay.swift`, `IntelligenceEngine.analyzeRecent` |
| R3 | Archive and recompute could fail half-way: `try?` archive, then unconditional delete, then the version was marked applied even after a failure. | `WhoopStore.writeDerived` archives (all five derived tables), deletes and writes in **one transaction**. The whole re-score is computed first. Any failure leaves previous rows untouched, and the version is marked applied only after a successful commit, so it's retried next launch. Rows older than the re-score horizon are kept with their provenance instead of being deleted. | `DerivedStore.swift`, `IntelligenceEngine.recomputeAll` |
| R4 | "24-h sleep" used an effectively unbounded window over the day's sessions only. | Exactly 86 400 s of elapsed time ending at the day's final awakening (main sleep, else the last nap), from **all** detected sessions, clipped at the window start. `observedWindowFraction` records how much of that window the data read for the day covered; below 1, `sleepMin` is a lower bound. | `SleepAccounting.sleep24h`, `AnalyticsEngine` |
| R5 | Provenance existed only in memory. | Migration **v11** adds `metricProvenance(deviceId, day, key, definition, unit, source, hardware, algorithmVersion, context, aggregation, coverage, exclusionReasons, scoringVersion)`. It's written in the same transaction as the values, for every derived key, and unavailable values carry a reason. Stored rows without readable current provenance never seed a reference. | `Database.swift` v11, `ProvenanceKey.records`, `MetricIdentity(record:)` |
| R6 | Time between stored segments was treated as observed, and `stateGrid` called it wake. | `SleepAccounting.normalized` tiles the period: gaps become `unknown` (`no segment`), and overlaps are trimmed so each second counts once. It's used by `summarize`, `hypnogramMetrics`, `SleepStager.efficiency`, `SleepVitals` and `stateGrid`. | `SleepAccounting.swift` and callers |

Preserved unchanged: median valid-window RMSSD, the lower-quartile-window resting HR, gap/rejection-aware adjacency in `analyzeTimed`, and every existing gate value.

---

## 2. Metric specifications

### Heart-rate variability and heart rate

| Metric | Inputs → units | Equation | Window / aggregation | Quality requirements (NOOP choice) | Missing → | Baseline identity | Evidence |
|---|---|---|---|---|---|---|---|
| RMSSD | accepted adjacent NN, ms | `sqrt(Σ ΔNN² / nPairs)` | 5-min window | ≥ 20 clean beats, ≥ 10 adjacent pairs. A pair needs both beats accepted, original neighbours, stamps ≤ 3 s apart | `nil` | — | Definition (Task Force 1996). Cleaning is a Malik 20 % local-median rule, **not** Lipponen–Tarvainen |
| SDNN | accepted NN, ms | `sqrt(Σ(NN−mean)² / (N−1))` | 5-min window | as above | `nil` | separate definition; never shares an RMSSD reference | Definition |
| pNN50 | adjacent pairs, % | `100 · count(|ΔNN|>50) / nPairs` | 5-min window | as above | `nil` | — | Definition |
| Nightly HRV (`avgHrv`) | window RMSSDs, ms | median of valid windows | sleep session, excluding the first 10 and last 5 min | ≥ 6 valid windows. Per window: ≤ 10 % wake **and** ≤ 10 % unknown, HR in ≥ 60 % of distinct seconds, beats ≥ 50 % of expected, ≥ 60 clean, ≥ 80 % retained, summed R-R ≤ 115 % of elapsed time | `nil` | `noopNightlyRMSSD` (`vitals-2026.10`, sleep, medianOf5MinWindows) | Aggregation is a candidate, not a validated nightly index |
| HRV distribution | valid windows | count per third of the session; `hrvTemporalCoverage` = valid ÷ all windows; `hrvSpansNight` = valid windows in ≥ 2 thirds | — | — | reported | — | NOOP choice (representativeness flag) |
| Sleeping resting HR | window mean HR, bpm | mean of the lowest 25 % of valid windows | sleep session | ≥ 6 valid HR windows | `nil` | `noopSleepRestingHR` | NOOP choice. It is distinct from overnight mean HR (`avgSleepHR`), the minimum-window HR (`minWindowHR`) and awake resting HR (not produced) |

### Respiration (experimental)

| Metric | Inputs → units | Method | Quality | Missing → | Evidence |
|---|---|---|---|---|---|
| Inferred breathing rate | timestamped R-R → breaths/min | Longest continuous run (stamp/R-R-clock drift ≤ 2 s, stamp gaps ≤ 3 s), 4 Hz resample, 10 s moving-average detrend, Hann window, Goertzel 0.15–0.40 Hz, `60 × Hz` | ≥ 30 beats, ≥ 120 s continuous, ≥ 80 % kept, peak ≥ 35 % of band power, not at the band edge. Nightly median of ≥ 6 windows | `nil` | **Experimental.** Synthetic tests only show known-frequency recovery. It has no reference validation, isn't in any recovery score, and shares no baseline with a direct respiration channel |

### Sleep accounting (`SleepAccounting`)

| Metric | Definition | Missingness / denominator |
|---|---|---|
| TST | union of all sleep states (incl. `asleep`) | `[S, S+U]` bounds from unknown time. These are **not** a confidence interval |
| 24-h sleep | union of all detected sleep in the 86 400 s ending at the day's final awakening | elapsed seconds; overlap counted once; episodes straddling the window start clipped; `observedWindowFraction` < 1 when the read window started later (a lower bound) |
| Efficiency (TIB) | `100 · TST / TIB` | `nil` without a real in-bed boundary source. NOOP has none today, so the stored `efficiency` field is the separately defined *observed sleep-period* efficiency |
| SOL | onset − attempt time | `nil` without an attempt time (never 0) |
| WASO | observed wake between first onset and final awakening | unknown time in that span reported beside it (`unknownInSleepPeriodS`) |
| Stage durations | per state | `stagedCoverage` = staged ÷ all sleep; `classifiedFractions` (sum to 1) vs `wholeSleepFractions` (sum to `stagedCoverage`) |
| Wake bouts | maximal observed-wake runs ≥ `minBoutS`, merged across sleep gaps < `mergeGapS` | never merged across unknown. **Not EEG arousals** |
| SRI | `200 · p_same − 100` over epochs exactly 86 400 s apart, sleep vs wake | only pairs where both states are known; `nil` when the valid-pair fraction is < 0.5 (NOOP choice); never clipped (−100…100). `stateGrid` marks only *worn* time outside sleep as wake |
| Bed/wake timing | circular mean, resultant length R, circular SD `sqrt(−2 ln R)·1440/2π` min | local clock per instant via `ZoneTimeline` |
| Shortfall | `max(0, target − sleep24h)`; `meetsTarget = sleep ≥ target` | `nil` when sleep is unknown. Window sums use observed days only and report completeness. Default target **7 h** (AASM/SRS adult consensus "≥ 7 h"). It is configurable and never lowered toward habitual sleep. Efficiency never enters it. No debt decay/repayment model |

### Personal references

| Reference | Transform | Center / scale | Eligibility | States |
|---|---|---|---|---|
| ln RMSSD (`ReferenceConfig.lnRMSSD`) | `ln(RMSSD / 1 ms)` | median; `max(1.4826 · MAD, 0.05)` in ln units | same identity; strictly earlier calendar days within 60 d; 5–250 ms; finite | `calibrating` < 5 prior, `provisional` < 14, `established`, `stale` > 21 d since last |
| Sleeping RHR (`ReferenceConfig.restingHR`) | identity | median; `max(1.4826 · MAD, 1 bpm)` | 30–120 bpm, rest as above | as above |
| Legacy EWMA (`Baselines.causalState`) | raw | Winsorized EWMA; mean-abs-dev × 1.253 | same identity; strictly earlier days; calendar gaps folded as missing nights | `calibrating` / `provisional` / `trusted` / `stale` (> 14 missing nights) |

All windows, floors and counts in this table are **NOOP choices**. 1.4826 (median absolute deviation) and 1.253 (mean absolute deviation) are different estimators; the two paths aren't mixed. Valid unusual nights still update the robust reference, because median/MAD tolerate them. Implausible or failed-quality values are excluded with a reason.

### Recovery (`RecoveryAssessor`)

| Component | Content | Missing behaviour | Evidence |
|---|---|---|---|
| Legacy score `legacy-whoop-fit-v1` | `RecoveryScorer` logistic; weights 0.86/0.04/(0.07 unused)/0.03 fitted to one WHOOP export | `nil` without ≥ 3 h sleep, HRV, RHR and a usable HRV baseline. **Withheld** (reason given) when \|HRV z\| > 3 on a marginal night (< 12 valid HRV windows or one third only). No population fallback | Index for continuity. Agreement with WHOOP is not validity |
| Sleep sufficiency | shortfall vs target; efficiency shown separately | `nil` sleep → unknown | Target from consensus guidance; the person's need is unknown |
| Autonomic deviation | ln-RMSSD z and RHR z vs the causal references, plus quality notes | `complete` / `partial` / `unavailable`, each with notes (`reference calibrating`, `stale`, `valid HRV windows cover only one third…`) | Signed deviations; no good/bad direction implied |
| Unusual values | \|z\| ≥ 2 in **either** direction, flagged `lowQuality` when measurement is marginal | none when unscored | NOOP choice |

Respiration inferred from the same R-R as HRV isn't counted as independent evidence, and there's no separate "stress" term. Components are persisted per day to `metricSeries` under `<device>-noop` with keys `noop.*` (not yet shown in the UI).

### Staging evaluation harness (`StagingEvaluation`)

- Epoch confusion matrix (wake/light/deep/rem), per-stage precision/recall/F1, macro-F1, Cohen's κ.
- Binary sleep sensitivity, wake specificity and κ.
- Sleep/wake coverage and stage coverage. Abstentions count as neither right nor wrong.
- Failure rate.
- Night-level TST, onset and final-wake bias, 95 % limits of agreement and MAE.
- κ 95 % interval from a **participant-level** bootstrap.
- Deterministic participant-disjoint folds.

Preprocessing must be fitted on training participants only; the harness can't enforce that.

---

## 3. Tests

| Package | Result | New |
|---|---|---|
| StrandAnalytics | 230 / 230 pass | 35 (`MeasurementValidityTests`) + 11 (`ReplayRegressionTests`: partial replay, persisted-provenance gating, 24-h clipping, implicit gaps) |
| WhoopStore | 90 / 90 pass | 15 (`RRSequenceTests` incl. split-batch ingestion, `DerivedIsolationTests`, `DerivedWriteTests`: injected-failure rollback for both write scopes, partial-replay cleanup, archive of all derived tables, provenance round trip, v11) |
| WhoopProtocol | 85 / 85 pass | — |
| StrandImport | 34 / 61 pass; aggregator 28 / 28 | 27 failures **before and after**: all are a missing `export.xml` fixture in importer/coordinator suites |
| App (`xcodebuild`, macOS, unsigned) | builds | — |

Mutation checks: removing gap normalisation fails the gap test. Removing BOTH the plan-day row filter and the plan-day provenance filter from `CausalReplay` fails the stale-row replay test. Removing either one alone doesn't, because the other still blocks the leak.

Item 12 is partly out of reach. Raw samples, imports and earlier algorithm outputs survive. **Manual corrections** don't exist as a feature yet, so there's nothing to preserve.

---

## 4. What changes for the user

- **First launch** runs store migrations v10 (rebuilds the R-R table once, a cost proportional to stored beats) and v11 (adds the provenance table). Then scoring v3 runs a full re-score that is written atomically, with previous rows archived under `-noop-v<old>`. If it fails, the old scores stay and it retries on the next launch.
- Existing NOOP rows have no provenance, so until the v3 re-score commits they don't seed baselines. Rows older than the 730-day re-score horizon are kept but never seed.
- **Recovery needs NOOP's own history.** Imported WHOOP nights no longer seed NOOP baselines, so a strap-only history needs ≥ 4 NOOP-measured nights (legacy) or ≥ 5 (autonomic component) before a score appears. Days with only an import still show WHOOP's own score.
- Recovery values shift: no inferred respiration term, causal baselines, and some nights withheld by the quality guard.
- Nightly HRV/RHR may be unavailable more often: duplicated streams, rows-not-seconds coverage, and unknown-state windows are now rejected.
- The stored `efficiency` now excludes unknown time. Hypnograms show `unknown` and `asleep` segments as gaps (the UI decoder ignores unrecognised labels). TST still counts unstaged sleep.
- **Before/after values on real data weren't measured** in this pass: no device database was read.

---

## 5. Claims that still need external data

| Claim | Needed |
|---|---|
| Sleep/wake and stage accuracy of `heuristic-quota-v1` (and of any replacement) | Simultaneous PSG and strap recordings from many participants, scored with `StagingEvaluation` |
| That the Malik 20 % rule removes artifacts without removing genuine variability | ECG-referenced beat annotations, or a Lipponen–Tarvainen reference run on the same R-R |
| Nightly RMSSD aggregation (median of windows vs other summaries) and its day-to-day noise floor | Repeated nights with ECG, plus a test-retest design |
| Inferred respiration accuracy | A respiratory reference (belt, capnography or PSG airflow) |
| Any recovery composite predicting anything | Pre-registered outcomes (morning self-report, vigilance test, standardised exercise test), compared against sleep-only, HRV-only, self-report-only and persistence baselines on future time blocks |
| A single missing beat inside a ≤ 3 s stamp gap | Device beat sequence numbers; whole-second stamps can't reveal it |

## 6. Not done here (deliberately)

- **No new stage classifier or quota removal.** Without labels, deleting the quotas would swap one unvalidated heuristic for another. The method is now named, documented as quota-constrained, abstains without cardiac data, and the evaluation harness is ready for when labels exist.
- **No morning check-in UI.** The `journal` table could hold it, but the screen work is out of scope for a measurement-repair pass.
- **SRI isn't wired into the app.** It needs a multi-day worn-time grid (`stateGrid` exists). It is only meaningful with daytime wear.
- **Components aren't surfaced in the UI** yet. They're persisted as `noop.*` metric series.

## 7. Next highest-value validation experiment

**A paired overnight recording study: NOOP strap plus a chest-strap ECG, then in-lab or home PSG.**

1. **Phase A (no lab):** 10–20 people, 5+ nights each, recording the strap (raw R-R and gravity) alongside a chest-strap ECG R-R logger (e.g. Polar H10).
   - Compare per-window and nightly RMSSD, RHR and beat coverage, with bias and limits of agreement per participant.
   - Quantify artifact-filter performance against ECG beats.
   - Estimate the night-to-night noise floor of ln RMSSD; it replaces the placeholder 0.05.
   - This needs only consumer hardware and gives the HRV pipeline its first reference.
2. **Phase B:** add PSG for 2+ nights per participant (at least 30 people, varied ages, skin tones and sleep quality). Export 30-s reference epochs and score `heuristic-quota-v1` with `StagingEvaluation` in participant-held-out folds. Report sleep sensitivity, **wake specificity**, κ with participant-clustered intervals, TST/WASO bias, and stage coverage.
3. Both phases need informed consent and an ethics review for any recruitment beyond the developer.

## Custom heart-rate zones (`zones-display-v1`, #113)

Users can replace the automatic %HRmax zones with five lower cutoffs in whole BPM (strictly increasing, 40–240). Below the Zone 1 cutoff is unzoned, a reading exactly on a cutoff is in the higher zone, and Zone 5 has no upper limit (readings above HRmax stay in Zone 5). Custom cutoffs do not move with age or HRmax; an invalid stored value falls back to automatic.

Custom zones are for **classification and display only**: live zone, day and Strain-detail zone time, Activity trends and the phone summary's zone minutes. Fitted load, strain, workout detection, sleep-need exertion and energy keep the calibrated %HRmax bands, so editing cutoffs never changes a score or past fitness by relabelling. Each scored day and session stores its supported seconds per BPM (`LoadSummary.bpmHistogram`, load version `cardio-load-awake-2026.12`), and display zones re-bucket that histogram with the day's own HRmax snapshot. A day scored before histograms existed is shown as not available in custom zones rather than mixed with the automatic split; scoring version 6 back-fills every day. A scheme change revises the phone's daily summaries through the existing revision path.
