import SwiftUI

struct RootView: View {
    let ride: RideController
    let spotify: SpotifyController
    let history: RideHistory
    let routes: RouteLibrary
    let workouts: WorkoutLibrary
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        MainView(ride: ride, spotify: spotify, history: history, routes: routes, workouts: workouts)
            // Any touch brightens a dimmed ride screen.
            .background(WindowTouchHook { ride.wakeScreen() })
            .onOpenURL { url in
                // A tap on the Live Activity; everything else is Spotify's sign-in reply.
                if RideLink.isRide(url) {
                    ride.showRideScreen()
                } else {
                    spotify.handle(url)
                }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                switch phase {
                case .active:
                    ride.appBecameActive()
                    spotify.appBecameActive()
                case .inactive:
                    ride.appBecameInactive()
                case .background:
                    ride.appWentToBackground()
                    spotify.appWentToBackground()
                @unknown default:
                    break
                }
            }
            .task {
                if DemoMode.isOn {
                    DemoMode.load(ride: ride, spotify: spotify, history: history, routes: routes, workouts: workouts)
                }
            }
    }
}
