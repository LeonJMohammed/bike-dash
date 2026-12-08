import BikeDashCore
import Foundation

/// The home PC's workouts service (server/workouts.js) behind the Cloudflare
/// Tunnel: Training Hub's bike workouts (later Garmin Connect's too), in one
/// format. Same app key as the routes (Info.plist RoutesAppKey).
struct WorkoutsService {
    let baseURL: URL
    let appKey: String

    /// The routes service's failures read the same here, with workout words.
    typealias Failure = RoutesService.Failure

    /// From Info.plist; nil when this build has no routes key.
    static var configured: WorkoutsService? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "WorkoutsServiceURL") as? String,
              let url = URL(string: text), !text.isEmpty,
              let key = Bundle.main.object(forInfoDictionaryKey: "RoutesAppKey") as? String,
              key.hasPrefix("v1.") else { return nil }
        return WorkoutsService(baseURL: url, appKey: key)
    }

    func list(source: String) async throws -> WorkoutList {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "source", value: source)]
        guard let url = components?.url else { throw Failure.server("bad_url") }
        let data = try await get(url, timeout: 30)
        guard let list = try? JSONDecoder().decode(WorkoutList.self, from: data) else {
            throw Failure.server("bad_reply")
        }
        return list
    }

    /// The Garmin Connect calendar's bike workouts on a day ("YYYY-MM-DD").
    func scheduled(on day: String) async throws -> WorkoutList {
        var components = URLComponents(url: baseURL.appendingPathComponent("garmin/scheduled"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "date", value: day)]
        guard let url = components?.url else { throw Failure.server("bad_url") }
        let data = try await get(url, timeout: 90)
        guard let list = try? JSONDecoder().decode(WorkoutList.self, from: data) else {
            throw Failure.server("bad_reply")
        }
        return list
    }

    func workout(_ summary: WorkoutSummary) async throws -> Workout {
        let url = baseURL.appendingPathComponent(summary.source).appendingPathComponent(summary.nativeID)
        let data = try await get(url, timeout: 60)
        guard let workout = try? JSONDecoder().decode(Workout.self, from: data) else {
            throw Failure.server("bad_reply")
        }
        return workout
    }

    private func get(_ url: URL, timeout: TimeInterval) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("Bearer \(appKey)", forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await NoRedirects.session.data(for: request)
        } catch {
            throw Failure.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200: return data
        case 300..<400: throw Failure.blocked
        case 401: throw Failure.refused
        default:
            let code = (try? JSONDecoder().decode(ErrorReply.self, from: data))?.error
            throw Failure.server(code ?? "http_\(status)")
        }
    }

    private struct ErrorReply: Decodable {
        let error: String?
    }

    /// What a failure means for workouts (the routes wording mentions Strava).
    static func message(_ failure: Failure) -> String {
        switch failure {
        case .offline: return "PC offline: can't reach the home PC. Workouts on this phone still work."
        case .blocked: return "The workouts address is behind the Cloudflare login. It needs the Access bypass, like the routes."
        case .refused: return "The home PC didn't accept this build's key."
        case .server(let code):
            switch code {
            case "hub_unreadable": return "The home PC couldn't read Training Hub's workouts. Try again in a moment."
            case "source_not_available": return "That source isn't available yet."
            case "garmin_login": return "Garmin Connect needs signing in again on the PC (npm run garmin-login in Training Hub), and there's no saved copy yet."
            case "garmin_unavailable": return "Garmin Connect didn't answer, and there's no saved copy yet. Try again in a few minutes."
            case "not_found": return "That workout isn't in Training Hub any more."
            default: return "The home PC couldn't get the workouts (\(code))."
            }
        }
    }
}
