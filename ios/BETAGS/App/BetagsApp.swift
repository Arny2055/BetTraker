import ActivityKit
import SwiftUI

@main
struct BetagsApp: App {
    var body: some Scene { WindowGroup { Scoreboard() } }
}

@MainActor
final class ScoreModel: ObservableObject {
    @Published var games:[Fixture] = []
    @Published var signedIn = false
    @Published var loading = false
    @Published var error:String?
    @Published var tracked:Set<Int> = []
    private let api = BetagsAPI()
    private var observers:[String:Task<Void,Never>] = [:]
    private let remote = (Bundle.main.object(forInfoDictionaryKey:"BETAGSRemoteUpdates") as? String) == "YES"

    var remoteEnabled: Bool { remote }

    func login(email:String,password:String) async {
        guard !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            // Sessions are intentionally in-memory. End any leftover activities before using another account.
            for activity in Activity<MatchAttributes>.activities {
                await activity.end(nil,dismissalPolicy:.immediate)
            }
            try await api.signIn(email:email,password:password)
            games = try await api.favorites()
            signedIn = true
        } catch {
            await api.signOut()
            self.error = error.localizedDescription
        }
    }

    func refresh() async {
        guard signedIn, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let latest = try await api.favorites()
            guard signedIn, !Task.isCancelled else { return }
            games = latest
            let byId = Dictionary(uniqueKeysWithValues:latest.map { ($0.id,$0) })
            for activity in Activity<MatchAttributes>.activities {
                guard let game = byId[activity.attributes.fixtureId] else {
                    await finish(activity, immediate:true)
                    continue
                }
                if game.state.terminal {
                    await finish(activity, state:game.state)
                } else if !remote {
                    await activity.update(ActivityContent(state:game.state, staleDate:Date().addingTimeInterval(120)))
                }
            }
            updateTracked()
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func start(_ game:Fixture) async {
        guard signedIn, game.state.active, !tracked.contains(game.id), ActivityAuthorizationInfo().areActivitiesEnabled else {
            error = "Selecciona un partido en vivo y habilita Actividades en vivo en Ajustes."
            return
        }
        do {
            let activity = try Activity.request(
                attributes:MatchAttributes(fixtureId:game.id,home:game.home,away:game.away),
                content:ActivityContent(state:game.state,staleDate:Date().addingTimeInterval(120)),
                pushType:remote ? .token : nil)
            updateTracked()
            if remote {
                observers[activity.id] = Task { [weak self] in
                    for await token in activity.pushTokenUpdates {
                        guard let self, !Task.isCancelled else { break }
                        let hex = token.map { String(format:"%02x",$0) }.joined()
                        var registered = false
                        for delay in [0,2,5] {
                            if delay > 0 { try? await Task.sleep(for:.seconds(delay)) }
                            guard !Task.isCancelled else { return }
                            do {
                                try await self.api.register(activityId:activity.id, fixture:game.id, token:hex)
                                registered = true; break
                            } catch { self.error = "No se pudo registrar el marcador remoto." }
                        }
                        if !registered {
                            await self.finish(activity, immediate:true)
                            return
                        }
                    }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    func stop(_ game:Fixture) async {
        for activity in Activity<MatchAttributes>.activities where activity.attributes.fixtureId == game.id {
            await finish(activity, immediate:true)
        }
    }

    private func finish(_ activity:Activity<MatchAttributes>,state:MatchAttributes.ContentState? = nil,immediate:Bool = false) async {
        observers.removeValue(forKey:activity.id)?.cancel()
        if remote {
            do { try await api.stop(activityId:activity.id) }
            catch { error = "El marcador local se cerró; no se confirmó la baja del token remoto." }
        }
        let content = ActivityContent(state:state ?? activity.content.state,staleDate:nil)
        await activity.end(content,dismissalPolicy:immediate ? .immediate : .after(Date().addingTimeInterval(900)))
        updateTracked()
    }

    func logout() async {
        signedIn = false
        for activity in Activity<MatchAttributes>.activities { await finish(activity, immediate:true) }
        await api.signOut()
        games = []; error = nil
    }
    private func updateTracked() {
        tracked = Set(Activity<MatchAttributes>.activities.map(\.attributes.fixtureId))
    }
}

struct Scoreboard: View {
    @StateObject private var model = ScoreModel()
    @Environment(\.scenePhase) private var phase
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Group {
                if model.signedIn {
                    List {
                        Section {
                            ForEach(model.games) { game in
                                VStack(alignment:.leading,spacing:8) {
                                    HStack {
                                        VStack(alignment:.leading) {
                                            Text(game.home).fontWeight(.semibold)
                                            Text(game.away).fontWeight(.semibold)
                                        }
                                        Spacer()
                                        VStack(alignment:.trailing) {
                                            Text(game.state.score).font(.title2.bold()).monospacedDigit()
                                            Text(game.state.label).font(.caption).foregroundStyle(.mint)
                                        }
                                    }
                                    if let kickoff = game.kickoff { Text(kickoff,style:.date).font(.caption).foregroundStyle(.secondary) }
                                    if model.tracked.contains(game.id) {
                                        Button("Dejar de mostrar") { Task { await model.stop(game) } }.buttonStyle(.bordered)
                                    } else if game.state.active {
                                        Button("Mostrar en pantalla bloqueada") { Task { await model.start(game) } }
                                            .buttonStyle(.borderedProminent).tint(.mint).foregroundStyle(.black)
                                    }
                                }.padding(.vertical,6)
                            }
                            if model.games.isEmpty { Text("Marca partidos como favoritos en BETAGS y actualiza esta lista.") }
                        } header: { Text("Partidos favoritos") }
                        Section {
                            Text(model.remoteEnabled ? "Modo remoto: requiere servicio APNs configurado." : "Modo de prueba: el marcador se actualiza mientras BETAGS está abierto. Al bloquear el iPhone puede quedar sin actualizar.")
                                .font(.footnote).foregroundStyle(.secondary)
                            Link("Abrir BETAGS web", destination:URL(string:"https://arny2055.github.io/BetTraker/")!)
                        }
                        if let error = model.error { Text(error).foregroundStyle(.orange) }
                    }
                    .refreshable { await model.refresh() }
                    .toolbar { Button("Salir") { Task { await model.logout() } } }
                } else {
                    Form {
                        Section("Tu cuenta BETAGS") {
                            TextField("Correo",text:$email).textContentType(.emailAddress)
                                .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                            SecureField("Contraseña",text:$password).textContentType(.password)
                            Button("Iniciar sesión") {
                                let secret = password; password = ""
                                Task { await model.login(email:email.trimmingCharacters(in:.whitespacesAndNewlines),password:secret) }
                            }.disabled(model.loading || email.isEmpty || password.isEmpty)
                            if model.loading { ProgressView() }
                            if let error = model.error { Text(error).foregroundStyle(.orange) }
                        }
                        Section { Text("Usa la misma cuenta de BETAGS. No se guardará tu contraseña ni tu sesión en disco.").font(.footnote) }
                    }
                }
            }
            .navigationTitle("BETAGS · En vivo")
            .preferredColorScheme(.dark)
        }
        .task(id:phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await model.refresh()
                do { try await Task.sleep(for:.seconds(45)) } catch { break }
            }
        }
    }
}
