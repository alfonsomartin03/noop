# NOOP fitness scale — model specification and validation report (#114)

**Status (2026-12-03): specification v1 frozen; numeric release WITHHELD — no reference data.** Inputs are implemented
and tested (`FitnessScaleInputs`, `fitness-inputs-v1`); the validation gate is implemented and tested
(`FitnessScaleEvaluation`). No coefficients exist and none may be fitted or shown until §6 passes. #49 (functional age) stays the
historical record; #115 implements the Health page against this contract.

## 1. Construct and target

- **Construct:** longer-term cardiorespiratory fitness, informed by band activity and recovery.
- **Scoring target:** relative VO₂peak/VO₂max in ml/kg/min from a **directly measured** maximal cardiopulmonary exercise test
  (CPET), as reported (VO₂peak vs VO₂max kept as reported). FRIEND (Kaminsky et al.) is the candidate reference for any
  population percentile, only after its cohort, strata and modality are checked for applicability.
- **Not references:** NOOP's HR-ratio estimate (`vo2-hr-ratio-v1`, a function of age and resting HR), vendor fitness
  scores, field-test predictions (secondary analysis only, never the gate).
- **Range, units, anchors and interpretation** of anything shown to users are set only after §6 passes. Until then the
  Health page shows the inputs and their coverage, never a number (#115).

## 2. Inputs (`fitness-inputs-v1`)

Every value is computed for an **as-of day** from the **28 completed local days before it** (the as-of day itself is never
read). NOOP nightly values only: imported WHOOP rows are a different measurement and are never spliced in. Missing is
never zero.

| Feature | Definition | Min. valid | Decision |
| --- | --- | --- | --- |
| Age | years on the as-of date: continuous from birth date, else the declared whole age | entered | **accept** (baseline) |
| Sex | male / female; other values have no reference stratum and stay missing | entered | **accept** (baseline) |
| Height, weight | canonical cm / kg | entered | **accept**; BMI vs separate terms decided on the reference fit, including body-size bias under the relative target |
| BMI | kg / m² | height + weight | candidate (see above) |
| Resting HR | median nightly NOOP resting HR | 14 nights | **accept** as candidate (stable on the archive, §5) |
| lnRMSSD | median ln of nightly NOOP RMSSD | 14 nights | **candidate**: must beat the model without it by §6.3 |
| lnRMSSD vs personal baseline | window median − median of the 60 days before the window (≥ 20 nights) | 14 + 20 | **candidate**, preferred HRV form (no universal "higher is better"); not computable before ~3 months of history |
| Vigorous minutes / day | median per complete day of calibrated Zone 3+ (≥ 70 % HRmax) awake seconds, from `DayLoadRecord` with status `complete` | 14 days | **candidate**; fixed calibrated bands, never user display zones (#113); noisy week to week (§5) |
| Steps / day | median strap steps over days whose counter window is complete (start reference, no reset, no unknown time) | 14 days | **deferred**: 0 complete days on the archive (the counter resets after alarm wake-ups) |
| Walking/running time | 5.0 activity codes | — | **deferred**: would double-count steps and intensity |
| Workout minutes, load, strain | detector/scoring outputs | — | **deferred**: depend on detector version (#112) and duplicate intensity |

**Profile caveat for #115:** `ProfileStore` stores defaults (age 30, male, 178 cm, 75 kg) when the user never entered a
value. Only age has an "entered" signal today (`sleepNeedAge`). #115 must add entered/updated-at metadata for sex, height
and weight before they can feed the scale; fallback values are missing inputs.

**Double counting:** a model may use at most one movement-volume feature (steps) and one intensity feature (vigorous
minutes). Workout minutes, load and walking time are excluded for that reason.

## 3. Candidate models

Fitted only on reference data, in this order; each step must earn its place (§6.3):

1. **M0 profile:** age, sex, body size (BMI or height + weight). The published non-exercise models (Jackson et al.; Nes et
   al./HUNT) use inputs NOOP does not collect (self-reported activity, waist circumference); their equations are not used
   as-is and would need refitting.
2. **M1 = M0 + activity:** vigorous minutes / day (and steps / day once complete-day coverage exists).
3. **M2 = M1 + resting HR.**
4. **M3 = M2 + HRV** (lnRMSSD vs personal baseline preferred; raw lnRMSSD as an alternative).

Model form: ordinary least squares on the target, with the person as the unit. Ablations remove one input group at a
time. Recovery features are checked for domination by same-day strain, illness or artefacts (a single anomalous night
must not move the snapshot: medians over ≥ 14 nights).

## 4. Evaluation design

- **Independent people and forward-in-time windows:** folds by person (`FitnessScaleEvaluation.personFolds`); the
  snapshot's as-of date is on or before the test date and within 30 days of it; only inputs available at the as-of date.
- **One test per person** in the scored set (the one nearest its snapshot).
- **Metrics:** MAE, bias, Bland–Altman 95 % limits of agreement, availability (share of people with a prediction), and
  MAE by age band, sex, BMI band and device (4.0 / 5.0) where a subgroup has ≥ 20 people.
- **Repeatability:** week-to-week |Δ| of each input and of the score; change against repeat tests where available.
- **Sensitivity:** missing inputs (each group removed), profile edits, user zone edits (must not move the score: intensity
  uses calibrated bands only).

## 5. Personal archive replay (stability and coverage only — not accuracy)

`perf_probe <copy> <device> <age> <hrMax> --fitness-inputs` on a SQLite-backup copy, 2026-12-03 (one person, 5.0 strap,
46 NOOP days 2026-10-15 … 2026-12-03, 46 as-of snapshots):

| Feature | Snapshots available | Week-to-week median \|Δ\| | p90 \|Δ\| |
| --- | --- | --- | --- |
| Resting HR | 63 % | 0.5 bpm | 1.0 bpm |
| lnRMSSD | 63 % | 0.026 | 0.087 |
| lnRMSSD vs baseline | 0 % | — | — |
| Vigorous minutes / day | 63 % | 9.9 min | 19.7 min |
| Steps / day | 0 % | — | — |

Days with each input: resting HR 43, RMSSD 43, complete load 43, step rows 17, complete step days **0**. Availability
below 100 % is the first 28 days of history; the HRV baseline needs ~88 days. Vigorous minutes move a lot week to week on
a 28-day median, so a longer window or a mean of weekly totals should be compared on reference data before it is
accepted. These figures cannot say whether any input predicts VO₂.

## 6. Numeric-release gate (frozen before any reference data)

Implemented in `FitnessScaleEvaluation.decide`. NOOP engineering choices, not values from a source:

1. **≥ 100 independent people** with a CPET within 30 days of their snapshot; otherwise *insufficient references*.
2. On held-out people: **MAE ≤ 3.5 ml/kg/min**, **|bias| ≤ 1.0**, limits of agreement within **±7.0**, availability
   **≥ 80 %**, and no subgroup (≥ 20 people) with MAE more than **1.5** above the overall.
3. An added input group is accepted only if it lowers held-out MAE by **≥ 0.5 ml/kg/min** (`accepts(added:without:)`).

A reduced-input model (an input group missing for a user) may be shown only if it passed the same gate on its own.

## 7. Decision

- **Numeric release: withheld.** Matched CPET references: **0** people (one owner-entered VO₂max is a single sanity
  check, not validation). Evidence gap: a cohort of ≥ 100 people with measured CPET, NOOP strap data around the test date,
  and entered profile values.
- **Accepted inputs:** age, sex, body size, resting HR (candidate). **Candidates pending reference data:** lnRMSSD (raw and
  vs baseline), vigorous minutes. **Deferred:** steps (no complete days), walking/running time, workout-derived features.
- **#115 (implemented 2026-12-03):** `FitnessScale` (`fitness-scale-v1`) result states — collecting data, incomplete,
  stale (newest night > 3 days), unsupported (< 18), awaiting validation — with contributors, coverage and the data
  window, shown as the Health hero. `score` is always nil while `numericRelease` is false. `ProfileStore` now records
  whether sex, height and weight were entered (and when); fallbacks feed nothing.

## Sources

From the #114 brief: Jackson et al. 2005 (non-exercise CRF; PMID 16168867); Nes et al. 2011, HUNT (PMID 21502897);
Spathis et al. 2022 (wearable CRF prediction, npj Digital Medicine); Paluch et al. 2022 (steps and mortality, PMID
35247352); Radin et al. 2020 (resting-HR variation, PMID 32023264); Plews et al. 2014 (lnRMSSD averaging, PMID 24334285);
Kaminsky et al. FRIEND (PMID 34809986).
