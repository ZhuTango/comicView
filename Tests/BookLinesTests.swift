import XCTest

final class BookLinesTests: XCTestCase {
    private func temporaryFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("book")
    }

    private func write(_ lines: [Line]) throws -> URL {
        let url = try temporaryFile()
        try BookLines.write(lines, to: url)
        return url
    }

    func testOldBookKeepsParagraphIDsAndCanOpenWithNoWritableCache() async throws {
        let url = try temporaryFile()
        let legacy = url.appendingPathExtension("json")
        let lines = [
            Line(text: "序言"), Line(text: "章节", heading: true),
            Line(text: "", image: "cover"), Line(text: "有笔记的段落")
        ]
        let original = try JSONEncoder().encode(lines)
        try original.write(to: legacy)
        let readOnly = try BookLines.open(url.appendingPathComponent("missing"), legacy: legacy)
        XCTAssertEqual(Array(readOnly), lines)
        let migrated = try BookLines.open(url, legacy: legacy)
        XCTAssertEqual(Array(migrated), lines)
        let reopened = try BookLines(contentsOf: url)
        let matches = try await reopened.matches("笔记")
        XCTAssertEqual(matches, [3])
        XCTAssertEqual(reopened[3].text, "有笔记的段落")
        XCTAssertEqual(try Data(contentsOf: legacy), original)
    }

    func testRoundTripAndPageLookup() throws {
        let lines = [
            Line(text: "中文👩‍🚀\"引号\"\n下一行", pdfPage: 0),
            Line(text: "同页第二段", pdfPage: 0),
            Line(text: "第二章", heading: true, pdfPage: 2),
            Line(text: "", image: "插图/海岸.png", pdfPage: 2)
        ]
        let book = try BookLines(contentsOf: write(lines))
        XCTAssertEqual(Array(book), lines)
        XCTAssertEqual(book.chapters, [0, 2])
        XCTAssertEqual(book.firstLine(on: 0), 0)
        XCTAssertEqual(book.firstLine(on: 2), 2)
        XCTAssertNil(book.firstLine(on: 1))
    }

    func testColumnsRespectHeadingsExactFitAndFullPageImages() async throws {
        let book = try BookLines(contentsOf: write([
            Line(text: "序"), Line(text: "标题", heading: true),
            Line(text: "一二三四五"), Line(text: "甲乙丙👩‍🚀"),
            Line(text: ""), Line(text: "", image: "图.png"), Line(text: "尾声")
        ]))
        // The heading and the next two paragraphs use exactly 3 + 3 + 2 rows.
        let starts = try await book.columnStarts(chars: 4, rows: 8)
        XCTAssertEqual(starts, [0, 1, 4, 5, 6])
    }

    func testRandomAccessAcrossLongBook() throws {
        let lines = (0..<60_000).map { Line(text: "路标\($0)", heading: $0 % 200 == 0) }
        let book = try BookLines(contentsOf: write(lines))
        XCTAssertEqual(book.count, lines.count)
        XCTAssertEqual(book.chapters, Array(stride(from: 0, to: lines.count, by: 200)))
        for index in [59_999, 0, 30_000, 199, 200, 59_999] {
            XCTAssertEqual(book[index], lines[index])
        }
    }

    func testTruncatedFileIsRejected() throws {
        let url = try write([Line(text: "开头"), Line(text: "末段")])
        let data = try Data(contentsOf: url)
        try data.dropLast().write(to: url)
        XCTAssertThrowsError(try BookLines(contentsOf: url))
    }

    func testSpokenSentencesKeepOriginalRanges() {
        let text = "  👩‍🚀她说：“等等？！”  回来。回来。\r\nEnglish only! 走吧……\n  尾声  "
        let phrases = SpeechPhrase.split(text)
        XCTAssertEqual(phrases.map(\.text), ["👩‍🚀她说：“等等？！”", "回来。", "回来。", "走吧……", "尾声"])
        XCTAssertEqual(phrases.map { (text as NSString).substring(with: $0.sentence) }, phrases.map(\.text))
        XCTAssertEqual(phrases[1].sentence.upperBound, phrases[2].sentence.location)
        XCTAssertTrue(SpeechPhrase.split(" \n…\tHello!").isEmpty)
    }

    func testSpeechKeepsDecimalAndLinkInOneSentence() {
        let sentence = "请打开 https://example.com/a.html?x=3.14，再读第 1.5 节。"
        XCTAssertEqual(SpeechPhrase.split(sentence + "好。").map(\.text), [sentence, "好。"])
    }

    func testLongSentenceSharesOneHighlightAcrossAudioChunks() {
        let sentence = String(repeating: "甲", count: 119) + "👩‍🚀" + String(repeating: "乙，", count: 70) + "好！"
        let text = "前言。 " + sentence + "下句。"
        let chunks = SpeechPhrase.split(text).dropFirst().dropLast()
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertEqual(chunks.map(\.text).joined(), sentence)
        XCTAssertTrue(chunks.allSatisfy { $0.text.utf16.count <= 120 })
        XCTAssertTrue(chunks.allSatisfy { $0.sentence == (text as NSString).range(of: sentence) })
    }
}
