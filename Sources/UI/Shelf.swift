import SwiftUI

/// 檔案盒：選單列上的小圖示。把散在各處的檔案先拖過來集中，再一起壓縮或拖到別的地方。
/// 只記住檔案的位置，不搬動也不複製；結束 App 就清空。
@MainActor
final class Shelf: ObservableObject {
    static let shared = Shelf()

    @Published private(set) var files: [URL] = []
    private var item: NSStatusItem?
    private var panel: NSPanel?
    private var outsideClicks: Any?

    var isOn: Bool { item != nil }

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        if on {
            let new = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            new.button?.image = NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: loc("檔案盒"))
            new.button?.toolTip = loc("檔案盒：把檔案拖到這裡先集中")
            new.button?.target = self
            new.button?.action = #selector(toggle)
            if let button = new.button {
                let drop = ShelfDropView(frame: button.bounds)
                drop.autoresizingMask = [.width, .height]
                button.addSubview(drop)
            }
            item = new
        } else {
            hide()
            files = []
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
        }
    }

    func add(_ urls: [URL]) {
        for url in urls.map(\.standardizedFileURL) where !files.contains(url) { files.append(url) }
    }

    func remove(_ url: URL) { files.removeAll { $0 == url } }
    func clear() { files = [] }

    /// 已經被移走或刪掉的檔案先拿掉。
    private func refresh() { files.removeAll { Extractor.itemType($0) == nil } }

    func compress() { take { AppDelegate.shared.showCompress($0) } }
    func extract() { take { FinderServices.shared.perform(.extract, $0) } }

    private func take(_ action: ([URL]) -> Void) {
        refresh()
        guard !files.isEmpty else { return }
        let urls = files
        hide()
        files = []
        action(urls)
    }

    // MARK: 小視窗

    @objc private func toggle() { if panel?.isVisible == true { hide() } else { show(focusing: true) } }

    /// 不用拖的也能加入；選檔視窗要在前面，所以先收起來。
    func choose() {
        hide()
        NSApp.activate()
        if let urls = AppDelegate.chooseItems() { add(urls) }
        show(focusing: true)
    }

    /// 到 Finder 按 ⌘V 就能貼上，和拖出去一樣。
    func copy() {
        refresh()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(files as [NSURL])
    }

    /// focusing：由使用者打開的，鍵盤可以直接操作；拖檔案經過時不搶鍵盤。
    func show(focusing: Bool = false) {
        guard let button = item?.button, let anchor = button.window?.convertToScreen(button.convert(button.bounds, to: nil)) else { return }
        refresh()
        if panel == nil {
            let new = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 340), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            new.level = .popUpMenu
            new.isOpaque = false
            new.backgroundColor = .clear
            new.hidesOnDeactivate = false
            new.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            new.title = loc("檔案盒")
            new.contentView = NSHostingView(rootView: ShelfView(shelf: self))
            panel = new
        }
        guard let panel else { return }
        let screen = (button.window?.screen ?? NSScreen.main)?.visibleFrame ?? anchor
        panel.setFrameTopLeftPoint(NSPoint(x: min(max(anchor.midX - 150, screen.minX + 8), screen.maxX - 308), y: anchor.minY - 6))
        panel.orderFrontRegardless()
        if focusing { panel.makeKey() }
        // 點其他地方就收起來；檔案還留著。
        if outsideClicks == nil { outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in MainActor.assumeIsolated { self?.hide() } } }
    }

    func hide() {
        panel?.orderOut(nil)
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
    }
}

/// 沒有標題列的視窗預設收不到鍵盤。按 Esc 收起來。
private final class ShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { Shelf.shared.hide() }
}

/// 蓋在選單列圖示上，檔案拖過來就展開。點擊仍交給圖示。
private final class ShelfDropView: NSView {
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { Shelf.shared.show(); return .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        Shelf.shared.add(urls)
        return !urls.isEmpty
    }
}

struct ShelfView: View {
    @ObservedObject var shelf: Shelf
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("檔案盒").font(.headline)
                Spacer()
                Button { shelf.choose() } label: { Image(systemName: "plus") }.buttonStyle(.borderless).tint(.primary).help("加入檔案…").accessibilityLabel("加入檔案…")
                if !shelf.files.isEmpty { Button("清空") { shelf.clear() }.buttonStyle(.plain).font(.callout).foregroundStyle(.secondary).help("只清掉清單，檔案還在原處") }
            }
            if shelf.files.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 28, weight: .light)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    Text("把檔案拖到這裡先集中，再一起壓縮").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(shelf.files, id: \.self) { url in
                            HStack(spacing: 8) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
                                Text(verbatim: FileManager.default.displayName(atPath: url.path)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 6)
                                Button { shelf.remove(url) } label: { Image(systemName: "minus.circle.fill").symbolRenderingMode(.hierarchical) }
                                    .buttonStyle(.plain).foregroundStyle(.secondary).help("從檔案盒拿掉").accessibilityLabel("移除 \(url.lastPathComponent)")
                            }
                            .padding(.horizontal, 10).frame(height: 28).contentShape(Rectangle())
                            .onDrag { NSItemProvider(object: url as NSURL) }
                            .help(url.path)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .cardSurface(cornerRadius: 12)
                DragAllHandle(files: shelf.files).frame(height: 26)
                HStack {
                    if shelf.files.allSatisfy(FinderBridge.isArchive) { Button("解壓縮") { shelf.extract() }.tint(.primary) }
                    Button("拷貝") { shelf.copy() }.tint(.primary).help("拷貝全部檔案，到 Finder 按 ⌘V 貼上")
                    Spacer()
                    Button { shelf.compress() } label: { Label("壓縮…", systemImage: "archivebox.fill") }.buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(14)
        .frame(width: 300, height: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(isTargeted ? Theme.accent : Color.primary.opacity(0.1), lineWidth: isTargeted ? 2 : 0.5))
        .tint(Theme.accent)
        .dropDestination(for: URL.self) { urls, _ in shelf.add(urls.filter(\.isFileURL)); return true } isTargeted: { isTargeted = $0 }
    }
}

/// 一次把全部檔案拖出去。SwiftUI 的拖放一次只能帶一個，所以用 AppKit。
private struct DragAllHandle: NSViewRepresentable {
    let files: [URL]
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) { view.files = files; view.label.stringValue = loc("拖這裡，一次帶走 \(files.count) 個項目") }

    final class Handle: NSView, NSDraggingSource {
        var files: [URL] = []
        let label = NSTextField(labelWithString: "")

        init() {
            super.init(frame: .zero)
            label.alignment = .center
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: centerXAnchor), label.centerYAnchor.constraint(equalTo: centerYAnchor)])
        }
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDragged(with event: NSEvent) {
            let start = convert(event.locationInWindow, from: nil)
            let items = files.enumerated().map { index, url -> NSDraggingItem in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                item.setDraggingFrame(NSRect(x: start.x - 16 + CGFloat(min(index, 5)) * 4, y: start.y - 16, width: 32, height: 32), contents: NSWorkspace.shared.icon(forFile: url.path))
                return item
            }
            if !items.isEmpty { beginDraggingSession(with: items, event: event, source: self) }
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { context == .outsideApplication ? [.copy, .move, .link, .generic] : .copy }
    }
}
