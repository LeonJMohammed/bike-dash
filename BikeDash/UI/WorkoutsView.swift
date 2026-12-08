import BikeDashCore
import SwiftUI

/// What a workout row opens: one listed by the PC (downloaded unless the phone
/// has the current version) or one already saved on the phone.
enum WorkoutRef: Hashable {
    case listed(WorkoutSummary)
    case saved(SavedWorkout)
}

/// The Workouts sheet (the bars button next to Routes, before a ride): the
/// workout armed for the next ride, workouts saved on the phone, and Training
/// Hub's bike workouts from the home PC.
struct WorkoutsView: View {
    let library: WorkoutLibrary
    @Environment(\.dismiss) private var dismiss
    /// `-page workoutPreview` opens the armed workout at launch (simulator screenshots).
    @State private var path: [WorkoutRef] = []
    @State private var openedDemoPage = false
    @State private var todayError: String?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                sourceSection
                todaySection
                nextRideSection
                savedSection
                listedSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .navigationTitle("Workouts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(for: WorkoutRef.self) { ref in
                WorkoutPreviewView(library: library, ref: ref)
            }
            .refreshable { await library.refresh() }
            .task {
                if library.listState == .idle { await library.refresh() }
            }
            .onChange(of: library.armedID, initial: true) {
                guard !openedDemoPage, UserDefaults.standard.string(forKey: "page") == "workoutPreview",
                      let id = library.armedID, let saved = library.savedWorkout(id: id) else { return }
                openedDemoPage = true
                path = [.saved(saved)]
            }
        }
    }

    private var sourceSection: some View {
        Section {
            Picker("Source", selection: Binding(
                get: { library.source },
                set: { new in Task { await library.setSource(new) } }
            )) {
                ForEach(WorkoutLibrary.Source.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    /// Today's bike workout on the Garmin Connect calendar, one tap from armed.
    @ViewBuilder private var todaySection: some View {
        if !library.today.isEmpty {
            Section {
                ForEach(library.today) { summary in
                    VStack(alignment: .leading, spacing: 10) {
                        NavigationLink(value: WorkoutRef.listed(summary)) {
                            WorkoutRow(summary: summary, detail: "On the Garmin calendar today", stale: library.todayStale,
                                       highlighted: summary.id == library.armedID)
                        }
                        if summary.id == library.armedID {
                            Label("Armed for the next ride", systemImage: "checkmark.circle.fill")
                                .font(.headline)
                                .foregroundStyle(Theme.workout)
                        } else {
                            Button {
                                Task {
                                    do { try await library.armToday(summary) } catch let failure as WorkoutsService.Failure {
                                        todayError = WorkoutsService.message(failure)
                                    } catch {
                                        todayError = error.localizedDescription
                                    }
                                }
                            } label: {
                                Text("USE FOR NEXT RIDE")
                                    .font(Theme.pillLabel)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(Capsule().fill(Theme.red))
                                    .foregroundStyle(Color.white)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if let todayError {
                    Text(todayError).foregroundStyle(Theme.warning)
                }
            } header: {
                Text("Today")
            }
        }
    }

    @ViewBuilder private var nextRideSection: some View {
        Section {
            if let id = library.armedID, let armed = library.savedWorkout(id: id) {
                NavigationLink(value: WorkoutRef.saved(armed)) {
                    WorkoutRow(summary: WorkoutSummary(armed.workout), detail: "Armed for the next ride", highlighted: true)
                }
                Button("Clear", role: .destructive) { library.clear() }
            } else {
                Text("None: the next ride is a normal ride.")
                    .foregroundStyle(Theme.dim)
            }
        } header: {
            Text("Next ride")
        } footer: {
            Text("One workout at a time. It clears when the ride that ran it ends; \"Ride without workout\" keeps it.")
        }
    }

    @ViewBuilder private var savedSection: some View {
        let others = library.saved.filter { $0.id != library.armedID }
        if !others.isEmpty {
            Section {
                ForEach(others) { saved in
                    NavigationLink(value: WorkoutRef.saved(saved)) {
                        WorkoutRow(summary: WorkoutSummary(saved.workout),
                                   detail: "Saved " + saved.savedAt.formatted(.dateTime.day().month(.abbreviated)))
                    }
                }
                .onDelete { offsets in
                    for index in offsets { library.delete(others[index]) }
                }
            } header: {
                Text("On this phone")
            } footer: {
                Text("Saved workouts run without signal. Swipe to remove one.")
            }
        }
    }

    @ViewBuilder private var listedSection: some View {
        Section {
            switch library.listState {
            case .idle, .loading:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Asking the home PC…").foregroundStyle(Theme.dim)
                }
            case .notSetUp:
                Text("Workouts aren't set up in this build (no routes key).")
                    .foregroundStyle(Theme.dim)
            case .failed(let failure):
                Label(WorkoutsService.message(failure), systemImage: "wifi.exclamationmark")
                    .foregroundStyle(Theme.warning)
            case .loaded:
                if library.listed.isEmpty {
                    Text(library.source == .hub
                         ? "No bike workouts in Training Hub yet. Build one in its Workouts tab, save it, then pull down to refresh."
                         : "No cycling workouts in your Garmin Connect library. Make one in the Garmin Connect app, then pull down to refresh.")
                        .foregroundStyle(Theme.dim)
                }
                ForEach(library.listed) { summary in
                    NavigationLink(value: WorkoutRef.listed(summary)) {
                        WorkoutRow(summary: summary, detail: detail(summary), stale: library.stale,
                                   highlighted: summary.id == library.armedID)
                    }
                }
            }
        } header: {
            Text(library.source.title)
        } footer: {
            if library.stale, library.listState == .loaded {
                Text("Garmin Connect couldn't be reached from the PC, so this is the last list it got (STALE).")
            }
        }
    }

    private func detail(_ s: WorkoutSummary) -> String {
        var parts: [String] = []
        if let updated = s.updatedAt.flatMap(Self.date) {
            parts.append("Updated " + updated.formatted(.dateTime.day().month(.abbreviated)))
        }
        if library.savedWorkout(id: s.id) != nil { parts.append("On this phone") }
        return parts.joined(separator: " · ")
    }

    static func date(_ iso: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: iso) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)
    }
}

/// Name, total time and step count, with the source badge and a line of detail.
struct WorkoutRow: View {
    let summary: WorkoutSummary
    let detail: String
    var stale = false
    var highlighted = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "chart.bar.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(highlighted ? Theme.workout : Theme.dim)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(summary.name)
                    .font(.headline)
                    .foregroundStyle(Color.white)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Badge(text: summary.source == "garmin" ? "GARMIN" : "HUB", colour: Theme.dim)
                    if stale { Badge(text: "STALE", colour: Theme.warning) }
                    Text(numbers + (detail.isEmpty ? "" : " · " + detail))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.dim)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private var numbers: String {
        let time = summary.totalSeconds.map { (summary.totalIsEstimate == true ? "~" : "") + WorkoutFormat.clock($0) } ?? "--"
        let steps = summary.stepCount.map { "\($0) step\($0 == 1 ? "" : "s")" } ?? ""
        return [time, steps].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private struct Badge: View {
        let text: String
        let colour: Color

        var body: some View {
            Text(text)
                .font(Theme.tileLabel)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .overlay(Capsule().strokeBorder(colour, lineWidth: 1))
                .foregroundStyle(colour)
        }
    }
}

/// One workout: its total time and steps, the profile bars, the steps with
/// repeats grouped, and "Use for next ride" (which keeps it on the phone).
struct WorkoutPreviewView: View {
    let library: WorkoutLibrary
    let ref: WorkoutRef

    private enum Load {
        case loading
        case ready(Workout)
        case failed(String)
    }

    @State private var load: Load = .loading

    var body: some View {
        Group {
            switch load {
            case .loading:
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Getting the workout…").foregroundStyle(Theme.dim)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView("Couldn't open the workout", systemImage: "chart.bar", description: Text(message))
            case .ready(let workout):
                ScrollView {
                    VStack(spacing: 0) {
                        numbers(workout)
                        HorizontalRule()
                        WorkoutProfile(steps: workout.flatSteps, zones: workout.hrZones)
                            .frame(height: 90)
                            .padding(16)
                        HorizontalRule()
                        stepList(workout)
                            .padding(16)
                        HorizontalRule()
                        useButton(workout)
                            .padding(16)
                        Text("Bike Dash shows the workout; the watch records the ride. Steps that end by time pause with the ride.")
                            .font(.footnote)
                            .foregroundStyle(Theme.dim)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 24)
                    }
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: ref) { await open() }
    }

    private var title: String {
        switch ref {
        case .listed(let s): return s.name
        case .saved(let s): return s.workout.name
        }
    }

    private var id: String {
        switch ref {
        case .listed(let s): return s.id
        case .saved(let s): return s.id
        }
    }

    private func numbers(_ w: Workout) -> some View {
        let flat = w.flatSteps
        let estimate = flat.contains { $0.step.duration.kind != .time }
        return HStack(spacing: 0) {
            MetricTile(label: estimate ? "TIME (ABOUT)" : "TIME", value: WorkoutFormat.clock(w.estimatedSeconds), size: 44)
            VerticalRule()
            MetricTile(label: "STEPS", value: "\(flat.count)", size: 44)
        }
        .frame(height: 96)
    }

    private func stepList(_ w: Workout) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("STEPS")
                .font(Theme.tileLabel)
                .foregroundStyle(Theme.dim)
            ForEach(Array(w.steps.enumerated()), id: \.offset) { _, item in
                switch item {
                case .step(let step):
                    StepLine(step: step)
                case .repeat(let count, let inner):
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(count) ×")
                            .font(.system(size: 18, weight: .heavy).width(.condensed))
                            .foregroundStyle(Theme.workout)
                        ForEach(Array(Workout(id: "", source: "", name: "", steps: inner).flatSteps.enumerated()), id: \.offset) { _, flat in
                            StepLine(step: flat.step)
                        }
                    }
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Theme.workout.frame(width: 2) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func useButton(_ workout: Workout) -> some View {
        if library.armedID == id {
            VStack(spacing: 10) {
                Label("Armed for the next ride", systemImage: "checkmark.circle.fill")
                    .font(Theme.barLabel)
                    .foregroundStyle(Theme.workout)
                Button("Clear", role: .destructive) { library.clear() }
                    .font(.headline)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
        } else {
            Button {
                library.arm(workout)
            } label: {
                Text("USE FOR NEXT RIDE")
                    .font(Theme.barLabel)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .background(Capsule().fill(Theme.red))
                    .foregroundStyle(Color.white)
            }
            .buttonStyle(.plain)
        }
    }

    private func open() async {
        switch ref {
        case .saved(let saved):
            load = .ready(saved.workout)
        case .listed(let summary):
            load = .loading
            do {
                load = .ready(try await library.open(summary))
            } catch let failure as WorkoutsService.Failure {
                load = .failed(WorkoutsService.message(failure))
            } catch {
                load = .failed(error.localizedDescription)
            }
        }
    }
}

/// "Sweet spot  8:00  85–95 rpm", with the kind's colour and any notes.
private struct StepLine: View {
    let step: WorkoutStep

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(step.type.colour)
                .frame(width: 6, height: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(step.name)
                        .font(.headline)
                        .foregroundStyle(Color.white)
                    Spacer()
                    Text(WorkoutFormat.duration(step.duration))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(Color.white)
                }
                Text(WorkoutFormat.target(step.target)
                     + (step.secondaryTarget.map { " + " + WorkoutFormat.target($0) } ?? ""))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(step.target.kind == .none ? Theme.dim : Color.white.opacity(0.8))
                if let notes = step.notes, !notes.isEmpty {
                    Text(notes)
                        .font(.footnote)
                        .foregroundStyle(Theme.dim)
                }
            }
        }
    }
}
