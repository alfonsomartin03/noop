import Foundation

// WorkoutEndEvaluation.swift — scores detected workout ends against the wearer's labelled stops (#112), exactly as frozen
// in docs/WORKOUT_END_EVALUATION.md. It contains no reference data and makes no accuracy claim by existing.

public enum WorkoutEndEvaluation {
    public enum Confidence: String, CaseIterable, Sendable {
        case timestamped, note, recalled, proxy
        /// Only these choose or reject a candidate.
        public var isConfident: Bool { self == .timestamped || self == .note }
    }

    public struct Reference: Equatable, Sendable {
        public let span: TimeSpan
        public let confidence: Confidence
        public let activity: String?
        /// The end fell in unsynced time or after the last synced sample: not a stop NOOP could see.
        public let truncated: Bool
        public init(span: TimeSpan, confidence: Confidence, activity: String? = nil, truncated: Bool = false) {
            self.span = span; self.confidence = confidence; self.activity = activity; self.truncated = truncated
        }
    }

    /// Frozen constants (§3–§5).
    public static let minReferenceCoverage = 0.5
    public static let prematureCutS = 120
    public static let acceptableEndS = 180
    public static let tuningShare = 0.6
    public static let minHoldout = 10

    public struct Report: Equatable, Sendable {
        public let references: Int
        public let matched: Int
        public let missed: Int
        public let truncated: Int
        public let unmatchedDetections: Int
        public let fragmented: Int
        public let merged: Int
        /// Signed end errors (detected − reference) of matched, non-truncated references, in reference order.
        public let signedEndErrorsS: [Int]
        public let medianSignedEndS: Double?
        public let p90SignedEndS: Double?
        public let prematureCuts: Int
        public let withinAcceptable: Int
        public let medianAbsOnsetS: Double?
        public var recall: Double? { references > 0 ? Double(matched) / Double(references) : nil }
        public var precision: Double? { matched + unmatchedDetections > 0 ? Double(matched) / Double(matched + unmatchedDetections) : nil }
        public var prematureCutRate: Double? {
            signedEndErrorsS.isEmpty ? nil : Double(prematureCuts) / Double(signedEndErrorsS.count)
        }
    }

    /// Chronological split of the confident references (§4). Non-confident references are returned apart.
    public static func split(_ refs: [Reference]) -> (tuning: [Reference], holdout: [Reference], other: [Reference]) {
        let confident = refs.filter(\.confidence.isConfident).sorted { $0.span.start < $1.span.start }
        let cut = Int((Double(confident.count) * tuningShare).rounded(.down))
        return (Array(confident.prefix(cut)), Array(confident.dropFirst(cut)), refs.filter { !$0.confidence.isConfident })
    }

    /// One-to-one matching by overlap, highest first, needing ≥ `minReferenceCoverage` of the reference covered.
    static func match(_ refs: [TimeSpan], _ detected: [TimeSpan]) -> [(Int, Int)] {
        var c: [(r: Int, d: Int, overlap: Int)] = []
        for (r, a) in refs.enumerated() where a.duration > 0 {
            for (d, b) in detected.enumerated() {
                let o = max(0, min(a.end, b.end) - max(a.start, b.start))
                if o > 0, Double(o) / Double(a.duration) >= minReferenceCoverage { c.append((r, d, o)) }
            }
        }
        c.sort { ($0.overlap, $1.r, $1.d) > ($1.overlap, $0.r, $0.d) }
        var ur = Set<Int>(), ud = Set<Int>(), out: [(Int, Int)] = []
        for x in c where !ur.contains(x.r) && !ud.contains(x.d) { ur.insert(x.r); ud.insert(x.d); out.append((x.r, x.d)) }
        return out.sorted { $0.0 < $1.0 }
    }

    /// `detected` should be every session in the period the references cover, so unmatched detections count.
    public static func evaluate(_ refs: [Reference], detected: [TimeSpan]) -> Report {
        let spans = refs.map(\.span)
        let pairs = match(spans, detected)
        func overlaps(_ a: TimeSpan, _ b: TimeSpan) -> Bool { a.start < b.end && b.start < a.end }
        var signed: [Int] = [], onset: [Double] = [], truncated = 0
        for (r, d) in pairs {
            if refs[r].truncated { truncated += 1; continue }
            signed.append(detected[d].end - spans[r].end)
            onset.append(Double(abs(detected[d].start - spans[r].start)))
        }
        let sortedSigned = signed.map(Double.init).sorted()
        return Report(
            references: refs.count, matched: pairs.count, missed: refs.count - pairs.count, truncated: truncated,
            unmatchedDetections: detected.count - pairs.count,
            fragmented: spans.filter { a in detected.filter { overlaps(a, $0) }.count >= 2 }.count,
            merged: detected.filter { a in spans.filter { overlaps(a, $0) }.count >= 2 }.count,
            signedEndErrorsS: signed, medianSignedEndS: quantile(sortedSigned, 0.5), p90SignedEndS: quantile(sortedSigned, 0.9),
            prematureCuts: signed.filter { $0 < -prematureCutS }.count,
            withinAcceptable: signed.filter { abs($0) <= acceptableEndS }.count,
            medianAbsOnsetS: quantile(onset.sorted(), 0.5))
    }

    /// Linear-interpolated quantile of sorted values (type 7).
    static func quantile(_ sorted: [Double], _ q: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let h = Double(sorted.count - 1) * q, lo = Int(h.rounded(.down)), hi = min(lo + 1, sorted.count - 1)
        return sorted[lo] + (h - Double(lo)) * (sorted[hi] - sorted[lo])
    }

    public enum Decision: Equatable, Sendable {
        case insufficientEvidence(holdout: Int)
        case ship
        case reject([String])
    }

    /// §5, on holdout reports of the baseline and a candidate.
    public static func decide(baseline b: Report, candidate c: Report) -> Decision {
        guard b.references >= minHoldout else { return .insufficientEvidence(holdout: b.references) }
        var failed: [String] = []
        if let bp = b.p90SignedEndS, let cp = c.p90SignedEndS { if bp - cp < 300 { failed.append("p90 late error not reduced by ≥ 5 min") } }
        else { failed.append("p90 unavailable") }
        if let bm = b.medianSignedEndS, let cm = c.medianSignedEndS { if abs(cm) >= abs(bm) { failed.append("median end error not closer to 0") } }
        else { failed.append("median unavailable") }
        let br = b.prematureCutRate ?? 0, cr = c.prematureCutRate ?? 0
        if cr > br + 0.05 || cr > 0.15 { failed.append("premature-cut rate too high") }
        if c.fragmented + c.merged > b.fragmented + b.merged { failed.append("more fragmented or merged sessions") }
        if c.matched < b.matched - 1 { failed.append("recall dropped by more than one reference") }
        return failed.isEmpty ? .ship : .reject(failed)
    }
}
