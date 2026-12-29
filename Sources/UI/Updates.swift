import AppKit

/// 檢查 GitHub 上有沒有新版本。預設關閉；只讀取公開的版本號碼，不傳送任何資料，也不會自動下載。
@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()
    enum State: Equatable { case idle, checking, latest, available(String), failed }

    nonisolated static let page = URL(string: "https://github.com/stone5202/SmallZip/releases/latest")!
    nonisolated private static let api = URL(string: "https://api.github.com/repos/stone5202/SmallZip/releases/latest")!

    @Published private(set) var state = State.idle
    @Published var isAutomatic = UserDefaults.standard.bool(forKey: "checksUpdates") {
        didSet { UserDefaults.standard.set(isAutomatic, forKey: "checksUpdates"); if isAutomatic { checkIfDue() } }
    }

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// 自動檢查一天最多一次。
    func checkIfDue() {
        guard isAutomatic, Date().timeIntervalSince(UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast) > 86400 else { return }
        check()
    }

    func check() {
        guard state != .checking else { return }
        state = .checking
        Task {
            var request = URLRequest(url: Self.api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("SmallZip", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession(configuration: .ephemeral).data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200, let latest = Self.version(in: data) else { state = .failed; return }
            UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
            state = Self.isNewer(latest, than: Self.version) ? .available(latest) : .latest
        }
    }

    nonisolated static func version(in data: Data) -> String? {
        guard let tag = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["tag_name"] as? String else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return version.range(of: #"^\d+(\.\d+){0,3}$"#, options: .regularExpression) == nil ? nil : version
    }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }
}
