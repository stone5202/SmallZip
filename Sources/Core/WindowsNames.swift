import Foundation

/// 給 Windows 用的檔名規則，和「壓縮給Windows」快速動作相同：
/// 換掉不能用的字元、不夾帶 macOS 輔助檔、檔名用 Big5；有 Big5 沒有的字時整包改用 UTF-8。
final class WindowsPlan {
    final class Item {
        let source: URL
        let name: String
        let isFolder: Bool
        var children: [Item] = []
        init(source: URL, name: String, isFolder: Bool) { self.source = source; self.name = name; self.isFolder = isFolder }
    }

    private(set) var items: [Item] = []
    private(set) var renamed: [String] = []
    private(set) var notInBig5: [String] = []
    private(set) var skipped: [String] = []
    private(set) var tooLong: [String] = []

    var usesBig5: Bool { notInBig5.isEmpty }

    private let isExcluded: (String) -> Bool

    init(_ sources: [URL], options: CompressOptions, token: CancelToken) throws {
        isExcluded = options.excludeFilter
        items = try collect(sources, path: "", token: token)
    }

    /// 壓縮前要讓使用者知道的事；空的就不用問。
    var notes: [String] {
        func list(_ lines: [String]) -> String { (lines.prefix(8).map { "・" + $0 } + (lines.count > 8 ? [loc("…共 \(lines.count) 個")] : [])).joined(separator: "\n") }
        var notes: [String] = []
        if !renamed.isEmpty { notes.append(loc("這些檔名在 Windows 不能用或會重複，壓縮檔裡會改名（原檔不動）：") + "\n" + list(renamed)) }
        if !notInBig5.isEmpty { notes.append(loc("這些檔名有 Big5 沒有的字，整包會改用 UTF-8 檔名。Windows 10／11 可以正常解壓，較舊的 Windows 請用 7-Zip：") + "\n" + list(notInBig5)) }
        if !tooLong.isEmpty { notes.append(loc("這些路徑很長，在 Windows 可能解不開，建議先縮短資料夾名稱：") + "\n" + list(tooLong)) }
        if !skipped.isEmpty { notes.append(loc("這些是連結或特殊檔案，不會放進壓縮檔：") + "\n" + list(skipped)) }
        return notes
    }

    private func collect(_ sources: [URL], path: String, token: CancelToken) throws -> [Item] {
        var used = Set<String>(), result: [Item] = []
        for source in sources.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if token.isCancelled { throw ArchiveError.cancelled }
            let original = source.lastPathComponent.precomposedStringWithCanonicalMapping
            if CompressSource.isJunk(original) || (!path.isEmpty && isExcluded(original)) { continue }
            // 指向檔案的連結放進實際內容；指向資料夾的連結可能繞圈，不放。
            var info = stat()
            let type = stat(source.path, &info) == 0 ? info.st_mode & S_IFMT : 0
            let isLink = Extractor.itemType(source) == S_IFLNK
            guard type == S_IFREG || (type == S_IFDIR && !isLink) else { skipped.append(Self.shown(original)); continue }

            let base = Self.clean(original)
            var name = base, number = 2
            while used.contains(name.lowercased()) {
                let ext = (base as NSString).pathExtension, stem = (base as NSString).deletingPathExtension
                name = "\(stem)_\(number)" + (ext.isEmpty ? "" : ".\(ext)")
                number += 1
            }
            used.insert(name.lowercased())
            if !name.unicodeScalars.elementsEqual(original.unicodeScalars) { renamed.append("\(Self.shown(original)) → \(name)") }
            if Self.big5(name) == nil { notInBig5.append(name) }

            let item = Item(source: source, name: name, isFolder: type == S_IFDIR), itemPath = path + name
            // Windows 的路徑上限是 260，扣掉使用者解壓位置的長度。
            if itemPath.utf16.count > 200 { tooLong.append(itemPath) }
            if item.isFolder {
                let children = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
                item.children = try collect(children, path: itemPath + "/", token: token)
            }
            result.append(item)
        }
        return result
    }

    /// Finder 把磁碟上的「:」顯示成「/」。
    private static func shown(_ name: String) -> String { name.replacingOccurrences(of: ":", with: "/") }

    static func clean(_ name: String) -> String {
        var name = name.replacingOccurrences(of: #"[<>:"\\|?*/\x00-\x1f]"#, with: "_", options: .regularExpression)
        name = name.replacingOccurrences(of: #"[ .]+$"#, with: "_", options: .regularExpression)
        if name.range(of: #"^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil { name = "_" + name }
        return name
    }

    /// 轉成 Big5；轉過去再轉回來不一樣（系統會偷換成形似字）就當作沒有這個字。
    static func big5(_ name: String) -> [UInt8]? { NameEncoding.big5.encode(name) }
}

/// 把 ZIP 目錄裡的英數代號換成等長的 Big5 檔名，直接在原位置改，不用重寫整個檔案。
enum ZipNames {
    /// names：代號路徑（資料夾不含結尾的 /）→ 真正的檔名位元組。
    static func rewrite(_ file: URL, names: [String: [UInt8]]) throws {
        let broken = ArchiveError.failed(loc("寫入 Big5 檔名時格式不符，沒有產生壓縮檔。"))
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        func read(_ offset: UInt64, _ count: Int) throws -> [UInt8] {
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: count), data.count == count else { throw broken }
            return [UInt8](data)
        }
        func number(_ bytes: [UInt8], _ at: Int, _ count: Int) -> UInt64 {
            (0..<count).reversed().reduce(0) { $0 << 8 | UInt64(bytes[at + $1]) }
        }

        // 7zz 不寫註解，結尾記錄固定在最後 22 個位元組。
        let length = try handle.seekToEnd()
        guard length >= 22 else { throw broken }
        let end = try read(length - 22, 22)
        guard number(end, 0, 4) == 0x06054b50 else { throw broken }
        var size = number(end, 12, 4), start = number(end, 16, 4)
        if (size == 0xFFFF_FFFF || start == 0xFFFF_FFFF || number(end, 10, 2) == 0xFFFF), length >= 42 {
            let locator = try read(length - 42, 20)
            guard number(locator, 0, 4) == 0x07064b50 else { throw broken }
            let large = try read(number(locator, 8, 8), 56)
            guard number(large, 0, 4) == 0x06064b50 else { throw broken }
            size = number(large, 40, 8); start = number(large, 48, 8)
        }
        guard start + size <= length else { throw broken }

        var directory = try read(start, Int(size)), at = 0
        while at < directory.count {
            guard at + 46 <= directory.count, number(directory, at, 4) == 0x02014b50 else { throw broken }
            let nameLength = Int(number(directory, at + 28, 2)), extraLength = Int(number(directory, at + 30, 2))
            let nameStart = at + 46, extraStart = nameStart + nameLength, next = extraStart + extraLength + Int(number(directory, at + 32, 2))
            guard next <= directory.count else { throw broken }
            directory[at + 5] = 0                                                   // 標成 DOS／Windows 建立
            for i in 1..<4 { directory[at + 38 + i] = 0 }                           // 只留 DOS 屬性

            let placeholder = Array(directory[nameStart..<extraStart]), isFolder = placeholder.last == UInt8(ascii: "/")
            if var name = names[String(decoding: isFolder ? Array(placeholder.dropLast()) : placeholder, as: UTF8.self)] {
                if isFolder { name.append(UInt8(ascii: "/")) }
                guard name.count == nameLength else { throw broken }
                var local = number(directory, at + 42, 4)
                if local == 0xFFFF_FFFF {
                    var i = extraStart
                    while i + 4 <= extraStart + extraLength, number(directory, i, 2) != 1 { i += 4 + Int(number(directory, i + 2, 2)) }
                    let skip = [at + 20, at + 24].filter { number(directory, $0, 4) == 0xFFFF_FFFF }.count * 8
                    guard i + 4 + skip + 8 <= extraStart + extraLength else { throw broken }
                    local = number(directory, i + 4 + skip, 8)
                }
                let header = try read(local, 30 + nameLength)
                guard number(header, 0, 4) == 0x04034b50, Int(number(header, 26, 2)) == nameLength, Array(header[30...]) == placeholder else { throw broken }
                try handle.seek(toOffset: local + 30)
                try handle.write(contentsOf: Data(name))
                directory.replaceSubrange(nameStart..<extraStart, with: name)
            }
            at = next
        }
        try handle.seek(toOffset: start)
        try handle.write(contentsOf: Data(directory))
    }
}
