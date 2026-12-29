import Foundation

/// 壓縮檔裡的檔案或資料夾（檔名已解碼）。建好之後不再變動，可以在背景執行緒讀。
final class ArchiveNode: @unchecked Sendable {
    let name: String
    let rawName: String
    let isFolder: Bool
    weak var parent: ArchiveNode?
    fileprivate(set) var children: [ArchiveNode] = []
    fileprivate(set) var size: Int64 = 0
    fileprivate(set) var fileCount = 0
    fileprivate(set) var modified = ""
    fileprivate(set) var isEncrypted = false
    fileprivate var rawPaths: [String] = []
    fileprivate var folders: [String: ArchiveNode] = [:]
    /// 同一個資料夾在壓縮檔裡的其他寫法，例如部分項目用 Big5、部分用 UTF-8。
    fileprivate(set) var otherRawNames: Set<String> = []

    init(name: String, rawName: String, isFolder: Bool, parent: ArchiveNode?) {
        self.name = name; self.rawName = rawName; self.isFolder = isFolder; self.parent = parent
    }

    /// 自己和底下所有項目在壓縮檔裡的路徑。
    var allRawPaths: [String] { rawPaths + children.flatMap(\.allRawPaths) }

    /// 只有自己的路徑；沒有另外記錄的資料夾是空的。
    var rawPathsHere: [String] { rawPaths }

    /// 從最上層到自己（不含根）。
    var ancestry: [ArchiveNode] { parent.map { $0.ancestry + [self] } ?? [] }

    /// 底下名稱含有這段文字的所有項目，不分大小寫。
    func search(_ text: String) -> [ArchiveNode] {
        children.flatMap { ($0.name.localizedStandardContains(text) ? [$0] : []) + $0.search(text) }
    }

    /// 拿掉已經包含在另一個選取資料夾裡的項目，避免同一個檔案解兩次。
    static func outermost(_ nodes: [ArchiveNode]) -> [ArchiveNode] {
        let chosen = Set(nodes.map(ObjectIdentifier.init))
        return nodes.filter { !$0.ancestry.dropLast().contains { chosen.contains(ObjectIdentifier($0)) } }
    }

    /// 解出來時用的名稱。來自不同資料夾的同名檔案加上編號（搜尋結果一次選好幾個時）。
    static func outputNames(_ nodes: [ArchiveNode]) -> [String] {
        guard nodes.contains(where: { $0.parent !== nodes[0].parent }) else { return nodes.map(\.name) }
        var used = Set<String>()
        return nodes.map { node in
            var name = node.name, number = 2
            while !used.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                let ext = (node.name as NSString).pathExtension, stem = (node.name as NSString).deletingPathExtension
                name = "\(stem) \(number)" + (ext.isEmpty ? "" : ".\(ext)")
                number += 1
            }
            return name
        }
    }
}

struct ArchiveTree {
    let root = ArchiveNode(name: "", rawName: "", isFolder: true, parent: nil)
    let encoding: NameEncoding
    /// 磁碟上的原始名稱 → 正確名稱；只記需要改名的。
    private(set) var renames: [String: String] = [:]
    /// 沒列出來的 macOS 輔助檔案數。
    private(set) var hiddenCount = 0

    static let junk = ["__MACOSX", ".DS_Store"]

    /// 需要判斷編碼的檔名片段（沒有標示 UTF-8、又含有非英文字）。
    static func undeclaredNames(_ entries: [ArchiveEntry]) -> [String] {
        entries.filter { !$0.isMarkedUTF8 && !$0.rawPath.utf8.allSatisfy { $0 < 0x80 } }.map(\.rawPath)
    }

    static func components(_ rawPath: String) -> [String] {
        // 和 7zz 解壓時的處理一致：拿掉開頭的 /、「.」和「..」。
        rawPath.split(separator: "/").map(String.init).filter { $0 != "." && $0 != ".." }
    }

    init(_ entries: [ArchiveEntry], encoding: NameEncoding) {
        self.encoding = encoding
        var decoded: [String: String] = [:]
        // Mac 打包的 TAR 會替每個檔案多放一個「._檔名」；有對應的檔案才算附屬檔。
        let paths = entries.contains { $0.rawPath.contains("._") } ? Set(entries.map { Self.components($0.rawPath) }) : []
        for entry in entries {
            let raw = Self.components(entry.rawPath)
            guard let last = raw.last else { continue }
            if !paths.isEmpty, last.hasPrefix("._"), !entry.isFolder, paths.contains(raw.dropLast() + [String(last.dropFirst(2))]) { hiddenCount += 1; continue }
            if last == "._." { hiddenCount += 1; continue }   // 最外層資料夾自己的附屬檔
            if raw.contains(where: Self.junk.contains) { if !entry.isFolder { hiddenCount += 1 }; continue }
            let names = raw.map { part -> String in
                if entry.isMarkedUTF8 { return part }
                if let known = decoded[part] { return known }
                let name = encoding.reinterpret(part)
                decoded[part] = name
                return name
            }
            var node = root
            for (index, name) in names.enumerated() {
                let isLast = index == names.count - 1
                if isLast, !entry.isFolder {
                    let file = ArchiveNode(name: name, rawName: raw[index], isFolder: false, parent: node)
                    file.size = entry.size; file.modified = entry.modified; file.isEncrypted = entry.isEncrypted
                    file.fileCount = 1; file.rawPaths = [entry.rawPath]
                    node.children.append(file)
                    var up: ArchiveNode? = node
                    while let folder = up { folder.size += entry.size; folder.fileCount += 1; if entry.isEncrypted { folder.isEncrypted = true }; up = folder.parent }
                } else {
                    let folder = node.folders[name] ?? {
                        let new = ArchiveNode(name: name, rawName: raw[index], isFolder: true, parent: node)
                        node.folders[name] = new
                        node.children.append(new)
                        return new
                    }()
                    if folder.rawName != raw[index] { folder.otherRawNames.insert(raw[index]) }
                    if isLast { folder.modified = entry.modified; folder.rawPaths.append(entry.rawPath) }
                    node = folder
                }
            }
        }
        renames = decoded.filter { !$0.key.unicodeScalars.elementsEqual($0.value.unicodeScalars) }
    }

    /// 磁碟上的一個名稱應該改成什麼。
    func correctedName(_ onDisk: String) -> String {
        renames[onDisk] ?? (NameEncoding.hasEscapes(onDisk) ? encoding.reinterpret(onDisk) : onDisk)
    }

    /// 錯誤訊息裡的路徑也換成看得懂的檔名。
    func readable(_ message: String) -> String {
        guard NameEncoding.hasEscapes(message) else { return message }
        return message.components(separatedBy: "/").map(correctedName).joined(separator: "/")
    }
}
