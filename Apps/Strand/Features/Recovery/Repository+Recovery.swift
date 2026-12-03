import Foundation
import Combine
import WhoopStore
import WhoopProtocol
import StrandAnalytics

extension Repository {
    // MARK: Field-level provenance (issue #17 review)
    // `mergeDaily` merges field by field (imported value, else NOOP's), so a day with ANY imported metric can still show
    // a NOOP value for another field. `isOfficial(day)` describes the day, not a field: never use it to pick a field's
    // baseline, unit or label.

    enum FieldSource: String, Equatable { case imported, noop }

    /// A merged field's value on `day` with the source it came from and that source's own history (oldest first).
    struct FieldReading: Equatable {
        let source: FieldSource
        let value: Double
        let history: [HealthPoint]
    }

    /// Mirrors `mergeDaily`'s precedence for one field. nil when neither source has a value that day.
    static func fieldReading(day: String, imported: [String: DailyMetric], computed: [String: DailyMetric],
                             _ pick: (DailyMetric) -> Double?) -> FieldReading? {
        let source: FieldSource, value: Double
        if let v = imported[day].flatMap(pick) { source = .imported; value = v }
        else if let v = computed[day].flatMap(pick) { source = .noop; value = v }
        else { return nil }
        let rows = source == .imported ? imported : computed
        let history = rows.values.compactMap { m in pick(m).map { HealthPoint(day: m.day, value: $0) } }.sorted { $0.day < $1.day }
        return FieldReading(source: source, value: value, history: history)
    }

    func fieldReading(day: String, _ pick: (DailyMetric) -> Double?) -> FieldReading? {
        Self.fieldReading(day: day, imported: official, computed: estimates, pick)
    }
}
