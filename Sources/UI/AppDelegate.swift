import AppKit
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

    // MARK: 啟動與結束

    func applicationDidFinishLaunching(_ notification: Notification) {
        TemporaryFiles.clean()
        NSApp.mainMenu = makeMenu()
        JobCenter.shared.onIdle = { [weak self] in self?.quitIfIdle() }
        FinderServices.shared.register()
        // 由 Finder 右鍵啟動時，要做的事馬上會送到，不顯示歡迎視窗。
        let launch = NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
        let isService = launch == keyAELaunchedAsServiceItem
        // 從 Finder 按兩下啟動時，檔案會在這之前送到；沒有才顯示歡迎視窗。
        if archives.isEmpty, compressions.isEmpty, !FinderServices.shared.isBusy, JobCenter.shared.jobs.isEmpty, !isService { showWelcome() }
        if !isService, !FinderServices.shared.isBusy { NSApp.activate() }
        if !FinderServices.shared.isBusy { Updates.shared.checkIfDue() }
        Snapshot.runIfRequested()
    }

    /// 在 Finder 按兩下，或拖到 Dock 圖示。按住 Option 時改用設定裡的另一種做法。
    func application(_ application: NSApplication, open urls: [URL]) {
        if let link = urls.first(where: { !$0.isFileURL }) {
            if let (action, files) = FinderBridge.receive(link) { FinderServices.shared.perform(action, files) } else { quitIfIdle() }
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { JobCenter.shared.jobs.isEmpty && !FinderServices.shared.isBusy }

    /// 沒有視窗也沒有工作時結束，不要留在 Dock。
    func quitIfIdle() {
        guard JobCenter.shared.jobs.isEmpty, !FinderServices.shared.isBusy, !NSApp.windows.contains(where: { $0.isVisible || $0.isMiniaturized }) else { return }
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) { Extractor.removeAllStaged() }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard JobCenter.shared.isWorking else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = loc("還有工作正在進行")
        alert.informativeText = loc("現在結束會取消還沒完成的工作，做到一半的檔案會清掉。")
        alert.addButton(withTitle: loc("繼續進行"))
        alert.addButton(withTitle: loc("取消並結束"))
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        JobCenter.shared.cancelAll { NSApp.reply(toApplicationShouldTerminate: true) }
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
            settingsWindow?.setContentSize(NSSize(width: 660, height: 460))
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
        window.setContentSize(window.contentView?.fittingSize ?? .zero)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return window
    }

    func showArchive(_ model: ArchiveModel) {
        let window = makeWindow(ArchiveView(model: model, settings: .shared), resizable: true)
        window.title = model.url.lastPathComponent
        window.setContentSize(NSSize(width: 720, height: 520))
        window.center()
        if let front = archives.keys.first(where: \.isKeyWindow) ?? archives.keys.first {
            window.setFrameTopLeftPoint(NSPoint(x: front.frame.minX + 26, y: front.frame.maxY - 26))
        }
        archives[window] = model
        present(window)
    }

    func showCompress(_ urls: [URL]) {
        let model = CompressModel(urls)
        var resize: (Bool) -> Void = { _ in }
        let window = makeWindow(CompressView(model: model, store: .shared, chooseItems: { [weak model] in
            if let urls = Self.chooseItems() { model?.add(urls) }
        }, onOptions: { resize($0) }), resizable: true)
        // 上緣固定；螢幕不夠高時內容可以捲動。
        resize = { [weak window] expanded in
            guard let window else { return }
            var frame = window.frame
            let height = min(expanded ? 860 : 500, window.screen?.visibleFrame.height ?? 860)
            frame.origin.y = max(frame.maxY - height, window.screen?.visibleFrame.minY ?? 0)
            frame.size.height = height
            window.setFrame(frame, display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
        window.title = loc("建立壓縮檔")
        window.setContentSize(NSSize(width: 640, height: 500))
        window.center()
        if UserDefaults.standard.bool(forKey: CompressView.optionsKey) { resize(true); window.center() }
        model.onStart = { [weak window] in window?.close() }
        compressions[window] = model
        present(window)
    }

    private func present(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        welcome?.orderOut(nil)
        NSApp.activate()
    }

    private static func chooseItems() -> [URL]? {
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
        window.delegate = self
        return window
    }

    /// 系統預設在有子視窗時擋下結束；密碼視窗沒有要保存的東西，⌘Q 應該能直接結束。
    func windowWillBeginSheet(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        DispatchQueue.main.async { window.attachedSheet?.preventsApplicationTerminationWhenModal = false }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === onboarding { AppSettings.shared.didOnboard = true }
        archives.removeValue(forKey: window)?.close()
        compressions.removeValue(forKey: window)?.close()
    }

    // MARK: 選單

    private var current: ArchiveModel? { NSApp.keyWindow.flatMap { archives[$0] } }

    @objc private func extractAll() { current?.extract(nil) }
    @objc private func testArchive() { current?.test() }
    @objc private func extractTo() { current?.extractToChosenFolder() }

    @objc private func find() { if let field = current?.searchField { field.window?.makeFirstResponder(field) } }
    @objc private func togglePreview() { AppSettings.shared.showsPreview.toggle() }
    @objc private func openRecent(_ item: NSMenuItem) { if let url = item.representedObject as? URL { open([url]) } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(togglePreview) { item.title = AppSettings.shared.showsPreview ? loc("隱藏預覽欄") : loc("顯示預覽欄") }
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
            item("關閉", #selector(NSWindow.performClose(_:)), "w"),
        ])
        _ = add("編輯", [
            item("剪下", #selector(NSText.cut(_:)), "x"), item("拷貝", #selector(NSText.copy(_:)), "c"),
            item("貼上", #selector(NSText.paste(_:)), "v"), item("全選", #selector(NSText.selectAll(_:)), "a"), .separator(),
            item("搜尋", #selector(find), "f", mine: true),
        ])
        _ = add("顯示方式", [item("顯示預覽欄", #selector(togglePreview), "p", [.command, .option], mine: true)])
        NSApp.windowsMenu = add("視窗", [
            item("縮到最小", #selector(NSWindow.performMiniaturize(_:)), "m"), item("縮放", #selector(NSWindow.performZoom(_:))),
        ])
        NSApp.helpMenu = add("輔助說明", [item("回報問題…", #selector(reportIssue), mine: true)])
        return main
    }
}

/// 測試用：-snapshot <png> 幾秒後把最前面的視窗存成圖片再結束；-panel YES 改存進度小視窗；-dark YES 用深色模式。
@MainActor
enum Snapshot {
    static func runIfRequested() {
        let defaults = UserDefaults.standard
        if let items = defaults.string(forKey: "compressFiles") { AppDelegate.shared.showCompress(items.split(separator: "|").map { URL(fileURLWithPath: String($0)) }) }
        if defaults.bool(forKey: "dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if let page = defaults.string(forKey: "settingsPage") { AppDelegate.shared.showSettings(SettingsPage(rawValue: page)) }
        if defaults.bool(forKey: "onboarding") { AppDelegate.shared.showOnboarding() }
        if let file = defaults.string(forKey: "browse") { AppDelegate.shared.open([URL(fileURLWithPath: file)]) }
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
