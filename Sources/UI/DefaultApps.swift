import AppKit
import UniformTypeIdentifiers

/// 各種壓縮檔按兩下時由哪個 App 打開。
struct ArchiveFormat: Identifiable {
    let title: String
    let extensions: [String]
    var id: String { title }
    var types: [UTType] { extensions.compactMap { UTType(filenameExtension: $0) } }

    static let all = [
        ArchiveFormat(title: "ZIP", extensions: ["zip"]), ArchiveFormat(title: "7z", extensions: ["7z"]), ArchiveFormat(title: "RAR", extensions: ["rar"]),
        ArchiveFormat(title: "TAR", extensions: ["tar"]), ArchiveFormat(title: "GZ / TGZ", extensions: ["gz", "tgz"]),
        ArchiveFormat(title: "BZ2 / TBZ", extensions: ["bz2", "tbz"]), ArchiveFormat(title: "XZ / TXZ", extensions: ["xz", "txz"]),
    ]
}

@MainActor
final class DefaultApps: ObservableObject {
    struct App: Identifiable, Hashable {
        let url: URL
        var id: String { url.path }
        var name: String { FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") }
    }

    @Published private(set) var current: [String: App] = [:]
    @Published private(set) var problem: String?
    @Published private(set) var isChanging = false

    /// 從下載資料夾或磁碟映像檔直接執行時，設成預設程式之後很容易失效。
    static var isInstalled: Bool { Bundle.main.bundlePath.hasPrefix("/Applications/") || Bundle.main.bundlePath.hasPrefix(NSHomeDirectory() + "/Applications/") }

    init() { refresh() }

    func refresh() {
        current = Dictionary(uniqueKeysWithValues: ArchiveFormat.all.compactMap { format in
            format.types.first.flatMap(NSWorkspace.shared.urlForApplication(toOpen:)).map { (format.id, App(url: $0)) }
        })
    }

    func isMine(_ format: ArchiveFormat) -> Bool { current[format.id].map { Bundle(url: $0.url)?.bundleIdentifier == Bundle.main.bundleIdentifier } ?? false }
    var allMine: Bool { ArchiveFormat.all.allSatisfy(isMine) }

    /// 打得開這種格式的 App；同一個 App 裝了兩份時只列一份。
    func choices(_ format: ArchiveFormat) -> [App] {
        guard let type = format.types.first else { return [] }
        var seen = Set<String>()
        return NSWorkspace.shared.urlsForApplications(toOpen: type).filter { seen.insert(Bundle(url: $0)?.bundleIdentifier ?? $0.path).inserted }.map(App.init)
    }

    func set(_ app: URL, for formats: [ArchiveFormat]) {
        isChanging = true
        problem = nil
        Task {
            var failed: [String] = []
            for format in formats {
                for type in format.types {
                    do { try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type) } catch { if !failed.contains(format.title) { failed.append(format.title) } }
                }
            }
            if !failed.isEmpty { problem = loc("這些格式沒有改成功：\(failed.joined(separator: loc("、")))。可以在 Finder 選檔案，按「取得資訊」更改。") }
            refresh()
            isChanging = false
        }
    }

    func useThisApp() { set(Bundle.main.bundleURL, for: ArchiveFormat.all) }
}
