import Foundation

/// Regroupement et recherche de l'historique des taches.
enum TaskHistory {
    enum Period: Int, CaseIterable, Equatable {
        case today, yesterday, week, older
    }

    struct Section: Equatable, Identifiable {
        let period: Period
        let conversations: [Conversation]
        var id: Int { period.rawValue }
    }

    static func period(of date: Date, now: Date = Date(), calendar: Calendar = .current) -> Period {
        if calendar.isDate(date, inSameDayAs: now) { return .today }
        let startOfToday = calendar.startOfDay(for: now)
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday), date >= yesterday {
            return date < startOfToday ? .yesterday : .today
        }
        if let weekAgo = calendar.date(byAdding: .day, value: -7, to: startOfToday), date >= weekAgo {
            return .week
        }
        return .older
    }

    /// Sections non vides, dans l'ordre chronologique inverse ; l'ordre interne est conserve.
    static func sections(_ conversations: [Conversation], matching query: String = "",
                         now: Date = Date(), calendar: Calendar = .current) -> [Section] {
        let filtered = conversations.filter { matches($0, query: query) }
        return Period.allCases.compactMap { period in
            let items = filtered.filter { self.period(of: $0.updatedAt, now: now, calendar: calendar) == period }
            return items.isEmpty ? nil : Section(period: period, conversations: items)
        }
    }

    /// Recherche sans casse ni accents dans le titre, les messages et le numero.
    static func matches(_ conversation: Conversation, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if conversation.title.range(of: needle, options: options) != nil { return true }
        if let number = conversation.number, String(format: "%04d", number).contains(needle) { return true }
        return conversation.messages.contains { $0.text.range(of: needle, options: options) != nil }
    }
}
