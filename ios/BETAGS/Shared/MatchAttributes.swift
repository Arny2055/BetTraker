import ActivityKit
import Foundation

struct MatchAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var homeGoals: Int?
        var awayGoals: Int?
        var minute: Int?
        var status: String

        var score: String {
            guard let h = homeGoals, let a = awayGoals else { return "– : –" }
            return "\(h) : \(a)"
        }
        var label: String {
            switch status {
            case "NS", "TBD": return "Pendiente"
            case "HT": return "Descanso"
            case "FT", "AET", "PEN", "AWD", "WO": return "Final"
            case "PST": return "Aplazado"
            case "CANC": return "Cancelado"
            case "SUSP", "INT", "ABD": return "Interrumpido"
            case "BT": return "Descanso"
            case "1H", "2H", "ET", "P", "LIVE":
                return minute.map { "\($0)′" } ?? "En vivo"
            default: return "Estado: \(status)"
            }
        }
        var terminal: Bool {
            ["FT", "AET", "PEN", "PST", "CANC", "ABD", "AWD", "WO"].contains(status)
        }
        var active: Bool {
            ["1H", "HT", "2H", "ET", "BT", "P", "LIVE", "SUSP", "INT"].contains(status)
        }
    }
    var fixtureId: Int
    var home: String
    var away: String
}
