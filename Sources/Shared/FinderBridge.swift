import AppKit

/// Finder 擴充功能和主程式之間的約定。擴充功能在沙盒裡，不能自己處理檔案，
/// 所以把路徑放在專用的剪貼板，再用網址叫醒主程式。
/// 網址本身不帶路徑：網頁也能打開這個網址，但沒辦法寫入剪貼板，就指定不了檔案。
enum FinderBridge {
    enum Action: String { case extract, browse, zip, compress, windows, preset }

    static let scheme = "smallzip"
    private static let host = "finder"
    private static var pasteboard: NSPasteboard { NSPasteboard(name: .init("net.yuchenhome.smallzip.finder")) }
    private static let type = NSPasteboard.PasteboardType("net.yuchenhome.smallzip.paths")
    private static let presetType = NSPasteboard.PasteboardType("net.yuchenhome.smallzip.preset")

    /// JAR、CBZ、CBR、EPUB 也打得開，但它們平常是拿來用的檔案，不當成壓縮檔；要看內容時從「打開」或「打開檔案的應用程式」選小壓縮。
    static let archiveExtensions: Set<String> = ["zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "zst", "tzst", "lzh", "lha", "cab", "iso", "001", "zipx", "cpio", "wim", "lzma", "taz", "z"]
    static func isArchive(_ url: URL) -> Bool { archiveExtensions.contains(url.pathExtension.lowercased()) && !url.hasDirectoryPath }

    static func send(_ action: Action, _ files: [URL], preset: String? = nil) {
        put(files, preset: preset)
        NSWorkspace.shared.open(URL(string: "\(scheme)://\(host)/\(action.rawValue)")!)
    }

    static func put(_ files: [URL], preset: String?) {
        let board = pasteboard
        board.clearContents()
        board.setPropertyList(files.map(\.path), forType: type)
        if let preset { board.setString(preset, forType: presetType) }
    }

    /// 主程式收到網址後取出檔案，只能取一次。
    static func receive(_ url: URL) -> (action: Action, files: [URL], preset: String?)? {
        guard url.scheme == scheme, url.host == host, let action = Action(rawValue: url.lastPathComponent) else { return nil }
        let board = pasteboard, paths = board.propertyList(forType: type) as? [String] ?? [], preset = board.string(forType: presetType)
        board.clearContents()
        let files = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        return files.isEmpty ? nil : (action, files, preset)
    }
}
