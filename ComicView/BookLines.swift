import Foundation

struct Line: Codable, Equatable, Sendable {
    let text: String
    var heading = false
    var image: String?
    var pdfPage: Int?
}

// One JSON header, a newline, then the paragraphs concatenated as UTF-8. Offsets
// refer to bytes in the body. Progress, notes and speech still use paragraph IDs.
struct BookLines: RandomAccessCollection, Sendable {
    private struct Header: Codable {
        var offsets = [0]
        var lengths = [Int]()
        var headings = Set<Int>()
        var images = [Int: String]()
        var pdfPages = [Int]()

        mutating func append(_ line: Line) {
            let i = lengths.count
            offsets.append(offsets[i] + line.text.utf8.count)
            lengths.append(line.text.count)
            if line.heading { headings.insert(i) }
            if let image = line.image { images[i] = image }
            if let page = line.pdfPage { pdfPages.append(page) }
        }

        func write(to url: URL, appendBody: (inout Data) -> Void) throws {
            var data = try JSONEncoder().encode(self)
            data.append(0x0a)
            data.reserveCapacity(data.count + offsets[lengths.count])
            appendBody(&data)
            try data.write(to: url, options: .atomic)
        }
    }

    // Decode the old JSON array one paragraph at a time, without keeping a
    // second, full array of Swift strings alive during conversion.
    private struct Legacy: Decodable {
        var header = Header()
        var body = Data()

        init(from decoder: Decoder) throws {
            var lines = try decoder.unkeyedContainer()
            while !lines.isAtEnd {
                try Task.checkCancellation()
                let line = try lines.decode(Line.self)
                header.append(line)
                body.append(contentsOf: line.text.utf8)
            }
        }
    }

    private let header: Header
    private let body: Data
    let chapters: [Int]
    let startIndex = 0
    var endIndex: Int { header.lengths.count }

    init() {
        header = Header()
        body = Data()
        chapters = []
    }

    static func write(_ lines: [Line], to url: URL) throws {
        var header = Header()
        for line in lines { header.append(line) }
        try header.write(to: url) { data in
            for line in lines { data.append(contentsOf: line.text.utf8) }
        }
    }

    static func open(_ url: URL, legacy: URL) throws -> BookLines {
        do {
            return try BookLines(contentsOf: url)
        } catch {
            guard FileManager.default.fileExists(atPath: legacy.path) else { throw error }
            let old = try JSONDecoder().decode(Legacy.self, from: Data(contentsOf: legacy, options: .alwaysMapped))
            try Task.checkCancellation()
            do {
                try old.header.write(to: url) { $0.append(old.body) }
                return try BookLines(contentsOf: url)
            } catch {
                // Keep the original intact. A full disk must not block reading an existing book.
                return try BookLines(header: old.header, body: old.body)
            }
        }
    }

    init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        guard let separator = data.firstIndex(of: 0x0a) else { throw CocoaError(.fileReadCorruptFile) }
        let header = try JSONDecoder().decode(Header.self, from: data[..<separator])
        try self.init(header: header, body: data[(separator + 1)...])
    }

    private init(header: Header, body: Data) throws {
        let count = header.lengths.count
        guard count > 0, header.offsets.count == count + 1,
              header.offsets.first == 0, header.offsets.last == body.count,
              header.headings.allSatisfy(header.lengths.indices.contains),
              header.pdfPages.isEmpty || header.pdfPages.count == count
        else { throw CocoaError(.fileReadCorruptFile) }
        for i in header.lengths.indices {
            let start = header.offsets[i], end = header.offsets[i + 1]
            guard start <= end, (0...(end - start)).contains(header.lengths[i]) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        self.header = header
        self.body = body
        chapters = header.headings.union([0]).sorted()
    }

    subscript(i: Int) -> Line {
        let start = body.startIndex + header.offsets[i]
        let end = body.startIndex + header.offsets[i + 1]
        return Line(text: String(decoding: body[start..<end], as: UTF8.self),
                    heading: header.headings.contains(i), image: header.images[i],
                    pdfPage: header.pdfPages.isEmpty ? nil : header.pdfPages[i])
    }

    func firstLine(on page: Int) -> Int? {
        let pages = header.pdfPages
        var lower = 0, upper = pages.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if pages[mid] < page { lower = mid + 1 } else { upper = mid }
        }
        return lower < pages.count && pages[lower] == page ? lower : nil
    }

    @concurrent func matches(_ query: String) async throws -> [Int] {
        try indices.filter { i in
            try Task.checkCancellation()
            return self[i].text.localizedStandardContains(query)
        }
    }

    // Reflow uses just the index, even when jumping to the end of a long book.
    @concurrent func columnStarts(chars: Int, rows: Int) async throws -> [Int] {
        var starts = [0], used = 0
        for i in indices {
            try Task.checkCancellation()
            let heading = header.headings.contains(i)
            let height = header.images[i] != nil
                ? rows : Swift.max(1, (header.lengths[i] + chars - 1) / chars) + (heading ? 2 : 1)
            if used > 0 && (heading || used + height > rows) {
                starts.append(i)
                used = 0
            }
            used += height
        }
        return starts
    }
}

// A synthesizer may need several short clips for a long sentence. Every clip
// carries the same UTF-16 range in the original paragraph, even for repeated text.
struct SpeechPhrase: Equatable, Sendable {
    let text: String
    let sentence: NSRange

    private static let stops = Set("。！？!?….")
    private static let closing = Set("”’」』）》】〗〉\"')]}")
    private static let clauses = Set("，、；：;:,")

    static func readable(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (48...57).contains($0.value) }
    }

    static func split(_ text: String) -> [SpeechPhrase] {
        var phrases: [SpeechPhrase] = []
        var cursor = text.startIndex, offset = 0
        while cursor < text.endIndex {
            if text[cursor].isWhitespace {
                offset += text[cursor].utf16.count
                text.formIndex(after: &cursor)
                continue
            }
            let start = cursor
            var end = cursor, inLink = false
            while cursor < text.endIndex {
                let c = text[cursor]
                text.formIndex(after: &cursor)
                if c.isNewline { break }
                if !c.isWhitespace { end = cursor }
                if c.isWhitespace || !c.isASCII { inLink = false }
                if c == ":" && text[cursor...].hasPrefix("//") { inLink = true }
                guard stops.contains(c) else { continue }
                // A decimal, filename or URL may contain punctuation inside a word.
                if cursor < text.endIndex, c == "." || inLink {
                    let next = text[cursor]
                    if next.isASCII && (next.isLetter || next.isNumber) { continue }
                }
                while cursor < text.endIndex, stops.contains(text[cursor]) || closing.contains(text[cursor]) {
                    text.formIndex(after: &cursor)
                }
                end = cursor
                break
            }
            let sentence = text[start..<end]
            let range = NSRange(location: offset, length: sentence.utf16.count)
            offset += text[start..<cursor].utf16.count
            var remaining = sentence
            while !remaining.isEmpty {
                let cut = clipEnd(in: remaining)
                let part = remaining[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
                if readable(part) { phrases.append(SpeechPhrase(text: part, sentence: range)) }
                remaining = remaining[cut...]
            }
        }
        return phrases
    }

    // Keep short sentences intact. Prefer a clause break within the model's
    // 120-unit input limit and never cut through a composed character.
    private static func clipEnd(in text: Substring) -> String.Index {
        var units = 0, cursor = text.startIndex
        var clause: String.Index?, fallback: String.Index?
        while cursor < text.endIndex {
            let c = text[cursor]
            units += c.utf16.count
            if units > 120, cursor != text.startIndex { return clause ?? fallback ?? cursor }
            text.formIndex(after: &cursor)
            if units >= 40 && (clauses.contains(c) || c.isWhitespace) { clause = cursor }
            if units >= 80 && fallback == nil { fallback = cursor }
        }
        return cursor
    }
}
