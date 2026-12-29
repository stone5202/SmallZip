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
    weak var table: NSTableView?
    @Published var passwordPrompt: PasswordReason?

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
    private let token = CancelToken()
    /// 已經解到暫存區的檔案。
    private var copies: [ObjectIdentifier: (node: ArchiveNode, file: URL, isOpened: Bool)] = [:]
    private var waiting: [ObjectIdentifier: [(Result<URL, Error>) -> Void]] = [:]
    private var previewing: ObjectIdentifier?
    private var previewToken = CancelToken()

    init(url: URL) {
        self.url = url
        folder = ArchiveNode(name: "", rawName: "", isFolder: true, parent: nil)
        load()
    }

    /// 視窗關閉時停止還沒讀完的工作。
    func close() { token.cancel(); stopPreview(); removePreviews() }

    private func load() {
        state = .loading
        archiveSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        let url = url, password = password, token = token
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () -> (ArchiveListing, [String], ArchiveTree) in
                let listing = try SevenZip.bundled().list(url, password: password, token: token)
                let names = ArchiveTree.undeclaredNames(listing.entries)
                return (listing, names, ArchiveTree(listing.entries, encoding: .detect(names)))
            }
            DispatchQueue.main.async { self.loaded(result) }
        }
    }

    private func loaded(_ result: Result<(ArchiveListing, [String], ArchiveTree), Error>) {
        switch result {
        case .success(let (listing, names, tree)):
            self.listing = listing
            detected = tree.encoding
            // 7z 和 RAR 的檔名一定是 Unicode，不需要選。
            canChooseEncoding = !names.isEmpty && !["7z", "Rar"].contains(where: listing.type.hasPrefix)
            show(tree)
            encodingChoices = canChooseEncoding ? Self.distinct(NameEncoding.plausible(names), names) : []
            state = .ready
        case .failure(ArchiveError.needPassword): ask(.first) { [weak self] in self?.load() }
        case .failure(ArchiveError.wrongPassword): ask(.wrong) { [weak self] in self?.load() }
        case .failure(ArchiveError.cancelled): break
        case .failure(let error): state = .failed(error.localizedDescription)
        }
        onSettled?()
    }

    private func show(_ tree: ArchiveTree) {
        removePreviews()
        self.tree = tree
        query = ""
        listID += 1
        folder = tree.root
        selection = []
        // 最外面只包一層資料夾時直接進去，少按一次。
        while folder.children.count == 1, let only = folder.children.first, only.isFolder { folder = only }
    }

    func choose(_ encoding: NameEncoding) {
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

    /// 按兩下：資料夾就進去，檔案就解到暫存區打開（唯讀，避免改了卻存不回壓縮檔）。
    func open(_ node: ArchiveNode) {
        if node.isFolder { enter(node); return }
        withPassword(for: [node]) { [weak self] in
            self?.temporaryCopy(of: node, quietly: false) { [weak self] result in
                guard let self, case .success(let file) = result else { return }   // 失敗時進度小視窗已經說明原因
                self.copies[ObjectIdentifier(node)]?.isOpened = true
                AppDelegate.shared.openExtracted(file)
            }
        }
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
                    chmod(file.path, 0o400)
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
        guard state == .ready else { return }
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
        guard state == .ready else { return }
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

    private func ask(_ reason: PasswordReason, then action: @escaping () -> Void) {
        afterPassword = action
        if let onNeedPassword { onNeedPassword(reason) } else { passwordPrompt = reason }
    }

    func submit(password: String) {
        self.password = password
        passwordPrompt = nil
        let action = afterPassword
        afterPassword = nil
        action?()
    }

    /// 密碼不對就忘掉，下次操作會重新詢問。
    func forgetPassword(after error: Error) { if case ArchiveError.wrongPassword = error { password = nil } }

    func cancelPassword() {
        passwordPrompt = nil
        afterPassword = nil
        if state == .loading { state = .failed(loc("這個壓縮檔需要密碼才能看到內容。")) }
    }

    func retry() { load() }
}

/// 按兩下打開的檔案放在這裡；結束 App 時不刪（別的 App 可能還開著），下次啟動再清。
enum TemporaryFiles {
    private static let root = FileManager.default.temporaryDirectory.appendingPathComponent("net.yuchenhome.smallzip", isDirectory: true)

    static func newFolder() throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func clean() { Extractor.remove(root) }
}
