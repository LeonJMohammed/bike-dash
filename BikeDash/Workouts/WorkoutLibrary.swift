import BikeDashCore
import Foundation
import Observation
import os

private let log = Logger(subsystem: "com.jlmoh.bikedash", category: "workouts")

/// A workout kept on the phone, so it runs without signal.
struct SavedWorkout: Codable, Hashable, Identifiable {
    var workout: Workout
    var savedAt: Date
    var id: String { workout.id }
}

/// The workouts the home PC lists (Training Hub's for now), the ones saved on
/// this phone, and the one armed for the next ride. Arming another replaces it.
/// It clears when a ride that ran it ends; "Ride without workout" keeps it.
@MainActor
@Observable
final class WorkoutLibrary {
    enum ListState: Equatable {
        case idle, loading, loaded
        case failed(WorkoutsService.Failure)
        case notSetUp
    }

    /// The two places workouts come from; the last one chosen is remembered.
    enum Source: String, CaseIterable, Identifiable {
        case hub, garmin
        var id: String { rawValue }
        var title: String { self == .hub ? "Training Hub" : "Garmin Connect" }
    }

    private(set) var source: Source
    private(set) var listed: [WorkoutSummary] = []
    /// The PC sent its cached copy (a Garmin Connect sign-in problem).
    private(set) var stale = false
    private(set) var listState: ListState = .idle
    /// Bike workouts on the Garmin Connect calendar today (the Today card).
    private(set) var today: [WorkoutSummary] = []
    private(set) var todayStale = false
    private(set) var saved: [SavedWorkout] = []
    private(set) var armedID: String?

    static let armedKey = "armedWorkout"
    static let sourceKey = "workoutSource"
    private let service = WorkoutsService.configured
    @ObservationIgnored private var demoLists: [Source: [WorkoutSummary]] = [:]

    init() {
        source = Source(rawValue: UserDefaults.standard.string(forKey: Self.sourceKey) ?? "") ?? .hub
        guard !DemoMode.isOn else { return }
        load()
        armedID = UserDefaults.standard.string(forKey: Self.armedKey)
        if let id = armedID, !saved.contains(where: { $0.id == id }) {
            setArmed(nil)
        }
    }

    /// The workout armed for the next ride.
    var armed: Workout? {
        armedID.flatMap { id in saved.first { $0.id == id }?.workout }
    }

    func savedWorkout(id: String) -> SavedWorkout? {
        saved.first { $0.id == id }
    }

    // MARK: - The list

    /// Training Hub or Garmin Connect: the list switches and refreshes.
    func setSource(_ new: Source) async {
        guard new != source else { return }
        source = new
        UserDefaults.standard.set(new.rawValue, forKey: Self.sourceKey)
        listed = []
        stale = false
        if DemoMode.isOn {
            listed = demoLists[new] ?? []
            return
        }
        await refresh()
    }

    /// The list for the chosen source, and today's Garmin calendar, side by side.
    func refresh() async {
        guard !DemoMode.isOn else { return }
        guard let service else {
            listState = .notSetUp
            return
        }
        listState = .loading
        let wanted = source
        async let todayList = try? service.scheduled(on: Self.todayString())
        do {
            let list = try await service.list(source: wanted.rawValue)
            guard wanted == source else { return }   // switched while it loaded
            listed = list.workouts
            stale = list.stale
            listState = .loaded
        } catch let failure as WorkoutsService.Failure {
            if wanted == source { listState = .failed(failure) }
        } catch {
            if wanted == source { listState = .failed(.offline) }
        }
        if let calendar = await todayList {
            today = calendar.workouts
            todayStale = calendar.stale
        }
    }

    /// The Today card's one tap: download it (or use the phone's copy) and arm it.
    func armToday(_ summary: WorkoutSummary) async throws {
        arm(try await open(summary))
    }

    static func todayString(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    // MARK: - Opening and arming

    /// The workout to preview: the phone's copy when it's current (works without
    /// signal), otherwise downloaded.
    func open(_ summary: WorkoutSummary) async throws -> Workout {
        if let copy = savedWorkout(id: summary.id), copy.workout.updatedAt == summary.updatedAt {
            return copy.workout
        }
        guard let service else { throw WorkoutsService.Failure.server("not_set_up") }
        do {
            return try await service.workout(summary)
        } catch let failure as WorkoutsService.Failure {
            // Offline with an older copy on the phone: that's better than nothing.
            if failure == .offline, let copy = savedWorkout(id: summary.id) { return copy.workout }
            throw failure
        }
    }

    /// Keeps the workout on the phone and arms it for the next ride.
    func arm(_ workout: Workout) {
        saved.removeAll { $0.id == workout.id }
        saved.insert(SavedWorkout(workout: workout, savedAt: Date()), at: 0)
        save()
        setArmed(workout.id)
    }

    func clear() {
        setArmed(nil)
    }

    /// A ride that ran the armed workout has ended: the next ride starts without one.
    func rideFinished(ranWorkout id: String?) {
        if let id, id == armedID { setArmed(nil) }
    }

    func delete(_ workout: SavedWorkout) {
        saved.removeAll { $0.id == workout.id }
        if armedID == workout.id { setArmed(nil) }
        save()
    }

    // MARK: - Demo

    /// Simulator screenshots: listed workouts for each source, all saved, one
    /// armed (or none), and today's Garmin calendar.
    func loadDemo(_ workouts: [Workout], garmin: [Workout] = [], today todays: [Workout] = [], arm armedWorkout: Workout?) {
        demoLists = [.hub: workouts.map(WorkoutSummary.init), .garmin: garmin.map(WorkoutSummary.init)]
        listed = demoLists[source] ?? []
        stale = source == .garmin
        listState = .loaded
        today = todays.map(WorkoutSummary.init)
        saved = (workouts + garmin).map { SavedWorkout(workout: $0, savedAt: Date()) }
        armedID = armedWorkout?.id
    }

    // MARK: - Files

    private func setArmed(_ id: String?) {
        armedID = id
        guard !DemoMode.isOn else { return }
        UserDefaults.standard.set(id, forKey: Self.armedKey)
    }

    private var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("workouts.json")
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([SavedWorkout].self, from: data) else { return }
        saved = list
    }

    private func save() {
        guard !DemoMode.isOn else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: fileURL, options: .atomic)
        } catch {
            log.error("Couldn't save the workouts: \(error.localizedDescription, privacy: .public)")
        }
    }
}
