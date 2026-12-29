import AppKit
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// 檔案清單。用 AppKit 的表格：多選、鍵盤、排序、拖到 Finder 都是系統原生行為。
struct FileTable: NSViewRepresentable {
    @ObservedObject var model: ArchiveModel

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = KeyTable()
        table.style = .inset
        table.rowHeight = 28
        table.backgroundColor = .clear
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.intercellSpacing = NSSize(width: 10, height: 2)
        for (id, title, width) in [("name", loc("名稱"), 280.0), ("place", loc("位置"), 150.0), ("size", loc("大小"), 84.0), ("modified", loc("修改日期"), 130.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.minWidth = id == "name" ? 150 : id == "place" ? 90 : width
            // 名稱欄從最窄開始，視窗有多的寬度再放大，後面的欄位才不會被擠出去。
            column.width = id == "name" ? 150 : width
            column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: id != "size")
            if id == "size" { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }
        table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.openClicked)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.onGoUp = { [weak model] in model?.goUp() }
        table.onOpen = { [weak coordinator = context.coordinator] in coordinator?.openSelected() }
        table.onPreview = { [weak coordinator = context.coordinator] in coordinator?.quickLook.toggle() }
        table.onType = { [weak model] event in
            // 在清單上直接打字就開始搜尋。
            guard let field = model?.searchField, field.window?.makeFirstResponder(field) == true, let editor = field.currentEditor() else { return }
            editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
            editor.keyDown(with: event)
        }
        table.quickLook = context.coordinator.quickLook
        table.setAccessibilityLabel(loc("壓縮檔內容"))

        let menu = NSMenu()
        menu.delegate = context.coordinator
        table.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        context.coordinator.table = table
        context.coordinator.quickLook.table = table
        model.table = table
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update() }

    /// 鍵盤操作：⌘↑ 回上層、⌘↓ 打開、空白鍵預覽、直接打字搜尋。
    final class KeyTable: NSTableView {
        var onGoUp: (() -> Void)?
        var onOpen: (() -> Void)?
        var onPreview: (() -> Void)?
        var onType: ((NSEvent) -> Void)?
        var quickLook: QuickLook?

        override func keyDown(with event: NSEvent) {
            guard event.modifierFlags.contains(.command) else {
                let text = event.charactersIgnoringModifiers?.unicodeScalars.first
                if text == " " { onPreview?() }
                else if event.modifierFlags.isDisjoint(with: [.control, .option]), let text, text.value > 0x20, text.value != 0x7F, !(0xF700...0xF8FF).contains(text.value) { onType?(event) }
                else { super.keyDown(with: event) }
                return
            }
            switch event.specialKey {
            case .upArrow: onGoUp?()
            case .downArrow: onOpen?()
            default: super.keyDown(with: event)
            }
        }

        override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { quickLook != nil }
        override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { quickLook?.begin(panel) }
        override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { quickLook?.end(panel) }
    }

    // MARK: 圖示與類型

    static func type(_ node: ArchiveNode) -> UTType {
        let ext = (node.name as NSString).pathExtension.lowercased()
        return node.isFolder && ext != "app" ? .folder : (UTType(filenameExtension: ext) ?? .data)
    }

    private static var icons: [UTType: NSImage] = [:]

    static func icon(_ node: ArchiveNode) -> NSImage {
        let type = type(node)
        if let known = icons[type] { return known }
        let image = NSWorkspace.shared.icon(for: type)
        icons[type] = image
        return image
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSFilePromiseProviderDelegate {
        private let model: ArchiveModel
        weak var table: NSTableView?
        let quickLook: QuickLook
        private var shown = -1
        private var selectedIDs = Set<ObjectIdentifier>()
        private var rows: [ArchiveNode] = []
        private var pendingItems: [DragItem] = []
        private nonisolated let promiseQueue: OperationQueue = {
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            queue.qualityOfService = .userInitiated
            return queue
        }()

        init(_ model: ArchiveModel) { self.model = model; quickLook = QuickLook(model) }

        func update() {
            guard shown != model.listID else { return }
            shown = model.listID
            table?.tableColumn(withIdentifier: .init("place"))?.isHidden = model.results == nil
            table?.sizeToFit()
            sort()
            table?.deselectAll(nil)
            let row = model.focus.flatMap { node in rows.firstIndex { $0 === node } } ?? 0
            if model.focus != nil, !rows.isEmpty { table?.selectRowIndexes([row], byExtendingSelection: false) }
            if !rows.isEmpty { table?.scrollRowToVisible(row) }
        }

        private func sort() {
            guard let table else { return }
            let order = table.sortDescriptors.first, up = order?.ascending ?? true
            rows = (model.results ?? model.folder.children).sorted { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                let byName = a.name.localizedStandardCompare(b.name)
                let result: ComparisonResult
                switch order?.key {
                case "size" where a.size != b.size: result = a.size < b.size ? .orderedAscending : .orderedDescending
                case "modified" where a.modified != b.modified: result = a.modified < b.modified ? .orderedAscending : .orderedDescending
                default: result = byName
                }
                return result == (up ? .orderedAscending : .orderedDescending)
            }
            table.reloadData()
        }

        // MARK: 內容

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) { sort() }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column else { return nil }
            let node = rows[row]
            let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? NSTableCellView ?? makeCell(column.identifier)
            switch column.identifier.rawValue {
            case "name":
                cell.textField?.stringValue = node.name
                cell.imageView?.image = FileTable.icon(node)
                cell.toolTip = node.name
            case "place":
                cell.textField?.stringValue = Self.place(node)
                cell.toolTip = Self.place(node)
            case "size": cell.textField?.stringValue = formatBytes(node.size)
            default: cell.textField?.stringValue = node.modified.replacingOccurrences(of: "-", with: "/")
            }
            return cell
        }

        private static func place(_ node: ArchiveNode) -> String { node.ancestry.dropLast().map(\.name).joined(separator: "/") }

        private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let cell = NSTableCellView(), text = NSTextField(labelWithString: "")
            cell.identifier = id
            text.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(text)
            cell.textField = text
            var leading = text.leadingAnchor.constraint(equalTo: cell.leadingAnchor)
            if id.rawValue == "name" {
                // 檔名太長時保留開頭和副檔名。
                text.lineBreakMode = .byTruncatingMiddle
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(image)
                cell.imageView = image
                NSLayoutConstraint.activate([
                    image.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                    image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    image.widthAnchor.constraint(equalToConstant: 20), image.heightAnchor.constraint(equalToConstant: 20),
                ])
                leading = text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 7)
            } else {
                text.textColor = .secondaryLabelColor
                text.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                if id.rawValue == "size" { text.alignment = .right }
                if id.rawValue == "place" { text.lineBreakMode = .byTruncatingHead }
            }
            NSLayoutConstraint.activate([
                leading, text.trailingAnchor.constraint(equalTo: cell.trailingAnchor), text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        // MARK: 選取與打開

        private var selected: [ArchiveNode] { table?.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil } ?? [] }

        func tableViewSelectionDidChange(_ notification: Notification) {
            let new = selected
            selectedIDs = Set(new.map(ObjectIdentifier.init))
            if !new.elementsEqual(model.selection, by: ===) { model.selection = new; quickLook.selectionChanged() }
        }

        @objc func openClicked() { if let row = table?.clickedRow, rows.indices.contains(row) { model.open(rows[row]) } }
        func openSelected() { if let node = selected.first, selected.count == 1 { model.open(node) } }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let row = table?.clickedRow, rows.indices.contains(row) else { return }
            if table?.isRowSelected(row) == false { table?.selectRowIndexes([row], byExtendingSelection: false) }
            if selected.count == 1, let node = selected.first {
                menu.addItem(withTitle: loc("打開"), action: #selector(menuOpen), keyEquivalent: "").target = self
                if !node.isFolder { menu.addItem(withTitle: loc("預覽"), action: #selector(menuPreview), keyEquivalent: "").target = self }
                if model.results != nil { menu.addItem(withTitle: loc("顯示所在資料夾"), action: #selector(menuReveal), keyEquivalent: "").target = self }
                menu.addItem(.separator())
            }
            menu.addItem(withTitle: loc("解壓縮"), action: #selector(menuExtract), keyEquivalent: "").target = self
            menu.addItem(withTitle: loc("解壓縮到…"), action: #selector(menuExtractTo), keyEquivalent: "").target = self
        }

        @objc private func menuOpen() { openSelected() }
        @objc private func menuPreview() { quickLook.toggle() }
        @objc private func menuReveal() { if let node = selected.first, let parent = node.parent { model.enter(parent, selecting: node) } }
        @objc private func menuExtract() { model.extract(selected) }
        @objc private func menuExtractTo() { model.extractToChosenFolder() }

        // MARK: 拖到 Finder

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            let node = rows[row]
            // 搜尋結果裡，已經跟著上層資料夾一起拖的就不用再拖一次。
            if model.results != nil, selectedIDs.contains(ObjectIdentifier(node)), node.ancestry.dropLast().contains(where: { selectedIDs.contains(ObjectIdentifier($0)) }) { return nil }
            // 還不知道密碼就先問，拖放中途沒辦法跳出詢問。
            if model.needsPassword(for: [node]) {
                DispatchQueue.main.async { self.model.withPassword(for: [node]) {} }
                return nil
            }
            let provider = NSFilePromiseProvider(fileType: (node.isFolder ? UTType.folder : FileTable.type(node)).identifier, delegate: self)
            let item = DragItem(node.name, node)
            provider.userInfo = item
            pendingItems.append(item)
            return provider
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            let items = pendingItems.filter { item in rowIndexes.contains { rows[$0] === item.node } }, nodes = items.map(\.node)
            guard !nodes.isEmpty else { return }
            let request = model.request(nodes, to: FileManager.default.temporaryDirectory)
            let batch = DragBatch(request) { [weak model] error in DispatchQueue.main.async { model?.forgetPassword(after: error) } }
            for (item, name) in zip(items, ArchiveNode.outputNames(nodes)) { item.batch = batch; item.name = name }
            pendingItems = []
        }

        nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            (provider.userInfo as? DragItem)?.name ?? loc("檔案")
        }

        nonisolated func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { promiseQueue }

        nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
            guard let item = provider.userInfo as? DragItem, let batch = item.batch else { return completionHandler(ArchiveError.cancelled) }
            do {
                try batch.deliver(item.name, to: url)
                completionHandler(nil)
            } catch { completionHandler(error) }
        }
    }
}

private final class DragItem: @unchecked Sendable {
    var name: String
    let node: ArchiveNode
    var batch: DragBatch?
    init(_ name: String, _ node: ArchiveNode) { self.name = name; self.node = node }
}

/// 一次拖好幾個檔案時只解壓縮一次（7z 重複解同一段很慢），再分別交給 Finder。
private final class DragBatch: @unchecked Sendable {
    private let request: ExtractRequest
    private var result: Result<StagedFiles, Error>?

    private let onFailure: @Sendable (Error) -> Void

    init(_ request: ExtractRequest, onFailure: @escaping @Sendable (Error) -> Void) { self.request = request; self.onFailure = onFailure; remaining = request.selection?.count ?? 1 }

    private var remaining: Int

    /// 只在拖放的單一佇列裡呼叫。全部交完就放掉暫存檔，不等下一次拖放。
    func deliver(_ name: String, to url: URL) throws {
        defer { remaining -= 1; if remaining <= 0 { result = .failure(ArchiveError.cancelled) } }
        try files(at: url.deletingLastPathComponent()).deliver(name, to: url)
    }

    private func files(at folder: URL) throws -> StagedFiles {
        if let result { return try result.get() }
        let request = ExtractRequest(archive: request.archive, listing: request.listing, tree: request.tree,
                                     selection: request.selection, password: request.password, destination: folder)
        let new = Result { try JobCenter.stage(request) }
        result = new
        if case .failure(let error) = new { onFailure(error) }
        return try new.get()
    }
}
