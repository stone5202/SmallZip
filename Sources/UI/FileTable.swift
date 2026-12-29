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
        table.sortDescriptors = [model.order]
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.openClicked)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.registerForDraggedTypes([.fileURL])
        table.keys = context.coordinator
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
        context.coordinator.quickLook.list = table
        model.list = table
        model.focusList = { [weak coordinator = context.coordinator] in coordinator?.focus() }
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update() }

    final class KeyTable: NSTableView {
        weak var keys: Coordinator?
        override func keyDown(with event: NSEvent) { if keys?.handle(event) != true { super.keyDown(with: event) } }
        override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { keys != nil }
        override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { keys?.quickLook.begin(panel) }
        override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { keys?.quickLook.end(panel) }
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
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSFilePromiseProviderDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate {
        private let model: ArchiveModel
        /// 清單和圖示只會有一個。
        weak var table: NSTableView?
        weak var grid: FileGrid.KeyGrid?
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

        init(_ model: ArchiveModel) {
            self.model = model
            quickLook = QuickLook(model)
            super.init()
            model.thumbnails.onReady = { [weak self] node, image in
                guard let self, let index = self.rows.firstIndex(where: { $0 === node }) else { return }
                self.grid?.item(at: index)?.imageView?.image = image
            }
        }

        /// 鍵盤操作：⌘↑ 回上層、⌘↓ 打開、空白鍵預覽、⌫ 刪除、直接打字搜尋。
        func handle(_ event: NSEvent) -> Bool {
            if event.specialKey == .delete || event.specialKey == .deleteForward { model.deleteSelection(); return true }
            if event.modifierFlags.contains(.command) {
                switch event.specialKey {
                case .upArrow: model.goUp()
                case .downArrow: openSelected()
                default: return false
                }
                return true
            }
            guard let text = event.charactersIgnoringModifiers?.unicodeScalars.first else { return false }
            if text == " " { quickLook.toggle(); return true }
            guard event.modifierFlags.isDisjoint(with: [.control, .option]), text.value > 0x20, text.value != 0x7F, !(0xF700...0xF8FF).contains(text.value) else { return false }
            // 直接打字就開始搜尋。
            guard let field = model.searchField, field.window?.makeFirstResponder(field) == true, let editor = field.currentEditor() else { return true }
            editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
            editor.keyDown(with: event)
            return true
        }

        func update() {
            guard shown != model.listID else { return }
            shown = model.listID
            let kept = model.selection   // 切換清單和圖示時，畫面上要看得出還選著什麼
            table?.tableColumn(withIdentifier: .init("place"))?.isHidden = model.results == nil
            table?.sizeToFit()
            sort()
            table?.deselectAll(nil)
            grid?.deselectAll(nil)
            guard !rows.isEmpty else { return }
            let focus = model.focus.flatMap { node in rows.firstIndex { $0 === node } }
            let chosen = kept.isEmpty ? IndexSet(focus.map { [$0] } ?? []) : IndexSet(kept.compactMap { node in rows.firstIndex { $0 === node } })
            let row = chosen.first ?? 0
            select(chosen)
            table?.scrollRowToVisible(row)
            grid?.scrollToItems(at: [IndexPath(item: row, section: 0)], scrollPosition: .nearestHorizontalEdge)
        }

        private func select(_ rows: IndexSet) {
            table?.selectRowIndexes(rows, byExtendingSelection: false)
            grid?.selectionIndexPaths = Set(rows.map { IndexPath(item: $0, section: 0) })
            selectionChanged()   // 程式設定的選取不一定會通知
        }

        /// 鍵盤移到清單；還沒選就選第一個。
        func focus() {
            guard !rows.isEmpty, let view = table ?? grid else { return }
            view.window?.makeFirstResponder(view)
            if selected.isEmpty { select([0]) }
        }

        private func sort() {
            guard table != nil || grid != nil else { return }
            let order = model.order, up = order.ascending
            rows = (model.results ?? model.folder.children).sorted { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                let byName = a.name.localizedStandardCompare(b.name)
                let result: ComparisonResult
                switch order.key {
                case "size" where a.size != b.size: result = a.size < b.size ? .orderedAscending : .orderedDescending
                case "modified" where a.modified != b.modified: result = a.modified < b.modified ? .orderedAscending : .orderedDescending
                default: result = byName
                }
                return result == (up ? .orderedAscending : .orderedDescending)
            }
            table?.reloadData()
            grid?.reloadData()
        }

        // MARK: 內容

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            if let order = tableView.sortDescriptors.first { model.order = order }
            sort()
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { rows.count }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: FileGrid.GridItem.id, for: indexPath), node = rows[indexPath.item]
            (item as? FileGrid.GridItem)?.show(node, model.thumbnails.image(node) ?? FileTable.icon(node))
            return item
        }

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

        private var selected: [ArchiveNode] {
            let indexes = table?.selectedRowIndexes ?? IndexSet(grid?.selectionIndexPaths.map(\.item) ?? [])
            return indexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
        }
        private var clicked: Int { table?.clickedRow ?? grid?.clicked ?? -1 }

        func tableViewSelectionDidChange(_ notification: Notification) { selectionChanged() }
        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }
        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }

        private func selectionChanged() {
            let new = selected
            selectedIDs = Set(new.map(ObjectIdentifier.init))
            if !new.elementsEqual(model.selection, by: ===) { model.selection = new; quickLook.selectionChanged() }
        }

        @objc func openClicked() { if rows.indices.contains(clicked) { model.open(rows[clicked]) } }
        func openSelected() { if let node = selected.first, selected.count == 1 { model.open(node) } }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard rows.indices.contains(clicked) else { return }
            if !selected.contains(where: { $0 === rows[clicked] }) { select([clicked]) }
            if selected.count == 1, let node = selected.first {
                menu.addItem(withTitle: loc("打開"), action: #selector(menuOpen), keyEquivalent: "").target = self
                if !node.isFolder { menu.addItem(withTitle: loc("預覽"), action: #selector(menuPreview), keyEquivalent: "").target = self }
                if model.results != nil { menu.addItem(withTitle: loc("顯示所在資料夾"), action: #selector(menuReveal), keyEquivalent: "").target = self }
                menu.addItem(.separator())
            }
            menu.addItem(withTitle: loc("解壓縮"), action: #selector(menuExtract), keyEquivalent: "").target = self
            menu.addItem(withTitle: loc("解壓縮到…"), action: #selector(menuExtractTo), keyEquivalent: "").target = self
            guard model.editBlocker == nil else { return }
            menu.addItem(.separator())
            if selected.count == 1 { menu.addItem(withTitle: loc("改名…"), action: #selector(menuRename), keyEquivalent: "").target = self }
            menu.addItem(withTitle: loc("從壓縮檔刪除…"), action: #selector(menuDelete), keyEquivalent: "").target = self
        }

        @objc private func menuOpen() { openSelected() }
        @objc private func menuPreview() { quickLook.toggle() }
        @objc private func menuReveal() { if let node = selected.first, let parent = node.parent { model.enter(parent, selecting: node) } }
        @objc private func menuExtract() { model.extract(selected) }
        @objc private func menuRename() { model.renameSelection() }
        @objc private func menuDelete() { model.deleteSelection() }
        @objc private func menuExtractTo() { model.extractToChosenFolder() }

        // MARK: 從 Finder 拖進來

        /// 拖到資料夾上就放進那個資料夾，其他位置放進目前的資料夾；搜尋結果裡只能拖到資料夾上。
        private func dropFolder(_ row: Int, isOn: Bool) -> ArchiveNode? {
            if isOn, rows.indices.contains(row), rows[row].isFolder { return rows[row] }
            return model.results == nil ? model.folder : nil
        }

        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
            guard info.draggingSource as? NSTableView !== tableView, model.editBlocker == nil, let folder = dropFolder(row, isOn: operation == .on) else { return [] }
            if folder === model.folder { tableView.setDropRow(-1, dropOperation: .on) }
            return .copy
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation operation: NSTableView.DropOperation) -> Bool {
            accept(info, dropFolder(row, isOn: operation == .on))
        }

        func collectionView(_ collectionView: NSCollectionView, validateDrop info: NSDraggingInfo, proposedIndexPath path: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                            dropOperation operation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
            guard info.draggingSource as? NSCollectionView !== collectionView, model.editBlocker == nil, let folder = dropFolder(path.pointee.item, isOn: operation.pointee == .on) else { return [] }
            // 不是放在資料夾圖示上，就是放進目前的資料夾，不標示任何項目。
            if folder === model.folder { path.pointee = NSIndexPath(forItem: rows.count, inSection: 0); operation.pointee = .before }
            return .copy
        }

        func collectionView(_ collectionView: NSCollectionView, acceptDrop info: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
            accept(info, dropFolder(indexPath.item, isOn: dropOperation == .on))
        }

        private func accept(_ info: NSDraggingInfo, _ folder: ArchiveNode?) -> Bool {
            guard let folder, let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
            // 先讓拖放結束，才不會在詢問要不要取代時卡住 Finder。
            DispatchQueue.main.async { self.model.add(urls, to: folder) }
            return true
        }

        // MARK: 拖到 Finder

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? { writer(row) }
        func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? { writer(indexPath.item) }
        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) { beginDrag(IndexSet(indexPaths.map(\.item))) }

        private func writer(_ row: Int) -> NSPasteboardWriting? {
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

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) { beginDrag(rowIndexes) }

        private func beginDrag(_ rowIndexes: IndexSet) {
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
