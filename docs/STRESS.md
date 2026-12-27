# Body stress

NOOP estimates how activated the body is while the wearer is awake and still, and can suggest a minute of slow breathing when it stays high. **Implemented and tested, not validated:** nothing here was compared with an ECG, a stress questionnaire or any other reference. The app says "raised body stress", never that someone "is stressed".

Owner: `StressAnalyzer`, `StressAlert` and `DeviceStress` (Backend/StrandAnalytics), `StressWindowStore` (WhoopStore, migration v27), `PhoneStressModel` and the views in `Apps/StrandPhone/PhoneStress.swift`. Tests: `StressAnalyzerTests`, `StressWindowStoreTests`, `BackfillPolicyTests`. Only the iPhone shows it for now; the calculation is shared code.

## What it can't show

- Heart rate and HRV follow physiological arousal. They don't say whether its cause is psychological, or whether it is bad. Excitement, illness, alcohol, caffeine, heat or a meal can look the same.
- Nothing is measured while the wearer moves. Stress while walking or gesturing is missed, and the app says "not measured" rather than "calm".
- Whether an alert helps anyone is unknown.

## Method (`stress-v1`)

Every constant is a provisional NOOP choice.

**Windows.** Five minutes, aligned to the clock, so two devices with the same data get the same windows. A window is measured only when all of these hold. Otherwise it is stored with its reason and without numbers.

| Condition | Value |
| --- | --- |
| Heart rate, motion | a reading in ≥ 60 % of the seconds, each |
| Mean second-to-second gravity change | ≤ 0.05 g |
| Steps in the window; walking or running code | ≤ 10; none |
| Steps in the 10 minutes before | ≤ 50 |
| Off the wrist | not during, nor in the 5 minutes before |
| Beats | the nightly HRV gates: ≥ 50 % of those expected, ≥ 60 clean, ≥ 80 % clean, summed length ≤ 115 % of the elapsed time |
| Sleep or nap | not during, nor in the 30 minutes before |
| Workout | not during, nor in the 2 hours before |

A strap without a step counter is judged by motion alone. Sleep and workouts are marked again on every pass, so a night found later removes its windows. Marks of days whose sleep and workouts the phone no longer keeps in full stay as they were.

**Baseline.** The wearer's own measured windows of the 14 calendar days before, never the same day. It needs 5 days with at least 6 windows each and 60 windows in all. Until then the app shows "Building your baseline" and no level; there is no population value. Center: median. Spread: 1.4826 × median absolute deviation, at least 3 bpm and 0.15 lnRMSSD.

**Level.** `z = (heart-rate deviation − lnRMSSD deviation) / 2`. Calm below −0.5, usual below 0.75, raised below 1.25, high from there. Levels are shown instead of a number, which would suggest more precision than there is.

**Alert.** Off by default. All of these must hold:

- In the last 20 minutes at least 3 of 4 windows are high and at most one measured one isn't. High here also needs heart rate ≥ 1 and lnRMSSD ≥ 0.5 deviations from the baseline, each in its direction.
- The newest measured window is one of the high ones and ended at most 20 minutes ago. Old data never alerts.
- The high windows' median lies at least 0.5 above the median of the same day's earlier windows. That separates an episode from a day that runs high throughout, which the card and its sheet say instead. With fewer than 6 earlier windows the two can't be told apart, and nothing is sent.
- 2 hours since the last alert, at most 2 a day. The times are stored before the notification is posted, so a relaunch doesn't repeat one.
- Not from 1 hour before the usual bedtime until 30 minutes after the usual wake time, taken from the last 14 days' main sleeps. With fewer than 5 nights nothing is sent. Fixed clock hours would be wrong for people who sleep at other times.

"Was this right?" after an alert is stored on that iPhone only and changes nothing yet.

## On Today

One row: the level, when it was measured and the last 12 hours in half-hour bars. The sheet behind it has the whole day, the legend and the alert switch. The row grows for one thing at a time: a Breathe button while the newest level is high and at most 20 minutes old, then "Was this right?" after an alert.

## Timing

The phone calculates after the scoring run that follows a strap download. In the background the 15-minute download timer stands still, so while alerts are on, the 5.0 strap's report (about every 10 minutes) asks for a download when the last one is at least 9 minutes old. It goes through the same gate and rate limit as other downloads, and not during an alarm's wake window. If the strap is out of range or iOS holds the app back, no alert is sent. The extra strap battery use has not been measured.

The live stream is not used: 5.0 live packets carry only some of the beats, and the standard heart-rate broadcast serves one listener and is left to other devices.

Windows are kept for 25 full days, so the oldest shown day still has its baseline.

## Sources

"Read" = the page itself was read. "Snippet" = only a search result's excerpt was seen; check the source before relying on it.

Vendor descriptions, which are not validation:

- Garmin: HRV while inactive, 0–100 in four bands ([manual](https://www8.garmin.com/manuals/webhelp/venu/EN-US/GUID-9282196F-D969-404D-B678-F48A13D8D0CB.html), read); gray bars when too active ([manual](https://www8.garmin.com/manuals/webhelp/GUID-08EC56EE-E275-4D3C-B02A-08407D5633DB/EN-US/GUID-F2014D67-C959-47C3-8651-C97C86BBD399.html), read); a relax reminder when stress is "unusually high", without a stated threshold ([manual](https://www8.garmin.com/manuals/webhelp/GUID-CB71AAE9-99E6-47B4-AB7F-F14BA316E7C6/EN-US/GUID-D29284A7-B95C-4536-82B7-0DF05581AD71.html), read).
- Oura: heart rate, HRV, motion and temperature against a personal baseline, not during movement or sleep, after at least 5 days ([support](https://support.ouraring.com/hc/en-us/articles/21205822135315), read).
- WHOOP: heart rate and HRV against 14 days, 0–3 ([article](https://www.whoop.com/ca/en/thelocker/introducing-stress-monitor-a-new-way-to-monitor-manage-stress/), snippet).

Independent evidence:

- Wrist optical beats are much less complete and less accurate awake than asleep, while mean heart rate holds up, in a daily-life comparison with ECG that included WHOOP ([Sensors 2024](https://www.mdpi.com/1424-8220/24/21/6826), read). Hence the strict gates and the use of heart rate beside HRV.
- Smartwatch stress scores and self-reported stress overlapped little in a large student sample ([Leiden University](https://www.universiteitleiden.nl/en/news/2025/07/does-your-smartwatch-say-youre-stressed-it-may-often-be-wrong), university news read, paper not; DOI 10.1037/abn0001013).
- Sustained RMSSD reductions not explained by movement have been used to mark stress in very small samples, and exceeded reported stress ([Frontiers in Neuroscience 2020](https://www.frontiersin.org/articles/10.3389/fnins.2020.564123/full), read).
- Mean beat interval and heart rate survived shortening below 5 minutes as stress markers; RMSSD isn't among the features listed ([BMC 2019](https://link.springer.com/article/10.1186/s12911-019-0742-y), snippet). Hence 5 minutes.
- Alcohol, smoking, medication and time of day move HRV ([review 2024](https://www.frontiersin.org/journals/physiology/articles/10.3389/fphys.2024.1430458/full), read). No usable source was found for posture or caffeine at rest.
- Breathing exercises lowered self-reported stress modestly in trials of mostly moderate risk of bias ([Scientific Reports 2023](https://pmc.ncbi.nlm.nih.gov/articles/PMC9828383/), snippet); slow paced breathing raised RMSSD ([Mindfulness 2024](https://link.springer.com/article/10.1007/s12671-023-02294-2), snippet). Neither tested alerts.
