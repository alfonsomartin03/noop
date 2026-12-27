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
        let type = ActivityType(shownAs: workout.sport)
        HStack(spacing: 12) {
            Image(systemName: type.symbol).font(.footnote.weight(.semibold)).foregroundStyle(StrandPalette.ink(tint))
                .frame(width: 32, height: 32).background(tint.opacity(0.2), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(workout.sport).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                Text(["\(PhoneFormat.time(Double(workout.startTs), utcOffsetMin: workout.utcOffsetMin.map(Double.init)))",
                      PhoneFormat.hm(workout.durationMin), workout.avgHr.map { "avg \($0) bpm" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(StrandPalette.textSecondary)
                if type == .unknown {
                    Text("Choose activity type").font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.accentInk)
                }
            }
            Spacer(minLength: 8)
            Text(workout.strain.map(PhoneFormat.one) ?? "—").font(.title3.bold().monospacedDigit())
                .foregroundStyle(workout.strain == nil ? StrandPalette.textTertiary : StrandPalette.scoreInk(tint))
                .accessibilityLabel(workout.strain.map { "strain \(PhoneFormat.one($0))" } ?? "no strain")
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textTertiary)
        }
        .padding(.vertical, 4).frame(minHeight: 44).contentShape(Rectangle())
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
        Text("The last 10 days. Older workouts and your session log are in NOOP on your Mac.")
            .font(.caption).foregroundStyle(StrandPalette.textTertiary)
    }
}

/// One workout: elapsed time, its numbers and the heart rate across it.
struct PhoneWorkoutPage: View {
    let workout: WorkoutSummary
    let facts: PhoneDayFacts
    @EnvironmentObject private var board: PhoneScoreboard
    @Environment(\.dismiss) private var dismiss
    @State private var notSaved = false

    var body: some View {
        // As stored now: the type can change while the page is open.
        let w = board.day(facts.day)?.summary.workouts?.first { $0.startTs == workout.startTs } ?? workout
        let offset = w.utcOffsetMin.map(Double.init)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(w.sport).font(.title.bold()).foregroundStyle(StrandPalette.textPrimary).accessibilityAddTraits(.isHeader)
                        Text("\(PhoneFormat.dayLong(facts.day)) · \(PhoneFormat.time(Double(w.startTs), utcOffsetMin: offset)) – \(PhoneFormat.time(Double(w.endTs), utcOffsetMin: offset))")
                            .font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
                    }
                    activity(w)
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
                    Text("Cardiovascular load only; muscular work isn't measured. Log effort and sets in NOOP on your Mac.")
                        .font(.caption).foregroundStyle(StrandPalette.textTertiary)
                }
                .padding(16)
            }
            .background(PhoneBackdrop(tint: StrandPalette.metricAmber))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationBarTitleDisplayMode(.inline)
            .alert("Activity type not saved", isPresented: $notSaved) {} message: { Text("NOOP couldn't write to this iPhone's storage. Try again.") }
        }
    }

    private func activity(_ w: WorkoutSummary) -> some View {
        let type = ActivityType(shownAs: w.sport), unknown = type == .unknown
        return NavigationLink {
            PhoneActivityPicker(current: type) { pick in
                Task { notSaved = !(await board.setActivity(pick, for: w, day: facts.day)) }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: type.symbol).font(.title3.weight(.semibold)).foregroundStyle(StrandPalette.accentInk)
                    .frame(width: 44, height: 44).background(StrandPalette.accent.opacity(0.16), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(unknown ? "What was this workout?" : "Activity type").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
                    Text(unknown ? "Choose activity type" : w.sport).font(.headline)
                        .foregroundStyle(unknown ? StrandPalette.accentInk : StrandPalette.textPrimary)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if !unknown { Text("Change").font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.accentInk) }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textTertiary)
            }
            .phoneCard(padding: 14).contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(PhonePressStyle())
    }
}

/// Every activity type as a tile. A tap picks it and goes back.
private struct PhoneActivityPicker: View {
    let current: ActivityType
    let pick: (ActivityType) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.phoneStacks ? 1 : 3), spacing: 10) {
                    ForEach(ActivityType.allCases, id: \.self, content: tile)
                }
                Text("The activity type is only a name: it changes no score. Choose Unknown to clear it.")
                    .font(.caption).foregroundStyle(StrandPalette.textTertiary)
            }
            .padding(16)
        }
        .background(PhoneBackdrop(tint: StrandPalette.metricAmber))
        .navigationTitle("Activity type").navigationBarTitleDisplayMode(.inline)
    }

    private func tile(_ type: ActivityType) -> some View {
        let on = type == current, shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return Button {
            if !on { pick(type) }
            dismiss()
        } label: {
            VStack(spacing: 8) {
                Image(systemName: type.symbol).font(.title2).frame(minHeight: 30)
                    .foregroundStyle(type == .unknown ? StrandPalette.textTertiary : StrandPalette.accentInk)
                Text(type.displayName).font(.subheadline.weight(on ? .bold : .medium)).foregroundStyle(StrandPalette.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 6).padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 92)
            .background(on ? StrandPalette.accent.opacity(0.16) : StrandPalette.surfaceRaised, in: shape)
            .overlay { shape.strokeBorder(on ? StrandPalette.accent : StrandPalette.hairline, lineWidth: on ? 2 : 0.5) }
            .overlay(alignment: .topTrailing) {
                if on { Image(systemName: "checkmark.circle.fill").font(.footnote).foregroundStyle(StrandPalette.accentInk).padding(8) }
            }
            .contentShape(shape)
        }
        .buttonStyle(PhonePressStyle())
        .accessibilityLabel(type.displayName).accessibilityAddTraits(on ? .isSelected : [])
    }
}
