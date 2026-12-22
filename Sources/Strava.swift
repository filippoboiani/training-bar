// Strava: sign-in on a local port, the API calls, the Keychain and the local cache.
import AppKit
import Foundation
import Network
import Security

struct Activity: Codable, Identifiable, Hashable {
    let id: Int
    let name: String
    let sport: String     // Strava sport_type
    let start: String     // local time, "yyyy-MM-ddTHH:mm:ss"
    let seconds: Int      // moving time
    let meters: Double
    let climb: Double
    let hr: Double?
    let maxHr: Double?
    let watts: Double?    // weighted average from a power meter; nil without one
    let powerMeter: Bool

    var date: String { String(start.prefix(10)) }
    var minutes: Int { seconds / 60 }
    var isRide: Bool { ["Ride", "MountainBikeRide", "GravelRide", "VirtualRide", "Velomobile", "Handcycle"].contains(sport) }
}

private struct StravaActivity: Decodable {
    let id: Int
    let name: String
    let sport_type: String
    let start_date_local: String
    let moving_time: Int
    let distance: Double
    let total_elevation_gain: Double
    let average_heartrate: Double?
    let max_heartrate: Double?
    let weighted_average_watts: Double?
    let average_watts: Double?
    let device_watts: Bool?

    var activity: Activity {
        let meter = device_watts ?? false  // without a meter Strava estimates power: not good enough for load
        return Activity(id: id, name: name, sport: sport_type, start: String(start_date_local.prefix(19)), seconds: moving_time,
                        meters: distance, climb: total_elevation_gain, hr: average_heartrate, maxHr: max_heartrate,
                        watts: meter ? (weighted_average_watts ?? average_watts) : nil, powerMeter: meter)
    }
}

struct Athlete: Decodable {
    let firstname: String?
    let measurement_preference: String?
}

enum StravaError: LocalizedError, Equatable {
    case notFound
    case message(String)

    var errorDescription: String? {
        switch self {
        case .notFound: "Not found on Strava."
        case .message(let m): m
        }
    }
}

// MARK: Keychain: the Strava app keys and tokens

struct Credentials: Codable {
    var clientId: String
    var clientSecret: String
    var accessToken: String?
    var refreshToken: String?
    var expiresAt: Double?
}

enum Keychain {
    static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                       kSecAttrService as String: "Training Bar", kSecAttrAccount as String: "strava"]

    static func load() -> Credentials? {
        var q = query
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    static func save(_ c: Credentials?) {
        SecItemDelete(query as CFDictionary)
        guard let c, let data = try? JSONEncoder().encode(c) else { return }
        var q = query
        q[kSecValueData as String] = data
        SecItemAdd(q as CFDictionary, nil)
    }
}

// MARK: Cache: activities and power curves, in Application Support

struct Cache: Codable {
    var activities: [Activity] = []
    var curves: [String: [Int]] = [:]  // activity id -> best watts for each of Durations.seconds; [] when the ride has no stream
    var imperial = false
    var name = ""
}

enum Store {
    static let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Training Bar")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cache.json")
    }()

    static func load() -> Cache {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) } ?? Cache()
    }

    static func save(_ c: Cache) {
        try? JSONEncoder().encode(c).write(to: url, options: .atomic)
    }

    static func delete() {
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: API

@MainActor
final class Strava {
    private(set) var creds = Keychain.load()
    var connected: Bool { creds?.refreshToken != nil }

    /// Opens Strava's consent page in the browser and waits for its redirect to 127.0.0.1.
    private func authorize(clientId: String) async throws -> String {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)  // never reachable from the network
        let listener = try NWListener(using: params)
        let state = UUID().uuidString
        return try await withCheckedThrowingContinuation { cont in
            var done = false
            func finish(_ r: Result<String, Error>) {
                if done { return }
                done = true
                listener.cancel()
                cont.resume(with: r)
            }
            listener.newConnectionHandler = { conn in
                conn.start(queue: .main)
                conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                    let line = data.flatMap { String(data: $0, encoding: .utf8) }?.components(separatedBy: "\r\n").first ?? ""
                    let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    let items = URLComponents(string: path)?.queryItems ?? []
                    func q(_ n: String) -> String? { items.first { $0.name == n }?.value }
                    let callback = path.hasPrefix("/callback")
                    let ok = callback && q("state") == state && q("code") != nil
                    let body = !callback ? "Not found" : ok ? "Training Bar is connected to Strava. You can close this tab." : "Strava did not connect. Close this tab and try again."
                    let head = callback ? "200 OK" : "404 Not Found"
                    let resp = "HTTP/1.1 \(head)\r\nContent-Type: text/plain; charset=utf-8\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
                    conn.send(content: resp.data(using: .utf8), completion: .contentProcessed { _ in conn.cancel() })
                    guard callback else { return }
                    if ok { finish(.success(q("code")!)) } else {
                        finish(.failure(StravaError.message(q("error") == "access_denied" ? "You denied access on Strava." : "Strava sent no sign-in code.")))
                    }
                }
            }
            listener.stateUpdateHandler = { st in
                switch st {
                case .ready:
                    var c = URLComponents(string: "https://www.strava.com/oauth/authorize")!
                    c.queryItems = [URLQueryItem(name: "client_id", value: clientId),
                                    URLQueryItem(name: "redirect_uri", value: "http://127.0.0.1:\(listener.port!.rawValue)/callback"),
                                    URLQueryItem(name: "response_type", value: "code"),
                                    URLQueryItem(name: "approval_prompt", value: "auto"),
                                    URLQueryItem(name: "scope", value: "read,activity:read_all"),
                                    URLQueryItem(name: "state", value: state)]
                    NSWorkspace.shared.open(c.url!)
                case .failed(let e):
                    finish(.failure(e))
                default:
                    break
                }
            }
            listener.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 300) {
                finish(.failure(StravaError.message("No answer from Strava in 5 minutes. Try again.")))
            }
        }
    }

    private func token(_ params: [String: String]) async throws -> Credentials {
        var r = URLRequest(url: URL(string: "https://www.strava.com/oauth/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        r.httpBody = form.percentEncodedQuery?.data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: r)
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let access = j["access_token"] as? String else {
            let why = (j["message"] as? String).map { ": \($0)" } ?? ""
            throw StravaError.message("Strava refused the sign-in\(why). Check the Client ID and Client Secret.")
        }
        return Credentials(clientId: params["client_id"]!, clientSecret: params["client_secret"]!, accessToken: access,
                           refreshToken: j["refresh_token"] as? String ?? params["refresh_token"],
                           expiresAt: (j["expires_at"] as? NSNumber)?.doubleValue)
    }

    func connect(clientId: String, clientSecret: String) async throws {
        let code = try await authorize(clientId: clientId)
        creds = try await token(["client_id": clientId, "client_secret": clientSecret, "code": code, "grant_type": "authorization_code"])
        Keychain.save(creds)
    }

    func disconnect() {
        creds = nil
        Keychain.save(nil)
    }

    private func accessToken() async throws -> String {
        guard let c = creds, let refresh = c.refreshToken else { throw StravaError.message("Not connected to Strava.") }
        if let t = c.accessToken, (c.expiresAt ?? 0) > Date().timeIntervalSince1970 + 120 { return t }
        creds = try await token(["client_id": c.clientId, "client_secret": c.clientSecret, "refresh_token": refresh, "grant_type": "refresh_token"])
        Keychain.save(creds)
        return creds!.accessToken!
    }

    private func get(_ path: String, _ query: [String: String] = [:]) async throws -> Data {
        var c = URLComponents(string: "https://www.strava.com/api/v3" + path)!
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var r = URLRequest(url: c.url!)
        r.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: r)
        switch (resp as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return data
        case 404: throw StravaError.notFound
        case 401: throw StravaError.message("Strava access ended. Open Settings, disconnect and connect again.")
        case 429: throw StravaError.message("Strava's request limit is reached. The data updates again in 15 minutes.")
        case let code: throw StravaError.message("Strava answered with error \(code).")
        }
    }

    func athlete() async throws -> Athlete {
        try JSONDecoder().decode(Athlete.self, from: try await get("/athlete"))
    }

    func activities(after: Date) async throws -> [Activity] {
        var out: [Activity] = []
        for page in 1... {
            let data = try await get("/athlete/activities", ["after": String(Int(after.timeIntervalSince1970)), "per_page": "200", "page": String(page)])
            let batch = try JSONDecoder().decode([StravaActivity].self, from: data)
            out += batch.map(\.activity)
            if batch.count < 200 { break }
        }
        return out
    }

    /// The ride's power, one value per second.
    func watts(_ id: Int) async throws -> [Double] {
        struct Stream: Decodable { let data: [Double?] }
        do {
            let data = try await get("/activities/\(id)/streams", ["keys": "time,watts", "key_by_type": "true"])
            let s = try JSONDecoder().decode([String: Stream].self, from: data)
            guard let t = s["time"]?.data, let w = s["watts"]?.data, t.count == w.count else { return [] }
            return resample(time: t.map { $0 ?? 0 }, watts: w)
        } catch StravaError.notFound {
            return []
        }
    }
}
