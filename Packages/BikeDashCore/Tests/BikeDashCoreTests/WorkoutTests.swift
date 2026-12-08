@testable import BikeDashCore
import XCTest

final class WorkoutTests: XCTestCase {
    /// The brief's example, as the PC service sends it.
    static let briefJSON = """
    {
      "id": "hub-42", "source": "hub", "name": "3x8 min sweet spot", "sport": "cycling",
      "updatedAt": "2026-12-07T10:00:00Z",
      "hrZones": {"from": "garmin", "zones": [{"zone":1,"low":102,"high":123},{"zone":2,"low":124,"high":142},
                  {"zone":3,"low":143,"high":164},{"zone":4,"low":165,"high":183},{"zone":5,"low":184,"high":206}]},
      "steps": [
        {"type": "warmup", "name": "Warm-up", "duration": {"kind": "time", "seconds": 600},
         "target": {"kind": "hrZone", "zone": 2, "low": 124, "high": 142}, "notes": "Easy spin"},
        {"type": "repeat", "count": 3, "steps": [
          {"type": "interval", "name": "Sweet spot", "duration": {"kind": "time", "seconds": 480},
           "target": {"kind": "cadence", "low": 85, "high": 95}},
          {"type": "recovery", "name": "Recover", "duration": {"kind": "time", "seconds": 240},
           "target": {"kind": "none"}}
        ]},
        {"type": "cooldown", "name": "Cool-down", "duration": {"kind": "lapButton"},
         "target": {"kind": "none"}}
      ]
    }
    """

    static func brief() throws -> Workout {
        try JSONDecoder().decode(Workout.self, from: Data(briefJSON.utf8))
    }

    /// 3 × (8 min at 85–95 rpm / 4 min easy), nothing else.
    static let threeByEight = Workout(id: "t", source: "hub", name: "3 × 8", steps: [
        .repeat(count: 3, steps: [
            .step(WorkoutStep(type: .interval, name: "Sweet spot", duration: .time(480),
                              target: WorkoutTarget(kind: .cadence, low: 85, high: 95))),
            .step(WorkoutStep(type: .recovery, name: "Recover", duration: .time(240))),
        ]),
    ])

    // MARK: - The format

    func testDecodesTheCommonFormatAndExpandsRepeats() throws {
        let w = try Self.brief()
        XCTAssertEqual(w.name, "3x8 min sweet spot")
        XCTAssertEqual(w.hrZones?.zones.count, 5)
        let flat = w.flatSteps
        XCTAssertEqual(flat.count, 8)
        XCTAssertEqual(flat.map(\.step.name), ["Warm-up", "Sweet spot", "Recover", "Sweet spot", "Recover",
                                               "Sweet spot", "Recover", "Cool-down"])
        XCTAssertEqual(flat[3].repeatIteration, 2)
        XCTAssertEqual(flat[3].repeatCount, 3)
        XCTAssertNil(flat[0].repeatIteration)
        XCTAssertEqual(flat[0].step.notes, "Easy spin")
        XCTAssertEqual(flat[0].step.target.metric, .heartRate)
        XCTAssertEqual(flat[1].step.target.range, 85...95)
        XCTAssertEqual(flat[7].step.duration.kind, .lapButton)
        XCTAssertEqual(w.estimatedSeconds, 600 + 3 * 720 + 300)
        // Round trip (the phone keeps the JSON).
        let again = try JSONDecoder().decode(Workout.self, from: JSONEncoder().encode(w))
        XCTAssertEqual(again, w)
    }

    func testUnknownOrBrokenPartsFallBackSafely() throws {
        let json = """
        {"id":"x","source":"garmin","name":"Odd","steps":[
          {"type":"mystery","duration":{"kind":"time"},"target":{"kind":"lasers","low":1,"high":2},
           "secondaryTarget":{"kind":"none"}},
          {"type":"interval","name":"  ","duration":{"kind":"hrAbove","bpm":150},"target":{"kind":"speed","low":30}}
        ]}
        """
        let w = try JSONDecoder().decode(Workout.self, from: Data(json.utf8))
        let flat = w.flatSteps
        XCTAssertEqual(flat[0].step.type, .other)
        XCTAssertEqual(flat[0].step.duration.kind, .lapButton, "a time step with no time is an open one")
        XCTAssertEqual(flat[0].step.target, .none)
        XCTAssertNil(flat[0].step.secondaryTarget)
        XCTAssertEqual(flat[1].step.name, "Interval")
        XCTAssertEqual(flat[1].step.duration, .hrAbove(150))
        XCTAssertEqual(flat[1].step.target, .none, "a target without a range is no target")
    }

    func testWordsForTheScreens() throws {
        let w = try Self.brief()
        XCTAssertEqual(WorkoutFormat.groupedLines(w.steps), [
            "Warm-up 10:00 · Zone 2 · 124–142 bpm",
            "3 × Sweet spot 8:00 · 85–95 rpm / Recover 4:00",
            "Cool-down Lap button · no target",
        ])
        XCTAssertEqual(WorkoutFormat.line(w.flatSteps[2].step), "Recover 4:00 · no target")
        XCTAssertEqual(WorkoutFormat.duration(.distance(2500)), "2.5 km")
        XCTAssertEqual(WorkoutFormat.duration(.distance(400)), "400 m")
        XCTAssertEqual(WorkoutFormat.duration(.hrBelow(120)), "until HR < 120")
        XCTAssertEqual(WorkoutFormat.clock(3900), "1:05:00")
        XCTAssertEqual(WorkoutFormat.target(WorkoutTarget(kind: .speed, low: 28, high: 32.5)), "28–32.5 km/h")
        // Harder steps make taller bars.
        let flat = w.flatSteps.map(\.step)
        let z = w.hrZones
        XCTAssertGreaterThan(WorkoutFormat.intensity(flat[1], zones: z), WorkoutFormat.intensity(flat[2], zones: z))
        XCTAssertEqual(WorkoutFormat.intensity(flat[0], zones: z), 0.4, accuracy: 0.001)   // zone 2 of 5
    }

    // MARK: - Running it

    /// Rides `seconds` more of the workout, one sample a second.
    @discardableResult
    static func ride(_ engine: inout WorkoutEngine, from t: inout Double, seconds: Int, metresPerSecond: Double = 8,
                     distance: inout Double, hr: Double? = 140, cadence: Double? = 90) -> [WorkoutEvent] {
        var events: [WorkoutEvent] = []
        for _ in 0..<seconds {
            t += 1
            distance += metresPerSecond
            events += engine.update(WorkoutSample(movingTime: t, distance: distance, heartRate: hr,
                                                  cadence: cadence, speedKph: metresPerSecond * 3.6))
        }
        return events
    }

    func testThreeByEightRunsEndToEnd() {
        var engine = WorkoutEngine(workout: Self.threeByEight, movingTime: 100, distance: 5000)
        var t = 100.0, d = 5000.0
        XCTAssertEqual(engine.current?.step.name, "Sweet spot")
        XCTAssertEqual(engine.progress, .time(left: 480, fraction: 0))

        var events = Self.ride(&engine, from: &t, seconds: 476, distance: &d)
        XCTAssertEqual(events, [])
        XCTAssertFalse(engine.isEndingSoon)
        events = Self.ride(&engine, from: &t, seconds: 1, distance: &d)
        XCTAssertEqual(events, [.countdown(3)])
        XCTAssertTrue(engine.isEndingSoon, "the Next banner is up for the last 3 seconds")
        XCTAssertEqual(Self.ride(&engine, from: &t, seconds: 2, distance: &d), [.countdown(2), .countdown(1)])
        XCTAssertEqual(Self.ride(&engine, from: &t, seconds: 1, distance: &d), [.stepChanged(from: 0, to: 1, reason: .completed)])
        XCTAssertEqual(engine.current?.step.name, "Recover")
        XCTAssertEqual(engine.current?.repeatIteration, 1)

        // The rest: 4 + 8 + 4 + 8 + 4 minutes.
        events = Self.ride(&engine, from: &t, seconds: 240 + 480 + 240 + 480 + 240, distance: &d)
        XCTAssertEqual(events.filter { if case .stepChanged = $0 { return true }; return false }.count, 4)
        XCTAssertEqual(events.filter { if case .countdown = $0 { return true }; return false }.count, 15)
        XCTAssertEqual(events.last, .finished)
        XCTAssertTrue(engine.isFinished)
        XCTAssertNil(engine.current)

        let result = engine.result()
        XCTAssertEqual(result.completed, 6)
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(result.seconds, 2160, accuracy: 0.001)
        XCTAssertEqual(result.timeInTarget ?? 0, 1, accuracy: 0.001, "90 rpm all the way")
        XCTAssertEqual(result.steps[0].averageCadence ?? 0, 90, accuracy: 0.001)
        XCTAssertEqual(result.steps[0].averageSpeedKph ?? 0, 28.8, accuracy: 0.001)
        XCTAssertNil(result.steps[1].inRange, "no target, no score")
        XCTAssertEqual(result.scoreText, "100%")
    }

    func testTheGaugeFollowsCadenceBelowInAndAboveRange() {
        var engine = WorkoutEngine(workout: Self.threeByEight, movingTime: 0, distance: 0)
        var t = 0.0, d = 0.0
        Self.ride(&engine, from: &t, seconds: 3, distance: &d, cadence: 70)
        XCTAssertEqual(engine.mainGauge?.state, .below)
        XCTAssertEqual(engine.mainGauge?.value ?? 0, 70, accuracy: 0.001)
        XCTAssertEqual(engine.mainGauge?.rangeText, "85–95 rpm")
        // One spike doesn't flip it: (70 + 70 + 130) / 3 = 90 is in range, but (70 + 70 + 100) / 3 isn't.
        Self.ride(&engine, from: &t, seconds: 1, distance: &d, cadence: 100)
        XCTAssertEqual(engine.mainGauge?.state, .below)
        Self.ride(&engine, from: &t, seconds: 3, distance: &d, cadence: 90)
        XCTAssertEqual(engine.mainGauge?.state, .inRange)
        Self.ride(&engine, from: &t, seconds: 3, distance: &d, cadence: 104)
        XCTAssertEqual(engine.mainGauge?.state, .above)
        // No cadence: grey, and the step goes on.
        Self.ride(&engine, from: &t, seconds: 3, distance: &d, cadence: nil)
        XCTAssertEqual(engine.mainGauge?.state, .noData)
        XCTAssertNil(engine.mainGauge?.value)
        XCTAssertEqual(engine.progress, .time(left: 480 - 13, fraction: 13.0 / 480))
    }

    func testPausingStopsTheStepClock() {
        var engine = WorkoutEngine(workout: Self.threeByEight, movingTime: 0, distance: 0)
        var t = 0.0, d = 0.0
        Self.ride(&engine, from: &t, seconds: 60, distance: &d)
        // Paused for two minutes: moving time and distance stand still.
        for _ in 0..<120 {
            XCTAssertEqual(engine.update(WorkoutSample(movingTime: t, distance: d, heartRate: 120, cadence: 0, speedKph: 0)), [])
        }
        XCTAssertEqual(engine.progress, .time(left: 420, fraction: 60.0 / 480))
        XCTAssertEqual(engine.elapsed, 60)
    }

    func testNextLapAndPrevious() {
        var engine = WorkoutEngine(workout: Self.threeByEight, movingTime: 0, distance: 0)
        var t = 0.0, d = 0.0
        Self.ride(&engine, from: &t, seconds: 30, distance: &d)
        XCTAssertEqual(engine.next(.lap), [.stepChanged(from: 0, to: 1, reason: .lap)])
        XCTAssertEqual(engine.records[0].status, .skipped, "a timed step cut short is skipped")
        XCTAssertEqual(engine.progress, .time(left: 240, fraction: 0), "the new step starts from its beginning")
        Self.ride(&engine, from: &t, seconds: 10, distance: &d)
        XCTAssertEqual(engine.next(), [.stepChanged(from: 1, to: 2, reason: .next)])
        XCTAssertEqual(engine.previous(), [.stepChanged(from: 2, to: 1, reason: .previous)])
        XCTAssertEqual(engine.current?.step.name, "Recover")
        XCTAssertEqual(engine.records[1].status, .running)
        XCTAssertEqual(engine.records[2].status, .notReached)
        XCTAssertEqual(engine.progress, .time(left: 240, fraction: 0), "back to the start of it")
        // End: the ride goes on, the workout is done.
        engine.end()
        XCTAssertTrue(engine.isFinished)
        XCTAssertTrue(engine.endedEarly)
        XCTAssertEqual(engine.update(WorkoutSample(movingTime: t + 1, distance: d)), [])
        let result = engine.result()
        XCTAssertEqual(result.skipped, 2)
        XCTAssertEqual(result.steps[5].status, .notReached)
    }

    func testAnOpenStepCountsUpAndNextCompletesIt() {
        let w = Workout(id: "o", source: "hub", name: "Open", steps: [
            .step(WorkoutStep(type: .cooldown, name: "Cool-down", duration: .lapButton)),
        ])
        var engine = WorkoutEngine(workout: w, movingTime: 0, distance: 0)
        var t = 0.0, d = 0.0
        Self.ride(&engine, from: &t, seconds: 95, distance: &d)
        XCTAssertEqual(engine.progress, .open(elapsed: 95))
        XCTAssertNil(engine.secondsLeft)
        XCTAssertEqual(engine.next(), [.finished])
        XCTAssertEqual(engine.result().completed, 1)
    }

    func testAHeartRateStepEndsOnceItHoldsFor5Seconds() {
        let w = Workout(id: "h", source: "garmin", name: "HR", steps: [
            .step(WorkoutStep(type: .recovery, name: "Recover", duration: .hrBelow(120))),
            .step(WorkoutStep(type: .interval, name: "Go", duration: .time(60))),
        ])
        var engine = WorkoutEngine(workout: w, movingTime: 0, distance: 0)
        var t = 0.0, d = 0.0
        XCTAssertEqual(Self.ride(&engine, from: &t, seconds: 3, distance: &d, hr: 118), [])
        XCTAssertEqual(Self.ride(&engine, from: &t, seconds: 1, distance: &d, hr: 125), [], "back above: the hold starts again")
        XCTAssertEqual(Self.ride(&engine, from: &t, seconds: 5, distance: &d, hr: 115), [])
        XCTAssertEqual(Self.ride(&engine, from: &t, seconds: 1, distance: &d, hr: 115), [.stepChanged(from: 0, to: 1, reason: .completed)])
        XCTAssertEqual(engine.records[0].status, .completed)
        // Missing heart rate never ends it.
        var other = WorkoutEngine(workout: w, movingTime: 0, distance: 0)
        var t2 = 0.0, d2 = 0.0
        XCTAssertEqual(Self.ride(&other, from: &t2, seconds: 30, distance: &d2, hr: nil), [])
        if case .heartRate(let elapsed, let bpm, let above)? = other.progress {
            XCTAssertEqual(elapsed, 30)
            XCTAssertEqual(bpm, 120)
            XCTAssertFalse(above)
        } else {
            XCTFail("expected a heart rate step")
        }
    }

    func testADistanceStepUsesTheRideDistanceAndCountsDownFromTheSpeed() {
        let w = Workout(id: "d", source: "hub", name: "Km", steps: [
            .step(WorkoutStep(type: .interval, name: "1 km", duration: .distance(1000),
                              target: WorkoutTarget(kind: .speed, low: 28, high: 32))),
            .step(WorkoutStep(type: .recovery, name: "Easy", duration: .time(60))),
        ])
        var engine = WorkoutEngine(workout: w, movingTime: 0, distance: 2000)
        var t = 0.0, d = 2000.0
        var events = Self.ride(&engine, from: &t, seconds: 121, distance: &d)   // 8 m/s: 968 m
        XCTAssertEqual(events, [])
        XCTAssertEqual(engine.progress, .distance(left: 32, fraction: 0.968))
        XCTAssertEqual(engine.secondsLeft ?? 0, 4, accuracy: 0.001)
        XCTAssertEqual(engine.mainGauge?.state, .inRange, "28.8 km/h")
        events = Self.ride(&engine, from: &t, seconds: 4, distance: &d)
        XCTAssertEqual(events, [.countdown(3), .countdown(2), .countdown(1), .stepChanged(from: 0, to: 1, reason: .completed)])
    }

    func testNudgesAfter10SecondsOutAndAtMostEvery30() {
        var engine = WorkoutEngine(workout: Self.threeByEight, movingTime: 0, distance: 0)
        var t = 0.0, d = 0.0
        var events = Self.ride(&engine, from: &t, seconds: 12, distance: &d, cadence: 75)
        // Out from second 1 (the 3-second average is 75): the nudge comes 10 s later.
        XCTAssertEqual(events, [.nudge(.speedUp)])
        events = Self.ride(&engine, from: &t, seconds: 28, distance: &d, cadence: 75)
        XCTAssertEqual(events, [], "not again within 30 s")
        events = Self.ride(&engine, from: &t, seconds: 1, distance: &d, cadence: 75)
        XCTAssertEqual(events, [.nudge(.speedUp)])
        // Back in range, then over: 10 s again, and still 30 s since the last.
        Self.ride(&engine, from: &t, seconds: 5, distance: &d, cadence: 90)
        events = Self.ride(&engine, from: &t, seconds: 40, distance: &d, cadence: 110)
        XCTAssertEqual(events, [.nudge(.slowDown)])
        // No target in the recovery: no nudges.
        _ = engine.next()
        XCTAssertEqual(Self.ride(&engine, from: &t, seconds: 60, distance: &d, cadence: 40), [])
        // Time in range was counted only where measured.
        let r = engine.records[0]
        XCTAssertEqual(r.measuredSeconds, 86, accuracy: 0.001)
        XCTAssertLessThan(r.inRangeFraction ?? 1, 0.2)
    }

    func testPickedUpAgainAfterTheAppCloses() throws {
        var engine = WorkoutEngine(workout: Self.threeByEight, movingTime: 0, distance: 0)
        var t = 0.0, d = 0.0
        Self.ride(&engine, from: &t, seconds: 500, distance: &d)
        var restored = try JSONDecoder().decode(WorkoutEngine.self, from: JSONEncoder().encode(engine))
        XCTAssertEqual(restored.index, 1)
        XCTAssertEqual(restored.progress, engine.progress)
        Self.ride(&restored, from: &t, seconds: 220, distance: &d)
        XCTAssertEqual(restored.index, 2)
    }

    func testAnEmptyWorkoutIsFinishedAtOnce() {
        let engine = WorkoutEngine(workout: Workout(id: "e", source: "hub", name: "E", steps: []), movingTime: 0, distance: 0)
        XCTAssertTrue(engine.isFinished)
        XCTAssertNil(engine.progress)
    }

    func testTheRideRecordKeepsTheWorkout() throws {
        var engine = WorkoutEngine(workout: Self.threeByEight, movingTime: 0, distance: 0)
        var t = 0.0, d = 0.0
        Self.ride(&engine, from: &t, seconds: 600, distance: &d)
        var session = RideSession()
        let t0 = Date(timeIntervalSince1970: 1_796_000_000)
        session.start(at: t0)
        session.workoutResult = engine.result()
        session = RideSession(restoring: try JSONDecoder().decode(RideSession.Snapshot.self, from: JSONEncoder().encode(session.snapshot)))
        session.finish(at: t0.addingTimeInterval(600))
        let record = try XCTUnwrap(session.record())
        XCTAssertEqual(record.workout?.name, "3 × 8")
        XCTAssertEqual(record.workout?.completed, 1)
    }
}
