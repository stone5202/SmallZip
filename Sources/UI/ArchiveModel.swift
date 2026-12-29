import AppKit
import SwiftUI

/// 一個壓縮檔視窗的狀態。
@MainActor
final class ArchiveModel: ObservableObject {
    enum State: Equatable { case loading, ready, failed(String) }
    enum PasswordReason { case first, wrong }

    let url: URL
    @Published private(set) var state = State.loading
    @Published private(set) var tree = ArchiveTree([], encoding: .utf8)
    @Published private(set) var folder: ArchiveNode
    @Published var selection: [ArchiveNode] = [] { didSet { if previewing.map({ id in !selection.contains { ObjectIdentifier($0) == id } }) == true { stopPreview() } } }
    /// 搜尋文字；results 不是 nil 時清單顯示搜尋結果。
    @Published var query = "" { didSet { if query != oldValue { search() } } }
    @Published private(set) var results: [ArchiveNode]?
    /// 清單內容每換一次就加一，表格才知道要重新整理。
    private(set) var listID = 0
    /// 換了資料夾之後要選取的項目。
    private(set) var focus: ArchiveNode?
    weak var searchField: NSSearchField?
    /// 顯示檔案的清單或圖示。
    weak var list: NSView?
    var focusList: (() -> Void)?
    /// 換成圖示或換資料夾時沿用的排序。
    var order = NSSortDescriptor(key: "name", ascending: true)
    private(set) lazy var thumbnails = Thumbnails(self)
    @Published var passwordPrompt: PasswordReason?
    @Published var isPinned = false

    private(set) var listing = ArchiveListing()
    private(set) var archiveSize: Int64 = 0
    private(set) var detected = NameEncoding.utf8
    /// 檔名沒有標示編碼，讓使用者可以自己換。
    private(set) var canChooseEncoding = false
    private(set) var password: String?
    /// 檔名編碼沒有把握時的選項；選了之後清空。
    @Published private(set) var encodingChoices: [NameEncoding] = []
    /// 從 Finder 右鍵來的，解壓縮要放的位置。
    var preferredFolder: URL?
    /// 不開視窗時，密碼由這裡統一詢問。
    var onNeedPassword: ((PasswordReason) -> Void)?
    /// 讀取有結果時（讀完、要密碼、打不開）通知；從 Finder 右鍵解壓縮時用。
    var onSettled: (() -> Void)?
    private var afterPassword: (() -> Void)?
    private var afterCancel: (() -> Void)?
    private var remembers = false
    private let token = CancelToken()
    /// 正在修改壓縮檔；完成並重新讀取之前不接受其他操作。
    @Published private(set) var isEditing = false
    private var stamp: FileStamp?
    private var backups: URL?
    /// 修改壓縮檔的「還原」「重做」。和視窗的分開，搜尋欄打字時才不會混在一起。
    let undoManager = UndoManager()
    /// 已經解到暫存區的檔案。
    private var copies: [ObjectIdentifier: (node: ArchiveNode, file: URL, isOpened: Bool)] = [:]
    private var waiting: [ObjectIdentifier: [(Result<URL, Error>) -> Void]] = [:]
    private var previewing: ObjectIdentifier?
    private var previewToken = CancelToken()
    private(set) lazy var opened = OpenedFiles(self)
    private let vault: PasswordVault
    /// 密碼本只自動試一次，試不出來才問使用者。
    private var triedVault = false
    /// 正在自動試密碼的壓縮檔數；這段時間 App 不能自動結束。
    private(set) static var guessing = 0

    init(url: URL, vault: PasswordVault? = nil) {
        self.url = url
        self.vault = vault ?? .shared
        folder = ArchiveNode(name: "", rawName: "", isFolder: true, parent: nil)
        undoManager.levelsOfUndo = 5
        undoManager.groupsByEvent = false   // 每次修改各自一步，不要被系統併在一起
        load()
    }

    /// 視窗關閉時停止還沒讀完的工作。
    func close() { token.cancel(); thumbnails.stop(); opened.releaseAll(); stopPreview(); removePreviews(); undoManager.removeAllActions(); if let backups { Extractor.remove(backups) } }

    /// 修改之後重讀時，回到原本的資料夾並選取 name。
    private struct Place { var path: [String]; var name: String?; let encoding: NameEncoding }

    private func load(returningTo place: Place? = nil) {
        if place == nil { state = .loading }
        stamp = FileStamp(url)
        archiveSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        let url = url, password = password, token = token
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () -> (ArchiveListing, [String], ArchiveTree) in
                let listing = try SevenZip.bundled().list(url, password: password, token: token)
                let names = ArchiveTree.undeclaredNames(listing.entries)
                return (listing, names, ArchiveTree(listing.entries, encoding: place?.encoding ?? .detect(names)))
            }
            DispatchQueue.main.async { self.loaded(result, place) }
        }
    }

    private func loaded(_ result: Result<(ArchiveListing, [String], ArchiveTree), Error>, _ place: Place?) {
        isEditing = false
        switch result {
        case .success(let (listing, names, tree)):
            self.listing = listing
            if place == nil { detected = tree.encoding }
            // 7z 和 RAR 的檔名一定是 Unicode，不需要選。
            canChooseEncoding = !names.isEmpty && !["7z", "Rar"].contains(where: listing.type.hasPrefix)
            show(tree, at: place)
            encodingChoices = canChooseEncoding && place == nil ? Self.distinct(NameEncoding.plausible(names), names) : []
            state = .ready
            rememberPassword()
        case .failure(ArchiveError.needPassword): ask(.first) { [weak self] in self?.load() }
        case .failure(ArchiveError.wrongPassword): ask(.wrong) { [weak self] in self?.load() }
        case .failure(ArchiveError.cancelled): break
        case .failure(let error): state = .failed(error.localizedDescription)
        }
        onSettled?()
    }

    private func show(_ tree: ArchiveTree, at place: Place? = nil) {
        removePreviews()
        self.tree = tree
        query = ""
        listID += 1
        folder = tree.root
        selection = []
        focus = nil
        if let place {
            for name in place.path { if let next = folder.children.first(where: { $0.isFolder && $0.name == name }) { folder = next } else { break } }
            focus = place.name.flatMap { name in folder.children.first { $0.name.precomposedStringWithCanonicalMapping == name.precomposedStringWithCanonicalMapping } }
            return
        }
        // 最外面只包一層資料夾時直接進去，少按一次。
        while folder.children.count == 1, let only = folder.children.first, only.isFolder { folder = only }
    }

    func choose(_ encoding: NameEncoding) {
        guard opened.canChange([tree.root]) else { return }
        opened.releaseAll()
        encodingChoices = []
        if encoding != tree.encoding { show(ArchiveTree(listing.entries, encoding: encoding)) }
    }

    /// 用某種編碼解讀時，第一個有疑問的檔名看起來是什麼。
    func sample(_ encoding: NameEncoding) -> String { Self.sample(encoding, ArchiveTree.undeclaredNames(listing.entries)) }

    private static func sample(_ encoding: NameEncoding, _ names: [String]) -> String {
        names.lazy.flatMap(ArchiveTree.components).first(where: NameEncoding.hasEscapes).map(encoding.reinterpret) ?? ""
    }

    /// 只剩一種看法，或看起來都一樣時就不用問。
    private static func distinct(_ choices: [NameEncoding], _ names: [String]) -> [NameEncoding] {
        Set(choices.map { sample($0, names) }).count > 1 ? choices : []
    }

    // MARK: 瀏覽

    func enter(_ node: ArchiveNode, selecting focus: ArchiveNode? = nil) { query = ""; self.focus = focus; selection = []; listID += 1; folder = node }
    func goUp() { if let parent = folder.parent { enter(parent) } }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespaces), root = tree.root
        listID += 1
        guard !text.isEmpty else { if results != nil { selection = []; results = nil }; return }
        let id = listID
        DispatchQueue.global(qos: .userInitiated).async {
            let found = root.search(text)
            DispatchQueue.main.async {
                guard self.listID == id else { return }   // 又打了別的字
                self.listID += 1
                self.selection = []
                self.results = found
            }
        }
    }

    /// 按兩下：資料夾就進去，檔案就解到暫存區打開。改過會問要不要存回；存不回去的壓縮檔打開的是唯讀副本。
    func open(_ node: ArchiveNode) {
        if node.isFolder { enter(node); return }
        if let file = opened.file(for: node) { NSWorkspace.shared.open(file); return }
        withPassword(for: [node]) { [weak self] in
            self?.temporaryCopy(of: node, quietly: false) { [weak self] result in
                guard let self, case .success(let file) = result else { return }   // 失敗時進度小視窗已經說明原因
                self.handOver(node, file)
                AppDelegate.shared.openExtracted(file)
            }
        }
    }

    /// 副本交給別的程式之後就不能刪；可以存回去的開始留意有沒有改過。
    func handOver(_ node: ArchiveNode, _ file: URL) {
        copies[ObjectIdentifier(node)]?.isOpened = true
        opened.track(node, file)
    }

    /// 已經放掉的副本不再拿來用。
    func forgetCopy(_ file: URL) { copies = copies.filter { $0.value.file != file } }

    // MARK: 修改

    /// 不能修改的原因；可以時是 nil。
    var editBlocker: String? {
        guard state == .ready, !isEditing else { return loc("正在讀取壓縮檔…") }
        if !listing.warnings.isEmpty { return loc("壓縮檔不完整或有損壞，不能修改。") }
        if !ArchiveEditor.canEdit(url, listing) { return loc("這種壓縮檔只能查看和解壓縮，不能直接修改。") }
        if TemporaryFiles.contains(url) { return loc("這是從另一個壓縮檔裡打開的副本，請先解壓縮出來再修改。") }
        if !encodingChoices.isEmpty { return loc("請先選正確的檔名，才能修改。") }
        return FileManager.default.isWritableFile(atPath: url.resolvingSymlinksInPath().deletingLastPathComponent().path) ? nil : loc("壓縮檔所在的資料夾不能寫入，所以沒辦法修改。")
    }

    func addChosenFiles() {
        guard editBlocker == nil, let urls = AppDelegate.chooseItems() else { return }
        add(urls, to: folder)
    }

    func add(_ urls: [URL], to folder: ArchiveNode) {
        guard editBlocker == nil, !urls.isEmpty else { return }
        if let problem = ArchiveEditor.problem(adding: urls, to: url) { Self.warn(loc("沒有加入"), problem); return }
        let replacing = urls.flatMap { ArchiveEditor.existing($0.lastPathComponent, in: folder) }
        if !replacing.isEmpty {
            let names = replacing.prefix(5).map(\.name).joined(separator: "\n") + (replacing.count > 5 ? "\n…" : "")
            guard Self.confirm(loc("壓縮檔裡已經有同名的項目，要取代嗎？"), names + "\n\n" + loc("資料夾會整個換掉，不會合併。") + (canUndoEdits ? "" : "\n" + loc("這個磁碟不能留舊版，之後沒辦法還原。")), button: loc("取代")) else { return }
        }
        guard opened.canChange(replacing) else { return }
        apply(.add(urls, into: folder, replacing: replacing), at: folder, focusing: urls[0].lastPathComponent, undoName: loc("加入檔案"), releasing: replacing)
    }

    func deleteSelection() {
        guard editBlocker == nil, !selection.isEmpty else { return }
        let nodes = ArchiveNode.outermost(selection)
        guard opened.canChange(nodes), Self.confirm(nodes.count == 1 ? loc("要從壓縮檔刪除「\(nodes[0].name)」嗎？") : loc("要從壓縮檔刪除這 \(nodes.count) 項嗎？"),
                           canUndoEdits ? loc("會直接修改這個壓縮檔，不會放到垃圾桶。視窗關閉前可以用「還原」復原。") : loc("會直接修改這個壓縮檔，不會放到垃圾桶。") + loc("這個磁碟不能留舊版，之後沒辦法還原。"), button: loc("刪除")) else { return }
        apply(.delete(nodes), at: folder, focusing: nil, undoName: loc("刪除"), releasing: nodes)
    }

    /// 名稱不能用時說明原因，讓使用者接著改。
    func renameSelection() {
        guard editBlocker == nil, selection.count == 1, let parent = selection[0].parent else { return }
        let node = selection[0], field = NSTextField(string: node.name)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        field.setAccessibilityLabel(loc("新名稱"))
        var problem: String?
        repeat {
            let alert = NSAlert()
            alert.messageText = loc("改名")
            alert.informativeText = problem ?? ""
            alert.accessoryView = field
            alert.addButton(withTitle: loc("改名"))
            alert.addButton(withTitle: loc("取消"))
            alert.window.initialFirstResponder = field
            // 和 Finder 一樣只選主檔名，不動副檔名。
            DispatchQueue.main.async { field.currentEditor()?.selectedRange = NSRange(location: 0, length: ((node.isFolder ? field.stringValue : (field.stringValue as NSString).deletingPathExtension) as NSString).length) }
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            problem = ArchiveEditor.problem(withName: field.stringValue, in: parent, renaming: node)
        } while problem != nil
        rename(node, to: field.stringValue.trimmingCharacters(in: .whitespaces))
    }

    func rename(_ node: ArchiveNode, to name: String) {
        guard editBlocker == nil, let parent = node.parent, name != node.name, opened.canChange([node]) else { return }
        apply(.rename(node, to: name), at: parent, focusing: name, undoName: loc("改名"), releasing: [node])
    }

    /// 把打開後改過的檔案存回原本的位置，畫面留在目前的資料夾。file 是要放進去的那一份。
    func saveBack(_ entry: OpenedFiles.Entry, _ file: URL, then done: @escaping (Bool) -> Void) {
        var target = tree.root
        for name in entry.folder {
            guard let next = target.children.first(where: { $0.isFolder && $0.name == name }) else { Self.warn(loc("沒有存回"), loc("壓縮檔裡已經沒有原本的資料夾，請改用「另存…」。")); return done(false) }
            target = next
        }
        // 只換掉原本那一個。壓縮檔裡可能有只差大小寫的別的檔案，不能一起換掉。
        let similar = ArchiveEditor.existing(entry.name, in: target), old = similar.filter { !$0.isFolder && $0.name == entry.name }
        guard old.count == 1 || similar.isEmpty else { Self.warn(loc("沒有存回"), loc("壓縮檔裡有好幾個同名的項目，分不出是哪一個，請改用「另存…」。")); return done(false) }
        apply(.add([file], into: target, replacing: old), at: folder, focusing: target === folder ? entry.name : nil, undoName: loc("存回「\(entry.name)」"), then: done)
    }

    /// 能不能留舊版讓使用者還原；外接磁碟不行。
    var canUndoEdits: Bool { ArchiveEditor.canKeepPrevious(of: url.resolvingSymlinksInPath(), in: FileManager.default.temporaryDirectory) }

    /// releasing 是會被刪除、改名或取代的項目，成功後才放掉它們打開的副本。
    private func apply(_ change: ArchiveChange, at folder: ArchiveNode, focusing name: String?, undoName: String, releasing nodes: [ArchiveNode] = [], then done: ((Bool) -> Void)? = nil) {
        let retry: () -> Void = { [weak self] in self?.apply(change, at: folder, focusing: name, undoName: undoName, releasing: nodes, then: done) }
        // ZIP 刪除和改名不用解開內容，不必問密碼。
        if password == nil, tree.root.isEncrypted, listing.type == "7z" || { if case .add = change { return true } else { return false } }() {
            ask(.first, cancelled: { done?(false) }, then: retry)
            return
        }
        isEditing = true
        if backups == nil { backups = try? TemporaryFiles.newFolder() }
        let place = Place(path: folder.ancestry.map(\.name), name: name, encoding: tree.encoding)
        let request = EditRequest(archive: url, listing: listing, change: change, password: password, stamp: stamp)
        JobCenter.shared.edit(request, size: archiveSize, keepingPreviousIn: backups) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let previous):
                if let previous { self.registerUndo(previous, place, undoName) } else { self.undoManager.removeAllActions() }
                self.opened.release(under: nodes.map { $0.ancestry.map(\.name) })
                self.load(returningTo: place)
                done?(true)
            case .failure(ArchiveError.wrongPassword):
                self.isEditing = false
                self.password = nil
                self.ask(.wrong, cancelled: { done?(false) }, then: retry)
            case .failure: self.isEditing = false; done?(false)
            }
        }
    }

    /// 換回修改前的版本；換下來的留著，可以再重做。
    private func registerUndo(_ previous: URL, _ place: Place, _ name: String) {
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                do {
                    if let current = try ArchiveEditor.replace(model.url.resolvingSymlinksInPath(), with: previous, keepingPreviousIn: model.backups, stamp: model.stamp) { model.registerUndo(current, place, name) }
                    model.opened.markStale()
                    model.isEditing = true
                    model.load(returningTo: Place(path: model.folder.ancestry.map(\.name), name: nil, encoding: place.encoding))
                } catch { Self.warn(loc("沒辦法還原"), error.localizedDescription) }
            }
        }
        undoManager.setActionName(name)
    }

    static func warn(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    private static func confirm(_ title: String, _ text: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: loc("取消"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: 暫存的副本（打開、預覽）

    /// 小檔案才自動預覽。7z、RAR 常要從頭解起，整包太大也不自動做。
    func isQuickToOpen(_ node: ArchiveNode) -> Bool { node.size <= 20_000_000 && (listing.type == "zip" || archiveSize <= 50_000_000) }

    /// 把一個檔案解到暫存區；解過的直接拿來用。quietly 時不顯示進度，換選別的檔案就會停止。
    func temporaryCopy(of node: ArchiveNode, quietly: Bool, completion: @escaping (Result<URL, Error>) -> Void) {
        let id = ObjectIdentifier(node)
        if let known = copies[id], FileManager.default.fileExists(atPath: known.file.path) { completion(.success(known.file)); return }
        if waiting[id] != nil, quietly || previewing != id { waiting[id]?.append(completion); return }
        stopPreview()
        waiting[id] = [completion]
        let work = CancelToken()
        if quietly { previewing = id; previewToken = work }
        do {
            let request = request([node], to: try TemporaryFiles.newFolder())
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { () -> URL in
                    let staged = quietly ? try Extractor.extract(request, engine: .bundled(), token: work) { _ in } : try JobCenter.stage(request)
                    guard let file = try staged.deliver().first else { throw ArchiveError.failed(loc("沒有解出任何檔案。")) }
                    var info = stat()
                    if stat(file.path, &info) == 0 { chmod(file.path, info.st_mode & 0o777 & ~0o222) }
                    return file
                }
                DispatchQueue.main.async {
                    if quietly, work.isCancelled { Extractor.remove(request.destination); return }
                    if quietly { self.previewing = nil }
                    if case .success(let file) = result { self.copies[id] = (node, file, false) } else { Extractor.remove(request.destination) }
                    if case .failure(let error) = result { self.forgetPassword(after: error) }
                    self.waiting.removeValue(forKey: id)?.forEach { $0(result) }
                }
            }
        } catch { waiting[id] = nil; completion(.failure(error)) }
    }

    private func stopPreview() {
        guard let id = previewing else { return }
        previewing = nil
        previewToken.cancel()
        waiting.removeValue(forKey: id)?.forEach { $0(.failure(ArchiveError.cancelled)) }
    }

    /// 只預覽過的副本馬上刪掉；用別的 App 打開過的要留著，下次啟動再清。
    private func removePreviews() {
        copies.values.filter { !$0.isOpened }.forEach { Extractor.remove($0.file.deletingLastPathComponent()) }
        copies = [:]
    }

    // MARK: 解壓縮

    /// nil 表示全部；folder 是 nil 時照設定的位置。
    func extract(_ nodes: [ArchiveNode]?, to folder: URL? = nil) {
        guard state == .ready, !isEditing else { return }
        withPassword(for: nodes ?? [tree.root]) { [weak self] in
            guard let self else { return }
            guard let folder = folder ?? self.preferredFolder ?? AppSettings.shared.extractFolder(for: self.url) else { return }
            let request = self.request(nodes, to: folder)
            // 沒有開視窗時只有這件工作留著 model，要等到做完才能放掉。
            JobCenter.shared.extract(request) {
                self.password = nil
                self.ask(.wrong) { [weak model = self] in model?.extract(nodes, to: folder) }
            }
        }
    }

    /// 檢查有沒有損壞，不解出檔案。
    func test() {
        guard state == .ready, !isEditing else { return }
        withPassword(for: [tree.root]) { [weak self] in
            guard let self else { return }
            JobCenter.shared.test(self.request(nil, to: FileManager.default.temporaryDirectory)) { [weak self] in
                self?.password = nil
                self?.ask(.wrong) { self?.test() }
            }
        }
    }

    func extractToChosenFolder() {
        let nodes = selection.isEmpty ? nil : selection
        guard let folder = AppSettings.chooseFolder(startingAt: url.deletingLastPathComponent(), prompt: loc("解壓縮到這裡")) else { return }
        extract(nodes, to: folder)
    }

    func request(_ nodes: [ArchiveNode]?, to destination: URL) -> ExtractRequest {
        ExtractRequest(archive: url, listing: listing, tree: tree, selection: nodes.map(ArchiveNode.outermost), password: password, destination: destination)
    }

    // MARK: 密碼

    func needsPassword(for nodes: [ArchiveNode]) -> Bool { password == nil && nodes.contains(where: \.isEncrypted) }

    func withPassword(for nodes: [ArchiveNode], _ action: @escaping () -> Void) {
        if needsPassword(for: nodes) { ask(.first, then: action) } else { action() }
    }

    /// cancelled：使用者不輸入密碼時，要告訴等著結果的人。
    private func ask(_ reason: PasswordReason, cancelled: (() -> Void)? = nil, then action: @escaping () -> Void) {
        let earlier = afterCancel
        afterPassword = action
        afterCancel = cancelled
        earlier?()
        let show = { if let onNeedPassword = self.onNeedPassword { onNeedPassword(reason) } else { self.passwordPrompt = reason } }
        guard reason == .first, !triedVault, vault.hasItems else { return show() }
        triedVault = true
        Self.guessing += 1
        Task {
            defer { Self.guessing -= 1 }
            let known = await vault.unlockForGuessing() ? await guess(vault.items ?? []) : nil
            if token.isCancelled { return }
            if let known { submit(password: known) } else { show() }
        }
    }

    /// 用密碼本裡的密碼一個一個試，同名的先試。
    private func guess(_ items: [PasswordVault.Item]) async -> String? {
        let name = url.lastPathComponent, passwords = (items.filter { $0.name == name } + items.filter { $0.name != name }).map(\.password)
        // 連檔名都加密的還沒有清單，要整個讀讀看。
        let url = url, listing = state == .ready ? listing : nil, token = token
        return await Task.detached(priority: .userInitiated) {
            for password in passwords {
                do {
                    if let listing { try SevenZip.bundled().verify(password, for: listing, in: url, token: token) } else { _ = try SevenZip.bundled().list(url, password: password, token: token) }
                    return password
                } catch ArchiveError.wrongPassword, ArchiveError.needPassword { continue } catch { return nil }
            }
            return nil
        }.value
    }

    func submit(password: String, remember: Bool = false) {
        self.password = password
        remembers = remember
        if state == .ready { rememberPassword() }
        passwordPrompt = nil
        let action = afterPassword
        afterPassword = nil
        afterCancel = nil
        action?()
    }

    /// 先確認密碼正確才記住，避免把打錯的存起來。
    private func rememberPassword() {
        guard remembers, let password else { return }
        remembers = false
        let url = url, listing = listing, token = token, name = url.lastPathComponent
        DispatchQueue.global(qos: .userInitiated).async {
            // 連檔名都加密的，讀得到內容就代表密碼正確。
            guard listing.hidesNames || (try? SevenZip.bundled().verify(password, for: listing, in: url, token: token)) != nil else { return }
            Task { @MainActor in await self.vault.add(name: name, password: password) }
        }
    }

    /// 密碼不對就忘掉，下次操作會重新詢問。
    func forgetPassword(after error: Error) { if case ArchiveError.wrongPassword = error { password = nil } }

    func cancelPassword() {
        passwordPrompt = nil
        afterPassword = nil
        let cancelled = afterCancel
        afterCancel = nil
        cancelled?()
        if state == .loading { state = .failed(loc("這個壓縮檔需要密碼才能看到內容。")) }
    }

    func retry() { load() }
}

/// 按兩下打開的檔案放在這裡；結束 App 時不刪（別的 App 可能還開著），下次啟動再清。
enum TemporaryFiles {
    /// 照 App 的代號分開。測試程式沒有代號，用自己的資料夾，才不會動到使用者正在編輯的檔案。
    private static let root = FileManager.default.temporaryDirectory.appendingPathComponent(Bundle.main.bundleIdentifier ?? "small-zip-test-\(getpid())", isDirectory: true)

    static func newFolder() throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func contains(_ url: URL) -> Bool { url.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/") }

    /// 記號放在副本的資料夾旁邊，不會和壓縮檔裡的檔名衝突；內容是檔名。
    private static func marker(_ folder: URL) -> URL { URL(fileURLWithPath: folder.path + ".changed") }

    /// 記下副本改過、還沒存回，App 意外結束時才救得回來。
    static func mark(_ file: URL, changed: Bool) {
        let marker = marker(file.deletingLastPathComponent())
        if changed { try? Data(file.lastPathComponent.utf8).write(to: marker) } else { try? FileManager.default.removeItem(at: marker) }
    }

    /// 上次意外結束時還沒存回的檔案搬到「下載」，其他的刪掉。回傳救回來的檔案。
    @discardableResult
    static func clean(rescuingTo downloads: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) -> [URL] {
        let files = FileManager.default
        var rescued: [URL] = []
        for folder in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where folder.pathExtension != "changed" {
            let marker = marker(folder)
            if let data = files.contents(atPath: marker.path) {
                let name = String(decoding: data, as: UTF8.self)
                do {
                    // 存到一半被中斷時，原本的名稱可能不在；整個資料夾裡的都救。
                    let names = Extractor.itemType(folder.appendingPathComponent(name)) != nil ? [name] : try files.contentsOfDirectory(atPath: folder.path)
                    // 隱藏檔在「下載」裡看不到，換一個看得到的名稱。
                    for name in names { rescued.append(try Extractor.move(folder.appendingPathComponent(name), into: downloads, as: name.hasPrefix(".") ? loc("救回的 ") + name : name)) }
                } catch { continue }   // 讀不到或搬不走就整個留著，不能刪
            }
            Extractor.remove(folder)
            if Extractor.itemType(folder) == nil { try? files.removeItem(at: marker) }
        }
        return rescued
    }
}
