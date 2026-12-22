import Foundation
import PDFKit

struct Publication {
    var lines: [Line]
    static func decode(_ data: Data) throws -> String {
        if data.starts(with: [255, 254]) || data.starts(with: [254, 255]),
            let s = String(data: data, encoding: .utf16)
        {
            return s
        }
        let gb = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        guard let s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: gb) else {
            throw ImportFailure("无法识别文字编码，请转换为 UTF-8")
        }
        return s
    }
    static func paragraphs(_ text: String, page: Int? = nil) -> [Line] {
        var lines = [Line]()
        for part in text.split(whereSeparator: { $0.isNewline }) {
            let s = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty else { continue }
            let title =
                s.count < 80
                && s.range(
                    of: #"^(第.{1,12}[章回节卷部篇集]|序章|尾声|前言|后记|番外|Chapter\s+\d+|#{1,6}\s)"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
            var start = s.startIndex
            while start < s.endIndex {
                let end = s.index(start, offsetBy: 400, limitedBy: s.endIndex) ?? s.endIndex
                lines.append(Line(text: String(s[start..<end]), heading: title, pdfPage: page))
                start = end
            }
        }
        return lines
    }
    static func load(_ url: URL) throws -> Publication {
        var lines = [Line]()
        switch url.pathExtension.lowercased() {
        case "pdf":
            guard let pdf = PDFDocument(url: url), !pdf.isLocked else { throw ImportFailure("PDF 已加密或无法打开") }
            for n in 0..<pdf.pageCount {
                lines.append(Line(text: "第 \(n+1) 页", heading: true, pdfPage: n))
                lines += paragraphs(pdf.page(at: n)?.string ?? "", page: n)
            }
        case "epub": lines = try EPUB.read(url)
        default: lines = paragraphs(try decode(Data(contentsOf: url)))
        }
        guard !lines.isEmpty else { throw ImportFailure("没有可阅读的内容，请检查文件或加密状态") }
        return Publication(lines: lines)
    }
}

// Parse the package spine in reading order. Archive paths are keys, never filesystem destinations.
private final class EPUB: NSObject, XMLParserDelegate {
    var root = "", manifest = [String: String](), spine = [String]()
    var result = [Line](), buffer = "", heading = false, skip = 0, base = ""
    var assets = [String: Data](), directory: URL!
    func parse(_ data: Data) {
        let xml = XMLParser(data: data)
        xml.shouldProcessNamespaces = true
        xml.shouldResolveExternalEntities = false
        xml.delegate = self
        _ = xml.parse()
        flush()
    }
    func path(_ relative: String) -> String {
        let name = relative.components(separatedBy: "#")[0].removingPercentEncoding ?? relative
        return (("/" + base + "/" + name) as NSString).standardizingPath.dropFirst().description
    }
    func flush() {
        let s = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        buffer = ""
        guard !s.isEmpty else { return }
        if heading { result.append(Line(text: s, heading: true)) } else { result += Publication.paragraphs(s) }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if skip == 0 { buffer += string } }
    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes a: [String: String]
    ) {
        if skip > 0 || ["head", "style", "script"].contains(name) {
            skip += 1
            return
        }
        switch name {
        case "rootfile": if root.isEmpty { root = a["full-path"] ?? "" }
        case "item": if let id = a["id"], let href = a["href"] { manifest[id] = path(href) }
        case "itemref": if let id = a["idref"] { spine.append(id) }
        case "h1", "h2", "h3", "h4", "h5", "h6":
            flush()
            heading = true
        case "p", "div", "br", "li", "section": flush()
        case "img", "image":
            if let ref = a["src"] ?? a["xlink:href"] ?? a["href"], let bytes = assets[path(ref)] {
                flush()
                let file = UUID().uuidString
                if (try? bytes.write(to: directory.appendingPathComponent(file))) != nil {
                    result.append(Line(text: "", image: file))
                }
            }
        default: break
        }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if skip > 0 {
            skip -= 1
            return
        }
        if ["p", "div", "li", "section", "h1", "h2", "h3", "h4", "h5", "h6"].contains(name) {
            flush()
            heading = false
        }
    }
    static func read(_ url: URL) throws -> [Line] {
        let invalid = ImportFailure("EPUB 目录不完整或文件损坏")
        guard let a = archive_read_new() else { throw invalid }
        defer { archive_read_free(a) }
        archive_read_support_format_zip(a)
        guard archive_read_open_filename(a, url.path, 65536) == 0 else { throw invalid }
        let parser = EPUB()
        parser.directory = url.deletingLastPathComponent()
        var remaining = 128 * 1024 * 1024
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            var entry: OpaquePointer?
            let status = archive_read_next_header(a, &entry)
            if status == 1 { break }
            guard status >= -20, let entry, let raw = archive_entry_pathname(entry) else { throw invalid }
            let key = String(cString: raw)
            guard
                ["xml", "opf", "html", "xhtml", "htm", "jpg", "jpeg", "webp", "png", "gif"].contains(
                    (key as NSString).pathExtension.lowercased())
            else { continue }
            var bytes = Data()
            while true {
                let n = chunk.withUnsafeMutableBytes { archive_read_data(a, $0.baseAddress, $0.count) }
                guard n >= 0 else { throw invalid }
                if n == 0 { break }
                remaining -= n
                if remaining < 0 { throw ImportFailure("EPUB 解压后超过 128 MB，请分卷导入") }
                bytes.append(contentsOf: chunk.prefix(n))
            }
            parser.assets[key] = bytes
        }
        guard let container = parser.assets["META-INF/container.xml"] else { throw invalid }
        parser.parse(container)
        guard let opf = parser.assets[parser.root] else { throw invalid }
        parser.base = (parser.root as NSString).deletingLastPathComponent
        parser.parse(opf)
        parser.result = []
        for id in parser.spine {
            guard let key = parser.manifest[id], let body = parser.assets[key] else { continue }
            parser.skip = 0
            parser.heading = false
            parser.base = (key as NSString).deletingLastPathComponent
            if let s = String(data: body, encoding: .utf8) {
                parser.parse(Data(s.replacingOccurrences(of: "&nbsp;", with: "&#160;").utf8))
            } else {
                parser.parse(body)
            }
        }
        return parser.result
    }
}
