import Foundation

enum ArchiveChange: @unchecked Sendable {
    /// 加進某個資料夾；replacing 是裡面要被換掉的同名項目。
    case add([URL], into: ArchiveNode, replacing: [ArchiveNode])
    case delete([ArchiveNode])
    case rename(ArchiveNode, to: String)
}

struct EditRequest: @unchecked Sendable {
    let archive: URL
    let listing: ArchiveListing
    let change: ArchiveChange
    let password: String?
    /// 讀取內容時檔案的樣子；動手前再比一次，避免蓋掉別的程式剛存的內容。
    let stamp: FileStamp?
}

/// 用大小、時間和檔案編號判斷檔案有沒有被改過。
struct FileStamp: Equatable, Sendable {
    let size: Int64, seconds: Int, nanoseconds: Int, inode: UInt64

    init?(_ url: URL) {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        size = Int64(info.st_size); seconds = info.st_mtimespec.tv_sec; nanoseconds = info.st_mtimespec.tv_nsec; inode = UInt64(info.st_ino)
    }
}

/// 直接修改現有的壓縮檔。都在副本上做，確認內容沒有少才換掉原檔；中途失敗或取消時原檔不變。
enum ArchiveEditor {
    /// 引擎能寫回、改了也不會影響用途的格式。JAR、EPUB 對內容順序有要求，不直接改。
    static func canEdit(_ archive: URL, _ listing: ArchiveListing) -> Bool {
        ["zip", "7z", "tar"].contains(listing.type) && ["zip", "7z", "tar", "cbz"].contains(archive.pathExtension.lowercased())
            && listing.warnings.isEmpty && !listing.isPAX
    }

    /// 檔名不能用的原因；可以用時是 nil。
    static func problem(withName name: String, in folder: ArchiveNode, renaming node: ArchiveNode? = nil) -> String? {
        let name = name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return loc("請輸入名稱。") }
        if name == "." || name == ".." || name.contains("/") || name.contains(where: \.isNewline) || name.contains("\0") { return loc("名稱不能是「.」「..」，也不能有「/」或換行。") }
        if ArchiveTree.junk.contains(name) { return loc("這是 macOS 輔助檔的名稱，請換一個。") }
        if existing(name, in: folder).contains(where: { $0 !== node }) { return loc("這裡已經有「\(name)」。") }
        return nil
    }

    /// 這些項目不能加進去的原因；可以時是 nil。
    static func problem(adding items: [URL], to archive: URL) -> String? {
        let target = archive.resolvingSymlinksInPath().path
        if items.map({ $0.resolvingSymlinksInPath().path }).contains(where: { target == $0 || target.hasPrefix($0 + "/") }) { return loc("不能把壓縮檔加進它自己裡面。") }
        let names = Dictionary(grouping: items) { $0.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() }
        return names.values.first { $0.count > 1 }.map { loc("有兩個項目都叫「\($0[0].lastPathComponent)」，請分開加入不同的資料夾。") }
    }

    /// 資料夾裡同名的項目；和 Mac、Windows 一樣不分大小寫。
    static func existing(_ name: String, in folder: ArchiveNode) -> [ArchiveNode] {
        let key = name.precomposedStringWithCanonicalMapping.lowercased()
        return folder.children.filter { $0.name.precomposedStringWithCanonicalMapping.lowercased() == key }
    }

    /// 回傳修改前的版本，讓使用者可以復原；沒辦法留時是 nil。
    static func apply(_ request: EditRequest, keepingPreviousIn backup: URL?, engine: SevenZip, token: CancelToken, progress: @escaping (Double) -> Void) throws -> URL? {
        let archive = request.archive.resolvingSymlinksInPath(), files = FileManager.default
        try checkUnchanged(archive, request.stamp)
        let staging: URL
        do { staging = try Extractor.makeStaging(in: archive.deletingLastPathComponent()) } catch { throw ArchiveError.failed(loc("壓縮檔所在的資料夾不能寫入，所以沒辦法修改。")) }
        defer { Extractor.remove(staging) }
        let work = staging.appendingPathComponent("edit." + archive.pathExtension)
        do { try files.copyItem(at: archive, to: work) } catch { throw ArchiveError.failed(loc("沒辦法準備修改用的副本：\(error.localizedDescription)")) }
        chmod(work.path, 0o600)
        if token.isCancelled { throw ArchiveError.cancelled }

        let entries = request.listing.entries, before = entries.reduce(0) { $0 + ($1.isFolder ? 0 : 1) }
        let folders = Set(entries.lazy.filter(\.isFolder).map(\.rawPath))
        func count(_ paths: [String]) -> Int { paths.reduce(0) { $0 + (folders.contains($1) ? 0 : 1) } }
        var expected = before
        switch request.change {
        case .delete(let nodes):
            let paths = ArchiveNode.outermost(nodes).flatMap(\.allRawPaths)
            try engine.delete(paths, from: work, password: request.password, token: token, progress: progress)
            expected -= count(paths)
        case .rename(let node, let name):
            let old = node.ancestry.map(\.name), new = old.dropLast() + [name.trimmingCharacters(in: .whitespaces)]
            try engine.rename(newPaths(of: node, to: new.joined(separator: "/")), in: work, password: request.password, token: token, progress: progress)
        case .add(let items, let folder, let replacing):
            // 檔名沒有加密的壓縮檔，密碼打錯也加得進去，要先確認和原本的一樣；取代會刪掉舊項目，所以一定要在刪除之前。
            if let password = request.password { try engine.verify(password, for: request.listing, in: work, token: token) }
            let old = replacing.flatMap(\.allRawPaths)
            if !old.isEmpty { try engine.delete(old, from: work, password: request.password, token: token) { progress($0 * 0.3) } }
            expected += try add(items, to: folder, in: work, request, staging, engine, token) { progress(old.isEmpty ? $0 : 0.3 + $0 * 0.7) } - count(old)
        }

        // 引擎找不到指定的項目時也會回報成功，所以要自己數一次。
        let result = try engine.list(work, password: request.password, token: token)
        let after = result.entries.reduce(0) { $0 + ($1.isFolder ? 0 : 1) }
        guard result.warnings.isEmpty, after == expected else { throw ArchiveError.failed(loc("修改後的內容和預期不同，所以沒有存檔，原本的壓縮檔沒有變。")) }
        return try replace(archive, with: work, keepingPreviousIn: backup, stamp: request.stamp, token: token)
    }

    /// 換掉原檔，保留它的標籤、權限和下載標記。stamp 是原檔應該有的樣子，換之前最後再核對一次。
    static func replace(_ archive: URL, with file: URL, keepingPreviousIn backup: URL?, stamp: FileStamp?, token: CancelToken = CancelToken()) throws -> URL? {
        let files = FileManager.default
        var previous: URL?, isReplaced = false
        defer { if !isReplaced, let previous { try? files.removeItem(at: previous) } }
        if let backup, canKeepPrevious(of: archive, in: backup) {
            let copy = backup.appendingPathComponent(UUID().uuidString + "." + archive.pathExtension)
            previous = copy
            // 畫面上答應過可以還原，留不了舊版就不改。
            do { try files.copyItem(at: archive, to: copy) } catch { throw ArchiveError.failed(loc("沒辦法留一份可以還原的舊版，所以沒有修改：\(error.localizedDescription)")) }
        }
        var info = stat()
        if stat(archive.path, &info) == 0 { chmod(file.path, info.st_mode & 0o777) }
        copyfile(archive.path, file.path, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_ACL))
        if token.isCancelled { throw ArchiveError.cancelled }
        try checkUnchanged(archive, stamp)
        do { _ = try files.replaceItemAt(archive, withItemAt: file) } catch {
            throw ArchiveError.failed(loc("沒辦法存回壓縮檔，原本的檔案沒有變：\(error.localizedDescription)"))
        }
        isReplaced = true
        return previous
    }

    /// 只在同一個磁碟留舊版（APFS 不佔空間）；外接磁碟要整份複製，太慢也可能放不下。
    static func canKeepPrevious(of archive: URL, in backup: URL) -> Bool { volume(archive).map { $0 == volume(backup) } ?? false }

    private static func volume(_ url: URL) -> dev_t? {
        var info = stat()
        return stat(url.path, &info) == 0 ? info.st_dev : nil
    }

    static func checkUnchanged(_ archive: URL, _ stamp: FileStamp?) throws {
        guard let stamp, FileStamp(archive) == stamp else { throw ArchiveError.failed(loc("這個壓縮檔已經被別的程式改過或移走，請關掉視窗再重新打開。")) }
    }

    /// 自己和底下所有項目的舊路徑 → 新路徑。新路徑用解碼後的檔名，引擎會標示成 UTF-8。
    private static func newPaths(of node: ArchiveNode, to path: String) -> [(String, String)] {
        node.rawPathsHere.map { ($0, path) } + node.children.flatMap { newPaths(of: $0, to: path + "/" + $0.name) }
    }

    /// 回傳放進去的檔案數。
    private static func add(_ items: [URL], to folder: ArchiveNode, in work: URL, _ request: EditRequest, _ staging: URL, _ engine: SevenZip,
                            _ token: CancelToken, _ progress: @escaping (Double) -> Void) throws -> Int {
        let files = FileManager.default
        let source = CompressSource(items, options: CompressOptions(), token: token)
        guard source.fileCount > 0 || items.contains(where: { Extractor.itemType($0) == S_IFDIR }) else { throw ArchiveError.failed(loc("選取的項目裡沒有可以加入的檔案。")) }
        let parents = folder.ancestry.map(\.name)
        var inputs = items.map(\.path), prefix = "", tree: URL?
        defer { if let tree { Extractor.remove(tree) } }
        if !parents.isEmpty {
            // 引擎照相對路徑記錄位置，所以先排出一樣的資料夾。同一個 APFS 磁碟的複製不佔空間。
            let top = files.temporaryDirectory.appendingPathComponent("small-zip-\(UUID().uuidString)", isDirectory: true)
            tree = top
            let holder = parents.reduce(top) { $0.appendingPathComponent($1, isDirectory: true) }
            try files.createDirectory(at: holder, withIntermediateDirectories: true)
            for item in items {
                if token.isCancelled { throw ArchiveError.cancelled }
                try files.copyItem(at: item, to: holder.appendingPathComponent(item.lastPathComponent))
            }
            prefix = parents.joined(separator: "/") + "/"
            inputs = items.map { prefix + $0.lastPathComponent }
        }
        var options = CompressOptions(format: request.listing.type == "7z" ? .sevenZip : request.listing.type == "tar" ? .tar : .zip)
        if entriesUseZipCrypto(request.listing) { options.encryption = .zipCrypto }
        let problems = try engine.create(work, inputs: inputs, workingFolder: tree, followLinks: false, excludingNames: CompressSource.junkNames + [staging.lastPathComponent],
                                         excludingPaths: source.excluded.map { prefix + $0 }, options: options, password: request.password,
                                         hidesNames: request.listing.hidesNames, isUpdate: true, token: token, progress: progress)
        if let first = problems.first { throw ArchiveError.failed(loc("有檔案讀不到，所以沒有加入。") + first) }
        return source.fileCount
    }

    private static func entriesUseZipCrypto(_ listing: ArchiveListing) -> Bool { listing.entries.contains { $0.isEncrypted && $0.method.contains("ZipCrypto") } }
}

extension SevenZip {
    func delete(_ paths: [String], from archive: URL, password: String?, token: CancelToken, progress: @escaping (Double) -> Void) throws {
        guard !paths.isEmpty else { return }
        try edit(paths, token) { list in ["d", "-spd", "-scsUTF-8", "-bso0", "-bsp1", "-i@" + list, "--", archive.path] } run: { try run([$0], password: password, token: token, progress: progress) }
    }

    func rename(_ pairs: [(String, String)], in archive: URL, password: String?, token: CancelToken, progress: @escaping (Double) -> Void) throws {
        try edit(pairs.flatMap { [$0.0, $0.1] }, token) { list in ["rn", "-spd", "-scsUTF-8", "-bso0", "-bsp1", archive.path, "@" + list] } run: { try run([$0], password: password, token: token, progress: progress) }
    }

    /// 路徑寫在清單檔裡，檔名開頭是 - 或 @ 時才不會被當成選項。
    private func edit(_ lines: [String], _ token: CancelToken, arguments: (String) -> [String], run: ([String]) throws -> Output) throws {
        let list = try Self.listFile(lines)
        defer { try? FileManager.default.removeItem(at: list) }
        let output = try run(arguments(list.path))
        guard output.status == 0 else { throw Self.error(from: output.errors, fallback: loc("壓縮檔沒有改成功，原本的檔案沒有變。")) }
    }

    /// 用最小的加密檔案確認密碼，避免同一個壓縮檔混進兩種密碼。
    func verify(_ password: String, for listing: ArchiveListing, in archive: URL, token: CancelToken) throws {
        guard let entry = listing.entries.filter({ $0.isEncrypted && !$0.isFolder }).min(by: { $0.size < $1.size }) else { return }
        let list = try Self.listFile([entry.rawPath])
        defer { try? FileManager.default.removeItem(at: list) }
        let output = try run([["t", "-spd", "-scsUTF-8", "-bso0", "-bsp0", "-i@" + list.path, "--", archive.path]], password: password, token: token)
        if output.status != 0 { throw ArchiveError.wrongPassword }
    }
}
