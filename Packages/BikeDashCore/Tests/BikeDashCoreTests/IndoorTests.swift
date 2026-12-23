import XCTest
@testable import BikeDashCore

/// Indoor mode: a wheel-on trainer, speed from the wheel sensor only.
final class IndoorTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func at(_ seconds: Double) -> Date {
        t0.addingTimeInterval(seconds)
    }

    func testIndoorNeverFallsBackToGPS() {
        var picker = SpeedSourcePicker()
        picker.indoor = true
        for s in 0...60 {
            picker.update(sensorConnected: false, ride: .riding, pedalling: true, at: at(Double(s)))
        }
        XCTAssertEqual(picker.source, .sensor)
        XCTAssertNil(picker.secondsUntilFallback(at: at(60)))
    }

    func testIndoorOverridesTheGPSPreference() {
        var picker = SpeedSourcePicker(preference: .gps)
        XCTAssertEqual(picker.source, .gps)
        picker.indoor = true
        XCTAssertTrue(picker.update(sensorConnected: true, ride: .idle, pedalling: false, at: t0))
        XCTAssertEqual(picker.source, .sensor)
        // Back outdoors, the preference counts again.
        picker.indoor = false
        XCTAssertTrue(picker.update(sensorConnected: true, ride: .idle, pedalling: false, at: at(1)))
        XCTAssertEqual(picker.source, .gps)
    }

    func testGoingIndoorMidFallbackHandsBackToTheSensor() {
        var picker = SpeedSourcePicker()
        for s in 0...11 {
            picker.update(sensorConnected: false, ride: .riding, pedalling: false, at: at(Double(s)))
        }
        XCTAssertEqual(picker.source, .gpsFallback)
        picker.indoor = true
        picker.update(sensorConnected: false, ride: .riding, pedalling: false, at: at(12))
        XCTAssertEqual(picker.source, .sensor)
    }

    func testIndoorRideIsKeptInTheSnapshotAndRecord() throws {
        var ride = RideSession(settings: .wheelSensor(autoPause: true))
        ride.indoor = true
        ride.start(at: t0)
        ride.addMovement(distance: 0, speed: 8, at: t0, stillSince: nil)
        ride.addMovement(distance: 800, speed: 8, at: at(100), stillSince: nil)

        let restored = RideSession(restoring: ride.snapshot)
        XCTAssertTrue(restored.indoor)

        ride.finish(at: at(100))
        let record = try XCTUnwrap(ride.record())
        XCTAssertEqual(record.indoor, true)
        XCTAssertEqual(record.distance, 800, accuracy: 0.001)
        let decoded = try JSONDecoder().decode(RideRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(decoded.indoor, true)
    }

    func testOutdoorAndOlderRidesAreNotIndoor() throws {
        var ride = RideSession()
        ride.start(at: t0)
        ride.finish(at: at(60))
        XCTAssertNil(ride.snapshot.indoor)
        XCTAssertNil(try XCTUnwrap(ride.record()).indoor)

        // A ride.json from before indoor mode.
        let old = """
        {"state":{"riding":{}},"movingBefore":0,"distance":1234,"maxSpeed":5,\
        "heartRateTotal":0,"heartRateSamples":0,"maxHeartRate":0,"startedAt":800000000,"ridingSince":800000000}
        """
        let snapshot = try JSONDecoder().decode(RideSession.Snapshot.self, from: Data(old.utf8))
        XCTAssertFalse(RideSession(restoring: snapshot).indoor)
    }
}
