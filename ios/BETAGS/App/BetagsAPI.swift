import Foundation

struct Fixture: Decodable, Identifiable {
    let id: Int
    let home: String
    let away: String
    let status: String
    let hg: Int?
    let ag: Int?
    let elapsed: Int?
    let kick: String
    var state: MatchAttributes.ContentState {
        .init(homeGoals: hg, awayGoals: ag, minute: elapsed, status: status)
    }
    var kickoff: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: kick) ?? ISO8601DateFormatter().date(from: kick)
    }
}
struct APIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

actor BetagsAPI {
    private let base = URL(string: "https://djvjhtkvghxnwlmaldiz.supabase.co")!
    private let key = Bundle.main.object(forInfoDictionaryKey: "BETAGSPublicKey") as? String ?? ""
    private struct Auth: Decodable {
        let access_token: String
        let refresh_token: String
        let expires_in: Int
    }
    private struct Session {
        let auth: Auth
        let expires: Date
    }
    private var session: Session?
    private var renewal: Task<Auth, Error>?
    private var generation = 0

    func signIn(email: String, password: String) async throws {
        let auth: Auth = try await request("auth/v1/token", query: [.init(name:"grant_type", value:"password")],
                                           body: ["email":email, "password":password], bearer:nil)
        generation += 1
        session = Session(auth: auth, expires: Date().addingTimeInterval(Double(auth.expires_in)))
    }
    func signOut() {
        generation += 1
        renewal?.cancel()
        renewal = nil
        session = nil
    }

    private func access() async throws -> String {
        guard let current = session else { throw APIError(message:"Inicia sesión nuevamente.") }
        if current.expires.timeIntervalSinceNow > 60 { return current.auth.access_token }
        let g = generation
        let task: Task<Auth, Error>
        if let existing = renewal { task = existing }
        else {
            task = Task {
                try await self.request("auth/v1/token", query: [.init(name:"grant_type", value:"refresh_token")],
                                       body:["refresh_token":current.auth.refresh_token], bearer:nil)
            }
            renewal = task
        }
        do {
            let auth = try await task.value
            guard g == generation else { throw CancellationError() }
            session = Session(auth:auth, expires:Date().addingTimeInterval(Double(auth.expires_in)))
            renewal = nil
            return auth.access_token
        } catch {
            if g == generation { renewal = nil }
            throw error
        }
    }

    private func request<T:Decodable>(_ path:String, query:[URLQueryItem] = [],
        body:[String:String]? = nil, bearer:String?) async throws -> T {
        guard key.hasPrefix("sb_publishable_") || key.hasPrefix("eyJ") else {
            throw APIError(message:"Falta configurar BETAGS_PUBLIC_KEY.")
        }
        var parts = URLComponents(url:base.appendingPathComponent(path), resolvingAgainstBaseURL:false)!
        if !query.isEmpty { parts.queryItems = query }
        guard let url = parts.url else { throw APIError(message:"Dirección inválida.") }
        var req = URLRequest(url:url)
        req.timeoutInterval = 20
        req.setValue(key, forHTTPHeaderField:"apikey")
        if let bearer { req.setValue("Bearer " + bearer, forHTTPHeaderField:"Authorization") }
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField:"Content-Type")
            req.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await URLSession.shared.data(for:req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw APIError(message: code == 401 || code == 400 ? "No se pudo autenticar o la sesión expiró." : "Error de BETAGS (\(code)).")
        }
        return try JSONDecoder().decode(T.self,from:data)
    }

    func favorites() async throws -> [Fixture] {
        struct WatchList: Decodable { let matches:[String:[String]] }
        let auth = try await access()
        let watch:WatchList = try await request("rest/v1/rpc/sc_watch_list",body:[:],bearer:auth)
        let ids = watch.matches.keys.compactMap(Int.init).sorted()
        var result:[Fixture] = []
        for start in stride(from:0,to:ids.count,by:100) {
            let chunk = ids[start..<min(ids.count,start+100)].map(String.init).joined(separator:",")
            let rows:[Fixture] = try await request("rest/v1/sc_games",query:[
                .init(name:"select",value:"id,home,away,status,hg,ag,elapsed,kick"),
                .init(name:"id",value:"in.(\(chunk))"),
                .init(name:"limit",value:"100")
            ],bearer:auth)
            result += rows
        }
        return result.sorted {
            if $0.state.active != $1.state.active { return $0.state.active }
            return ($0.kickoff ?? .distantFuture) > ($1.kickoff ?? .distantFuture)
        }
    }

    func register(activityId:String, fixture:Int, token:String) async throws {
        let auth = try await access()
        // PostgREST coerces the JSON string to the integer argument.
        let _:Bool = try await request("rest/v1/rpc/sc_ios_register_activity",
            body:["p_activity_id":activityId,"p_fixture":String(fixture),"p_token":token],bearer:auth)
    }
    func stop(activityId:String) async throws {
        let auth = try await access()
        let _:Bool = try await request("rest/v1/rpc/sc_ios_stop_activity",body:["p_activity_id":activityId],bearer:auth)
    }
}
