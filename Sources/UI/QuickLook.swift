import QuickLookThumbnailing
import QuickLookUI
import SwiftUI

/// 空白鍵預覽：先把選取的檔案解到暫存區，再交給系統的「快速查看」。
@MainActor
final class QuickLook: NSObject, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    private let model: ArchiveModel
    weak var table: NSTableView?
    private var file: URL?

    init(_ model: ArchiveModel) { self.model = model }

    private var isOpen: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    func toggle() {
        if isOpen { QLPreviewPanel.shared().orderOut(nil); return }
        load { QLPreviewPanel.shared().makeKeyAndOrderFront(nil) }
    }

    /// 預覽開著時換選別的檔案，內容跟著換。
    func selectionChanged() { if isOpen, QLPreviewPanel.shared().dataSource === self { load { QLPreviewPanel.shared().reloadData() } } }

    private func load(then show: @escaping () -> Void) {
        guard model.selection.count == 1, let node = model.selection.first, !node.isFolder else { return }
        model.withPassword(for: [node]) { [weak self] in
            guard let self else { return }
            self.model.temporaryCopy(of: node, quietly: self.model.isQuickToOpen(node)) { [weak self] result in
                guard let self, case .success(let url) = result, self.model.selection.first === node else { return }
                self.file = url
                show()
            }
        }
    }

    func begin(_ panel: QLPreviewPanel) { panel.dataSource = self; panel.delegate = self; panel.reloadData() }
    func end(_ panel: QLPreviewPanel) { panel.dataSource = nil; panel.delegate = nil }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { file == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { file as NSURL? }

    /// 預覽視窗在前面時，上下鍵仍然在清單裡換檔案。
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, [.upArrow, .downArrow].contains(event.specialKey) else { return false }
        table?.keyDown(with: event)
        return true
    }
}

/// 視窗右側的預覽欄。
struct PreviewPane: View {
    @ObservedObject var model: ArchiveModel
    @State private var image: NSImage?

    private var node: ArchiveNode? { model.selection.count == 1 ? model.selection[0] : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let node {
                Group {
                    if let image { Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous)) }
                    else { Image(nsImage: FileTable.icon(node)).resizable().scaledToFit().frame(width: 64, height: 64) }
                }
                .frame(maxWidth: .infinity, minHeight: 130, maxHeight: 220)
                .accessibilityHidden(true)
                Text(node.name).font(.headline).lineLimit(3).textSelection(.enabled)
                VStack(alignment: .leading, spacing: 4) {
                    Text(FileTable.type(node).localizedDescription ?? "")
                    Text(node.isFolder ? loc("\(node.fileCount) 個檔案，\(formatBytes(node.size))") : formatBytes(node.size)).monospacedDigit()
                    if !node.modified.isEmpty { Text(node.modified.replacingOccurrences(of: "-", with: "/")).monospacedDigit() }
                    if node.isEncrypted { Label("有密碼保護", systemImage: "lock.fill") }
                }
                .font(.callout).foregroundStyle(.secondary)
                if !node.isFolder { Text("按空白鍵放大預覽").font(.caption).foregroundStyle(.secondary) }
            } else {
                Text(model.selection.isEmpty ? "選一個檔案，這裡會顯示內容" : "已選 \(model.selection.count) 項")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: 210)
        .frame(maxHeight: .infinity)
        .cardSurface()
        .task(id: node.map(ObjectIdentifier.init)) { await load() }
    }

    /// 只有很快就能解開的檔案才自動顯示；大檔案等使用者按空白鍵。
    private func load() async {
        image = nil
        guard let node, !node.isFolder, !model.needsPassword(for: [node]), model.isQuickToOpen(node) else { return }
        // 按住方向鍵快速經過的檔案不必解開。
        try? await Task.sleep(for: .milliseconds(150))
        if Task.isCancelled { return }
        let file = await withCheckedContinuation { done in model.temporaryCopy(of: node, quietly: true) { done.resume(returning: try? $0.get()) } }
        guard let file, !Task.isCancelled else { return }
        let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: 182, height: 220), scale: 2, representationTypes: .thumbnail)
        let result = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        if !Task.isCancelled { image = result?.nsImage }
    }
}

/// 搜尋欄。用 AppKit 的元件，才能把清單上打的第一個字連同輸入法一起接過來。
struct SearchField: NSViewRepresentable {
    @ObservedObject var model: ArchiveModel

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = loc("搜尋")
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.setAccessibilityLabel(loc("搜尋壓縮檔內容"))
        model.searchField = field
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) { if field.currentEditor() == nil || model.query.isEmpty, field.stringValue != model.query { field.stringValue = model.query } }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        private let model: ArchiveModel
        init(_ model: ArchiveModel) { self.model = model }

        func controlTextDidChange(_ notification: Notification) { if let field = notification.object as? NSSearchField { model.query = field.stringValue } }

        /// 打完字按 ↓ 就到清單裡選。
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.moveDown(_:)), let table = model.table, table.numberOfRows > 0 else { return false }
            table.window?.makeFirstResponder(table)
            if table.selectedRow < 0 { table.selectRowIndexes([0], byExtendingSelection: false) }
            return true
        }
    }
}
