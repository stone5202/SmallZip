import Foundation

/// 右鍵選單要顯示哪些項目、什麼順序。主程式存進自己的偏好設定，Finder 擴充功能只讀。
struct MenuConfig: Codable, Equatable {
    /// 選到的都是壓縮檔，或是一般檔案。
    enum Group { case archives, files }

    struct Item: Identifiable, Equatable {
        /// 固定動作的名稱，或「preset:」加上卡片代號。
        let id: String
        let title: String
        let symbol: String
        var isOn: Bool
        var action: FinderBridge.Action { FinderBridge.Action(rawValue: id) ?? .preset }
        var preset: String? { id.hasPrefix(MenuConfig.presetPrefix) ? String(id.dropFirst(MenuConfig.presetPrefix.count)) : nil }
    }

    /// 只需要卡片的代號和名稱。
    private struct Card: Decodable { let id: String, name: String }

    static let suite = "net.yuchenhome.smallzip", key = "finderMenu", presetsKey = "presets"
    private static let presetPrefix = "preset:"

    var order: [String] = []
    /// 使用者改過的；沒改過的固定項目預設顯示，自己的卡片預設不顯示。
    var shown: [String: Bool] = [:]
    var usesSubmenu = false
    /// 「服務」已經有的動作就不顯示，避免同一個動作出現兩次。nil 表示還沒決定過；舊版存的設定沒有這一項。
    var skipsServices: Bool?

    init() {}

    init(from defaults: UserDefaults) {
        self = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(MenuConfig.self, from: $0) } ?? MenuConfig()
    }

    /// Finder 的「服務」選單目前打開的動作。系統只記錄使用者改過的項目，沒有紀錄就是打開。
    static func activeServices(_ status: [String: Any]?) -> Set<String> {
        let services = ["extractHere": "extract", "compress": "compress", "compressForWindows": "windows"]
        return Set(services.filter { message, _ in
            guard let entry = status?.first(where: { $0.key.hasPrefix(suite + " - ") && $0.key.hasSuffix(" - " + message) })?.value as? [String: Any] else { return true }
            return (entry["presentation_modes"] as? [String: Any])?["ContextMenu"] as? Bool ?? entry["enabled_context_menu"] as? Bool ?? true
        }.values)
    }

    static func activeServices() -> Set<String> {
        let domain = "pbs" as CFString
        CFPreferencesAppSynchronize(domain)
        return activeServices(CFPreferencesCopyAppValue("NSServicesStatus" as CFString, domain) as? [String: Any])
    }

    func save(to defaults: UserDefaults) { defaults.set(try? JSONEncoder().encode(self), forKey: Self.key) }

    func items(_ group: Group, presets: Data?) -> [Item] {
        func item(_ action: FinderBridge.Action, _ title: String, _ symbol: String) -> Item { Item(id: action.rawValue, title: title, symbol: symbol, isOn: shown[action.rawValue] ?? true) }
        var all: [Item]
        switch group {
        case .archives:
            all = [item(.extract, String(localized: "解壓縮到這裡"), "arrow.up.bin"), item(.browse, String(localized: "查看壓縮檔內容"), "list.bullet")]
        case .files:
            all = [item(.windows, String(localized: "壓縮給 Windows"), "pc"), item(.zip, String(localized: "壓縮成 ZIP"), "archivebox"), item(.compress, String(localized: "壓縮…"), "slider.horizontal.3")]
            all += (presets.flatMap { try? JSONDecoder().decode([Card].self, from: $0) } ?? []).map { card in
                let id = Self.presetPrefix + card.id
                return Item(id: id, title: String(localized: "壓縮成「\(card.name)」"), symbol: "star", isOn: shown[id] ?? false)
            }
        }
        // 沒排過的（新功能、新卡片）放在最後，彼此維持原本的順序。
        return all.enumerated().sorted { a, b in
            let x = order.firstIndex(of: a.element.id) ?? Int.max, y = order.firstIndex(of: b.element.id) ?? Int.max
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
    }

    /// 只更新這一組的順序，另一組不變。
    mutating func reorder(_ ids: [String]) { order = order.filter { !ids.contains($0) } + ids }
}
