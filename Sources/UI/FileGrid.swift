import AppKit
import QuickLookThumbnailing
import QuickLookUI
import SwiftUI

/// 用大圖示顯示檔案。選取、右鍵選單、拖放和清單共用同一個 Coordinator。
struct FileGrid: NSViewRepresentable {
    @ObservedObject var model: ArchiveModel

    func makeCoordinator() -> FileTable.Coordinator { FileTable.Coordinator(model) }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 108, height: 124)
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 6
        layout.sectionInset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        let grid = KeyGrid()
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.allowsEmptySelection = true
        grid.backgroundColors = [.clear]
        grid.register(GridItem.self, forItemWithIdentifier: GridItem.id)
        grid.registerForDraggedTypes([.fileURL])
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.dataSource = context.coordinator
        grid.delegate = context.coordinator
        grid.keys = context.coordinator
        grid.setAccessibilityLabel(loc("壓縮檔內容"))
        let menu = NSMenu()
        menu.delegate = context.coordinator
        grid.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        context.coordinator.grid = grid
        context.coordinator.quickLook.list = grid
        model.list = grid
        model.focusList = { [weak coordinator = context.coordinator] in coordinator?.focus() }
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update() }

    final class KeyGrid: NSCollectionView {
        weak var keys: FileTable.Coordinator?
        /// 按右鍵或按兩下的項目。
        private(set) var clicked = -1

        override func keyDown(with event: NSEvent) { if keys?.handle(event) != true { super.keyDown(with: event) } }

        override func mouseDown(with event: NSEvent) {
            clicked = index(event)
            super.mouseDown(with: event)
            if event.clickCount == 2 { keys?.openClicked() }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            clicked = index(event)
            return clicked < 0 ? nil : super.menu(for: event)
        }

        private func index(_ event: NSEvent) -> Int { indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item ?? -1 }

        override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { keys != nil }
        override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { keys?.quickLook.begin(panel) }
        override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { keys?.quickLook.end(panel) }
    }

    final class GridItem: NSCollectionViewItem {
        static let id = NSUserInterfaceItemIdentifier("file")
        private let plate = NSView()

        override func loadView() {
            let image = NSImageView(), label = NSTextField(wrappingLabelWithString: "")
            image.imageScaling = .scaleProportionallyUpOrDown
            label.isSelectable = false
            label.alignment = .center
            label.font = .systemFont(ofSize: 12)
            label.maximumNumberOfLines = 2
            label.lineBreakMode = .byTruncatingMiddle
            label.cell?.truncatesLastVisibleLine = true
            plate.wantsLayer = true
            plate.layer?.cornerRadius = 8
            view = NSView()
            for part in [plate, image, label] { part.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(part) }
            NSLayoutConstraint.activate([
                plate.topAnchor.constraint(equalTo: view.topAnchor), plate.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                plate.leadingAnchor.constraint(equalTo: view.leadingAnchor), plate.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                image.topAnchor.constraint(equalTo: view.topAnchor, constant: 8), image.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                image.widthAnchor.constraint(equalToConstant: 96), image.heightAnchor.constraint(equalToConstant: 72),
                label.topAnchor.constraint(equalTo: image.bottomAnchor, constant: 5),
                label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4), label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            ])
            imageView = image
            textField = label
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.cell)
        }

        func show(_ node: ArchiveNode, _ image: NSImage) {
            textField?.stringValue = node.name
            imageView?.image = image
            view.toolTip = node.name
            view.setAccessibilityLabel(node.name)
            view.setAccessibilityValue(node.isFolder ? loc("檔案夾") : formatBytes(node.size))
        }

        override var isSelected: Bool { didSet { mark() } }
        override var highlightState: NSCollectionViewItem.HighlightState { didSet { mark() } }
        private func mark() {
            let isOn = isSelected && highlightState != .forDeselection || highlightState == .forSelection
            plate.layer?.backgroundColor = isOn || highlightState == .asDropTarget ? NSColor(Theme.accent).withAlphaComponent(0.22).cgColor : nil
            view.setAccessibilitySelected(isOn)
        }
    }
}

/// 圖片和 PDF 的縮圖。一次解一批，比一個一個解快很多；縮圖做好就刪掉解出來的檔案。
@MainActor
final class Thumbnails {
    private unowned let model: ArchiveModel
    private var root: ArchiveNode?
    private var images: [ObjectIdentifier: NSImage] = [:]
    private var asked = Set<ObjectIdentifier>()
    private var wanted: [ArchiveNode] = []
    private var work: CancelToken?
    var onReady: ((ArchiveNode, NSImage) -> Void)?

    init(_ model: ArchiveModel) { self.model = model }

    /// 有就給，沒有就排進去，做好再通知。
    func image(_ node: ArchiveNode) -> NSImage? {
        if root !== model.tree.root { stop(); images = [:]; asked = []; root = model.tree.root }
        let id = ObjectIdentifier(node), type = FileTable.type(node)
        if let known = images[id] { return known }
        guard !node.isFolder, type.conforms(to: .image) || type.conforms(to: .pdf), !model.needsPassword(for: [node]), model.isQuickToOpen(node), asked.insert(id).inserted else { return nil }
        wanted.append(node)
        if wanted.count == 1, work == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.next() } }
        return nil
    }

    func stop() { work?.cancel(); work = nil; wanted = [] }

    private func next() {
        guard work == nil, !wanted.isEmpty, let folder = try? TemporaryFiles.newFolder() else { return }
        let batch = Array(wanted.prefix(24)), names = ArchiveNode.outputNames(batch), token = CancelToken(), root = root
        wanted.removeFirst(batch.count)
        work = token
        let request = model.request(batch, to: folder)
        Task { [weak self] in
            let staged = await Task.detached(priority: .utility) { try? Extractor.extract(request, engine: .bundled(), token: token) { _ in } }.value
            for (node, name) in zip(batch, names) where staged != nil && !token.isCancelled {
                let file = folder.appendingPathComponent(name)
                guard (try? staged?.deliver(name, to: file)) != nil else { continue }
                let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: 96, height: 72), scale: 2, representationTypes: .thumbnail)
                guard let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage, let self, self.root === root else { continue }
                self.images[ObjectIdentifier(node)] = image
                self.onReady?(node, image)
            }
            Extractor.remove(folder)
            guard let self, self.work === token else { return }
            self.work = nil
            self.next()
        }
    }
}
