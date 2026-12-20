import XCTest
@testable import HermesClient

final class MarkdownBlockTests: XCTestCase {
    func testParagraphsHeadingsAndCode() {
        let text = """


        # Resultat
        Voici **la** liste :
        - a.txt
          * b.txt

        ```swift
        let x = 1

        print(x)
        ```
        Fin.
        """
        XCTAssertEqual(MarkdownBlock.parse(text), [
            .heading(level: 1, text: "Resultat"),
            .paragraph("Voici **la** liste :"),
            .listItem(level: 0, marker: "•", text: "a.txt"),
            .listItem(level: 1, marker: "•", text: "b.txt"),
            .code(language: "swift", code: "let x = 1\n\nprint(x)"),
            .paragraph("Fin."),
        ])
    }

    func testUnclosedCodeBlockWhileStreaming() {
        XCTAssertEqual(MarkdownBlock.parse("Avant\n```\nls -la"), [
            .paragraph("Avant"),
            .code(language: nil, code: "ls -la"),
        ])
    }

    func testOrderedListAndContinuation() {
        XCTAssertEqual(MarkdownBlock.parse("1. Un\n   suite\n2) Deux\n-pas une puce"), [
            .listItem(level: 0, marker: "1.", text: "Un\nsuite"),
            .listItem(level: 0, marker: "2.", text: "Deux"),
            .paragraph("-pas une puce"),
        ])
    }

    func testHashWithoutSpaceIsNotHeading() {
        XCTAssertEqual(MarkdownBlock.parse("#hashtag"), [.paragraph("#hashtag")])
    }
}
