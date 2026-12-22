import Foundation
import ImageIO
import UnrarKit

struct Page: Codable {
    let file: String
    let ratio: Double
}

struct Book: Codable, Identifiable {
    let id: UUID
    let title: String
    let pages: [Page]
    var series: String?
    var storageURL: URL?
    enum CodingKeys: String, CodingKey { case id, title, pages }
    var folder: URL { storageURL ?? Library.root.appendingPathComponent(id.uuidString) }
    var displayTitle: String {
        guard let series, title.hasPrefix(series + " · ") else { return title }
        return String(title.dropFirst(series.count + 3))
    }
    var fullTitle: String { series.map { "\($0) · \(displayTitle)" } ?? title }
    var hasProgress: Bool { UserDefaults.standard.object(forKey: id.uuidString) != nil }
    var savedPage: Int { max(0, min(UserDefaults.standard.integer(forKey: id.uuidString), pages.count - 1)) }
    func url(_ index: Int) -> URL { folder.appendingPathComponent(pages[index].file) }
}

struct ImportFailure: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
    init(_ reason: String) { self.reason = reason }
}

enum Library {
    static let fm = FileManager.default
    static let root = URL.applicationSupportDirectory.appendingPathComponent("Volumes")
    static let seriesRoot = URL.documentsDirectory.appendingPathComponent("漫画书架", isDirectory: true)
    static let images: Set<String> = ["jpg","jpeg","png","webp","heic","heif","gif","tif","tiff","avif"]
    static let archives: Set<String> = ["zip","rar","cbz","cbr"]
    static func children(_ dir: URL) throws -> [URL] {
        try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey,.isSymbolicLinkKey], options: .skipsHiddenFiles)
            .filter { $0.lastPathComponent != "__MACOSX" && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    static func directory(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    static func load() throws -> [Book] {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: seriesRoot, withIntermediateDirectories: true)
        func readBooks(_ parent: URL, series: String?) throws -> [Book] {
            try children(parent).filter(directory).compactMap { folder in
                let manifest = folder.appendingPathComponent("book.json")
                guard fm.fileExists(atPath: manifest.path) else { return nil }
                var book = try JSONDecoder().decode(Book.self, from: Data(contentsOf: manifest))
                guard !book.pages.isEmpty else { return nil }
                book.series = series
                book.storageURL = folder
                return book
            }
        }
        var books = try readBooks(root, series: nil)
        for folder in try children(seriesRoot) where directory(folder) {
            books += try readBooks(folder, series: folder.lastPathComponent)
        }
        return books.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }
    static func volumes(_ url: URL) throws -> [URL] {
        guard directory(url) else { return [url] }
        let items = try children(url)
        if items.contains(where: { images.contains($0.pathExtension.lowercased()) }) { return [url] }
        let dirs = items.filter(directory)
        let names = Set(dirs.map(\.lastPathComponent))
        let packages = items.filter { archives.contains($0.pathExtension.lowercased()) && !names.contains($0.deletingPathExtension().lastPathComponent) }
        let result = (dirs + packages).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return result.isEmpty ? [url] : result
    }
    static func importVolume(_ source: URL, series: String? = nil) throws -> Book {
        let id = UUID()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let stage = root.appendingPathComponent("." + id.uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        var entries: [(String, Page)] = []
        func record(_ name: String, _ url: URL) throws {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString:Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double, min(w,h) > 0
            else { throw ImportFailure("无法读取图片「" + name + "」。") }
            let swapped = (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            entries.append((name, Page(file: url.lastPathComponent, ratio: swapped ? h/w : w/h)))
        }
        func destination(_ ext: String) -> URL { stage.appendingPathComponent(String(entries.count) + "." + ext) }
        func copy(_ item: URL) throws {
            if directory(item) {
                for child in try children(item) { try copy(child) }
            } else if images.contains(item.pathExtension.lowercased()) {
                let dst = destination(item.pathExtension)
                try fm.copyItem(at: item, to: dst)
                try record(item.path, dst)
            }
        }
        if directory(source) || images.contains(source.pathExtension.lowercased()) {
            try copy(source)
        } else if ["rar","cbr"].contains(source.pathExtension.lowercased()) {
            let archive = try URKArchive(url: source)
            var writeError: Error?
            try archive.performOnData(inArchive: { info, data, stop in
                let name = info.filename.replacingOccurrences(of: "\\", with: "/")
                let ext = (name as NSString).pathExtension.lowercased()
                guard images.contains(ext), !name.split(separator: "/").contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }) else { return }
                let dst = destination(ext)
                do {
                    try data.write(to: dst)
                    try record(name, dst)
                } catch { writeError = error; stop.pointee = true }
            })
            if let writeError { throw writeError }
        } else {
            guard archives.contains(source.pathExtension.lowercased()), let a = archive_read_new() else { throw ImportFailure("请选择漫画文件夹、ZIP 或 RAR。") }
            defer { archive_read_free(a) }
            archive_read_support_format_zip(a)
            func failure() -> ImportFailure { ImportFailure(archive_error_string(a).map { String(cString: $0) } ?? "压缩包读取失败。") }
            guard archive_read_open_filename(a, source.path, 65536) == 0 else { throw failure() }
            var buffer = [UInt8](repeating: 0, count: 131072)
            while true {
                var entry: OpaquePointer?
                let status = archive_read_next_header(a, &entry)
                if status == 1 { break }
                guard status >= -20, let entry else { throw failure() }
                guard archive_entry_filetype(entry) == S_IFREG, let raw = archive_entry_pathname(entry) else { continue }
                let name = String(cString: raw).replacingOccurrences(of: "\\", with: "/")
                let ext = (name as NSString).pathExtension.lowercased()
                guard images.contains(ext), !name.split(separator: "/").contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }) else { continue }
                let dst = destination(ext)
                try Data().write(to: dst)
                let handle = try FileHandle(forWritingTo: dst)
                do {
                    defer { try? handle.close() }
                    while true {
                        let n = buffer.withUnsafeMutableBytes { archive_read_data(a, $0.baseAddress, $0.count) }
                        guard n >= 0 else { throw failure() }
                        if n == 0 { break }
                        try handle.write(contentsOf: Data(buffer.prefix(n)))
                    }
                }
                try record(name, dst)
            }
        }
        guard !entries.isEmpty else { throw ImportFailure("没有找到可阅读的图片。") }
        entries.sort { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
        let title = directory(source) ? source.lastPathComponent : source.deletingPathExtension().lastPathComponent
        var book = Book(id: id, title: title, pages: entries.map(\.1), series: series)
        if let series {
            let parent = seriesRoot.appendingPathComponent(series)
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let dest = parent.appendingPathComponent(title)
            book.storageURL = fm.fileExists(atPath: dest.path) ? parent.appendingPathComponent(title + " " + id.uuidString) : dest
        }
        try JSONEncoder().encode(book).write(to: stage.appendingPathComponent("book.json"))
        try fm.moveItem(at: stage, to: book.folder)
        return book
    }
}
