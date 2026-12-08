import SwiftUI

@main
struct BikeDashApp: App {
    // Created at launch so Bluetooth state restoration can hand the watch and
    // sensors back, and a ride saved before the app closed is picked up again.
    @State private var history: RideHistory
    @State private var routes: RouteLibrary
    @State private var workouts: WorkoutLibrary
    @State private var ride: RideController
    @State private var spotify: SpotifyController

    init() {
        let history = RideHistory()
        let routes = RouteLibrary()
        let workouts = WorkoutLibrary()
        _history = State(initialValue: history)
        _routes = State(initialValue: routes)
        _workouts = State(initialValue: workouts)
        _ride = State(initialValue: RideController(
            heartRate: HeartRateService(),
            sensors: CyclingSensorService(),
            location: LocationService(),
            altimeter: AltimeterService(),
            history: history,
            routes: routes,
            workouts: workouts
        ))
        _spotify = State(initialValue: SpotifyController())
    }

    var body: some Scene {
        WindowGroup {
            RootView(ride: ride, spotify: spotify, history: history, routes: routes, workouts: workouts)
                .preferredColorScheme(.dark)
        }
    }
}
