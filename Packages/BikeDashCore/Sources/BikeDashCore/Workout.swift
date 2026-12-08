import Foundation

/// A structured bike workout in the PC service's common format (server/workouts.js),
/// whichever source it came from (Training Hub's builder, later Garmin Connect).
public struct Workout: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var source: String
    public var name: String
    public var sport: String?
    /// ISO 8601, as the source gave it.
    public var updatedAt: String?
    public var totalSeconds: Double?
    public var totalIsEstimate: Bool?
    public var stepCount: Int?
    public var hrZones: HeartRateZoneTable?
    public var steps: [WorkoutItem]

    public init(id: String, source: String, name: String, updatedAt: String? = nil,
                hrZones: HeartRateZoneTable? = nil, steps: [WorkoutItem]) {
        self.id = id
        self.source = source
        self.name = name
        self.sport = "cycling"
        self.updatedAt = updatedAt
        self.hrZones = hrZones
        self.steps = steps
        let flat = Self.flatten(steps)
        self.stepCount = flat.count
        self.totalSeconds = flat.reduce(0) { $0 + $1.step.estimatedSeconds }
        self.totalIsEstimate = flat.contains { $0.step.duration.kind != .time }
    }

    /// The steps in riding order, repeats expanded.
    public var flatSteps: [FlatStep] { Self.flatten(steps) }

    /// Estimated total time: timed steps exactly, others guessed.
    public var estimatedSeconds: Double { flatSteps.reduce(0) { $0 + $1.step.estimatedSeconds } }

    static func flatten(_ items: [WorkoutItem]) -> [FlatStep] {
        var out: [FlatStep] = []
        func walk(_ items: [WorkoutItem], group: Int?, iteration: Int?, of count: Int?) {
            for (index, item) in items.enumerated() {
                switch item {
                case .step(let step):
                    out.append(FlatStep(step: step, number: out.count + 1,
                                        repeatGroup: group ?? index, repeatIteration: iteration, repeatCount: count))
                case .repeat(let times, let inner):
                    for n in 1...max(1, times) {
                        walk(inner, group: group ?? index, iteration: n, of: max(1, times))
                    }
                }
            }
        }
        walk(items, group: nil, iteration: nil, of: nil)
        return out
    }
}

/// The list entry: enough to show a row without the steps.
public struct WorkoutSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var source: String
    public var name: String
    public var totalSeconds: Double?
    public var totalIsEstimate: Bool?
    public var stepCount: Int?
    public var updatedAt: String?

    public init(id: String, source: String, name: String, totalSeconds: Double?, totalIsEstimate: Bool?,
                stepCount: Int?, updatedAt: String?) {
        self.id = id
        self.source = source
        self.name = name
        self.totalSeconds = totalSeconds
        self.totalIsEstimate = totalIsEstimate
        self.stepCount = stepCount
        self.updatedAt = updatedAt
    }

    public init(_ workout: Workout) {
        self.init(id: workout.id, source: workout.source, name: workout.name,
                  totalSeconds: workout.totalSeconds ?? workout.estimatedSeconds,
                  totalIsEstimate: workout.totalIsEstimate, stepCount: workout.stepCount ?? workout.flatSteps.count,
                  updatedAt: workout.updatedAt)
    }

    /// The id without its "<source>-" prefix, as the service's URL takes it.
    public var nativeID: String {
        id.hasPrefix(source + "-") ? String(id.dropFirst(source.count + 1)) : id
    }
}

/// `GET /bike-dash/workouts?source=…`
public struct WorkoutList: Codable, Hashable, Sendable {
    public var source: String
    /// The server sent its cached copy (Garmin Connect couldn't be reached).
    public var stale: Bool
    public var workouts: [WorkoutSummary]

    public init(source: String, stale: Bool, workouts: [WorkoutSummary]) {
        self.source = source
        self.stale = stale
        self.workouts = workouts
    }
}

public struct HeartRateZoneTable: Codable, Hashable, Sendable {
    public struct Zone: Codable, Hashable, Sendable {
        public var zone: Int
        public var low: Double
        public var high: Double

        public init(zone: Int, low: Double, high: Double) {
            self.zone = zone
            self.low = low
            self.high = high
        }
    }

    /// "garmin" (Leon's Garmin zones) or "max" (percent of max heart rate).
    public var from: String?
    public var zones: [Zone]

    public init(from: String?, zones: [Zone]) {
        self.from = from
        self.zones = zones
    }
}

/// A step, or a repeat of steps.
public indirect enum WorkoutItem: Codable, Hashable, Sendable {
    case step(WorkoutStep)
    case `repeat`(count: Int, steps: [WorkoutItem])

    private enum Keys: String, CodingKey { case type, count, steps }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if (try? c.decode(String.self, forKey: .type)) == "repeat" {
            self = .repeat(count: (try? c.decode(Int.self, forKey: .count)) ?? 1,
                           steps: (try? c.decode([WorkoutItem].self, forKey: .steps)) ?? [])
        } else {
            self = .step(try WorkoutStep(from: decoder))
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .step(let step):
            try step.encode(to: encoder)
        case .repeat(let count, let steps):
            var c = encoder.container(keyedBy: Keys.self)
            try c.encode("repeat", forKey: .type)
            try c.encode(count, forKey: .count)
            try c.encode(steps, forKey: .steps)
        }
    }
}

public struct WorkoutStep: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case warmup, interval, recovery, rest, cooldown, other

        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: (try? decoder.singleValueContainer().decode(String.self)) ?? "") ?? .other
        }
    }

    public var type: Kind
    public var name: String
    public var duration: StepDuration
    public var target: WorkoutTarget
    public var secondaryTarget: WorkoutTarget?
    public var notes: String?

    public init(type: Kind, name: String, duration: StepDuration, target: WorkoutTarget = .none,
                secondaryTarget: WorkoutTarget? = nil, notes: String? = nil) {
        self.type = type
        self.name = name
        self.duration = duration
        self.target = target
        self.secondaryTarget = secondaryTarget
        self.notes = notes
    }

    private enum Keys: String, CodingKey { case type, name, duration, target, secondaryTarget, notes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        type = (try? c.decode(Kind.self, forKey: .type)) ?? .other
        duration = (try? c.decode(StepDuration.self, forKey: .duration)) ?? .lapButton
        target = (try? c.decode(WorkoutTarget.self, forKey: .target)) ?? .none
        secondaryTarget = try? c.decode(WorkoutTarget.self, forKey: .secondaryTarget)
        if secondaryTarget?.kind == WorkoutTarget.Kind.none { secondaryTarget = nil }
        notes = try? c.decode(String.self, forKey: .notes)
        let decodedName = (try? c.decode(String.self, forKey: .name))?.trimmingCharacters(in: .whitespaces)
        name = decodedName.flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultName(type)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(type, forKey: .type)
        try c.encode(name, forKey: .name)
        try c.encode(duration, forKey: .duration)
        try c.encode(target, forKey: .target)
        try c.encodeIfPresent(secondaryTarget, forKey: .secondaryTarget)
        try c.encodeIfPresent(notes, forKey: .notes)
    }

    public static func defaultName(_ kind: Kind) -> String {
        switch kind {
        case .warmup: return "Warm-up"
        case .interval: return "Interval"
        case .recovery: return "Recovery"
        case .rest: return "Rest"
        case .cooldown: return "Cool-down"
        case .other: return "Step"
        }
    }

    /// Seconds for a timed step; a guess for the rest (distance at the target
    /// speed or 25 km/h, an open step 5 minutes), as the PC service guesses.
    public var estimatedSeconds: Double {
        switch duration.kind {
        case .time: return duration.seconds ?? 0
        case .distance:
            let kph = target.kind == .speed ? target.middle ?? 25 : 25
            return (duration.meters ?? 0) / (kph / 3.6)
        case .lapButton, .hrBelow, .hrAbove: return 300
        }
    }
}

/// How a step ends.
public struct StepDuration: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// `seconds` of ride time (it stops while the ride is paused).
        case time
        /// `meters` of ride distance.
        case distance
        /// Open: until the rider taps Next (or presses LAP).
        case lapButton
        /// Until heart rate stays below / above `bpm` for 5 seconds.
        case hrBelow, hrAbove
    }

    public var kind: Kind
    public var seconds: Double?
    public var meters: Double?
    public var bpm: Double?

    public static func time(_ seconds: Double) -> StepDuration { StepDuration(kind: .time, seconds: seconds) }
    public static func distance(_ meters: Double) -> StepDuration { StepDuration(kind: .distance, meters: meters) }
    public static let lapButton = StepDuration(kind: .lapButton)
    public static func hrBelow(_ bpm: Double) -> StepDuration { StepDuration(kind: .hrBelow, bpm: bpm) }
    public static func hrAbove(_ bpm: Double) -> StepDuration { StepDuration(kind: .hrAbove, bpm: bpm) }

    public init(kind: Kind, seconds: Double? = nil, meters: Double? = nil, bpm: Double? = nil) {
        self.kind = kind
        self.seconds = seconds
        self.meters = meters
        self.bpm = bpm
    }

    private enum Keys: String, CodingKey { case kind, seconds, meters, bpm }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let raw = (try? c.decode(String.self, forKey: .kind)) ?? ""
        seconds = try? c.decode(Double.self, forKey: .seconds)
        meters = try? c.decode(Double.self, forKey: .meters)
        bpm = try? c.decode(Double.self, forKey: .bpm)
        kind = Kind(rawValue: raw) ?? .lapButton
        // A step that can't end by itself is an open one.
        switch kind {
        case .time where !((seconds ?? 0) > 0),
             .distance where !((meters ?? 0) > 0),
             .hrBelow where !((bpm ?? 0) > 0),
             .hrAbove where !((bpm ?? 0) > 0):
            kind = .lapButton
        default: break
        }
    }
}

/// What a step aims at. Heart rate, cadence and speed can be measured; power
/// waits for a power meter.
public struct WorkoutTarget: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case none, hrZone, hrRange, cadence, speed, power
    }

    public enum Metric: String, Codable, Sendable {
        case heartRate, cadence, speed, power
    }

    public var kind: Kind
    public var zone: Int?
    /// bpm, rpm, km/h or watts.
    public var low: Double?
    public var high: Double?

    public static let none = WorkoutTarget(kind: .none)

    public init(kind: Kind, zone: Int? = nil, low: Double? = nil, high: Double? = nil) {
        self.kind = kind
        self.zone = zone
        self.low = low
        self.high = high
    }

    private enum Keys: String, CodingKey { case kind, zone, low, high }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        kind = Kind(rawValue: (try? c.decode(String.self, forKey: .kind)) ?? "") ?? .none
        zone = try? c.decode(Int.self, forKey: .zone)
        low = try? c.decode(Double.self, forKey: .low)
        high = try? c.decode(Double.self, forKey: .high)
        if kind == .none || range == nil {
            kind = .none
            zone = nil
            low = nil
            high = nil
        }
    }

    public var metric: Metric? {
        switch kind {
        case .none: return nil
        case .hrZone, .hrRange: return .heartRate
        case .cadence: return .cadence
        case .speed: return .speed
        case .power: return .power
        }
    }

    public var range: ClosedRange<Double>? {
        guard let low, let high, low > 0, high >= low else { return nil }
        return low...high
    }

    public var middle: Double? { range.map { ($0.lowerBound + $0.upperBound) / 2 } }

    /// Bike Dash can read it (no power meter yet).
    public var isMeasurable: Bool { metric != nil && metric != .power && range != nil }
}

/// One step of the expanded list, with where it sits in its repeat.
public struct FlatStep: Codable, Hashable, Sendable {
    public var step: WorkoutStep
    /// 1-based position in the workout.
    public var number: Int
    /// The top-level item it belongs to (a repeat's steps share it).
    public var repeatGroup: Int
    /// "Interval 2 of 3": which time round the repeat, and how many.
    public var repeatIteration: Int?
    public var repeatCount: Int?
}
