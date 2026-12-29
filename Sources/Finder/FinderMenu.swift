import FinderSync

/// Finder 右鍵第一層的項目。這裡只負責顯示選單，實際工作都交給主程式。
@objc(FinderMenu)
final class FinderMenu: FIFinderSync {
    override init() {
        super.init()
        // 用 iCloud 同步的「桌面」和「文件」由 iCloud 自己的擴充功能獨占，另外指定那些資料夾也不會出現（已實測）；那裡靠「服務」。
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    /// 上次顯示的項目；Finder 只會傳回 tag，不會保留其他資料。
    private var items: [MenuConfig.Item] = []

    override func menu(for kind: FIMenuKind) -> NSMenu? {
        let files = FIFinderSyncController.default().selectedItemURLs() ?? []
        guard kind == .contextualMenuForItems, !files.isEmpty else { return nil }
        // 讀主程式的設定；讀不到時用預設的項目。
        let defaults = UserDefaults(suiteName: MenuConfig.suite) ?? .standard
        let config = MenuConfig(from: defaults)
        items = config.items(files.allSatisfy(FinderBridge.isArchive) ? .archives : .files, presets: defaults.data(forKey: MenuConfig.presetsKey)).filter(\.isOn)
        if config.skipsServices == true { let services = MenuConfig.activeServices(); items.removeAll { services.contains($0.id) } }
        guard !items.isEmpty else { return nil }
        let menu = NSMenu()
        for (index, item) in items.enumerated() {
            let entry = NSMenuItem(title: item.title, action: #selector(run(_:)), keyEquivalent: "")
            entry.tag = index
            entry.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
            menu.addItem(entry)
        }
        guard config.usesSubmenu else { return menu }
        let outer = NSMenu(), holder = NSMenuItem(title: String(localized: "小壓縮"), action: nil, keyEquivalent: "")
        holder.image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: nil)
        holder.submenu = menu
        outer.addItem(holder)
        return outer
    }

    @objc private func run(_ item: NSMenuItem) {
        guard items.indices.contains(item.tag), let files = FIFinderSyncController.default().selectedItemURLs(), !files.isEmpty else { return }
        FinderBridge.send(items[item.tag].action, files, preset: items[item.tag].preset)
    }
}
