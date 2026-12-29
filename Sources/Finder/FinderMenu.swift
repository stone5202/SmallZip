import FinderSync

/// Finder 右鍵第一層的項目。這裡只負責顯示選單，實際工作都交給主程式。
@objc(FinderMenu)
final class FinderMenu: FIFinderSync {
    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    private static let actions: [FinderBridge.Action] = [.extract, .browse, .windows, .zip, .compress]

    override func menu(for kind: FIMenuKind) -> NSMenu? {
        let files = FIFinderSyncController.default().selectedItemURLs() ?? []
        guard kind == .contextualMenuForItems, !files.isEmpty else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ action: FinderBridge.Action, _ symbol: String) {
            let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: "")
            // Finder 只會傳回 tag，不會保留其他資料。
            item.tag = Self.actions.firstIndex(of: action)!
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        if files.allSatisfy(FinderBridge.isArchive) {
            add(String(localized: "解壓縮到這裡"), .extract, "arrow.up.bin")
            add(String(localized: "查看壓縮檔內容"), .browse, "list.bullet")
        } else {
            add(String(localized: "壓縮給 Windows"), .windows, "pc")
            add(String(localized: "壓縮成 ZIP"), .zip, "archivebox")
            add(String(localized: "壓縮…"), .compress, "slider.horizontal.3")
        }
        return menu
    }

    @objc private func run(_ item: NSMenuItem) {
        guard Self.actions.indices.contains(item.tag), let files = FIFinderSyncController.default().selectedItemURLs(), !files.isEmpty else { return }
        FinderBridge.send(Self.actions[item.tag], files)
    }
}
