import AudioToolbox
import BikeDashCore
import Foundation
import Observation
import UIKit

/// The workout being ridden: the step engine (BikeDashCore), plus what it says
/// to the rider: the 3-2-1 beeps, the full-screen banners, a buzz at each step,
/// and the "Speed up" / "Slow down" nudge.
@MainActor
@Observable
final class WorkoutRunner {
    enum Banner: Equatable {
        /// The last 3 seconds of a step: "Next: Recover 4:00 · no target".
        case upcoming(String)
        /// A new step, for 3 seconds: "Recover 4:00 · no target".
        case now(String)
        case done
    }

    private(set) var engine: WorkoutEngine
    /// "Speed up" / "Slow down", for a few seconds after a nudge.
    private(set) var nudge: NudgeDirection?
    @ObservationIgnored private var nudgeUntil: Date?
    @ObservationIgnored private var nowBannerUntil: Date?
    private(set) var nowBanner: Banner?

    static let nudgesKey = "workoutNudges"
    /// The Settings switch (on to start).
    static var nudgesOn: Bool { UserDefaults.standard.object(forKey: nudgesKey) as? Bool ?? true }

    /// A step changed or the workout ended: brighten a dimmed screen.
    @ObservationIgnored var onWake: () -> Void = {}
    private let sounds = WorkoutSounds()

    init(engine: WorkoutEngine) {
        self.engine = engine
    }

    convenience init(workout: Workout, movingTime: TimeInterval, distance: Double) {
        self.init(engine: WorkoutEngine(workout: workout, movingTime: movingTime, distance: distance))
    }

    var isRunning: Bool { !engine.isFinished }

    /// The banner on screen now, if any.
    var banner: Banner? {
        if let nowBanner { return nowBanner }
        if isRunning, engine.isEndingSoon {
            return .upcoming(engine.upcoming.map { WorkoutFormat.line($0.step) } ?? "Workout done")
        }
        return nil
    }

    /// Once a second during the ride.
    func update(_ sample: WorkoutSample, at now: Date) {
        if let until = nowBannerUntil, now >= until { nowBanner = nil; nowBannerUntil = nil }
        if let until = nudgeUntil, now >= until { nudge = nil; nudgeUntil = nil }
        guard isRunning else { return }
        handle(engine.update(sample), at: now)
    }

    /// NEXT, or LAP on a workout ride.
    func next(_ reason: StepEndReason = .next) {
        handle(engine.next(reason), at: Date())
    }

    func previous() {
        handle(engine.previous(), at: Date())
    }

    /// END WORKOUT: the ride goes on as a normal ride.
    func end() {
        engine.end()
        nowBanner = nil
        nudge = nil
    }

    private func handle(_ events: [WorkoutEvent], at now: Date) {
        for event in events {
            switch event {
            case .countdown:
                sounds.play(.countdown)
            case .stepChanged(_, let to, _):
                sounds.play(.step)
                buzz()
                nudge = nil
                nowBanner = .now(WorkoutFormat.line(engine.steps[to].step))
                nowBannerUntil = now.addingTimeInterval(3)
                onWake()
            case .finished:
                sounds.play(.finished)
                buzz()
                nowBanner = .done
                nowBannerUntil = now.addingTimeInterval(4)
                onWake()
            case .nudge(let direction):
                guard Self.nudgesOn else { continue }
                if !DemoMode.isOn { UIImpactFeedbackGenerator(style: .heavy).impactOccurred() }
                nudge = direction
                nudgeUntil = now.addingTimeInterval(5)
            }
        }
    }

    private func buzz() {
        guard !DemoMode.isOn else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}
