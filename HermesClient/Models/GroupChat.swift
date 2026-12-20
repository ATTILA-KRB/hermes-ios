import Foundation

/// Groupe de discussion du Mac (« Group Chat » du desktop, salle hebergee par un profil) :
/// plusieurs bots discutent entre eux et avec l'utilisateur. Servi par `/api/groups`
/// (extension groupes du gateway, côté serveur).
struct GroupRoom: Identifiable, Equatable, Hashable {
    var roomID: String
    var name: String
    var members: [GroupMember]
    var updatedAt: Date
    var latestSeq: Int
    /// Profil qui heberge le groupe (nil : bot principal) : prefixe `/p/<profil>/` et cle d'API.
    var host: String?
    /// Date de creation (secondes epoch cote serveur), absente des anciennes salles.
    var createdAt: Date? = nil

    /// Un meme identifiant de salle peut exister dans deux profils.
    var id: String { "\(host ?? "")/\(roomID)" }

    var memberSummary: String { members.map(\.name).joined(separator: ", ") }

    /// Participants, puis la date de creation si connue : distingue deux salles homonymes.
    var detailSummary: String {
        guard let createdAt else { return memberSummary }
        let date = createdAt.formatted(.dateTime.day().month(.abbreviated).year().hour().minute())
        return memberSummary.isEmpty ? date : "\(memberSummary) · \(date)"
    }
}

struct GroupMember: Equatable, Hashable {
    var memberID: String
    var profile: String?
    var displayName: String?

    var name: String { displayName?.nilIfEmpty ?? profile?.nilIfEmpty ?? memberID }
}

/// Element affiche dans le fil d'un groupe.
struct GroupEvent: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Message de l'utilisateur (depuis le desktop ou l'iPhone).
        case user
        /// Reponse d'un bot membre.
        case member(name: String)
        /// Discussion arretee par une limite : `canContinue` propose « Continuer ».
        case paused(discussionEventID: String, canContinue: Bool)
        /// Discussion arretee par l'utilisateur ou en echec.
        case stopped(String)
    }

    var seq: Int
    var kind: Kind
    var text: String
    var createdAt: Date

    var id: Int { seq }
}

/// Activite en cours d'un groupe (`driver_status` de `groups.state`).
struct GroupActivity: Equatable {
    /// Membres qui repondent (ou attendent leur tour) et outil en cours.
    struct Turn: Equatable {
        var name: String
        var running: Bool
        var tool: String?
    }

    var working: Bool
    var turns: [Turn]
    var purpose: String?

    static let idle = GroupActivity(working: false, turns: [], purpose: nil)

    /// « coder répond… » ; nil si personne ne travaille.
    var label: String? {
        let running = turns.filter(\.running)
        guard working || !running.isEmpty else { return nil }
        guard !running.isEmpty else { return "Le groupe réfléchit…" }
        let names = running.map(\.name).joined(separator: ", ")
        let verb = running.count > 1 ? "répondent" : "répond"
        if running.count == 1, let tool = running[0].tool?.nilIfEmpty { return "\(names) \(verb)… (\(tool))" }
        return "\(names) \(verb)…"
    }
}

/// Page du journal d'un groupe (`groups.log`).
struct GroupLogPage {
    var events: [RawGroupEvent]
    var cursor: Int
    var latestSeq: Int
    var hasMore: Bool
}

/// Evenement brut du journal, avant mise en forme (la mise en forme a besoin du fil entier :
/// une pause n'est « continuable » que si elle n'a pas deja ete relancee).
struct RawGroupEvent: Equatable {
    var seq: Int
    var kind: String
    var actorKind: String
    var actorID: String
    var actorProfile: String?
    var actorName: String?
    var payload: [String: String]
    var createdAt: Date
}

/// Decodage des reponses `/api/groups` (contrats `tui_gateway/contracts/groups_bot_relay.py`,
/// Hermes, dec. 2026) : `{"rooms":[Room]}`, `{"room":Room,"driver_status":…,"context":…}`,
/// `{"events":[RoomEvent],"cursor","latest_seq","has_more"}`.
enum GroupDecoder {
    static func rooms(from data: Data, host: String?) throws -> [GroupRoom] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["rooms"] as? [[String: Any]]
        else { throw HermesError.invalidResponse }
        return items.compactMap { room($0, host: host) }
    }

    static func room(_ item: [String: Any], host: String?) -> GroupRoom? {
        guard let roomID = (item["room_id"] as? String)?.nilIfEmpty, item["disbanded_at"] as? Double == nil
        else { return nil }
        let members = (item["members"] as? [[String: Any]] ?? []).compactMap { row -> GroupMember? in
            guard let id = (row["member_id"] as? String)?.nilIfEmpty ?? (row["profile"] as? String)?.nilIfEmpty
            else { return nil }
            return GroupMember(memberID: id, profile: (row["profile"] as? String)?.nilIfEmpty,
                               displayName: (row["display_name"] as? String)?.nilIfEmpty)
        }
        return GroupRoom(roomID: roomID, name: (item["name"] as? String)?.nilIfEmpty ?? roomID,
                         members: members, updatedAt: date(item["updated_at"]) ?? Date(),
                         latestSeq: item["latest_seq"] as? Int ?? 0, host: host,
                         createdAt: date(item["created_at"]))
    }

    static func activity(from data: Data, members: [GroupMember]) throws -> GroupActivity {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw HermesError.invalidResponse }
        let status = json["driver_status"] as? [String: Any] ?? [:]
        let turns = (status["member_activity"] as? [[String: Any]] ?? []).compactMap { row -> GroupActivity.Turn? in
            guard let id = row["member_id"] as? String else { return nil }
            let name = members.first { $0.memberID == id }?.name ?? id
            return GroupActivity.Turn(name: name, running: row["status"] as? String == "running",
                                      tool: (row["tool"] as? String)?.nilIfEmpty)
        }
        let context = json["context"] as? [String: Any]
        return GroupActivity(working: status["working"] as? Bool ?? false, turns: turns,
                             purpose: (context?["purpose"] as? String)?.nilIfEmpty)
    }

    static func log(from data: Data) throws -> GroupLogPage {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["events"] as? [[String: Any]]
        else { throw HermesError.invalidResponse }
        let events = items.compactMap { item -> RawGroupEvent? in
            guard let seq = item["seq"] as? Int, let kind = item["kind"] as? String else { return nil }
            let actor = item["actor"] as? [String: Any] ?? [:]
            var payload: [String: String] = [:]
            for (key, value) in item["payload"] as? [String: Any] ?? [:] {
                if let text = value as? String { payload[key] = text }
            }
            return RawGroupEvent(seq: seq, kind: kind, actorKind: actor["kind"] as? String ?? "",
                                 actorID: actor["id"] as? String ?? "",
                                 actorProfile: (actor["profile"] as? String)?.nilIfEmpty,
                                 actorName: (actor["display_name"] as? String)?.nilIfEmpty,
                                 payload: payload, createdAt: date(item["created_at"]) ?? Date())
        }
        let latest = json["latest_seq"] as? Int ?? events.last?.seq ?? 0
        return GroupLogPage(events: events, cursor: json["cursor"] as? Int ?? latest, latestSeq: latest,
                            hasMore: json["has_more"] as? Bool ?? false)
    }

    /// Fil lisible : messages de l'utilisateur et des bots, plus les arrets de discussion.
    /// Les evenements techniques (affectations, tours, contexte) sont ignores.
    static func thread(_ raw: [RawGroupEvent], members: [GroupMember]) -> [GroupEvent] {
        let continued = Set(raw.filter { $0.kind == "room.continued" }.compactMap { $0.payload["discussion_event_id"] })
        let lastUserSeq = raw.last { $0.kind == "message.user" }?.seq ?? 0
        var result: [GroupEvent] = []
        for event in raw.sorted(by: { $0.seq < $1.seq }) {
            let text = event.payload["text"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            switch event.kind {
            case "message.user":
                guard !text.isEmpty else { continue }
                result.append(GroupEvent(seq: event.seq, kind: .user, text: text, createdAt: event.createdAt))
            case "message.member":
                guard !text.isEmpty else { continue }
                let member = members.first { $0.memberID == event.actorID }
                let name = event.actorName ?? member?.name ?? event.actorProfile ?? event.actorID
                result.append(GroupEvent(seq: event.seq, kind: .member(name: name), text: text,
                                         createdAt: event.createdAt))
            case "room.activity":
                switch event.payload["status"] {
                case "bounded":
                    guard let discussion = event.payload["discussion_event_id"] else { continue }
                    // Relancable si pas deja relancee et si aucun message plus recent n'a ouvert une autre discussion.
                    let open = !continued.contains(discussion) && event.seq > lastUserSeq
                    result.append(GroupEvent(seq: event.seq,
                                             kind: .paused(discussionEventID: discussion, canContinue: open),
                                             text: pauseReason(event.payload["reason_code"]), createdAt: event.createdAt))
                case "stopped", "cancelled", "failed":
                    result.append(GroupEvent(seq: event.seq, kind: .stopped(event.payload["status"] ?? ""),
                                             text: event.payload["status"] == "failed" ? "La discussion a échoué."
                                                 : "Discussion arrêtée.", createdAt: event.createdAt))
                default:
                    continue
                }
            default:
                continue
            }
        }
        return result
    }

    private static func pauseReason(_ code: String?) -> String {
        switch code {
        case "max_rounds": "Discussion en pause : nombre de tours atteint."
        case "max_messages": "Discussion en pause : nombre de messages atteint."
        default: "Discussion en pause."
        }
    }

    static func date(_ value: Any?) -> Date? {
        switch value {
        case let seconds as Double: Date(timeIntervalSince1970: seconds)
        case let seconds as Int: Date(timeIntervalSince1970: TimeInterval(seconds))
        default: nil
        }
    }
}
