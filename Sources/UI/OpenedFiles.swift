import SwiftUI

/// 從壓縮檔打開、可以改的檔案。發現存過檔就問要不要存回壓縮檔；答應一次之後，同一個檔案會自動存回。
@MainActor
final class OpenedFiles: ObservableObject {
    struct Entry: Identifiable {
        let id = UUID()
        /// 在壓縮檔裡的資料夾和檔名。修改後清單會重讀，所以記路徑，不記項目本身。
        let folder: [String], name: String
        let file: URL
        /// 和壓縮檔內容相同時的樣子。
        fileprivate(set) var saved: FileStamp
        fileprivate var last: FileStamp?
        fileprivate(set) var isChanged = false
        fileprivate var savesAutomatically = false
        /// 壓縮檔已經用「還原」換回舊內容，下次打開要重新解開。
        fileprivate var isStale = false
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var saving: UUID?
    private unowned let model: ArchiveModel
    private var timer: Timer?
    private var whenSaved: (() -> Void)?

    init(_ model: ArchiveModel) { self.model = model }

    var canUndo: Bool { model.canUndoEdits }
    var changed: [Entry] { entries.filter(\.isChanged) }

    private static func path(_ node: ArchiveNode) -> ([String], String) { (node.ancestry.dropLast().map(\.name), node.name) }

    /// 還開著的副本；已經過時就先收掉，讓它重新解開。
    func file(for node: ArchiveNode) -> URL? {
        refresh()
        let (folder, name) = Self.path(node)
        guard let entry = entries.first(where: { $0.folder == folder && $0.name == name }), FileManager.default.fileExists(atPath: entry.file.path) else { return nil }
        if entry.isStale, !entry.isChanged { release(entry.id); return nil }
        return entry.file
    }

    /// 能存回去的才改成可以寫入，其他維持唯讀，使用者才不會改了卻存不回去。
    func track(_ node: ArchiveNode, _ file: URL) {
        let (folder, name) = Self.path(node)
        guard model.editBlocker == nil, !node.isFolder, !FinderBridge.isArchive(file), !entries.contains(where: { $0.file == file }),
              file.lastPathComponent.precomposedStringWithCanonicalMapping == name.precomposedStringWithCanonicalMapping else { return }
        Self.setWritable(file, true)
        guard let stamp = FileStamp(file) else { return }
        entries.append(Entry(folder: folder, name: name, file: file, saved: stamp))
        if timer == nil { timer = .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } } }
    }

    /// 馬上看一次有沒有改過，不等下一秒。要關視窗、結束、刪除或放掉副本之前都要先看。
    func refresh() {
        for entry in entries where !entry.isChanged {
            var now = FileStamp(entry.file)
            // 有些程式存檔時會先移走舊檔，等它換好。
            if now == nil { usleep(200_000); now = FileStamp(entry.file) }
            if let now, now != entry.saved { markChanged(entry.id) }
        }
    }

    private func markChanged(_ id: UUID) {
        guard let entry = entries.first(where: { $0.id == id }), !entry.isChanged else { return }
        update(id) { $0.isChanged = true }
        TemporaryFiles.mark(entry.file, changed: true)
        if !entry.savesAutomatically { NSApp.requestUserAttention(.informationalRequest) }
    }

    /// 每秒看一次大小和時間；連續兩次一樣才算存好，避免拿到寫到一半的檔案。
    func check() {
        var ready: UUID?
        for entry in entries {
            let now = FileStamp(entry.file), isStable = now != nil && now == entry.last
            if now != entry.last { update(entry.id) { $0.last = now } }
            guard isStable, now != entry.saved else { continue }
            markChanged(entry.id)
            if ready == nil, entry.savesAutomatically || whenSaved != nil { ready = entry.id }
        }
        guard saving == nil, model.editBlocker == nil else { return }
        if let ready { save(ready) } else { finishIfSaved() }
    }

    private func finishIfSaved() {
        guard let done = whenSaved else { return }
        refresh()   // 存回期間可能又改過
        if changed.isEmpty { whenSaved = nil; done() }
    }

    func save(_ id: UUID) {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        if let reason = model.editBlocker, !model.isEditing { whenSaved = nil; update(id) { $0.savesAutomatically = false }; ArchiveModel.warn(loc("沒有存回"), reason); return }
        update(id) { $0.savesAutomatically = true }
        guard saving == nil, !model.isEditing else { return }   // 正在存別的，等一下輪到它
        // 放進壓縮檔的是現在這一份；編輯的程式之後再存，也不會混到寫到一半的內容。
        let copy: URL, stamp: FileStamp
        do {
            guard let before = FileStamp(entry.file) else { return }
            copy = try TemporaryFiles.newFolder().appendingPathComponent(entry.file.lastPathComponent)
            try FileManager.default.copyItem(at: entry.file, to: copy)
            guard FileStamp(entry.file) == before else { Extractor.remove(copy.deletingLastPathComponent()); return }   // 正在寫入，下一秒再試
            stamp = before
        } catch { whenSaved = nil; update(id) { $0.savesAutomatically = false }; ArchiveModel.warn(loc("沒有存回"), error.localizedDescription); return }
        saving = id
        model.saveBack(entry, copy) { [weak self] isSaved in
            Extractor.remove(copy.deletingLastPathComponent())
            guard let self else { return }
            self.saving = nil
            guard isSaved else { self.whenSaved = nil; self.update(id) { $0.savesAutomatically = false }; return }
            // 存回期間又改過的話，壓縮檔裡還不是最新的，記號要留著。
            let isLatest = FileStamp(entry.file) == stamp
            self.update(id) { $0.saved = stamp; $0.isStale = false; $0.isChanged = !isLatest }
            if isLatest { TemporaryFiles.mark(entry.file, changed: false) }
        }
    }

    /// 全部存回之後再做 done；有一個沒存成功就不做。
    func saveAll(then done: @escaping () -> Void) {
        refresh()
        if let reason = model.editBlocker, !model.isEditing { ArchiveModel.warn(loc("沒有存回"), reason); return }
        whenSaved = done
        check()
    }

    func saveElsewhere(_ id: UUID) {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = entry.name
        panel.directoryURL = model.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let target = panel.url else { return }
        do {
            // 先寫到旁邊再換過去，失敗時不會弄丟原本同名的檔案。
            let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let copy = folder.appendingPathComponent(target.lastPathComponent)
            try FileManager.default.copyItem(at: entry.file, to: copy)
            if FileManager.default.fileExists(atPath: target.path) { _ = try FileManager.default.replaceItemAt(target, withItemAt: copy) } else { try FileManager.default.moveItem(at: copy, to: target) }
            release(id)
        } catch { ArchiveModel.warn(loc("沒有存好"), error.localizedDescription) }
    }

    /// 不再管這個副本。改成唯讀，使用者繼續存檔時，編輯的程式會提醒他另存。
    func release(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let entry = entries.remove(at: index)
        Self.setWritable(entry.file, false)
        TemporaryFiles.mark(entry.file, changed: false)
        model.forgetCopy(entry.file)   // 再打開時要從壓縮檔重新解開，不能拿到已經放棄的內容
        if entries.isEmpty { timer?.invalidate(); timer = nil }
    }

    func releaseAll() { entries.map(\.id).forEach(release) }

    private func inside(_ paths: [[String]]) -> [Entry] { entries.filter { entry in paths.contains { (entry.folder + [entry.name]).starts(with: $0) } } }

    /// 要刪除、改名或取代這些項目之前；裡面有還沒存回的檔案時不放行。
    func canChange(_ nodes: [ArchiveNode]) -> Bool {
        refresh()
        guard let waiting = inside(nodes.map { $0.ancestry.map(\.name) }).first(where: \.isChanged) else { return true }
        ArchiveModel.warn(loc("「\(waiting.name)」改過了，還沒存回壓縮檔"), loc("請先選擇要不要存回，再繼續。"))
        return false
    }

    /// 這些項目真的刪除、改名或取代之後，才放掉對應的副本。等待期間又改過的留著，讓使用者決定。
    func release(under paths: [[String]]) {
        refresh()
        inside(paths).filter { !$0.isChanged }.map(\.id).forEach(release)
    }

    /// 壓縮檔換回別的版本：下次打開要重新解開；開著的副本再改過也要重新問，不能自動蓋掉剛還原的內容。
    func markStale() { for index in entries.indices { entries[index].isStale = true; entries[index].savesAutomatically = false } }

    private func update(_ id: UUID, _ change: (inout Entry) -> Void) { if let index = entries.firstIndex(where: { $0.id == id }) { change(&entries[index]) } }

    /// 有些程式存檔時會換掉整個檔案，所以資料夾也要一起設。
    private static func setWritable(_ file: URL, _ isWritable: Bool) {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return }
        chmod(file.path, isWritable ? info.st_mode & 0o777 | 0o200 : info.st_mode & 0o777 & ~0o222)
        chmod(file.deletingLastPathComponent().path, isWritable ? 0o700 : 0o500)
    }
}

/// 壓縮檔視窗上方的詢問。
struct OpenedFilesBanner: View {
    @ObservedObject var opened: OpenedFiles

    var body: some View {
        if let entry = opened.changed.first(where: { !$0.savesAutomatically }) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("「\(entry.name)」改過了，要存回壓縮檔嗎？").lineLimit(1).truncationMode(.middle)
                    Text(opened.canUndo ? "存回之後，這個檔案再改會自動存回；按 ⌘Z 可以還原" : "存回之後，這個檔案再改會自動存回").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("不存") { opened.release(entry.id) }
                Button("另存…") { opened.saveElsewhere(entry.id) }
                Button("存回") { opened.save(entry.id) }.buttonStyle(.borderedProminent)
            }
            .tint(.primary)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}
