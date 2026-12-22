import AVKit
import Security
import SwiftUI

struct Film: Codable, Identifiable, Hashable {
    let id, title, pic, year, remarks, category: String
}
struct Episode: Identifiable, Codable, Hashable {
    let share, drive, file, name, origin, ext: String
    var id: String { share + "-" + file }
}
struct Credentials: Codable {
    let uid, key: String
    static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.tango.comicview.i4k",
            kSecAttrAccount as String: "profile",
        ]
    }
    static func load() -> Credentials? {
        var q = query
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    static func clear() { SecItemDelete(query as CFDictionary) }
    func save() throws {
        let value = try JSONEncoder().encode(self)
        var q = Self.query
        q[kSecValueData as String] = value
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        if status == errSecDuplicateItem {
            guard
                SecItemUpdate(Self.query as CFDictionary, [kSecValueData as String: value] as CFDictionary)
                    == errSecSuccess
            else { throw ImportFailure("无法更新钥匙串") }
        } else if status != errSecSuccess {
            throw ImportFailure("无法保存登录信息")
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) { completionHandler(nil) }
}
enum Screen {
    typealias Row = [String: Any]
    static let agent = "okhttp/4.12.0"
    static let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    static func str(_ r: Row, _ k: String) -> String {
        (r[k] as? String) ?? (r[k] as? NSNumber)?.stringValue ?? ""
    }
    static func request(_ path: String, _ params: [String: String]) async throws -> Any {
        var parts = URLComponents(string: "http://43.143.112.172:8168/" + path)!
        parts.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw ImportFailure("请求参数不正确") }
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        r.setValue(agent, forHTTPHeaderField: "User-Agent")
        do {
            let (bytes, res) = try await session.bytes(for: r)
            guard (res as? HTTPURLResponse)?.statusCode == 200 else { throw ImportFailure("片源服务暂时不可用") }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 2 * 1024 * 1024 else { throw ImportFailure("片单过大") }
                data.append(byte)
            }
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ImportFailure(
                path.contains("login")
                    ? "登录失败，请检查账号、密码或网络" : path.contains("api.php") ? "无法获取播放地址，请检查登录和片源权限" : "片库暂时不可用，请检查网络后重试")
        }
    }
    static func login(_ c: Credentials) async throws {
        guard
            let r = try await request("4k/login.php", ["uid": c.uid, "ukey": c.key, "appid": "1020240302"])
                as? Row,
            !str(r, "uid").isEmpty, !str(r, "vip").isEmpty, r["count"] != nil, r["expire"] != nil
        else { throw ImportFailure("账号信息无效") }
        try c.save()
    }
    static func movies(_ keyword: String, _ category: String, _ page: Int) async throws -> [Film] {
        let term = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        var p =
            term.isEmpty ? ["calss": category, "area": "", "year": "", "type": ""] : ["wd": term, "type": "0"]
        p["pg"] = String(page * 20)
        p["pagesize"] = "20"
        guard let data = try await request(term.isEmpty ? "4k/getlist.php" : "4k/search.php", p) as? [Row] else {
            throw ImportFailure("无法识别片单")
        }
        return data.compactMap { r in
            let id = str(r, "id")
            guard !id.isEmpty, id.allSatisfy(\.isNumber), !str(r, "title").isEmpty else { return nil }
            return Film(
                id: id, title: str(r, "title"), pic: str(r, "pic"), year: str(r, "year"),
                remarks: str(r, "remarks"), category: term.isEmpty ? category : str(r, "calss"))
        }
    }
    static func episodes(_ film: Film) async throws -> [Episode] {
        var p = ["id": film.id, "fileid": "null", "marker": "null", "token": "null", "from": ""]
        var episodes = [Episode]()
        var seen = Set<String>()
        for _ in 0..<60 {
            guard let r = try await request("aliyun/getlist.php", p) as? Row, let list = r["list"] as? [Row] else {
                throw ImportFailure("片源无法读取")
            }
            for row in list {
                let ep = Episode(
                    share: str(row, "share_id"), drive: str(row, "drive_id"), file: str(row, "file_id"),
                    name: str(row, "name"), origin: str(r, "from"), ext: str(row, "type").lowercased())
                if ["mp4", "ts", "mkv", "i4k"].contains(ep.ext), !ep.file.isEmpty, seen.insert(ep.id).inserted {
                    episodes.append(ep)
                }
            }
            let marker = str(r, "marker")
            let file = str(r, "fileid")
            if list.isEmpty || ["", "null"].contains(marker.lowercased())
                || ["", "null"].contains(file.lowercased()) || (p["marker"] == marker && p["fileid"] == file)
            {
                break
            }
            p["marker"] = marker
            p["fileid"] = file
            p["token"] = str(r, "token")
            p["from"] = str(r, "from")
        }
        return episodes
    }
    static func resolve(_ ep: Episode) async throws -> URLRequest {
        guard let c = Credentials.load() else { throw ImportFailure("请先登录 i4K 账号") }
        let p = [
            "share_id": ep.share, "uid": c.uid, "ukey": c.key, "appid": "1020240302", "share_pwd": "",
            "drive_id": ep.drive, "file_id": ep.file, "type": "0", "from": ep.origin,
        ]
        guard let r = try await request("aliyun/api.php", p) as? Row, let url = URL(string: str(r, "url")),
            url.scheme == "https", url.user == nil, url.password == nil, let host = url.host, host.contains("."),
            !host.hasSuffix(".local"), host.last?.isLetter == true
        else { throw ImportFailure("未取得可安全访问的 HTTPS 视频地址，请更换片源") }
        var request = URLRequest(url: url)
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let ref = URL(string: str(r, "referer")), ["http", "https"].contains(ref.scheme), ref.host != nil {
            request.setValue(ref.absoluteString, forHTTPHeaderField: "Referer")
        }
        return request
    }
}

struct Watch: Codable, Identifiable {
    let film: Film
    let episode: Episode
    var id: String { film.id }
}
@MainActor final class Cinema: ObservableObject {
    @Published var account = Credentials.load()?.uid
    @Published var stars =
        (try? JSONDecoder().decode([Film].self, from: UserDefaults.standard.data(forKey: "filmStars") ?? Data()))
        ?? []
    {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(stars), forKey: "filmStars") }
    }
    @Published var history =
        (try? JSONDecoder().decode([Watch].self, from: UserDefaults.standard.data(forKey: "watches") ?? Data()))
        ?? []
    @Published var selected: Film?
    @Published var login = false
    func watched(_ film: Film, _ ep: Episode) {
        history.removeAll { $0.id == film.id }
        history.insert(Watch(film: film, episode: ep), at: 0)
        history = Array(history.prefix(80))
        UserDefaults.standard.set(try? JSONEncoder().encode(history), forKey: "watches")
    }
}

struct Poster: View {
    let film: Film
    @State private var image: UIImage?
    var body: some View {
        Color(white: 0.16).aspectRatio(0.7, contentMode: .fit).overlay {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "film").font(.largeTitle).foregroundStyle(.gray)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 12)).task(id: film.pic) {
            image = nil
            guard let url = URL(string: film.pic), url.scheme == "https", let host = url.host,
                host.range(of: #"^img\d*\.doubanio\.com$"#, options: .regularExpression) != nil
            else { return }
            var req = URLRequest(url: url)
            req.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")
            if let (data, _) = try? await URLSession.shared.data(for: req), !Task.isCancelled {
                image = UIImage(data: data)?.preparingThumbnail(of: CGSize(width: 400, height: 600))
            }
        }
    }
}

struct AccountView: View {
    @EnvironmentObject var cinema: Cinema
    @Environment(\.dismiss) var dismiss
    @State var uid = ""
    @State var password = ""
    @State var warning = ""
    @State var consent = false
    @State var busy = false
    var body: some View {
        NavigationStack {
            Form {
                if let account = cinema.account {
                    Text(account)
                    Section {
                        NavigationLink {
                            CloudAuthorizationView(account: account)
                        } label: {
                            Label("阿里云盘授权", systemImage: "icloud")
                        }
                    } footer: {
                        Text("可选 · 仅在需要设置 OpenToken 时使用。")
                    }
                    Button("退出登录", role: .destructive) {
                        Credentials.clear()
                        cinema.account = nil
                        dismiss()
                    }
                } else {
                    Section("仅播放或下载时需要账号") {
                        TextField("i4K 账号", text: $uid).autocorrectionDisabled().textInputAutocapitalization(
                            .never)
                        SecureField("密码", text: $password)
                    }
                    Section {
                        Label(
                            "i4K 通过未加密的 HTTP 验证账号。登录及每次获取视频地址时，网络中的第三方可能看到账户和密码。请勿使用与其他服务相同的密码。凭据只存入本机钥匙串。",
                            systemImage: "exclamationmark.triangle"
                        ).foregroundStyle(.orange)
                        Toggle("我了解风险，允许向 i4K 发送凭据", isOn: $consent)
                    }
                    if !warning.isEmpty { Text(warning).foregroundStyle(.red) }
                    Button(busy ? "登录中…" : "登录") {
                        busy = true
                        Task {
                            defer { busy = false }
                            let c = Credentials(
                                uid: uid.trimmingCharacters(in: .whitespacesAndNewlines), key: password)
                            do {
                                try await Screen.login(c)
                                cinema.account = c.uid
                                dismiss()
                            } catch { warning = error.localizedDescription }
                        }
                    }.disabled(!consent || busy || uid.isEmpty || password.isEmpty)
                }
            }.navigationTitle("i4K 账号").toolbar { Button("完成") { dismiss() }.disabled(busy) }
        }.interactiveDismissDisabled(busy)
    }
}
