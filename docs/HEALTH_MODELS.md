# Health page models (issue #14)

What the Health page computes, from which inputs, and why some estimates stay off. Code: `Backend/StrandAnalytics/Sources/StrandAnalytics/HealthMonitor.swift` (analytics), `Apps/Strand/Screens/HealthPageView.swift` (presentation). Unit tests (`HealthMonitorTests`) check logic only. They are **not** clinical validation.

## Inputs NOOP actually has

| Input | NOOP (strap) | WHOOP import | Notes |
| --- | --- | --- | --- |
| Resting HR, HRV (RMSSD) | nightly, `DailyMetric.restingHr`/`avgHrv` | nightly | |
| Respiratory rate | nightly `respRateBpm` | nightly | |
| SpO₂ | nightly `spo2Pct` where the strap reports it | nightly | wrist SpO₂ is less precise than a fingertip oximeter |
| Skin temperature | nightly **change** from baseline (`skinTempDevC`, WHOOP 5.0 only, `skin-temp-night-v2`) | **absolute °C** | different quantities; imported skin temp is not compared with NOOP's |
| Continuous HR | yes (`hrSample`) | no | used for the activation timeline |
| Accelerometer | raw gravity samples (no validated activity model) | no | |
| Age, sex, height, weight | profile (user-entered) | — | |
| Blood biomarkers, VO₂max test, waist circumference, questionnaires | **no** | no | |

## Biological age / healthspan — **unavailable**

Models reviewed (references under *Sources* below; DOIs resolved 2026-11-13, numbers quoted from the papers' abstracts as recalled — read the paper before relying on a figure):

- **Klemera–Doubal method** (Klemera & Doubal, 2006): combines several biomarkers regressed on age. Validated versions use blood chemistry, lung function and blood pressure. NOOP has none of the blood or spirometry inputs.
- **PhenoAge** (Levine et al., 2018): chronological age plus nine blood biomarkers (albumin, creatinine, glucose, CRP, lymphocyte %, MCV, RDW, alkaline phosphatase, white-cell count). It needs lab results.
- **Epigenetic clocks** (Horvath 2013; GrimAge; DunedinPACE, Belsky et al. 2022, the source of "pace of aging"): these need DNA methylation from blood or saliva.
- **Fitness age** (Nes et al., 2011, HUNT Fitness Study non-exercise VO₂peak model): estimates VO₂peak from age, sex, waist circumference, resting HR and a physical-activity index, then maps it to an age. It's the closest fit for the inputs NOOP collects. NOOP doesn't collect waist circumference or the activity questionnaire, and the model was calibrated on a Norwegian adult population. **Dependency:** if both inputs are added with a faithful port of the published equations and population limits, this is the candidate. It's a fitness-age estimate, not biological age.
- **Vendor ages** (e.g. WHOOP's age/healthspan features): these are proprietary and NOOP can't reproduce or validate them. NOOP doesn't claim parity with them.

Decision: `BiologicalAgeModel.version = nil`. The hero shows chronological age from the profile, "estimate unavailable", "pace of aging: needs an age model" and the missing inputs. NOOP never synthesizes missing biomarkers or shows a wellness score labelled as biological age.

Researched decision (issue #16, 2026-11-13): **stays unavailable.** What each candidate needs and NOOP lacks:

| Model | Required inputs | NOOP has | Missing |
| --- | --- | --- | --- |
| Klemera–Doubal | a panel of age-related biomarkers (published versions: blood chemistry, blood pressure, lung function) + a reference population | age | every biomarker, reference data |
| PhenoAge | age + 9 blood biomarkers | age | all 9 lab values |
| Horvath / GrimAge / DunedinPACE | DNA methylation array | — | the assay |
| HUNT non-exercise VO₂peak → fitness age | age, sex, waist circumference, resting HR, self-reported activity index; age/sex reference table | age, sex, resting HR (sleep-derived, a different protocol) | waist, activity questionnaire, reference table |

No subset of NOOP's inputs (age, sex, height, weight, sleep-derived HR/HRV, respiratory rate, skin-temperature deviation) is a published, validated biological-age model. A fitness estimate is **not** substituted for it.

Issue #16 re-review: still unavailable. The VO₂max estimate below is a *fitness* measure, not biological age, and no fitness-age mapping is shown because the published age/sex reference medians (HUNT) and waist/activity inputs are not in NOOP; the hero keeps its unavailable state.

> **Replaced on the Health page (#115, 2026-12-03):** the hero now shows the Fitness Scale ([FITNESS_SCALE.md](FITNESS_SCALE.md)): inputs, coverage and state, no number until its validation gate passes. Functional age is no longer shown; this section and its analytics stay as the #49 record.

## Functional age and pace (issue #49, `noop-functional-age-v1-groups`, shown on the Health page, **experimental**)

Lane chosen by the owner (2026-11-18): a **wearable functional-age** estimate in the hazard-equivalent ("effective
age") framework. It is not lab biological age, not fitness age, and not WHOOP numerical parity. Code:
`StrandAnalytics/FunctionalAge.swift`.

Implemented and unit-tested (synthetic only):

- **Risk → years:** `ageImpactYears = ln(HR) / 0.1` (WHOOP 2025 Healthspan white paper p. 12; hazard-equivalent age
  per Spiegelhalter 2016). The 0.1 log-hazard/year slope is a population approximation.
- **Pace:** `pace = 1 + (D_projected − D_current) / H`, with `H` taken from the real dates (mean Gregorian year), so
  stable inputs give exactly 1.0× and chronological aging counts once. The raw value is kept; clamping is a display
  choice.
- **Chronological age:** continuous from a birth date, with no step on birthdays. The Profile still stores an
  integer age; a birth date is needed before release.
- **Gate:** `evaluate(inputs:chronologicalAge:)` returns `.unsupported` with every reason (missing age, unverified
  parameters, sparse inputs, refused derived inputs) while `numericRelease == false`. It never returns a number.
- **Input policy:** a value derived from other contributors is refused. The HR-ratio VO₂max (`vo2-hr-ratio-v1`) is
  15.3 × HRmax / RHR, a function of age and RHR, so it would count them twice. Sparse coverage is reported as
  coverage, never imputed as zero.

**Parameter manifest v0 (marginal associations, all-cause mortality; checked 2026-11-18):**

| Contributor | Contrast | HR (95 % CI) | Source | Status |
| --- | --- | --- | --- | --- |
| Resting HR | +10 bpm | 1.09 (1.07–1.12) | Zhang 2016, CMAJ, doi:10.1503/cmaj.150535 | verified (marginal) |
| VO₂max (measured) | +1 MET | 0.87 (0.84–0.90) | Kodama 2009, JAMA, doi:10.1001/jama.2009.681 | verified (marginal) |
| Sleep duration | short vs reference | 1.12 (1.06–1.18) | Cappuccio 2010, Sleep, doi:10.1093/sleep/33.5.585 | verified (marginal, categorical) |
| Sleep duration | long vs reference | 1.30 (1.22–1.38) | same | verified (marginal, categorical) |
| Daily steps | Q2 / Q3 / Q4 vs Q1 (medians 5,801 / 7,842 / 10,901 vs 3,553 steps/day) | 0.60 (0.51–0.71) / 0.55 (0.49–0.62) / 0.47 (CI unconfirmed) | Paluch 2022, Lancet Public Health, doi:10.1016/S2468-2667(21)00302-9 | verified (marginal) |
| Sleep regularity | top four vs bottom SRI quintile | 20–48 % lower (range only) | Windred 2024, Sleep, doi:10.1093/sleep/zsad253 | needs per-quintile HRs |
| Strength training | 30–60 min/week vs none | 10–20 % lower (range only) | Momma 2022, BJSM, doi:10.1136/bjsports-2021-105061 | needs exact RR |
| Moderate / vigorous HR-zone minutes, lean mass | — | — | not chosen | needs a source |

**Combining correlated contributors — search, then fallback (2026-11-18).** A bounded search found no published
model that estimates steps, resting HR and sleep (or fitness) together with usable mutually adjusted
coefficients:

- UK Biobank accelerometer papers model pairs (activity × sleep, sleep duration × efficiency), not this set.
- A 2025 wearable mortality model (steps plus cadence; UK Biobank, validated on NHANES) does not expose
  coefficients that could be reused.
- An arXiv "health age" model uses literature-assumed effects, the same approach as here.
- Fitness and RHR: the Henry Ford cohort found RHR ≥ 90 still predicted mortality after fitness adjustment
  (HR 1.22), so RHR carries information beyond fitness, but no paper gives both effects mutually adjusted.

**v1 combination (owner decision): one contributor per group, summed.** This is a NOOP simplification. Residual
overlap between groups (fit people sleep better and have a lower RHR) is not removed, so totals may overstate.

| Group | Contributor | Mapping | NOOP choices |
| --- | --- | --- | --- |
| Activity / fitness | measured VO₂max (manual, method stated) if present, else daily steps; never both | 0.87^(METs − 7.9); steps log-interpolated between the Paluch medians (HR 1.0 / 0.60 / 0.55 / 0.47) | referent 7.9 METs (Kodama's suggested minimum); range 4–16 METs; flat below 3,553 and above 10,901 steps (no extrapolation) |
| Resting HR | resting heart rate | 1.09^((RHR − 60) / 10) | referent 60 bpm; range 40–100 bpm; clinic RHR vs NOOP nightly RHR is a known protocol mismatch |
| Sleep | sleep duration (h/night) | short 1.12, long 1.30, otherwise 1.0 | cut-offs < 6 h and > 9 h (the paper's studies vary) |

- Each impact is ln(HR) / 0.1 years, and functional age = chronological age + their sum.
- Clipped values are flagged. Every group is required: a missing group gives no number, never a neutral value.
- Not used in v1: sleep regularity and strength (exact ratios unconfirmed), zone minutes (no HRR-compatible
  source) and lean mass.

**Inputs (`FunctionalAgeSnapshot`, 2026-11-18).** Engineering choices, frozen before any evaluation:

- **Current age:** taken from the 180 completed local days before today (today excluded); each contributor needs
  ≥ 90 days.
- **Projected impact:** taken from the last 30 completed days (≥ 20 days), held for a 6-calendar-month horizon. Its
  true length comes from the calendar, so DST and leap days only change H.
- **Value per window:** the median of the daily values.
- **One source per contributor per window:** whichever of NOOP and the WHOOP import has more days, NOOP on a tie.
  `Repository.functionalAgeDays` passes NOOP and imported rows separately, so they never mix.
- **Resting HR and sleep:** resting HR comes from `DailyMetric.restingHr`; sleep hours from `totalSleepMin / 60`
  (0 = missing).
- **Steps:** not used (owner choice; the counter is accepted as accurate since 2026-11-27, #84). Activity/fitness therefore needs a measured VO₂max; there is
  no entry field yet.
- **Age:** comes only from an optional **birth date** (Settings ▸ Profile, `profile.birthDate`). The integer age is
  not used, so birthdays never step.

**Health page (2026-11-18).** The age hero now shows functional age (`numericRelease = true`).

- **Ready state:** the value appears only when every group has a usable input. It shows functional age, the
  difference from chronological age, and the pace (years per year over the 6-month projection). Pace below 0× or
  above 3× is shown as "< 0×" / "> 3×"; the raw value stays in the model. Each group's contribution is listed, with
  "(limit)" when its input was held at the supported edge.
- **Calibrating state:** an expanded list of exactly what is missing.
- **Labelling:** "Experimental", the model version, "not biological age", and a note that lab biological age is
  not available.
- **Measured VO₂max:** entered in Settings ▸ Profile (value in ml/kg/min, test method, test date). A test more than
  2 years old, or dated in the future, is not used (engineering choice). NOOP's HR-ratio estimate is never used here.
- **Known property:** the Kodama per-MET slope applied across 4–16 METs gives a large fitness contribution (e.g.
  46 ml/kg/min ≈ −7 years at referent 7.9 METs). That is what the cited marginal curve implies; it is not
  age/sex-specific.
- **Not done:** evaluation (replay or held-out), comparison with imported WHOOP values, a VoiceOver pass and an
  in-app check. Renders were checked from synthetic summaries.

**Replay evaluation design (frozen 2026-11-19, before any replay output was seen).** No outcome (mortality,
lab age) exists for one person, so this checks what the model *claims* about its own numbers, not validity.

- **What is checked:** the pace's 6-month projection. At as-of date *t* the model predicts that, at the horizon end
  *t + 6 months*, functional age − chronological age will equal the 30-day impact D_projected(t). The realized value
  is the 180-day impact D_current(t + 6 months) computed by the same model at that later date. Chronological age
  cancels, so only impacts are compared and no birth date is needed.
- **Baseline:** no change, i.e. D_current(t). The projection is useful only if it beats this.
- **Activity / fitness group:** held at a neutral measured VO₂max (27.65 ml/kg/min = the 7.9-MET referent, impact 0)
  dated at each as-of date. One measured test is constant over time, so it would cancel in both the error and the
  week-to-week change. The replay therefore covers resting HR, sleep, the windows and the source rule only.
- **Inputs:** the same daily rows the Health page uses (NOOP and imported, never mixed within a contributor and
  window). The model and its window rules are unchanged; nothing is fitted or tuned on the replay.
- **As-of grid:** every 7 days, from the first date with a ready estimate to the last date whose horizon end is a
  completed day. A point counts only when both *t* and *t + 6 months* give a ready estimate; others are counted as
  skipped, with the reason.
- **Reported (aggregates only, never absolute ages):**
  - n points;
  - n non-overlapping points (spaced ≥ 6 months apart; weekly points overlap heavily and are not independent);
  - MAE, median absolute error and bias, in years, for the projection and for the baseline;
  - the share of points where the projection is closer;
  - week-to-week |Δ D_current| (median, p90) as a stability check;
  - the input source per point.
- **Decision rule:** if the projection's MAE is not lower than the baseline's, pace is reported as "not supported by
  replay". The UI then needs a product decision (keep it labelled, or hide it). No re-tuning on the same data.

**Replay result (2026-11-19; `FunctionalAgeReplay`, `perf_probe --fa-replay`; one person's SQLite-backup copy).**

| | n | MAE (y) | median AE (y) | bias (y) |
| --- | --- | --- | --- | --- |
| Projection, all weekly points | 51 | 0.144 | 0.086 | −0.041 |
| No-change baseline, all points | 51 | 0.068 | 0.086 | −0.068 |
| Projection, non-overlapping | 2 | 0.086 | 0.086 | −0.086 |
| Baseline, non-overlapping | 2 | 0.043 | 0.043 | −0.043 |

- **Verdict: pace projection NOT SUPPORTED by replay.** The projection was closer on 33 % of points.
- **Sources:** every evaluated point used imported WHOOP resting HR and sleep. NOOP's own rows cover too few days for
  a 180-day window, so NOOP-sourced inputs are not evaluated yet.
- **Skipped:** 5 grid dates had too few resting-HR days.
- **Stability:** week-to-week |Δ impact| had median 0.000 y and p90 0.043 y.
- **Limits:** only 2 independent 6-month points, one person and about 1.5 years of history. Errors are quantized:
  integer resting HR moves the impact in steps of 0.086 y per bpm.
- **What this means for the display:** pace = 1 + (D_projected − D_current) / H with H = 0.5 y. The projection's
  typical miss of 0.09–0.14 y is therefore a pace error of about ±0.2–0.3×, and a 1-bpm difference between the
  30- and 180-day medians alone moves pace by 0.17×. Month-to-month noise dominates the displayed pace. The
  functional-age value itself (180-day window) is stable.
- **Owner decision (2026-11-19):** keep pace. It is a display feature for interest, not a validated prediction,
  and is labelled that way ("A projection for interest, not a prediction").
  - **Smoothing:** the projected impact is now the mean of the 30-day impacts at the as-of date and the 7 weekly
    dates before it (`paceSmoothingWeeks` = 8). Each window must be ready on its own; one that isn't is left out,
    never counted as zero. The as-of date itself must be ready.
  - **Replay, unsmoothed → 8 weeks:** week-to-week |Δ pace| median 0.09× → 0.06×, p90 0.27× → 0.11× (4 weeks gave
    p90 0.17×, 6 weeks 0.13×). Projection MAE 0.144 → 0.116 y, still above no change (0.068 y), so the verdict is
    unchanged. 8 weeks was picked for steadiness, not accuracy.
- **Display floor (owner decision 2026-11-19):** a functional age below 18 is shown as "<18" (`FunctionalAge.display`).
  - The Difference line then shows the bound, e.g. "−10.0 y or more", so it never reveals the hidden value. When
    chronological age is 18 or under, it shows "—" instead.
  - The model value, the pace and the per-contributor years are unchanged; the contributor rows still sum to the
    real impact.

## VO₂max estimate (issue #16, `vo2-hr-ratio-v1`, implemented, **not validated**)

- Method: Uth, Sørensen, Overgaard & Pedersen (2004), "heart rate ratio method": VO₂max ≈ 15.3 × HRmax ÷ HRrest mL/kg/min. Only heart rate is needed, which is all NOOP has (no pace, power, GPS or lab test). Code: `FitnessEstimates.swift` (`VO2MaxEstimate`); UI: `VO2MaxCard` on the Health page.
- Source population and protocol: well-trained men aged 21–51; HRrest measured awake, supine, after rest; HRmax and VO₂max **measured** in a maximal test. Outside that group (women, older or untrained people, heart-rate-altering medication) the proportionality constant is not established by the paper.
- Inputs in NOOP: HRmax = the profile's entered max (preferred) else Tanaka et al. (2001) 208 − 0.7·age; HRrest = median NOOP sleep-derived resting HR over ≥ 5 of the last 7 nights, newest ≤ 3 days old. Imported resting HR is not used (different measurement).
- Known mismatches, stated in the UI:
  - **Resting-HR protocol.** The model's HRrest is an awake supine value; NOOP's is derived from sleep and is lower, so the ratio — and the estimate — is biased **upward** by an amount NOOP cannot measure (it has no awake-rest protocol).
  - **Predicted HRmax.** Tanaka's equation has a between-person spread of roughly ±10 bpm (1 SD) around the prediction; at HRrest 50 that alone moves the estimate by about ±3 mL/kg/min, on top of the method's own error. An entered, measured max removes this term only.
- Uncertainty shown: none as a number — no interval is displayed because none has been derived for NOOP's inputs. The card says "estimate", names the version and the two inputs with their dates.
- Unavailable (with the missing inputs listed) without age/max or enough recent nights.
- **Validation: not done.** It needs a measured VO₂max (lab CPET, or at least a graded field test) for the wearer, close in time to a 7-night window; none is available. Until then the number is a formula output, not a validated estimate.
- **Protocol mismatch.** Uth's HRrest is the lowest 1-min mean of a 5-min awake supine morning recording and HRmax the highest 5-s exercise mean; NOOP uses the median of sleep-derived resting HR (≥ 5 of 7 nights) and an entered or Tanaka age-predicted HRmax. Sleep HR is typically lower than awake supine HR, which raises the ratio; age-predicted HRmax has a wide individual error. The paper's error figures therefore do not transfer to NOOP.
- **Reference packet (when one exists).** Per test, privately: test time/zone, kind (measured CPET vs field prediction — secondary only), mode, VO₂ in mL/kg/min (`1000 × L/min ÷ kg` if given in L/min; keep VO₂peak vs VO₂max as reported), maximality notes, measured HRmax and its date/source, any awake-rest HR and protocol, NOOP resting HR with its nights, age, model version, applicability notes, exclusion reason. Freeze the model's reference day; compare measured-HRmax and predicted-HRmax variants separately; report individual errors and, with enough independent references, bias, MAE/RMSE and Bland–Altman limits (correlation alone is not agreement).
- **Decision rule must be set by the owner before evaluation** (intended claim and population, tolerable error in mL/kg/min, precision, sample-size rationale). None of the sources gives a universal threshold, so none is invented here. One person's single test is a sanity check, not validation; if the method proves unsuitable, an unavailable state with a documented failed validation beats a "validated" label.

## NOOP sleep performance (issue #16, `noop-sleep-perf-v1`, implemented)

- `SleepPerformance`: 100 × min(1, asleep ÷ need), need = max(7.5 h, mean asleep over up to 14 earlier NOOP nights) (`SleepNeed` fallback). Causal; NOOP rows only; a night without minutes asleep has no value (not 0 %).
- Shown in Highlights (NOOP source: Best sleep + sleep streak, labelled "NOOP sleep performance … hours vs estimated need").
- WHOOP research: `docs/archive/WHOOP_REVERSE_ENGINEERING.md` in-sample fit = hours-vs-need + consistency + efficiency (MAE 3.0). `Tools/reverse_engineer/sleep_performance_eval.py` now gives a **held-out** (time-split) MAE for the hours-vs-need hypothesis and the 3-term fit on a user-supplied export. No parity is claimed. NOOP v1 deliberately uses hours-vs-need only (NOOP has no WHOOP consistency score or sleep-stress input).
- **Real-export held-out run (2026-11-13, one person's export, private, not in the repo).** Both CSVs joined per sleep; 641 main sleeps after dropping 103 naps; 634 with a reported performance (7 excluded: no reported performance; 2 more lack consistency/efficiency for H2). Chronological 70/30 split, 443 fit / 191 held out, both hypotheses scored on the same 191 nights:

  | Hypothesis | Held-out MAE (points) |
  | --- | --- |
  | H1 `100·min(1, asleep/need)` with WHOOP's own need | 7.84 |
  | H2 intercept + hours-vs-need + consistency + efficiency, fitted on the first 443 nights | 3.46 |

  A 50/50 split gives 9.47 / 4.90 over 317 nights. The fitted H2 coefficients differ a lot between the two splits and from the in-sample fit in `WHOOP_REVERSE_ENGINEERING.md`, so the structure (three terms) is supported but **the weights are not pinned down**. Limits: one person, one device generation and time span; WHOOP's formula may have changed inside the span; "sleep stress" is not exported; H1 here uses WHOOP's own asleep and need, whereas NOOP's v1 uses its own asleep minutes and estimated need. 7.84 is therefore **not** a lower bound on NOOP-vs-WHOOP disagreement: NOOP's input errors can cancel or add to the formula difference. It describes the formula on exported inputs only.

### NOOP vs WHOOP on the same nights (`perf_probe … --sleepperf`, `SleepPairing`)

- **Pairing is by sleep interval, never by date string.** The importer keys a cycle's values by its cycle-start date and NOOP by final-wake date; the two need not match. A NOOP main sleep (first onset → final wake, longest per wake day) matches the imported main sleep it overlaps with IoU ≥ 0.5; none, several, or one imported sleep claimed by two NOOP nights → excluded with a logged reason. WHOOP values come only from the cycle that **declares** that sleep: the importer stores each cycle's Sleep/Wake onset (`sleep_onset_ts`/`wake_onset_ts`; from the cycle row, else the single main sleep in sleeps.csv naming that cycle start) and the link needs both within 60 s. Cycle start time is never used to guess the link — in the bundled fixture the cycle starts at wake, 7 h 15 min after onset. No declared sleep, or two cycles declaring one sleep → excluded. Cycles imported before 2026-11-13 have no declared sleep: re-import the export (upserts are idempotent) before running the report.
- **Four comparisons, reported separately**, each over all pairs and over stable-history pairs (the night's NOOP need had ≥ 14 earlier NOOP nights): NOOP performance vs WHOOP performance (*agreement*, not parity — WHOOP also weighs consistency, efficiency and sleep stress); NOOP performance vs `100·min(1, WHOOP asleep / WHOOP need)` (the comparable hours-vs-need component, capped like NOOP's); the same vs the importer's **uncapped** `hours_vs_needed_pct` (so cap differences are not mistaken for model error); NOOP asleep vs exported asleep; NOOP need vs exported need. Each row gives n, MAE, median absolute error, signed bias (NOOP − WHOOP) and how many pairs lacked the WHOOP field. Aggregates only.
- **Result (local data, 2026-11-13): 0 pairs.** 22 NOOP nights (2026-10-22 → 11-12), each with a main sleep; 634 imported main sleeps end 2026-10-20; every NOOP night is excluded as "no overlapping WHOOP sleep". No agreement figure exists.
- **Next data needed:** a fresh WHOOP account export after a period both systems recorded the same nights (WHOOP must have ingested those nights; already-acknowledged strap history may not be re-offloadable). Keep the ZIP private; run the probe on a SQLite-backup copy. One person's nights are not population generalisation; with enough pairs, add participant/day-block uncertainty.


## Overview activation strip (issue #16)

The Overview heart-rate card shows the latest known activation state (15-min bin), a thin day strip and coverage, from the same `HRActivation.timeline` as the Health page's Activation section (`ActivationViews.swift`). Labelled "not a stress score"; no-data bins stay empty. Only confirmed NOOP sessions (main, interrupted main, nap) are drawn as Asleep; an **uncertain** episode is not sleep — its bins show activation where readings exist and no data where they don't, and it adds nothing to coverage (`ActivationLoad.sleepIntervals`, hosted `ActivationLoadTests`).

## Nightly skin-temperature change (`skin-temp-night-v2`, implemented 2026-11-16, **not validated**)

Source: WHOOP 5.0 history records (type 47 v0x12, payload 65, u16 in 1/100 °C), decoded since 2026-11-16 and stored
with unit `centi_celsius`. The field layout comes from two external reverse-engineering projects and is consistent
with local frames (≈ 35 °C, matching the firmware console's `skin_temp`); it has not been checked against a
reference thermometer. 4.0 ADC counts have no verified conversion and are never used.

- **Night value:** median of the samples inside the asleep stages (light/deep/REM/asleep) of the night's primary
  sleep. Wake, unknown and gap time are excluded, and so is time the strap itself reported as off the wrist (events
  10 → 9, `WristWear`; v2). Needs ≥ 1,800 samples (30 min at 1 Hz) and samples for ≥ 50 % of
  asleep seconds; otherwise the night is unavailable with the reason recorded. Stored as `noop.skin_temp_night_c`
  with its own provenance identity.
- **Change (`skinTempDevC`):** night value − median of earlier nights with the same identity, from the last 30 days
  only (`CausalReference`, identity transform). Needs ≥ 5 earlier nights (provisional; established at 14); none after
  21 days without a night. Nights outside 25–40 °C are excluded as implausible. The current night never enters its own
  reference.
- **Limits:** off-wrist time is excluded only when the strap reports it (a loose strap is not detected); room
  temperature, bedding and strap fit move wrist temperature. A change is not a fever, illness, ovulation or core
  temperature reading. Imported WHOOP skin temperature is an absolute °C and is never mixed with this value.

## Health Monitor — personal ranges (implemented)

- Five metrics: respiratory rate, SpO₂, resting HR, HRV and skin temperature. Skin temperature is labelled as skin, not core, temperature.
- **Source isolation:** each metric uses NOOP's values when they are fresh, otherwise imported values when those are fresher. The value and its baseline always come from the same source. Imported values never enter NOOP baselines.
- **Latest value:** the newest night up to today with a plausible value. Implausible values are dropped (not zero).
- **Stale:** the latest value is more than 2 days old.
- **Baseline (causal):** nights strictly before the latest night, within 30 days of it. At least 14 nights are needed; otherwise the status is "building baseline (n of 14)".
- **Outliers:** values more than 4 scaled MADs from the median are dropped once. The range is then median ± max(2 scaled MADs, a per-metric minimum half-width: RR 0.6, SpO₂ 1 %, RHR 3 bpm, HRV 6 ms, skin 0.3 °C). A scaled MAD is 1.4826 × MAD.
- **Status:** within / above / below the personal range, building baseline, stale, or no data.
- **Summary:** counts usable metrics and deviations, and names the unavailable count. A missing or stale metric never produces an all-clear.
- **Calendar:** day keys are local calendar days, so DST doesn't change day boundaries in this logic.
- **Recompute:** the page reloads on `Repository.dataVersion` (sync and scoring), on daily-row changes (imports and rescoring) and when the day changes. The computation runs in a detached task, never in view bodies. Nothing is stored, so a model change can't leave stale results behind.

### HRV position against the median (issue #17)

- Before: the Recovery detail compared HRV with a 30-day **mean** and coloured any non-zero difference green/amber; its summary said "HRV below your norm" for a value 1 ms under that mean, while the Health page called the same value "within your range". Two rules disagreed.
- Now one rule (`PersonalRangePosition`, StrandAnalytics) feeds the Health Monitor HRV tile/detail and the Recovery detail: personal range = `HealthMonitor.baseline` (median ± max(2 robust SD, 6 ms), ≥ 14 of 30 earlier nights, same source, causal). Within **one robust SD** of the median (floor 3 ms, half the range floor, for very steady histories) = "Typical for you"; one–two spreads = "Within your range, higher/lower than usual"; outside = above/below range. No population cut-offs; the 1-SD band is half the existing 2-SD range, not a new tuned threshold.
- Stale, missing or < 14 prior nights: no position (building baseline / stale shown as before).

### Nightly maximum HRV (issue #17)

- Recovery detail only (not Overview): highest 5-min RMSSD among the selected night's main-sleep windows that pass `SleepVitalsCalculator`'s HRV gates (inside the session, past onset/waking edges, ≥ 90 % asleep and known state, beat coverage, ≥ 60 clean beats, ≥ 80 % surviving artifact rejection). Needs ≥ 6 valid windows; otherwise "Unavailable" with the reason. Recomputed from this Mac's raw RR, so imported nights show unavailable. It never replaces the nightly median used by recovery and baselines.
- Eligible sleep interval: the NOOP **main sleep whose final wake falls on the selected day** (`Repository.mainSleepEpisodes`), resolved as a whole session — every episode sharing its session id, including a fragment that ended before midnight. Naps and uncertain episodes are never eligible. Two main sessions waking the same day: the longer one.
- Source: always NOOP strap data. The tile is titled "Nightly maximum HRV (NOOP)" and its caption gives the time of the maximum, the main-sleep bounds (and the number of parts), the clean-window count and "not used for recovery"; when the recovery values beside it come from the WHOOP import it adds "(not from the WHOOP import)". An imported-only night is unavailable — no average is borrowed and no maximum invented.
- Refresh: the lookup is keyed by day + `Repository.dataVersion` + shown source (`NightlyMaxHRVRequest`), so a late RR sync, rescoring, a sleep correction or a source change recomputes it while the detail stays open; a superseded lookup is cancelled and cannot overwrite the newer result; the previous value stays visible during a same-night refresh.
- Tested (hosted `NightlyMaxHRVTests`, in-memory store, synthetic streams): maximum in a pre-midnight fragment, pre-midnight fragment counted toward the ≥ 6-window gate, imported-only and uncertain-only nights unavailable, late sync and a nap correction changing the result, request identity. The view-level cancellation guard is not unit-tested.

Personal ranges describe the wearer's usual values. They are not clinical reference ranges or diagnoses.

## Activation — heart-rate activation timeline (implemented; the Health page section was headed "Stress Monitor" before 2.1); stress score — **unavailable**

Methods considered for a stress score:

- **HRV-based indices** (RMSSD, LF/HF and Baevsky's stress index): these need clean beat-to-beat intervals in stationary windows. Awake RR from a wrist strap is intermittent and dominated by movement artefacts, and NOOP has no validated way to separate movement from mental load.
- **Vendor stress scores** (e.g. Firstbeat/Garmin, WHOOP): these are proprietary HRV- and HR-based models that can't be reproduced or validated here.

Decision: no numerical stress score. The page instead shows **heart-rate activation**:

- 15-minute bins over the local day (up to now for today), scaled to the day's real length (23–25 h across DST).
- Bins inside NOOP sleep episodes are labelled "Asleep", and bins inside stored workouts are labelled "Workout". A bin is "No data" when its readings span less than 50 % of it. Gaps are never shown as calm.
- Other bins are classified by mean HR as a share of heart-rate reserve (resting HR → profile HR max): < 20 % low activation (near resting), 20–40 % moderate activation, ≥ 40 % high activation (labels renamed in #26; thresholds unchanged). Overview and Health draw the same strip, legend and colours (`HeartRateDayChart.swift`): purple asleep, green/amber/red low/moderate/high, blue + running figure workout, hatched no data, dashed empty upcoming.
- Resting HR comes from NOOP's latest scored night up to that day, or from the imported night (labelled) when NOOP has none. With no resting HR at all, the section reports that it's unavailable.
- The copy says this can't separate stress from movement, heat, caffeine or illness. It infers nothing about emotions or mental health.

## Not validated

None of the above has been checked against labelled real-world data. The thresholds are defensible starting points, not tuned values.

## Sources

Resolved through Crossref on 2026-11-13. Titles and venues are from the registry; population notes are summaries.

| Reference | Used for | Population / inputs |
| --- | --- | --- |
| Uth N, Sørensen H, Overgaard K, Pedersen PK. *Estimation of VO₂max from the ratio between HRmax and HRrest — the Heart Rate Ratio Method.* Eur J Appl Physiol 2004;91:111–115. https://doi.org/10.1007/s00421-003-0988-y | VO₂max estimate | well-trained men 21–51; measured HRmax, awake supine HRrest |
| Tanaka H, Monahan KD, Seals DR. *Age-predicted maximal heart rate revisited.* J Am Coll Cardiol 2001;37:153–156. https://doi.org/10.1016/S0735-1097(00)01054-8 | predicted HRmax | meta-analysis + lab sample of healthy adults; 208 − 0.7·age |
| Nes BM, et al. *Estimating VO₂peak from a nonexercise prediction model: the HUNT Study, Norway.* Med Sci Sports Exerc 2011;43:2024–2030. https://doi.org/10.1249/MSS.0b013e31821d3f6f | fitness-age candidate (not implemented) | Norwegian adults; age, sex, waist, resting HR, activity index |
| Klemera P, Doubal S. *A new approach to the concept and computation of biological age.* Mech Ageing Dev 2006;127:240–248. https://doi.org/10.1016/j.mad.2005.10.004 | biological age (reviewed) | biomarker panel + reference population |
| Levine ME, Lu AT, Quach A, et al. *An epigenetic biomarker of aging for lifespan and healthspan.* Aging 2018;10:573–591. https://doi.org/10.18632/aging.101414 | PhenoAge (reviewed) | age + 9 blood biomarkers; methylation |
| Horvath S. *DNA methylation age of human tissues and cell types.* Genome Biol 2013;14:R115. https://doi.org/10.1186/gb-2013-14-10-r115 | epigenetic clock (reviewed) | DNA methylation |
| Belsky DW, Caspi A, Corcoran DL, et al. *DunedinPACE, a DNA methylation biomarker of the pace of aging.* eLife 2022;11:e73420. https://doi.org/10.7554/eLife.73420 | "pace of aging" (reviewed) | DNA methylation |
