import BikeDashCore
import SwiftUI

/// One screen: the numbers (with a route picked, fewer numbers and the map), a
/// row of small ride buttons, Spotify, and the heart rate zone strip along the
/// very bottom. Routes, Workouts, History and Settings open as sheets from the
/// small buttons. On a workout ride, the workout page comes first and a swipe
/// goes to the map (or the numbers) and back, as on the Edge.
struct MainView: View {
    enum Panel: String, Identifiable {
        case routes, workouts, history, settings
        var id: String { rawValue }
    }

    let ride: RideController
    let spotify: SpotifyController
    let history: RideHistory
    let routes: RouteLibrary
    let workouts: WorkoutLibrary
    /// `-sheet routes|workouts|history|settings` opens one at launch (simulator screenshots).
    @State private var panel = Panel(rawValue: UserDefaults.standard.string(forKey: "sheet") ?? "")
    /// On a workout ride: 0 the workout page, 1 the map or the numbers.
    @State private var page = UserDefaults.standard.integer(forKey: "ridePage")

    var body: some View {
        VStack(spacing: 0) {
            if let lap = ride.lapShowing {
                LapPage(lap: lap) { ride.dismissLap() }
            } else if let runner = ride.workout {
                TabView(selection: $page) {
                    WorkoutPage(ride: ride, runner: runner)
                        .tag(0)
                    ridePage
                        .tag(1)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            } else {
                ridePage
            }
            if ride.session.state == .idle, let armed = workouts.armed {
                WorkoutStartStrip(name: armed.name) { ride.start(withWorkout: false) }
            }
            RideControlRow(
                ride: ride,
                routePicked: routes.nextRide != nil,
                workoutArmed: workouts.armed != nil,
                showRoutes: { panel = .routes },
                showWorkouts: { panel = .workouts },
                showHistory: { panel = .history },
                showSettings: { panel = .settings }
            )
            NowPlayingPanel(spotify: spotify)
            HeartRateZoneBar(ride: ride)
        }
        .overlay(alignment: .top) {
            if ride.reminderShowing, !ride.workoutBannerShowing {
                ReminderBanner { ride.dismissReminder() }
            }
        }
        .overlay {
            if let banner = ride.workout?.banner {
                WorkoutBannerView(banner: banner)
                    .ignoresSafeArea()
            }
        }
        // Indoors the lines and labels turn violet (not the sheets or the summary).
        .environment(\.rideAccent, ride.showsIndoor ? Theme.indoor : nil)
        .background(Color.black.ignoresSafeArea())
        .onChange(of: ride.workout == nil) { _, none in
            // A workout starting opens on its page (`-ridePage 1`: the other, for screenshots).
            if !none { page = UserDefaults.standard.integer(forKey: "ridePage") }
        }
        .onChange(of: ride.rideScreenRequests) {
            panel = nil
        }
        .sheet(item: $panel) { panel in
            switch panel {
            case .routes: RoutesView(library: routes)
            case .workouts: WorkoutsView(library: workouts)
            case .history: HistoryView(history: history)
            case .settings: SettingsView(ride: ride, spotify: spotify)
            }
        }
        .fullScreenCover(isPresented: summaryShown) {
            if let record = ride.session.record() {
                RideSummaryView(record: record) { ride.newRide() }
            }
        }
    }

    /// The map with a route picked, otherwise the numbers.
    @ViewBuilder private var ridePage: some View {
        if let route = ride.mapRoute {
            RouteRidePage(ride: ride, route: route, navigator: ride.navigator, showWorkout: { page = 0 })
        } else {
            MetricsPage(ride: ride, showWorkout: { page = 0 })
        }
    }

    /// Shown while the ride is finished; DONE starts afresh.
    private var summaryShown: Binding<Bool> {
        Binding(
            get: { ride.session.state == .finished },
            set: { shown in
                if !shown { ride.newRide() }
            }
        )
    }
}

/// Above the ride buttons before a ride with a workout armed: START runs it, or
/// ride without it (it stays armed).
struct WorkoutStartStrip: View {
    let name: String
    let rideWithout: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "chart.bar.fill")
                .foregroundStyle(Theme.workout)
            VStack(alignment: .leading, spacing: 0) {
                Text("START WITH WORKOUT")
                    .font(Theme.tileLabel)
                    .foregroundStyle(Theme.dim)
                Text(name)
                    .font(.system(size: 18, weight: .bold).width(.condensed))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button(action: rideWithout) {
                Text("RIDE WITHOUT WORKOUT")
                    .font(Theme.tileLabel)
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .overlay(Capsule().strokeBorder(Theme.outline, lineWidth: 1.5))
                    .foregroundStyle(Color.white)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: 52)
        .overlay(alignment: .top) { HorizontalRule() }
    }
}

/// The compact workout line on the map and number pages: step, time left and
/// an in-range dot. A tap goes to the workout page.
struct WorkoutLineView: View {
    let runner: WorkoutRunner
    let open: () -> Void

    var body: some View {
        let engine = runner.engine
        Button(action: open) {
            HStack(spacing: 8) {
                Circle()
                    .fill(engine.mainGauge?.state.colour ?? Theme.dim)
                    .frame(width: 12, height: 12)
                Text(engine.current?.step.name.uppercased() ?? (engine.endedEarly ? "WORKOUT ENDED" : "WORKOUT DONE"))
                    .font(.system(size: 18, weight: .heavy).width(.condensed))
                    .foregroundStyle(engine.current.map { $0.step.type.colour } ?? Theme.workout)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(left(engine))
                    .font(.system(size: 20, weight: .bold).width(.condensed).monospacedDigit())
                    .foregroundStyle(Color.white)
                if let target = engine.mainGauge?.rangeText {
                    Text(target)
                        .font(Theme.tileLabel)
                        .foregroundStyle(Theme.dim)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Workout: open the workout page")
    }

    private func left(_ engine: WorkoutEngine) -> String {
        switch engine.progress {
        case .time(let left, _): return WorkoutFormat.clock(left)
        case .distance(let left, _): return WorkoutFormat.metres(left)
        case .open(let elapsed), .heartRate(let elapsed, _, _): return "+" + WorkoutFormat.clock(elapsed)
        case nil: return ""
        }
    }
}
