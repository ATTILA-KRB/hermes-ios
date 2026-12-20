import XCTest
import SwiftUI
@testable import HermesClient

final class MarkdownRenduTests: XCTestCase {
    // MARK: Parseur

    func testCRLFIsNormalized() {
        XCTAssertEqual(MarkdownBlock.parse("# T\r\n- a\r\n  suite\r\n\r\n```\r\nx\r\n```\r\n"), [
            .heading(level: 1, text: "T"),
            .listItem(level: 0, marker: "•", text: "a\nsuite"),
            .code(language: nil, code: "x"),
        ])
    }

    func testListLevelIsCapped() {
        let deep = String(repeating: " ", count: 40) + "- profond"
        XCTAssertEqual(MarkdownBlock.parse(deep), [.listItem(level: 6, marker: "•", text: "profond")])
    }

    func testTripleBacktickWithClosingTextOnSameLineDoesNotOpenBlock() {
        XCTAssertEqual(MarkdownBlock.parse("```du code```\nsuite"), [.paragraph("```du code```\nsuite")])
    }

    func testLongFenceAndTildeFence() {
        XCTAssertEqual(MarkdownBlock.parse("````md\n```\ninterne\n```\n````\napres"), [
            .code(language: "md", code: "```\ninterne\n```"),
            .paragraph("apres"),
        ])
        XCTAssertEqual(MarkdownBlock.parse("~~~sh\nls\n~~~"), [.code(language: "sh", code: "ls")])
        // Une cloture plus courte ne ferme pas.
        XCTAssertEqual(MarkdownBlock.parse("````\na\n```\nb"), [.code(language: nil, code: "a\n```\nb")])
    }

    func testLanguageTagIsBounded() {
        let blocks = MarkdownBlock.parse("```" + String(repeating: "x", count: 500) + "\ncode\n```")
        guard case let .code(language?, _) = blocks.first else { return XCTFail("bloc de code attendu") }
        XCTAssertEqual(language.count, MarkdownBlock.maxLanguageLength)
    }

    func testHeadingLevelsThroughSix() {
        XCTAssertEqual(MarkdownBlock.parse("### a\n#### b\n##### c\n###### d"), [
            .heading(level: 3, text: "a"), .heading(level: 4, text: "b"),
            .heading(level: 5, text: "c"), .heading(level: 6, text: "d"),
        ])
    }

    // MARK: Inline

    func testStrikethroughIsRendered() {
        let result = MarkdownText.inline("a ~~barre~~ b", trustedHost: nil)
        XCTAssertTrue(result.runs.contains { $0.strikethroughStyle != nil })
    }

    func testBareURLBecomesLinkWithoutTrailingPunctuation() {
        let result = MarkdownText.inline("Voir https://exemple.fr/page.", trustedHost: nil)
        let links = result.runs.compactMap(\.link)
        XCTAssertEqual(links, [URL(string: "https://exemple.fr/page")!])
    }

    func testMarkdownImageBecomesTextLinkNotImage() {
        let result = MarkdownText.inline("![logo](https://exemple.fr/a.png)", trustedHost: nil)
        XCTAssertTrue(result.runs.allSatisfy { $0.imageURL == nil })
        XCTAssertEqual(result.runs.compactMap(\.link), [URL(string: "https://exemple.fr/a.png")!])
        XCTAssertEqual(String(result.characters), "logo")
    }

    func testUnsafeSchemesLoseTheirLink() {
        for raw in ["javascript:alert(1)", "tel:+33123456789", "mailto:a@b.fr", "file:///etc/hosts", "hermes://x", "ftp://exemple.fr/a"] {
            let result = MarkdownText.inline("[clic](\(raw))", trustedHost: nil)
            XCTAssertTrue(result.runs.allSatisfy { $0.link == nil }, raw)
            XCTAssertEqual(String(result.characters), "clic")
        }
    }

    func testHTTPOnlyToTrustedHost() {
        let ok = MarkdownText.inline("[a](http://mon-mac.tailnet.ts.net/x)", trustedHost: "mon-mac.tailnet.ts.net")
        XCTAssertEqual(ok.runs.compactMap(\.link).count, 1)
        let ko = MarkdownText.inline("[a](http://autre.fr/x)", trustedHost: "mon-mac.tailnet.ts.net")
        XCTAssertTrue(ko.runs.allSatisfy { $0.link == nil })
        let https = MarkdownText.inline("[a](https://autre.fr/x)", trustedHost: nil)
        XCTAssertEqual(https.runs.compactMap(\.link).count, 1)
    }

    func testDeceptiveLinkTextShowsRealTarget() {
        let result = MarkdownText.inline("[https://banque.fr](https://pirate.example/login)", trustedHost: nil)
        XCTAssertEqual(String(result.characters), "https://banque.fr (pirate.example)")
        // Texte identique a la cible : rien n'est ajoute.
        let same = MarkdownText.inline("[https://exemple.fr/a](https://exemple.fr/a)", trustedHost: nil)
        XCTAssertEqual(String(same.characters), "https://exemple.fr/a")
        // Texte ordinaire : rien n'est ajoute.
        let plain = MarkdownText.inline("[ici](https://exemple.fr/a)", trustedHost: nil)
        XCTAssertEqual(String(plain.characters), "ici")
    }

    func testIsAllowedRules() {
        XCTAssertTrue(SafeLink.isAllowed(URL(string: "https://a.fr")!, trustedHost: nil))
        XCTAssertFalse(SafeLink.isAllowed(URL(string: "http://a.fr")!, trustedHost: nil))
        XCTAssertTrue(SafeLink.isAllowed(URL(string: "http://A.fr")!, trustedHost: "a.fr"))
        XCTAssertFalse(SafeLink.isAllowed(URL(string: "javascript:alert(1)")!, trustedHost: "a.fr"))
        XCTAssertEqual(SafeLink.displayHost(URL(string: "https://pirate.example/x")!), "pirate.example")
    }

    // MARK: Performance et robustesse

    func testContinuationLinesPerformance() {
        let text = "- item\n" + String(repeating: "  suite\n", count: 10_000)
        var blocks: [MarkdownBlock] = []
        measure { blocks = MarkdownBlock.parse(text) }
        XCTAssertEqual(blocks.count, 1)
    }

    func testLargeTextPerformance() {
        let paragraph = "Un **paragraphe** de texte avec `code` et un [lien](https://exemple.fr).\n\n"
        let text = String(repeating: paragraph, count: 500_000 / paragraph.utf8.count + 1)
        XCTAssertGreaterThan(text.utf8.count, 500_000)
        measure { _ = MarkdownBlock.parse(text) }
    }

    func testHostileTextTerminates() {
        let samples = [
            String(repeating: "```\n", count: 50_000),
            String(repeating: "````~~~\n", count: 20_000),
            String(repeating: "|", count: 100_000) + "\n" + String(repeating: "-|", count: 50_000),
            String(repeating: ">", count: 100_000),
            String(repeating: "  ", count: 50_000) + "- x",
            String(repeating: "\r", count: 100_000),
            String(repeating: "*", count: 100_000),
        ]
        for sample in samples {
            let start = Date()
            _ = MarkdownBlock.parse(sample)
            XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        }
    }

    func testParseCacheReturnsSameBlocks() {
        let text = "# Titre\n\ntexte"
        XCTAssertEqual(MarkdownParseCache.blocks(for: text), MarkdownBlock.parse(text))
        XCTAssertEqual(MarkdownParseCache.blocks(for: text), MarkdownBlock.parse(text))
    }

    func testTruncation() {
        let short = RenduTruncation.apply("abc")
        XCTAssertEqual(short.text, "abc"); XCTAssertFalse(short.isTruncated)
        let long = RenduTruncation.apply(String(repeating: "a", count: RenduTruncation.limit + 5))
        XCTAssertTrue(long.isTruncated)
        XCTAssertEqual(long.text.count, RenduTruncation.limit)
    }

    // MARK: Presse-papiers et masque

    func testPasteboardOptionsAreLocalOnlyWithExpiry() {
        let now = Date(timeIntervalSince1970: 1_000)
        let options = Pasteboard.options(now: now)
        XCTAssertEqual(options[.localOnly] as? Bool, true)
        XCTAssertEqual(options[.expirationDate] as? Date, now.addingTimeInterval(120))
    }

    func testPasteboardCopyWritesText() {
        let board = UIPasteboard.withUniqueName()
        Pasteboard.copy("secret", to: board)
        XCTAssertEqual(board.string, "secret")
    }

    func testPrivacyShieldCoversUnlessActive() {
        XCTAssertFalse(PrivacyShield.shouldCover(.active))
        XCTAssertTrue(PrivacyShield.shouldCover(.inactive))
        XCTAssertTrue(PrivacyShield.shouldCover(.background))
    }
}
