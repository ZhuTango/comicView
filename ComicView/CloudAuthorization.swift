import SwiftUI

// The upstream returns an official QR image URL. Only the user can initiate
// the binding request. Never ask for or forward a raw Alipan refresh token.
enum CloudAuthorization {
    static func imageURL(_ row: Screen.Row) throws -> URL {
        guard let sid = row["sid"] as? String,
            sid.range(of: "^[a-zA-Z0-9_-]{16,128}$", options: .regularExpression) != nil,
            let raw = row["qrCodeUrl"] as? String,
            raw == "https://openapi.alipan.com/oauth/qrcode/" + sid,
            let url = URL(string: raw)
        else { throw ImportFailure("二维码地址无法验证，请重新获取。") }
        return url
    }

    static func issue() async throws -> (URL, Data) {
        guard let row = try await Screen.request("aliyun/qrcode2/qr.php", ["from": "aliyun"]) as? Screen.Row
        else { throw ImportFailure("未取得授权二维码。") }
        let url = try imageURL(row)
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (stream, response) = try await Screen.session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
            ["image/jpeg", "image/png"].contains(http.mimeType ?? ""), http.url == url
        else { throw ImportFailure("无法加载阿里云盘二维码。") }
        var data = Data()
        for try await byte in stream {
            guard data.count < 1_048_576 else { throw ImportFailure("二维码图片过大。") }
            data.append(byte)
        }
        return (url, data)
    }

    enum Result { case waiting, expired, accepted, unknown }
    static func result(_ row: Screen.Row) -> Result {
        let message = Screen.str(row, "msg")
        if message.contains("过期") || message.contains("失效") || message.contains("取消") { return .expired }
        if message.contains("请打开阿里云盘") || message.contains("等待扫码") || message.contains("请扫码") { return .waiting }
        guard ["1", "200"].contains(Screen.str(row, "code")),
            ["授权成功", "设置成功", "绑定成功", "保存成功", "已设置「OpenToken」"].contains(where: { message.contains($0) })
        else { return .unknown }
        return .accepted
    }

    static func submit(_ url: URL, account: String) async throws -> Result {
        guard !account.isEmpty, Credentials.load()?.uid == account else { throw ImportFailure("登录账号已变化，请重新进入。") }
        let params = ["type": "3", "from": "aliyun", "uid": account, "qrCodeUrl": url.absoluteString]
        guard let row = try await Screen.request("aliyun/qrcode2/status.php", params) as? Screen.Row else {
            return .unknown
        }
        return result(row)
    }
}

struct CloudAuthorizationView: View {
    let account: String
    @State private var consent = false
    @State private var ticket: URL?
    @State private var image: UIImage?
    @State private var message = ""
    @State private var accepted = false
    @State private var busy = false
    @State private var work: Task<Void, Never>?
    @State private var expiry: Task<Void, Never>?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Form {
            Section {
                LabeledContent("当前 i4K 账号", value: account)
                Text("此处只设置 OpenToken。若需要普通 Token，请在原 i4K 中完成第一步。无需重复绑定已有授权。")
                Text("扫码可能允许第三方服务访问你的云盘。i4K 使用明文 HTTP，账号和授权会话可能被截取或替换。请在手机上核对应用名称和权限，无法确认时请取消。")
                    .foregroundStyle(.orange)
                Toggle("我了解风险，本次允许连接 i4K 授权服务", isOn: $consent)
                    .accessibilityIdentifier("cloudConsent").disabled(busy || accepted)
            } footer: {
                Text("不授权也可继续使用当前播放方式。关闭页面会清除本机二维码，已授予的权限需在阿里云盘中撤销。")
            }
            if accepted {
                Label("i4K 已确认设置 OpenToken", systemImage: "checkmark.circle").foregroundStyle(.green)
            } else if consent {
                Section {
                    if let image, phase == .active {
                        Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                            .frame(maxWidth: 224).padding(8).background(.white)
                            .frame(maxWidth: .infinity).privacySensitive()
                            .accessibilityLabel("阿里云盘授权二维码").accessibilityIdentifier("cloudQR")
                        Text("请用手机上的阿里云盘扫码并确认，再点下方按钮，将本次授权关联到当前 i4K 账号。")
                        Button("已扫码，提交给 i4K") { run(submit: true) }.accessibilityIdentifier("cloudSubmit")
                    }
                    if busy { ProgressView("正在连接…") }
                    if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                    Button(image == nil ? "获取二维码" : "刷新二维码") { run(submit: false) }
                        .accessibilityIdentifier("cloudIssue")
                }.disabled(busy)
            }
        }
        .navigationTitle("阿里云盘授权").navigationBarTitleDisplayMode(.inline)
        .onChange(of: consent) { _, value in
            if !value {
                clear()
                message = ""
            }
        }
        .onDisappear {
            work?.cancel()
            clear()
            consent = false
        }
    }

    private func clear() {
        expiry?.cancel()
        ticket = nil
        image = nil
    }

    private func run(submit: Bool) {
        guard consent, !busy, !accepted else { return }
        busy = true
        message = ""
        work = Task { @MainActor in
            defer { busy = false }
            do {
                if submit {
                    guard let ticket else { return }
                    let result = try await CloudAuthorization.submit(ticket, account: account)
                    try Task.checkCancellation()
                    switch result {
                    case .accepted:
                        clear()
                        accepted = true
                    case .waiting: message = "尚未确认，请先在手机上完成扫码授权。"
                    case .expired:
                        clear()
                        message = "授权已过期或取消，请重新获取二维码。"
                    case .unknown: message = "未能确认设置结果，请在原 i4K 中核对绑定状态。"
                    }
                } else {
                    clear()
                    let (url, bytes) = try await CloudAuthorization.issue()
                    try Task.checkCancellation()
                    guard let qr = UIImage(data: bytes) else { throw ImportFailure("图片无效") }
                    ticket = url
                    image = qr
                    expiry = Task { @MainActor in
                        do { try await Task.sleep(for: .seconds(120)) } catch { return }
                        clear()
                        message = "二维码已隐藏，请重新获取。"
                    }
                }
            } catch {
                if !Task.isCancelled { message = submit ? "未能确认绑定结果，请在原 i4K 中核对。" : "获取二维码失败，请检查网络后重试。" }
            }
        }
    }
}
