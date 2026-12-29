import Foundation
import os

/// 建立後內容不再變動，可以交給背景執行緒。
struct ExtractRequest: @unchecked Sendable {
    let archive: URL
    let listing: ArchiveListing
    let tree: ArchiveTree
    /// nil 是全部；否則是選取的項目，可以來自不同資料夾，但不能一個包著另一個。
    let selection: [ArchiveNode]?
    let password: String?
    var destination: URL

    var totalSize: Int64 { selection?.reduce(0) { $0 + $1.size } ?? tree.root.size }
    var fileCount: Int { selection?.reduce(0) { $0 + $1.fileCount } ?? tree.root.fileCount }
}

/// 已經做好（解壓縮或壓縮）、還沒交到使用者手上的檔案；在目的地的隱藏資料夾裡。沒交出去的會自動刪除。
final class StagedFiles {
    fileprivate let folder: URL
    /// 要交出去的項目放在這一層。
    fileprivate let base: URL
    let destination: URL
    private let groupName: String?
    /// 損壞、缺少的檔案。
    let problems: [String]
    /// 指向壓縮檔外面、因此沒有保留的連結。
    let droppedLinks: [String]

    init(folder: URL, base: URL, destination: URL, groupName: String?, problems: [String], droppedLinks: [String]) {
        self.folder = folder; self.base = base; self.destination = destination
        self.groupName = groupName; self.problems = problems; self.droppedLinks = droppedLinks
    }

    deinit { Extractor.remove(folder) }

    /// 移到目的地，不覆蓋同名的檔案。全部解壓縮而最上層不只一個項目時，收進以壓縮檔命名的資料夾。
    func deliver() throws -> [URL] {
        let names = try Extractor.names(in: base).sorted()
        guard !names.isEmpty else { throw ArchiveError.failed(loc("沒有產生任何檔案。")) }
        defer { Extractor.remove(folder) }
        if let groupName, names.count > 1 { return [try Extractor.move(base, into: destination, as: groupName)] }
        return try names.map { try Extractor.move(base.appendingPathComponent($0), into: destination, as: $0) }
    }

    /// 拖放時由 Finder 指定每個檔案的位置。
    func deliver(_ name: String, to url: URL) throws {
        try FileManager.default.moveItem(at: base.appendingPathComponent(name), to: url)
    }
}

enum Extractor {
    static func extract(_ request: ExtractRequest, engine: SevenZip, token: CancelToken, progress: @escaping (Double) -> Void) throws -> StagedFiles {
        let files = FileManager.default
        if let free = freeSpace(at: request.destination), request.totalSize > free {
            throw ArchiveError.noSpace(need: request.totalSize, free: free)
        }
        let folder = try makeStaging(in: request.destination)
        var handedOver = false
        defer { if !handedOver { remove(folder) } }

        // 內容放在下一層，整包改名交出去時不影響外層的隱藏資料夾。
        let content = folder.appendingPathComponent("內容", isDirectory: true)
        try files.createDirectory(at: content, withIntermediateDirectories: false)
        var problems = try engine.extract(
            request.archive, compressedTar: request.listing.isCompressedTar,
            paths: request.selection?.flatMap(\.allRawPaths), excluding: ArchiveTree.junk, to: content,
            password: request.password, token: token, progress: progress
        )

        // 7zz 會擋下所有帶 ../ 的連結，在原位置留一個 0 位元組的空檔。空檔要拿掉，才不會被誤認成真的檔案；
        // 其中只指向壓縮檔內部的是正常連結，這時檔案都已寫完，補建回來不會讓別的檔案經由它寫到外面。
        var blocked: [String] = []
        problems.removeAll { line in
            let parts = line.components(separatedBy: " : ")
            guard parts.count >= 3, parts[0].hasPrefix("Dangerous link path") else { return false }
            let path = ArchiveTree.components(parts[1]), target = parts[2...].joined(separator: " : ")
            let left = path.reduce(content) { $0.appendingPathComponent($1) }
            var info = stat()
            if lstat(left.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == 0, unlink(left.path) == 0,
               Cleaner.staysInside(target, depth: path.count - 1), symlink(target, left.path) == 0 { return true }
            blocked.append(request.tree.readable(parts[1]))
            return true
        }

        try mergeFolders(of: request.tree.root, at: content)
        var base = content
        if let nodes = request.selection, nodes.contains(where: { $0.parent !== nodes[0].parent }) {
            // 選取的項目散在不同資料夾：集中到同一層，再一起整理。
            base = folder.appendingPathComponent("選取", isDirectory: true)
            try files.createDirectory(at: base, withIntermediateDirectories: false)
            for (node, name) in zip(nodes, ArchiveNode.outputNames(nodes)) {
                let item = node.ancestry.reduce(content) { $0.appendingPathComponent($1.rawName) }
                if itemType(item) != nil { try files.moveItem(at: item, to: base.appendingPathComponent(name)) }
            }
        } else {
            for parent in request.selection?.first?.parent?.ancestry ?? [] { base.appendPathComponent(parent.rawName) }
        }
        guard itemType(base) == S_IFDIR else { throw ArchiveError.failed(problems.first.map(request.tree.readable) ?? loc("沒有解出任何檔案。")) }

        var cleaner = Cleaner(tree: request.tree, quarantine: quarantine(of: request.archive))
        try cleaner.clean(base, depth: 0)
        if token.isCancelled { throw ArchiveError.cancelled }

        // 只相信引擎的回報不夠：再數一次檔案，少了就告訴使用者。
        let missing = request.fileCount - cleaner.fileCount - blocked.count
        if problems.isEmpty, missing > 0, ["zip", "7z", "Rar", "Rar5", "tar"].contains(where: request.listing.type.hasPrefix) {
            problems.append(loc("有 \(missing) 個檔案沒有解出來。"))
        }
        handedOver = true
        return StagedFiles(
            folder: folder, base: base, destination: request.destination,
            groupName: request.selection == nil ? groupName(for: request.archive) : nil,
            problems: problems.map(request.tree.readable), droppedLinks: cleaner.droppedLinks + blocked
        )
    }

    /// 檔名編碼不同的同一個資料夾會解成兩個，合併回一個。
    private static func mergeFolders(of node: ArchiveNode, at folder: URL) throws {
        for child in node.children where child.isFolder {
            let main = folder.appendingPathComponent(child.rawName)
            for name in child.otherRawNames { try merge(folder.appendingPathComponent(name), into: main) }
            if itemType(main) == S_IFDIR { try mergeFolders(of: child, at: main) }
        }
    }

    private static func merge(_ other: URL, into main: URL) throws {
        var a = stat(), b = stat()
        guard lstat(other.path, &a) == 0, a.st_mode & S_IFMT == S_IFDIR else { return }
        guard lstat(main.path, &b) == 0 else { return try FileManager.default.moveItem(at: other, to: main) }
        guard b.st_mode & S_IFMT == S_IFDIR, a.st_ino != b.st_ino else { return }   // 只差在組字方式時，磁碟上本來就是同一個
        chmod(other.path, a.st_mode & 0o777 | 0o700); chmod(main.path, b.st_mode & 0o777 | 0o700)
        for name in try names(in: other) {
            let item = other.appendingPathComponent(name), target = main.appendingPathComponent(name)
            if itemType(item) == S_IFDIR, itemType(target) == S_IFDIR { try merge(item, into: target) } else { _ = try move(item, into: main, as: name) }
        }
        remove(other)
    }

    /// 「報告.tar.gz」「報告.7z.001」→「報告」。
    static func groupName(for archive: URL) -> String {
        let name = archive.lastPathComponent
        let base = name.replacingOccurrences(of: #"(\.tar)?\.[A-Za-z0-9]{1,5}$"#, with: "", options: .regularExpression)
        let trimmed = name.range(of: #"\.\d{3}$"#, options: .regularExpression) == nil ? base
            : base.replacingOccurrences(of: #"\.(7z|zip|rar|tar)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return trimmed.isEmpty ? loc("解壓縮") : trimmed
    }

    /// 這個壓縮檔的所有分卷（.001／.002、.part1.rar、.z01、.r00）；沒有分卷就是它自己。
    static func volumes(of archive: URL) -> [URL] {
        let name = archive.lastPathComponent, folder = archive.deletingLastPathComponent()
        let patterns: [(String, String)] = [
            (#"\.\d{3}$"#, #"\.\d{3}"#), (#"\.part\d+\.rar$"#, #"\.part\d+\.rar"#), (#"\.zip$"#, #"\.(zip|z\d{2,3})"#), (#"\.rar$"#, #"\.(rar|r\d{2,3})"#),
        ]
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        guard let (ending, sibling) = patterns.first(where: { name.range(of: $0.0, options: options) != nil }), let range = name.range(of: ending, options: options) else { return [archive] }
        let pattern = "^" + NSRegularExpression.escapedPattern(for: String(name[..<range.lowerBound])) + sibling + "$"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let found = names.filter { $0.range(of: pattern, options: options) != nil }.sorted().map(folder.appendingPathComponent)
        return found.isEmpty ? [archive] : found
    }

    static func freeSpace(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // ExFAT／FAT32 的「重要用途可用空間」固定回 0，要看一般的可用空間。
        return [values?.volumeAvailableCapacityForImportantUsage, values?.volumeAvailableCapacity.map(Int64.init)].compactMap { $0 }.max()
    }

    /// 改名搬過去；已有同名項目時依序試「名稱 2」「名稱 3」。用不覆蓋的改名，不會有檢查和搬移之間的空檔。
    static func move(_ source: URL, into folder: URL, as name: String) throws -> URL {
        var isPackageOrFile = itemType(source) != S_IFDIR
        if !isPackageOrFile { isPackageOrFile = (try? source.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false }
        var ext = isPackageOrFile ? (name as NSString).pathExtension : ""
        if !ext.isEmpty, (name as NSString).deletingPathExtension.lowercased().hasSuffix(".tar") { ext = String(name.suffix(ext.count + 4)) }   // 「資料.tar.gz」要變成「資料 2.tar.gz」
        let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        for number in 1...9999 {
            let candidate = number == 1 ? name : "\(stem) \(number)" + (ext.isEmpty ? "" : ".\(ext)")
            let target = folder.appendingPathComponent(candidate)
            if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            switch errno {
            case EEXIST: continue
            case ENOTSUP where itemType(target) == nil:   // 不支援的磁碟格式（例如部分網路磁碟）
                try FileManager.default.moveItem(at: source, to: target)
                return target
            case ENOTSUP: continue
            default: throw ArchiveError.failed(loc("「\(candidate)」搬不過去：\(String(cString: strerror(errno)))"))
            }
        }
        throw ArchiveError.failed(loc("同名的「\(name)」太多了，請換個位置。"))
    }

    static func uniqueFolder(in folder: URL, named name: String) throws -> URL {
        let new = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: false)
        return try move(new, into: folder, as: name)
    }

    /// 還在使用的暫存資料夾；結束 App 時一定要清掉，不能留在使用者的資料夾裡。
    private static let live = OSAllocatedUnfairLock(initialState: Set<URL>())

    /// 目的地裡的隱藏暫存資料夾：和成品在同一個磁碟，最後只要改名就好。
    static func makeStaging(in destination: URL) throws -> URL {
        let folder = destination.appendingPathComponent(".小壓縮-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) } catch {
            throw ArchiveError.notWritable(folder: FileManager.default.displayName(atPath: destination.path))
        }
        live.withLock { _ = $0.insert(folder) }
        return folder
    }

    /// 資料夾裡的所有名稱。FileManager 會略過「._」開頭的檔案，解壓縮時不能漏掉它們。
    static func names(in folder: URL) throws -> [String] {
        guard let directory = opendir(folder.path) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { closedir(directory) }
        var names: [String] = []
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) } }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    static func removeAllStaged() { live.withLock { $0 }.forEach(remove) }

    /// 刪除暫存資料夾；裡面有唯讀資料夾時先打開權限。
    static func remove(_ folder: URL) {
        live.withLock { _ = $0.remove(folder) }
        let files = FileManager.default
        guard itemType(folder) != nil, (try? files.removeItem(at: folder)) == nil else { return }
        var folders = [folder]
        while let next = folders.popLast() {
            chmod(next.path, 0o700)
            for name in (try? names(in: next)) ?? [] {
                let child = next.appendingPathComponent(name)
                if itemType(child) == S_IFDIR { folders.append(child) }
            }
        }
        try? files.removeItem(at: folder)
    }

    /// 不跟隨連結的檔案類型。
    static func itemType(_ url: URL) -> mode_t? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    private static let quarantineKey = "com.apple.quarantine"

    private static func quarantine(of url: URL) -> [UInt8]? {
        let length = getxattr(url.path, quarantineKey, nil, 0, 0, 0)
        guard length > 0 else { return nil }
        var value = [UInt8](repeating: 0, count: length)
        return getxattr(url.path, quarantineKey, &value, length, 0, 0) == length ? value : nil
    }

    /// 解完後逐一整理：修正檔名、拿掉指到外面的連結、補上下載來源標記。
    private struct Cleaner {
        let tree: ArchiveTree
        let quarantine: [UInt8]?
        var fileCount = 0
        var droppedLinks: [String] = []

        mutating func clean(_ folder: URL, depth: Int) throws {
            let files = FileManager.default
            for name in try Extractor.names(in: folder) where name.hasPrefix("._") { Self.mergeAppleDouble(name, in: folder) }
            for name in try Extractor.names(in: folder) {
                var item = folder.appendingPathComponent(name)
                var info = stat()
                guard lstat(item.path, &info) == 0 else { continue }
                let type = info.st_mode & S_IFMT
                let corrected = tree.correctedName(name)

                if type == S_IFLNK {
                    fileCount += 1
                    let target = (try? files.destinationOfSymbolicLink(atPath: item.path)) ?? "/"
                    guard Self.staysInside(target, depth: depth) else {
                        try files.removeItem(at: item)
                        droppedLinks.append(corrected)
                        continue
                    }
                } else {
                    // 有唯讀的項目也要能標記；資料夾一律保留可寫，之後才搬得動、刪得掉。
                    let isFolder = type == S_IFDIR
                    let mode = info.st_mode & 0o777
                    chmod(item.path, mode | (isFolder ? 0o700 : 0o600))
                    if let quarantine { setxattr(item.path, Extractor.quarantineKey, quarantine, quarantine.count, 0, 0) }
                    if isFolder { try clean(item, depth: depth + 1) } else { fileCount += 1; chmod(item.path, mode | 0o400) }
                }
                if !corrected.unicodeScalars.elementsEqual(name.unicodeScalars) {
                    item = try Extractor.move(item, into: folder, as: corrected)
                }
            }
        }

        /// Mac 打包的 TAR 會把標籤、圖示等附加資料另存成「._檔名」。合併回原本的檔案後刪掉；
        /// 找不到對應的檔案、內容不是這種格式、或合併失敗時都保留，不丟掉使用者的檔案。
        private static func mergeAppleDouble(_ name: String, in folder: URL) {
            let extra = folder.appendingPathComponent(name), item = folder.appendingPathComponent(String(name.dropFirst(2)))
            var info = stat()
            guard name.count > 2, itemType(extra) == S_IFREG, lstat(item.path, &info) == 0, [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) else { return }
            chmod(extra.path, 0o600)
            guard let handle = try? FileHandle(forReadingFrom: extra) else { return }
            let magic = try? handle.read(upToCount: 4)
            try? handle.close()
            guard magic == Data([0x00, 0x05, 0x16, 0x07]) else { return }
            chmod(item.path, info.st_mode & 0o777 | 0o700)
            let merged = copyfile(extra.path, item.path, nil, copyfile_flags_t(COPYFILE_UNPACK | COPYFILE_XATTR | COPYFILE_NOFOLLOW)) == 0
            chmod(item.path, info.st_mode & 0o777)
            if merged { unlink(extra.path) }
        }

        /// 連結只能指向解出來的範圍內。「..」只准出現在最前面，否則可能經由另一個連結繞出去。
        static func staysInside(_ target: String, depth: Int) -> Bool {
            guard !target.isEmpty, !target.hasPrefix("/") else { return false }
            let parts = target.split(separator: "/").filter { $0 != "." }
            let ups = parts.prefix { $0 == ".." }.count
            return ups <= depth && !parts.dropFirst(ups).contains("..")
        }
    }
}
