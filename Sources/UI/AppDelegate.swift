import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    static let shared = AppDelegate()

    private var welcome: NSWindow?
    private var settingsWindow: NSWindow?
    private var onboarding: NSWindow?
    private let router = SettingsRouter()
    private lazy var defaultApps = DefaultApps()
    private let recentMenu = NSMenu(title: loc("最近打開"))
    private var archives: [NSWindow: ArchiveModel] = [:]
    private var compressions: [NSWindow: CompressModel] = [:]
    private var firstLoad: [NSWindow: AnyCancellable] = [:]
    private var shelfSetting: AnyCancellable?

    // MARK: 啟動與結束

    func applicationDidFinishLaunching(_ notification: Notification) {
        let rescued = TemporaryFiles.clean()
        NSApp.mainMenu = makeMenu()
        JobCenter.shared.onIdle = { [weak self] in self?.quitIfIdle() }
        FinderServices.shared.register()
        FinishNotice.shared.start()
        // 桌面在 iCloud 的人需要「服務」，預設就不要重複；其他人維持原本的選單。
        var menu = MenuConfig(from: .standard)
        if menu.skipsServices == nil, FinderExtension.isDesktopInICloud { menu.skipsServices = true; menu.save(to: .standard) }
        shelfSetting = AppSettings.shared.$showsShelf.sink { Shelf.shared.setOn($0) }
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            // 只剩檔案盒時從 Dock 拿掉；有視窗打開就放回來，選單和 ⌘Tab 才能用。
            guard let window = note.object as? NSWindow, !(window is NSPanel) else { return }
            MainActor.assumeIsolated { if NSApp.activationPolicy() == .accessory { NSApp.setActivationPolicy(.regular); NSApp.activate() } }
        }
        // 由 Finder 右鍵啟動時，要做的事馬上會送到，不顯示歡迎視窗。
        let launch = NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
        // 「捷徑」在背景執行動作時也不是一般的啟動。
        let isNormal = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        let isService = launch == keyAELaunchedAsServiceItem || !isNormal
        // 從 Finder 按兩下啟動時，檔案會在這之前送到；沒有才顯示歡迎視窗。
        if archives.isEmpty, compressions.isEmpty, !FinderServices.shared.isBusy, JobCenter.shared.jobs.isEmpty, !isService { showWelcome() }
        if !isService, !FinderServices.shared.isBusy { NSApp.activate() }
        if !FinderServices.shared.isBusy { Updates.shared.startIfAutomatic() }
        if !rescued.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(rescued)
            ArchiveModel.warn(loc("上次有檔案還沒存回壓縮檔"), loc("小壓縮上次沒有正常結束。改過的檔案已經放到「下載」資料夾。"))
        }
        #if TESTING
        Snapshot.runIfRequested()
        #endif
    }

    /// 在 Finder 按兩下，或拖到 Dock 圖示。按住 Option 時改用設定裡的另一種做法。
    func application(_ application: NSApplication, open urls: [URL]) {
        if let link = urls.first(where: { !$0.isFileURL }) {
            if let (action, files, preset) = FinderBridge.receive(link) { FinderServices.shared.perform(action, files, preset: preset) } else { quitIfIdle() }
            return
        }
        let settings = AppSettings.shared
        guard (settings.openAction == .extract) != NSEvent.modifierFlags.contains(.option) else { return open(urls) }
        urls.forEach(NSDocumentController.shared.noteNewRecentDocumentURL)
        // 一次打開好幾個時，「每次詢問」只問一次。
        guard let first = urls.first, let folder = settings.extractFolder(for: first) else { return quitIfIdle() }
        FinderServices.shared.extract(urls) { settings.destination == .beside ? $0.deletingLastPathComponent() : folder }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showWelcome() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 關掉視窗的當下還算有視窗，等這一輪結束再看。
        DispatchQueue.main.async { self.quitIfIdle() }
        return false
    }

    /// 沒有視窗也沒有工作時結束，不要留在 Dock。
    func quitIfIdle() {
        guard JobCenter.shared.jobs.isEmpty, !FinderServices.shared.isBusy, !Updates.shared.isUpdating, !NSApp.windows.contains(where: { ($0.isVisible || $0.isMiniaturized) && $0.styleMask.contains(.titled) }) else { return }
        if Shelf.shared.isOn { NSApp.setActivationPolicy(.accessory) } else { NSApp.terminate(nil) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        archives.values.forEach { $0.close() }
        Extractor.removeAllStaged()
        PasswordVault.clearCopied()
    }

    /// 還有東西沒處理完，現在換掉或重開 App 會弄丟。
    var isBusy: Bool {
        archives.values.forEach { $0.opened.refresh() }
        return JobCenter.shared.isWorking || JobCenter.shared.hasLeftovers || FinderServices.shared.isBusy || compressions.values.contains(where: \.isChecking)
            || archives.values.contains { $0.isEditing || !$0.opened.changed.isEmpty }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        archives.values.forEach { $0.opened.refresh() }
        let unsaved = archives.values.filter { !$0.opened.changed.isEmpty }
        if !unsaved.isEmpty {
            let names = unsaved.flatMap { model in model.opened.changed.map { "\($0.name)（\(model.url.lastPathComponent)）" } }
            let alert = NSAlert()
            alert.messageText = loc("有 \(names.count) 個檔案改過，還沒存回壓縮檔")
            alert.informativeText = names.prefix(8).joined(separator: "\n") + (names.count > 8 ? "\n…" : "")
            alert.addButton(withTitle: loc("全部存回並結束"))
            alert.addButton(withTitle: loc("取消"))
            alert.addButton(withTitle: loc("全部不存"))
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                // 存回時可能還要輸入密碼，所以先不結束，全部存好才再結束一次。
                var left = unsaved.count
                unsaved.forEach { $0.opened.saveAll { left -= 1; if left == 0 { NSApp.terminate(nil) } } }
                return .terminateCancel
            case .alertThirdButtonReturn: break
            default: return .terminateCancel
            }
        }
        let isWorking = JobCenter.shared.isWorking || ShortcutWork.running > 0
        guard isWorking || JobCenter.shared.hasLeftovers else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = isWorking ? loc("還有工作正在進行") : loc("有不完整的檔案還沒決定要不要保留")
        alert.informativeText = isWorking ? loc("現在結束會取消還沒完成的工作，做到一半的檔案會清掉。") : loc("現在結束會清掉這些檔案。要保留的話，先在進度小視窗選擇。")
        alert.addButton(withTitle: isWorking ? loc("繼續進行") : loc("取消"))
        alert.addButton(withTitle: isWorking ? loc("取消並結束") : loc("清掉並結束"))
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        JobCenter.shared.cancelAll { ShortcutWork.cancelAll { NSApp.reply(toApplicationShouldTerminate: true) } }
        return .terminateLater
    }

    // MARK: 打開

    func open(_ urls: [URL]) {
        for url in urls {
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            if let window = archives.first(where: { $0.value.url == url })?.key { window.makeKeyAndOrderFront(nil) } else { showArchive(ArchiveModel(url: url)) }
        }
    }

    /// 拖進歡迎視窗：全部都是壓縮檔就打開，否則拿來壓縮。
    func receive(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if urls.allSatisfy(FinderBridge.isArchive) { open(urls) } else { showCompress(urls) }
    }

    /// 從壓縮檔裡打開的檔案：壓縮檔就用自己開，其他交給預設的 App。
    func openExtracted(_ file: URL) {
        if FinderBridge.isArchive(file) { open([file]) } else { NSWorkspace.shared.open(file) }
    }

    @objc func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = loc("打開")
        if panel.runModal() == .OK { open(panel.urls) }
    }

    // MARK: 視窗

    private func showWelcome() {
        guard AppSettings.shared.didOnboard else { return showOnboarding() }
        if welcome == nil {
            welcome = makeWindow(WelcomeView(updates: .shared, open: { [weak self] in self?.receive($0) }, choose: { [weak self] in self?.chooseFiles() }, compress: { [weak self] in self?.newCompression() }), resizable: false)
            welcome?.title = loc("小壓縮")
            welcome?.center()
        }
        welcome?.makeKeyAndOrderFront(nil)
    }

    func showOnboarding() {
        defaultApps.refresh()
        if onboarding == nil {
            onboarding = makeWindow(OnboardingView(apps: defaultApps, settings: .shared, updates: .shared) { [weak self] in self?.onboarding?.close(); self?.showWelcome() }, resizable: false)
            onboarding?.title = loc("歡迎使用小壓縮")
        }
        onboarding?.setContentSize(onboarding?.contentView?.fittingSize ?? .zero)
        onboarding?.center()
        onboarding?.makeKeyAndOrderFront(nil)
    }

    func showSettings(_ page: SettingsPage? = nil) {
        if let page { router.page = page }
        defaultApps.refresh()
        if settingsWindow == nil {
            settingsWindow = makeWindow(SettingsView(router: router, settings: .shared, store: .shared, apps: defaultApps) { [weak self] in self?.showOnboarding() }, resizable: false)
            settingsWindow?.title = loc("設定")
            settingsWindow?.setContentSize(SettingsView.size)
            settingsWindow?.center()
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func openSettings() { showSettings() }
    @objc private func reportIssue() { NSWorkspace.shared.open(Diagnostics.issues) }
    @objc private func checkUpdates() { showSettings(.about); Updates.shared.check() }
    @objc private func openAbout() { showSettings(.about) }

    /// 沒有開壓縮檔視窗時，單獨問密碼。
    func showPassword(_ view: PasswordSheet) -> NSWindow {
        let window = makeWindow(view, resizable: false)
        window.styleMask.remove([.closable, .miniaturizable])
        window.title = loc("需要密碼")
        window.level = .floating
        // 沒有關閉按鈕，不用留標題列的位置；改成拖曳空白處移動。
        if let content = window.contentView { content.additionalSafeAreaInsets.top = -content.safeAreaInsets.top }
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isMovableByWindowBackground = true
        window.layoutIfNeeded()
        window.setContentSize(window.contentView?.fittingSize ?? .zero)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return window
    }

    func showArchive(_ model: ArchiveModel) {
        let window = makeWindow(ArchiveView(model: model, settings: .shared), resizable: true)
        window.title = model.url.lastPathComponent
        window.setContentSize(NSSize(width: 640, height: 400))
        window.center()
        if let front = archives.keys.first(where: \.isKeyWindow) ?? archives.keys.first {
            window.setFrameTopLeftPoint(NSPoint(x: front.frame.minX + 26, y: front.frame.maxY - 26))
        }
        archives[window] = model
        present(window)
        // 第一次讀完時依檔案數量調整高度；之後由使用者自己決定。
        firstLoad[window] = model.$state.first { $0 == .ready }.receive(on: DispatchQueue.main).sink { [weak self, weak window, weak model] _ in
            guard let self, let window, let model else { return }
            self.firstLoad[window] = nil
            window.layoutIfNeeded()
            guard let scroll = model.list?.enclosingScrollView else { return }
            let count = model.folder.children.count, wanted: CGFloat
            if let table = model.list as? NSTableView {
                let rows = min(16, max(AppSettings.shared.showsPreview ? 9 : 5, count))
                wanted = CGFloat(rows) * (table.rowHeight + table.intercellSpacing.height) + (table.headerView?.frame.height ?? 0) + 12
            } else {
                // 一排大約五個，兩到四排。
                wanted = CGFloat(min(4, max(2, (count + 4) / 5))) * 130 + 14
            }
            self.fit(window, height: window.frame.height + wanted - scroll.frame.height)
        }
    }

    /// 改變視窗高度，上緣固定；螢幕不夠高時內容可以捲動。
    private func fit(_ window: NSWindow, height: CGFloat) {
        let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? window.frame
        var frame = window.frame
        frame.size.height = min(height, screen.height).rounded()
        frame.origin.y = max(window.frame.maxY - frame.height, screen.minY)
        if frame != window.frame { window.setFrame(frame, display: true, animate: window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) }
    }

    func showCompress(_ urls: [URL]) {
        let model = CompressModel(urls)
        var wanted: CGFloat = 0, resize = {}
        let window = makeWindow(CompressView(model: model, store: .shared, chooseItems: { [weak model] in
            if let urls = Self.chooseItems() { model?.add(urls) }
        }, onHeight: { wanted = $0; DispatchQueue.main.async { resize() } }), resizable: true)
        window.title = loc("建立壓縮檔")
        window.setContentSize(NSSize(width: 640, height: 500))
        // 使用者自己拉過大小之後就不再調整。
        var fitted = window.frame.height
        resize = { [weak self, weak window] in
            guard let self, let window, wanted > 0, abs(window.frame.height - fitted) < 1 else { return }
            self.fit(window, height: wanted + window.frame.height - window.contentLayoutRect.height)
            fitted = window.frame.height
        }
        window.layoutIfNeeded()
        resize()
        window.center()
        model.onStart = { [weak window] in window?.close() }
        compressions[window] = model
        present(window)
    }

    private func present(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        welcome?.orderOut(nil)
        NSApp.activate()
    }

    static func chooseItems() -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = loc("加入")
        return panel.runModal() == .OK ? panel.urls : nil
    }

    @objc func newCompression() { if let urls = Self.chooseItems() { showCompress(urls) } }

    private func makeWindow<Content: View>(_ view: Content, resizable: Bool) -> NSWindow {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        if resizable { style.insert(.resizable) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 360), styleMask: style, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        return window
    }

    /// 系統預設在有子視窗時擋下結束；密碼視窗沒有要保存的東西，⌘Q 應該能直接結束。
    func windowWillBeginSheet(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        DispatchQueue.main.async { window.attachedSheet?.preventsApplicationTerminationWhenModal = false }
    }

    func windowShouldClose(_ window: NSWindow) -> Bool {
        guard let opened = archives[window]?.opened else { return true }
        opened.refresh()
        guard let first = opened.changed.first else { return true }
        let alert = NSAlert()
        alert.messageText = loc("「\(first.name)」改過了，還沒存回壓縮檔")
        alert.informativeText = opened.changed.count > 1 ? loc("共有 \(opened.changed.count) 個檔案改過。") : ""
        alert.addButton(withTitle: loc("存回並關閉"))
        alert.addButton(withTitle: loc("取消"))
        alert.addButton(withTitle: loc("不存"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: opened.saveAll { [weak window] in window?.close() }; return false
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === onboarding { AppSettings.shared.didOnboard = true }
        firstLoad[window] = nil
        archives.removeValue(forKey: window)?.close()
        compressions.removeValue(forKey: window)?.close()
    }

    // MARK: 選單

    private var current: ArchiveModel? { NSApp.keyWindow.flatMap { archives[$0] } }

    @objc private func extractAll() { current?.extract(nil) }
    @objc private func testArchive() { current?.test() }
    /// 正在打字就還原文字，否則還原壓縮檔的修改；有工作在讀寫時先不能還原。
    private var undoTarget: UndoManager? {
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView { return text.undoManager }
        return current.flatMap { $0.isEditing || JobCenter.shared.isWorking ? nil : $0.undoManager }
    }
    @objc private func undoEdit() { undoTarget?.undo() }
    @objc private func redoEdit() { undoTarget?.redo() }
    @objc private func addFiles() { current?.addChosenFiles() }
    @objc private func renameItem() { current?.renameSelection() }
    @objc private func deleteItems() { current?.deleteSelection() }
    @objc private func extractTo() { current?.extractToChosenFolder() }

    @objc private func find() { if let field = current?.searchField { field.window?.makeFirstResponder(field) } }
    /// 讓目前的壓縮檔視窗留在其他 App 前面，方便拖檔案。
    @objc func togglePin() {
        guard let window = NSApp.keyWindow, let model = archives[window] else { return }
        model.isPinned.toggle()
        window.level = model.isPinned ? .floating : .normal
    }
    @objc private func showIcons() { AppSettings.shared.showsIcons = true }
    @objc private func showList() { AppSettings.shared.showsIcons = false }
    @objc private func togglePreview() { AppSettings.shared.showsPreview.toggle() }
    @objc private func openRecent(_ item: NSMenuItem) { if let url = item.representedObject as? URL { open([url]) } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(togglePreview) { item.title = AppSettings.shared.showsPreview ? loc("隱藏預覽欄") : loc("顯示預覽欄") }
        if item.action == #selector(showIcons) || item.action == #selector(showList) { item.state = AppSettings.shared.showsIcons == (item.action == #selector(showIcons)) ? .on : .off; return current?.state == .ready }
        if item.action == #selector(togglePin) { item.state = current?.isPinned == true ? .on : .off; return current != nil }
        if item.action == #selector(undoEdit) { item.title = undoTarget.flatMap { $0.canUndo ? $0.undoMenuItemTitle : nil } ?? loc("還原"); return undoTarget?.canUndo ?? false }
        if item.action == #selector(redoEdit) { item.title = undoTarget.flatMap { $0.canRedo ? $0.redoMenuItemTitle : nil } ?? loc("重做"); return undoTarget?.canRedo ?? false }
        if item.action == #selector(addFiles) { return current.map { $0.editBlocker == nil } ?? false }
        if item.action == #selector(renameItem) { return current.map { $0.editBlocker == nil && $0.selection.count == 1 } ?? false }
        if item.action == #selector(deleteItems) { return current.map { $0.editBlocker == nil && !$0.selection.isEmpty } ?? false }
        return [#selector(extractAll), #selector(extractTo), #selector(testArchive), #selector(find), #selector(togglePreview)].contains(item.action) ? current?.state == .ready : true
    }

    /// 「最近打開」每次展開時更新；檔案已經不在的不列。
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for url in NSDocumentController.shared.recentDocumentURLs where FileManager.default.fileExists(atPath: url.path) {
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecent), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
            menu.addItem(item)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: loc("清除選單"), action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "").target = NSDocumentController.shared
    }

    private func makeMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String.LocalizationValue, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: loc(title)), holder = NSMenuItem()
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        func item(_ title: String.LocalizationValue, _ action: Selector, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command, mine: Bool = false) -> NSMenuItem {
            let item = NSMenuItem(title: loc(title), action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            if mine { item.target = self }
            return item
        }
        _ = add("小壓縮", [
            item("關於小壓縮", #selector(openAbout), mine: true), .separator(),
            item("檢查新版本…", #selector(checkUpdates), mine: true), item("設定…", #selector(openSettings), ",", mine: true), .separator(),
            item("隱藏小壓縮", #selector(NSApplication.hide(_:)), "h"),
            item("隱藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]), .separator(),
            item("結束小壓縮", #selector(NSApplication.terminate(_:)), "q"),
        ])
        recentMenu.delegate = self
        let recent = NSMenuItem(title: recentMenu.title, action: nil, keyEquivalent: "")
        recent.submenu = recentMenu
        _ = add("檔案", [
            item("建立壓縮檔…", #selector(newCompression), "n", mine: true),
            item("打開壓縮檔…", #selector(chooseFiles), "o", mine: true), recent, .separator(),
            item("全部解壓縮", #selector(extractAll), "e", mine: true),
            item("解壓縮到…", #selector(extractTo), "e", [.command, .shift], mine: true),
            item("檢驗壓縮檔", #selector(testArchive), "t", mine: true), .separator(),
            item("加入檔案到壓縮檔…", #selector(addFiles), "a", [.command, .shift], mine: true),
            item("改名…", #selector(renameItem), mine: true),
            item("從壓縮檔刪除…", #selector(deleteItems), mine: true), .separator(),
            item("關閉", #selector(NSWindow.performClose(_:)), "w"),
        ])
        _ = add("編輯", [
            item("還原", #selector(undoEdit), "z", mine: true), item("重做", #selector(redoEdit), "z", [.command, .shift], mine: true), .separator(),
            item("剪下", #selector(NSText.cut(_:)), "x"), item("拷貝", #selector(NSText.copy(_:)), "c"),
            item("貼上", #selector(NSText.paste(_:)), "v"), item("全選", #selector(NSText.selectAll(_:)), "a"), .separator(),
            item("搜尋", #selector(find), "f", mine: true),
        ])
        _ = add("顯示方式", [item("圖示", #selector(showIcons), "1", mine: true), item("列表", #selector(showList), "2", mine: true), .separator(), item("顯示預覽欄", #selector(togglePreview), "p", [.command, .option], mine: true)])
        NSApp.windowsMenu = add("視窗", [
            item("縮到最小", #selector(NSWindow.performMiniaturize(_:)), "m"), item("縮放", #selector(NSWindow.performZoom(_:))), .separator(),
            item("固定在最上層", #selector(togglePin), "t", [.command, .option], mine: true),
        ])
        NSApp.helpMenu = add("輔助說明", [item("回報問題…", #selector(reportIssue), mine: true)])
        return main
    }
}

#if TESTING
/// 測試用，發布版不包含：-snapshot <png> 幾秒後把最前面的視窗存成圖片再結束；-panel YES 改存進度小視窗；-dark YES 用深色模式。
@MainActor
enum Snapshot {
    private static var update: AnyCancellable?

    static func runIfRequested() {
        let defaults = UserDefaults.standard
        if let items = defaults.string(forKey: "compressFiles") { AppDelegate.shared.showCompress(items.split(separator: "|").map { URL(fileURLWithPath: String($0)) }) }
        if defaults.bool(forKey: "dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if let page = defaults.string(forKey: "settingsPage") { AppDelegate.shared.showSettings(SettingsPage(rawValue: page)) }
        if defaults.bool(forKey: "onboarding") { AppDelegate.shared.showOnboarding() }
        if let items = defaults.string(forKey: "shelfFiles") { Shelf.shared.add(items.split(separator: "|").map { URL(fileURLWithPath: String($0)) }); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Shelf.shared.show() } }
        if let file = defaults.string(forKey: "browse") { AppDelegate.shared.open([URL(fileURLWithPath: file)]) }
        // 更新測試：檢查到新版本就直接安裝。更新清單和下載檔仍然都要通過簽名核對。
        if defaults.bool(forKey: "testUpdate") {
            AppDelegate.shared.showSettings(.about)
            update = Updates.shared.$state.sink { state in
                print("update: \(state)")
                if case .available = state { DispatchQueue.main.asyncAfter(deadline: .now() + 4) { Updates.shared.update() } }
            }
            setlinebuf(stdout)
            Updates.shared.check()
        }
        guard let path = defaults.string(forKey: "snapshot") else { return }
        if let file = defaults.string(forKey: "openFile") { AppDelegate.shared.open([URL(fileURLWithPath: file)]) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            let window = NSApp.windows.first { $0.isVisible && ($0 is NSPanel) == defaults.bool(forKey: "panel") && $0.sheetParent == nil }
            if let view = (window?.attachedSheet ?? window)?.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: image)
                try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            exit(0)
        }
    }
}
#endif
