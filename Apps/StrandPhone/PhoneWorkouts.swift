import StrandAnalytics
import StrandDesign
import SwiftUI
import WhoopStore

struct PhoneWorkoutPick: Identifiable {
    let day: String
    let workout: WorkoutSummary
    var id: Int { workout.startTs }
}

/// One workout in a list; opens its page.
struct PhoneWorkoutRow: View {
    let workout: WorkoutSummary
    var body: some View {
        let tint = workout.strain.map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing
        HStack(spacing: 12) {
            Image(systemName: "figure.run").font(.footnote.weight(.semibold)).foregroundStyle(StrandPalette.ink(tint))
                .frame(width: 32, height: 32).background(tint.opacity(0.2), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(workout.sport).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                Text(["\(PhoneFormat.time(Double(workout.startTs), utcOffsetMin: workout.utcOffsetMin.map(Double.init)))",
                      PhoneFormat.hm(workout.durationMin), workout.avgHr.map { "avg \($0) bpm" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(StrandPalette.textSecondary)
            }
            Spacer(minLength: 8)
            Text(workout.strain.map(PhoneFormat.one) ?? "—").font(.title3.bold().monospacedDigit())
                .foregroundStyle(workout.strain == nil ? StrandPalette.textTertiary : StrandPalette.scoreInk(tint))
                .accessibilityLabel(workout.strain.map { "strain \(PhoneFormat.one($0))" } ?? "no strain")
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textTertiary)
        }
        .padding(.vertical, 4).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A day's workouts in one card.
struct PhoneWorkoutList: View {
    let facts: PhoneDayFacts
    var title = "Workouts"
    @State private var open: PhoneWorkoutPick?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PhoneCardHeader(title: title, symbol: "figure.run", tint: StrandPalette.metricAmber,
                            trailing: facts.workouts.isEmpty ? nil : "\(PhoneFormat.hm(facts.workouts.reduce(0) { $0 + $1.durationMin })) total")
            if facts.workouts.isEmpty {
                Text("None detected").font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
            }
            ForEach(facts.workouts, id: \.startTs) { w in
                if w.startTs != facts.workouts.first?.startTs { Divider() }
                Button { open = .init(day: facts.day, workout: w) } label: { PhoneWorkoutRow(workout: w) }.buttonStyle(PhonePressStyle())
            }
        }
        .phoneCard()
        .sheet(item: $open) { PhoneWorkoutPage(workout: $0.workout, facts: facts) }
    }
}

/// Strain ▸ Workouts: the kept days' workouts, newest first.
struct PhoneWorkoutsView: View {
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var profile: ProfileStore

    var body: some View {
        let days = board.index.days.reversed().filter { !($0.workouts ?? []).isEmpty }
        if days.isEmpty {
            StrandNotice(symbol: "figure.run", title: "No workouts yet", message: "NOOP detects them from your heart rate and movement while you wear the strap.")
        }
        LazyVStack(spacing: 14) {
            ForEach(days, id: \.day) { PhoneWorkoutList(facts: nav.facts.facts($0.day, board, profile), title: PhoneFormat.dayTitle($0.day)) }
        }
        Text("The last 10 days. Older workouts, activity types and your session log are in NOOP on your Mac.")
            .font(.caption).foregroundStyle(StrandPalette.textTertiary)
    }
}

/// One workout: elapsed time, its numbers and the heart rate across it.
struct PhoneWorkoutPage: View {
    let workout: WorkoutSummary
    let facts: PhoneDayFacts
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let w = workout, offset = w.utcOffsetMin.map(Double.init)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(w.sport).font(.title.bold()).foregroundStyle(StrandPalette.textPrimary).accessibilityAddTraits(.isHeader)
                        Text("\(PhoneFormat.dayLong(facts.day)) · \(PhoneFormat.time(Double(w.startTs), utcOffsetMin: offset)) – \(PhoneFormat.time(Double(w.endTs), utcOffsetMin: offset))")
                            .font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
                    }
                    PhoneTiles {
                        PhoneTile(label: "Elapsed", value: PhoneFormat.hm(w.durationMin), tint: StrandPalette.accent)
                        PhoneTile(label: "Cardio strain", value: w.strain.map(PhoneFormat.one), note: "From heart rate",
                                  tint: w.strain.map { StrandPalette.strainColor($0) })
                        PhoneTile(label: "Avg HR", value: w.avgHr.map(String.init), unit: "bpm", tint: StrandPalette.metricRose)
                        PhoneTile(label: "Peak HR", value: w.maxHr.map(String.init), unit: "bpm", tint: StrandPalette.statusCritical)
                        if let k = w.kcal { PhoneTile(label: "Energy", value: PhoneFormat.whole(k), unit: "kcal", tint: StrandPalette.metricAmber) }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        PhoneCardHeader(title: "Heart rate", symbol: "heart.fill", tint: StrandPalette.metricRose, trailing: "minute averages")
                        PhoneHeartRateChart(facts: facts, now: Date(), height: 200, span: (w.startTs, max(w.endTs, w.startTs + 60)))
                    }
                    .phoneCard()
                    Text("Cardiovascular load only; muscular work isn't measured. Change the activity type or log effort and sets in NOOP on your Mac.")
                        .font(.caption).foregroundStyle(StrandPalette.textTertiary)
                }
                .padding(16)
            }
            .background(PhoneBackdrop(tint: StrandPalette.metricAmber))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
