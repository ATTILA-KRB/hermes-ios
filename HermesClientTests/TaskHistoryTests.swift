import XCTest
@testable import HermesClient

final class TaskHistoryTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
    }

    private func task(_ title: String, _ day: Int, _ hour: Int, number: Int? = nil, text: String = "") -> Conversation {
        Conversation(title: title, updatedAt: date(day, hour),
                     messages: text.isEmpty ? [] : [ChatMessage(role: .assistant, text: text)], number: number)
    }

    func testPeriods() {
        let now = date(13, 9)
        XCTAssertEqual(TaskHistory.period(of: date(13, 0), now: now, calendar: calendar), .today)
        XCTAssertEqual(TaskHistory.period(of: date(12, 23), now: now, calendar: calendar), .yesterday)
        XCTAssertEqual(TaskHistory.period(of: date(11, 23), now: now, calendar: calendar), .week)
        XCTAssertEqual(TaskHistory.period(of: date(6, 0), now: now, calendar: calendar), .week)
        XCTAssertEqual(TaskHistory.period(of: date(5, 23), now: now, calendar: calendar), .older)
    }

    func testSectionsSkipEmptyPeriodsAndKeepOrder() {
        let tasks = [task("c", 13, 8), task("b", 13, 7), task("a", 1, 7)]
        let sections = TaskHistory.sections(tasks, now: date(13, 9), calendar: calendar)
        XCTAssertEqual(sections.map(\.period), [.today, .older])
        XCTAssertEqual(sections[0].conversations.map(\.title), ["c", "b"])
    }

    func testSearchIgnoresCaseAndAccents() {
        let tasks = [
            task("Relance le serveur", 13, 8, number: 12),
            task("Autre", 13, 7, number: 7, text: "Le résumé est prêt"),
        ]
        func found(_ query: String) -> [String] {
            TaskHistory.sections(tasks, matching: query, now: date(13, 9), calendar: calendar)
                .flatMap(\.conversations).map(\.title)
        }
        XCTAssertEqual(found("SERVEUR"), ["Relance le serveur"])
        XCTAssertEqual(found("resume"), ["Autre"])
        XCTAssertEqual(found("0012"), ["Relance le serveur"])
        XCTAssertEqual(found("  "), ["Relance le serveur", "Autre"])
        XCTAssertEqual(found("introuvable"), [])
    }

    func testFormats() {
        let french = Locale(identifier: "fr_FR")
        XCTAssertEqual(TaskFormat.number(7), "0007")
        XCTAssertEqual(TaskFormat.number(12345), "12345")
        XCTAssertEqual(TaskFormat.duration(4.26, locale: french), "4,3 s")
        XCTAssertEqual(TaskFormat.duration(125.4, locale: french), "2 min 05 s")
        XCTAssertEqual(TaskFormat.toolDetail("💻 ls -la"), "ls -la")
        XCTAssertEqual(TaskFormat.toolDetail("ls 3 fichiers"), "ls 3 fichiers")
        XCTAssertEqual(TaskFormat.toolDetail("💻"), "💻")
        XCTAssertEqual(TaskFormat.toolDetail(nil), "")
    }

    func testHeadingInlineCodeLosesMonospace() {
        let heading = MarkdownText.inline("Lancer `git status`", monospacedCode: false)
        XCTAssertEqual(String(heading.characters), "Lancer git status")
        XCTAssertFalse(heading.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
        let body = MarkdownText.inline("Lancer `git status`")
        XCTAssertTrue(body.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
    }
}
