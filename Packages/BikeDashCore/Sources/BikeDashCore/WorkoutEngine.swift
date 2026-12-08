import Foundation

/// One second of the ride, as the workout sees it.
public struct WorkoutSample: Sendable {
    /// The ride's moving time: it stops while the ride is paused (manual or auto).
    public var movingTime: TimeInterval
    /// The ride's distance in metres (the wheel sensor, or GPS when it drops out).
    public var distance: Double
    public var heartRate: Double?
    public var cadence: Double?
    public var speedKph: Double?

    public init(movingTime: TimeInterval, distance: Double, heartRate: Double? = nil,
                cadence: Double? = nil, speedKph: Double? = nil) {
        self.movingTime = movingTime
        self.distance = distance
        self.heartRate = heartRate
        self.cadence = cadence
        self.speedKph = speedKph
    }
}

public enum StepEndReason: String, Codable, Sendable {
    /// Its time, distance or heart rate was reached.
    case completed
    /// NEXT on the workout page.
    case next
    /// LAP, as on the Edge.
    case lap
    /// PREV went back.
    case previous
}

public enum NudgeDirection: String, Codable, Sendable {
    case speedUp, slowDown
}

public enum WorkoutEvent: Equatable, Sendable {
    /// 3, 2, 1 seconds left in the step: a beep, and the "Next:" banner from 3.
    case countdown(Int)
    /// A new step (indexes into `steps`): sound, buzz, the new step's banner.
    case stepChanged(from: Int, to: Int, reason: StepEndReason)
    /// The last step ended.
    case finished
    /// Out of the target for 10 s: one short buzz and "Speed up" / "Slow down".
    case nudge(NudgeDirection)
}

/// Where the live value sits against the target.
public enum GaugeState: String, Codable, Sendable {
    case below, inRange, above, noData
}

/// A target with the live value against it, for the gauge.
public struct TargetGauge: Equatable, Sendable {
    public var metric: WorkoutTarget.Metric
    public var low: Double
    public var high: Double
    /// Smoothed over 3 seconds; nil without a reading (or no power meter).
    public var value: Double?
    public var state: GaugeState
    /// "85–95 rpm", "Zone 3 · 143–164 bpm".
    public var rangeText: String
}

/// What's left of the step.
public enum StepProgress: Equatable, Sendable {
    /// A timed step: seconds left, and how far through (0–1).
    case time(left: Double, fraction: Double)
    /// A distance step: metres left, and how far through.
    case distance(left: Double, fraction: Double)
    /// An open step: time since it started, until NEXT.
    case open(elapsed: Double)
    /// Until heart rate holds past `bpm` for 5 s; time since it started.
    case heartRate(elapsed: Double, bpm: Double, above: Bool)
}

/// How each step went, for the ride summary.
public struct StepRecord: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable {
        case notReached, running, completed, skipped
    }

    public var status: Status = .notReached
    public var seconds: Double = 0
    public var meters: Double = 0
    var heartRateSum = 0.0, heartRateTime = 0.0
    var cadenceSum = 0.0, cadenceTime = 0.0
    var speedSum = 0.0, speedTime = 0.0
    /// Seconds with a reading for the main target, and how many of them in range.
    public var measuredSeconds: Double = 0
    public var inRangeSeconds: Double = 0

    public var averageHeartRate: Double? { heartRateTime > 0 ? heartRateSum / heartRateTime : nil }
    public var averageCadence: Double? { cadenceTime > 0 ? cadenceSum / cadenceTime : nil }
    public var averageSpeedKph: Double? { speedTime > 0 ? speedSum / speedTime : nil }
    public var inRangeFraction: Double? { measuredSeconds >= 1 ? inRangeSeconds / measuredSeconds : nil }
}

/// Runs a workout against the live ride, one sample a second: which step it's
/// on, what's left of it, where the numbers sit against its target, and when
/// to beep, change step or nudge. Pure, and Codable so a ride picked up again
/// after the app closes carries on where it was.
///
/// - Timed steps run on the ride's moving time, so they stop while it's paused.
/// - Distance steps use the ride's distance (the wheel sensor, or GPS when it drops out).
/// - Heart rate steps end once it holds past the threshold for 5 seconds.
/// - In range or not uses a 3-second average, so one spike doesn't flip the gauge.
/// - Missing heart rate or cadence leaves the gauge grey; the step goes on.
public struct WorkoutEngine: Codable, Sendable {
    public let workoutID: String
    public let workoutName: String
    public let source: String
    public let steps: [FlatStep]
    public let zones: HeartRateZoneTable?
    /// The step being ridden (`steps.count` once finished).
    public private(set) var index = 0
    public private(set) var isFinished = false
    /// END WORKOUT before the last step.
    public private(set) var endedEarly = false
    public private(set) var records: [StepRecord]

    let startMoving: TimeInterval
    var stepStartMoving: TimeInterval
    var stepStartDistance: Double
    var lastMoving: TimeInterval
    var lastDistance: Double
    var heartRates: [Double?] = []
    var cadences: [Double?] = []
    var speeds: [Double?] = []
    /// The lowest countdown number beeped in this step (4: none yet).
    var countdownSent = 4
    var holdSince: TimeInterval?
    var outOfRangeSince: TimeInterval?
    var lastNudgeAt: TimeInterval?

    static let smoothing = 3
    static let holdFor: TimeInterval = 5
    static let nudgeAfter: TimeInterval = 10
    static let nudgeEvery: TimeInterval = 30

    public init(workout: Workout, movingTime: TimeInterval, distance: Double) {
        workoutID = workout.id
        workoutName = workout.name
        source = workout.source
        steps = workout.flatSteps
        zones = workout.hrZones
        records = Array(repeating: StepRecord(), count: steps.count)
        startMoving = movingTime
        stepStartMoving = movingTime
        stepStartDistance = distance
        lastMoving = movingTime
        lastDistance = distance
        if steps.isEmpty {
            isFinished = true
        } else {
            records[0].status = .running
        }
    }

    // MARK: - Running

    /// One second of the ride. Returns what to tell the rider.
    public mutating func update(_ s: WorkoutSample) -> [WorkoutEvent] {
        guard !isFinished else { return [] }
        let dt = max(0, s.movingTime - lastMoving)
        let dd = max(0, s.distance - lastDistance)
        lastMoving = s.movingTime
        lastDistance = s.distance
        Self.push(&heartRates, s.heartRate)
        Self.push(&cadences, s.cadence)
        Self.push(&speeds, s.speedKph)

        let step = steps[index].step
        var record = records[index]
        record.seconds += dt
        record.meters += dd
        if let hr = s.heartRate { record.heartRateSum += hr * dt; record.heartRateTime += dt }
        if let c = s.cadence, c > 0 { record.cadenceSum += c * dt; record.cadenceTime += dt }
        if let v = s.speedKph { record.speedSum += v * dt; record.speedTime += dt }

        var events: [WorkoutEvent] = []
        let main = gauge(step.target)
        if let main, main.state != .noData, step.target.isMeasurable {
            record.measuredSeconds += dt
            if main.state == .inRange { record.inRangeSeconds += dt }
        }
        records[index] = record
        events += nudge(main, measurable: step.target.isMeasurable, moving: s.movingTime, moved: dt > 0)

        switch step.duration.kind {
        case .time:
            let left = (step.duration.seconds ?? 0) - (s.movingTime - stepStartMoving)
            if left <= 0.0001 { return events + advance(.completed) }
            events += countdown(left)
        case .distance:
            let left = (step.duration.meters ?? 0) - (s.distance - stepStartDistance)
            if left <= 0.0001 { return events + advance(.completed) }
            if let seconds = Self.secondsFor(metres: left, kph: smoothed(speeds)) { events += countdown(seconds) }
        case .hrAbove, .hrBelow:
            let bpm = step.duration.bpm ?? 0
            let past = s.heartRate.map { step.duration.kind == .hrAbove ? $0 > bpm : $0 < bpm } ?? false
            if past {
                let since = holdSince ?? s.movingTime
                holdSince = since
                if s.movingTime - since >= Self.holdFor { return events + advance(.completed) }
            } else {
                holdSince = nil
            }
        case .lapButton:
            break
        }
        return events
    }

    /// NEXT (or LAP): on to the next step. An open step counts as done; a timed
    /// or distance step ended early counts as skipped.
    public mutating func next(_ reason: StepEndReason = .next) -> [WorkoutEvent] {
        guard !isFinished else { return [] }
        return advance(reason)
    }

    /// PREV: back to the start of the step before (or of this one, on the first).
    public mutating func previous() -> [WorkoutEvent] {
        guard !isFinished else { return [] }
        let from = index
        records[index] = StepRecord()
        if index > 0 { index -= 1 }
        startStep()
        return [.stepChanged(from: from, to: index, reason: .previous)]
    }

    /// END WORKOUT: the ride goes on as a normal ride.
    public mutating func end() {
        guard !isFinished else { return }
        records[index].status = steps[index].step.duration.kind == .lapButton && records[index].seconds > 0 ? .completed : .skipped
        isFinished = true
        endedEarly = true
        index = steps.count
    }

    // MARK: - What the screen shows

    public var current: FlatStep? { index < steps.count ? steps[index] : nil }
    public var upcoming: FlatStep? { index + 1 < steps.count ? steps[index + 1] : nil }

    /// Moving time since the workout started.
    public var elapsed: TimeInterval { lastMoving - startMoving }

    public var progress: StepProgress? {
        guard let step = current?.step else { return nil }
        let elapsed = lastMoving - stepStartMoving
        switch step.duration.kind {
        case .time:
            let total = step.duration.seconds ?? 1
            return .time(left: max(0, total - elapsed), fraction: min(1, elapsed / total))
        case .distance:
            let total = step.duration.meters ?? 1
            let covered = lastDistance - stepStartDistance
            return .distance(left: max(0, total - covered), fraction: min(1, covered / total))
        case .lapButton:
            return .open(elapsed: elapsed)
        case .hrAbove, .hrBelow:
            return .heartRate(elapsed: elapsed, bpm: step.duration.bpm ?? 0, above: step.duration.kind == .hrAbove)
        }
    }

    /// Seconds left in a timed step, or estimated from the speed for a distance step.
    public var secondsLeft: Double? {
        switch progress {
        case .time(let left, _): return left
        case .distance(let left, _): return Self.secondsFor(metres: left, kph: smoothed(speeds))
        default: return nil
        }
    }

    /// The last 3 seconds of a step: the full-screen "Next:" banner.
    public var isEndingSoon: Bool { (secondsLeft ?? .infinity) <= 3.0001 }

    /// The live value against a target, smoothed over 3 seconds. Nil for no target.
    public func gauge(_ target: WorkoutTarget?) -> TargetGauge? {
        guard let target, let metric = target.metric, let range = target.range else { return nil }
        let value: Double?
        switch metric {
        case .heartRate: value = smoothed(heartRates)
        case .cadence: value = smoothed(cadences)
        case .speed: value = smoothed(speeds)
        case .power: value = nil
        }
        let state: GaugeState
        if let value {
            state = value < range.lowerBound ? .below : value > range.upperBound ? .above : .inRange
        } else {
            state = .noData
        }
        return TargetGauge(metric: metric, low: range.lowerBound, high: range.upperBound, value: value,
                           state: state, rangeText: WorkoutFormat.target(target))
    }

    public var mainGauge: TargetGauge? { gauge(current?.step.target) }
    public var secondaryGauge: TargetGauge? { gauge(current?.step.secondaryTarget) }

    // MARK: - Summary

    public func result() -> WorkoutResult {
        let outcomes = steps.enumerated().map { i, flat in
            let r = records[i]
            return StepOutcome(
                number: flat.number,
                name: flat.step.name,
                kind: flat.step.type,
                planned: WorkoutFormat.duration(flat.step.duration),
                target: WorkoutFormat.target(flat.step.target),
                plannedSeconds: flat.step.duration.kind == .time ? flat.step.duration.seconds : nil,
                status: r.status,
                seconds: r.seconds,
                meters: r.meters,
                averageHeartRate: r.averageHeartRate,
                averageCadence: r.averageCadence,
                averageSpeedKph: r.averageSpeedKph,
                inRange: flat.step.target.isMeasurable ? r.inRangeFraction : nil
            )
        }
        let measured = records.reduce(0) { $0 + $1.measuredSeconds }
        let inRange = records.reduce(0) { $0 + $1.inRangeSeconds }
        return WorkoutResult(
            workoutID: workoutID,
            name: workoutName,
            source: source,
            seconds: elapsed,
            completed: records.filter { $0.status == .completed }.count,
            skipped: records.filter { $0.status == .skipped }.count,
            total: steps.count,
            endedEarly: endedEarly,
            timeInTarget: measured >= 1 ? inRange / measured : nil,
            steps: outcomes
        )
    }

    // MARK: - Private

    private mutating func advance(_ reason: StepEndReason) -> [WorkoutEvent] {
        let from = index
        let open = steps[from].step.duration.kind == .lapButton
        records[from].status = reason == .completed || open ? .completed : .skipped
        index += 1
        if index >= steps.count {
            isFinished = true
            return [.finished]
        }
        records[index] = StepRecord(status: .running)
        startStep()
        return [.stepChanged(from: from, to: index, reason: reason)]
    }

    private mutating func startStep() {
        records[index].status = .running
        stepStartMoving = lastMoving
        stepStartDistance = lastDistance
        countdownSent = 4
        holdSince = nil
        outOfRangeSince = nil
        lastNudgeAt = nil
    }

    private mutating func countdown(_ secondsLeft: Double) -> [WorkoutEvent] {
        let n = Int((secondsLeft - 0.0001).rounded(.up))
        guard (1...3).contains(n), n < countdownSent else { return [] }
        countdownSent = n
        return [.countdown(n)]
    }

    private mutating func nudge(_ gauge: TargetGauge?, measurable: Bool, moving: TimeInterval, moved: Bool) -> [WorkoutEvent] {
        guard measurable, let gauge, gauge.state != .noData else {
            outOfRangeSince = nil
            return []
        }
        if gauge.state == .inRange {
            outOfRangeSince = nil
            return []
        }
        guard moved else { return [] }   // paused: the clock for the nudge stops too
        let since = outOfRangeSince ?? moving
        outOfRangeSince = since
        guard moving - since >= Self.nudgeAfter else { return [] }
        if let lastNudgeAt, moving - lastNudgeAt < Self.nudgeEvery { return [] }
        lastNudgeAt = moving
        return [.nudge(gauge.state == .below ? .speedUp : .slowDown)]
    }

    private func smoothed(_ values: [Double?]) -> Double? {
        let known = values.compactMap { $0 }
        return known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
    }

    private static func push(_ window: inout [Double?], _ value: Double?) {
        window.append(value)
        if window.count > smoothing { window.removeFirst(window.count - smoothing) }
    }

    private static func secondsFor(metres: Double, kph: Double?) -> Double? {
        guard let kph, kph > 3.6 else { return nil }
        return metres / (kph / 3.6)
    }
}

/// A finished (or ended) workout, kept with the ride on the phone only.
public struct WorkoutResult: Codable, Hashable, Sendable {
    public var workoutID: String
    public var name: String
    public var source: String
    /// Moving time from the first step to the end.
    public var seconds: Double
    public var completed: Int
    public var skipped: Int
    public var total: Int
    public var endedEarly: Bool
    /// Share of the measured time in the target, over every step with one.
    public var timeInTarget: Double?
    public var steps: [StepOutcome]

    /// "86%".
    public var scoreText: String? { timeInTarget.map { "\(Int(($0 * 100).rounded()))%" } }
}

public struct StepOutcome: Codable, Hashable, Sendable, Identifiable {
    public var id: Int { number }
    public var number: Int
    public var name: String
    public var kind: WorkoutStep.Kind
    /// "8:00", "2 km", "Lap button".
    public var planned: String
    /// "85–95 rpm", "no target".
    public var target: String
    public var plannedSeconds: Double?
    public var status: StepRecord.Status
    public var seconds: Double
    public var meters: Double
    public var averageHeartRate: Double?
    public var averageCadence: Double?
    public var averageSpeedKph: Double?
    /// Share of the step in its target (0–1), for steps with a target Bike Dash can read.
    public var inRange: Double?
}
