# Sleep

| Request | Open first | Check and follow through |
| --- | --- | --- |
| Day detail copy or time labels | [SleepDetailView](../../Apps/Strand/Features/Sleep/SleepDetailView.swift) | For target-card wording shared by Sleep ▸ Tonight and the alarm manager open [SleepTargetCard](../../Apps/Strand/Features/Sleep/SleepNeedCard.swift). For bed/wake copy (Today and Sleep ▸ Tonight) open [TonightSleepCard](../../Apps/Strand/Features/Sleep/SleepScheduleCard.swift). The page itself (night, Tonight, sessions) is `SleepDayPage` in [DomainPages](../../Apps/Strand/Screens/DomainPages.swift); Tonight is dated by the clock, never by the selected day. |
| Change tonight’s target, debt or catch-up | [SleepNeed.estimate](../../Backend/StrandAnalytics/Sources/StrandAnalytics/SleepNeed.swift) | [SleepNeedTests](../../Backend/StrandAnalytics/Tests/StrandAnalyticsTests/SleepNeedTests.swift), then [Repository.sleepEstimate and targetForNight](../../Apps/Strand/Features/Sleep/Repository+Sleep.swift) and [SleepNeedIntegrationTests](../../Apps/StrandTests/SleepNeedIntegrationTests.swift). |
| Wake anchor or bedtime policy | [SleepSchedule.recommend](../../Backend/StrandAnalytics/Sources/StrandAnalytics/SleepSchedule.swift) | SleepScheduleTests and SleepScheduleIntegrationTests. Inspect AlarmController when changing the deadline input or delivery. |
| Session boundaries, stages or duration | [Sleep session model](../SLEEP_SESSIONS.md), StrandAnalytics SleepStager and feature SleepSessionsCard | Run SleepStagerTests and SleepSessionClassifierTests. Trace changed stage or wake-day semantics through observedSleep, Trends and the target ledger. |

Bedtime consistency comes from [SleepDetailView.consistency](../../Apps/Strand/Features/Sleep/SleepDetailView.swift). Check ZoneTimelineTests when changing the wearer’s wall-clock day. Historical performance comes from [SleepPerformance](../../Backend/StrandAnalytics/Sources/StrandAnalytics/FitnessEstimates.swift) and FitnessEstimatesTests.

Targets are minutes for the night after the as-of day. The ledger uses covered NOOP wake dates, counted naps and calibrated exertion. Missing coverage can withhold debt while leaving a target. Sleep-goal alarms use the target set that evening. A change to exertion inputs crosses into Strain. [Measurement contract](../MEASUREMENT_VALIDITY.md)

The sleep-performance denominator uses historical sleep or imported need. The Mac adapter maps performance and its denominator to sleepPerformance and sleepNeedMin, and the upcoming target to sleepTargetMin. Older summaries can omit the target. Inspect both ends when changing any key, unit or fallback. [SummaryDetailBuilder](../../Apps/Strand/Sync/SummaryDetailBuilder.swift) · [PhoneSleepDetail](../../Apps/StrandPhone/PhoneSleepDetail.swift)
