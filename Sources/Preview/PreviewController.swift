import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// 在 Finder 選壓縮檔按空白鍵時顯示的內容。
@objc(PreviewController)
final class PreviewController: NSViewController, QLPreviewingController {
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 460))
        preferredContentSize = view.frame.size
    }

    func preparePreviewOfFile(at url: URL) async throws {
        let result = await ArchivePeek.read(url, seconds: 4)
        let tree = ArchiveTree(result.entries, encoding: .detect(ArchiveTree.undeclaredNames(result.entries)))
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let host = NSHostingView(rootView: PreviewView(archiveSize: Int64(size), result: result, root: tree.root))
        host.frame = view.bounds
        host.autoresizingMask = [.width, .height]
        view.addSubview(host)
    }
}

private struct PreviewView: View {
    let archiveSize: Int64
    let result: ArchivePeek.Result
    let root: ArchiveNode

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 檔名已經在預覽視窗的標題。
            Text(subtitle).font(.callout).foregroundStyle(.secondary).monospacedDigit().padding([.horizontal, .top], 18)
            if rows.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: result.needsPassword ? "lock.fill" : "archivebox").font(.system(size: 34, weight: .light)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    Text(result.needsPassword ? "檔名也有加密，用小壓縮打開並輸入密碼才看得到內容。" : "這裡列不出內容，請用小壓縮打開。").foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List { OutlineGroup(rows, children: \.children) { RowView(node: $0.node) } }
                    .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var subtitle: String {
        guard !rows.isEmpty else { return formatBytes(archiveSize) }
        if result.isPartial { return loc("\(formatBytes(archiveSize)) · 檔案很多，只列出前面一部分") }
        return [formatBytes(archiveSize), loc("\(root.fileCount) 個檔案"), loc("解開後 \(formatBytes(root.size))")].joined(separator: " · ")
    }

    /// 最外面只包一層資料夾時直接展開，和主程式一樣。
    private var rows: [Row] {
        var folder = root
        while folder.children.count == 1, let only = folder.children.first, only.isFolder, !only.children.isEmpty { folder = only }
        return Row(node: folder).children ?? []
    }
}

private struct Row: Identifiable {
    let node: ArchiveNode
    var id: ObjectIdentifier { ObjectIdentifier(node) }
    var children: [Row]? {
        guard node.isFolder else { return nil }
        return node.children.sorted { $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map(Row.init)
    }
}

private struct RowView: View {
    let node: ArchiveNode

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(for: node.isFolder ? .folder : UTType(filenameExtension: (node.name as NSString).pathExtension) ?? .data)).resizable().frame(width: 18, height: 18).accessibilityHidden(true)
            Text(node.name).lineLimit(1).truncationMode(.middle)
            if node.isEncrypted, !node.isFolder { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("有密碼保護") }
            Spacer(minLength: 12)
            Text(formatBytes(node.size)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}
