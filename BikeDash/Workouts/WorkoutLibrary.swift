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

    /// Where the list comes from: "hub" (Training Hub) for now.
    private(set) var source = "hub"
    private(set) var listed: [WorkoutSummary] = []
    /// The PC sent its cached copy (a Garmin Connect sign-in problem).
    private(set) var stale = false
    private(set) var listState: ListState = .idle
    private(set) var saved: [SavedWorkout] = []
    private(set) var armedID: String?

    static let armedKey = "armedWorkout"
    private let service = WorkoutsService.configured

    init() {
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

    func refresh() async {
        guard !DemoMode.isOn else { return }
        guard let service else {
            listState = .notSetUp
            return
        }
        listState = .loading
        do {
            let list = try await service.list(source: source)
            listed = list.workouts
            stale = list.stale
            listState = .loaded
        } catch let failure as WorkoutsService.Failure {
            listState = .failed(failure)
        } catch {
            listState = .failed(.offline)
        }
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

    /// Simulator screenshots: listed workouts, all saved, one armed (or none).
    func loadDemo(_ workouts: [Workout], arm armedWorkout: Workout?) {
        listed = workouts.map(WorkoutSummary.init)
        listState = .loaded
        saved = workouts.map { SavedWorkout(workout: $0, savedAt: Date()) }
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
