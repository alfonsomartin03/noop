# Domain ownership migration

Baseline: fetched origin/main at e22ef12. These traces count source file lengths and declaration positions. They do not measure time to complete a task.

| Product request | Baseline files inspected and misleading entry | Route after extraction | Focused regression |
| --- | --- | --- | --- |
| Change the HRV source label | TodayDetailViews.swift, RecoveryDetailView.hrvCaption (line 326 of 841), then Repository.swift for provenance. The day’s official flag can disagree with the field. | [Recovery](../owners/Recovery.md) → RecoveryDetailView.swift (line 120 of 183). Open Repository+Recovery.swift only for selection or history. | FieldProvenanceTests, partial import |
| Change tonight’s sleep target | SleepScheduleCard.swift and Repository.swift lead back to SleepNeed.swift. SleepSchedule places the target on a clock. SleepNeed.summarize supplies a different denominator. | [Sleep](../owners/Sleep.md) → SleepNeed.estimate (line 88 in both versions). The guide lists the display, alarm and phone consumers. | SleepNeedTests, rolling debt and catch-up. SleepNeedIntegrationTests for the evening target |
| Change custom-zone presentation on the day card | TodayDetailViews.swift, StrainDetailView.zoneCard (line 765 of 841). TrendSections.swift contains the multi-day aggregate. HRZones.swift also contains the calibration used by scoring. | [Strain](../owners/Strain.md) → StrainDetailView.swift (line 178 of 254). Open ActivityTrendsView.swift for range copy. | CustomZonesTests for day stats, HRZoneSchemeTests for historical redistribution |

The source split preserves view bodies, day arithmetic and actor isolation. Target membership comes from project.yml. The repository still opens one shared store for dashboard reads. SummaryDetailBuilder remains the Mac adapter across all three domains. A phone without a newer optional summary key continues to show the existing unavailable state.

The only executable deletion was SoftAxis.x(count:). All references to the module-local type resolve to the dated or explicit-tick overloads and the y-axis helper. Its signature has no runtime selector, stored representation, fixture key or wire format. The older sleep denominator remains in production and old phone cache keys still decode. A proposal to retire either would need consumer and payload compatibility evidence.
