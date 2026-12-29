import AppKit

/// 使用者的設定；改了立刻存。
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    enum OpenAction: String, CaseIterable { case extract, browse }
    enum Destination: String, CaseIterable { case beside, folder, ask }
    enum AfterExtract: String, CaseIterable { case keep, ask, trash }

    private let defaults: UserDefaults

    /// 在 Finder 按兩下壓縮檔時。
    @Published var openAction: OpenAction { didSet { defaults.set(openAction.rawValue, forKey: "openAction") } }
    @Published var destination: Destination { didSet { defaults.set(destination.rawValue, forKey: "destination") } }
    @Published var folder: URL { didSet { defaults.set(folder.path, forKey: "destinationFolder") } }
    /// 全部成功之後，原本的壓縮檔要怎麼處理。
    @Published var afterExtract: AfterExtract { didSet { defaults.set(afterExtract.rawValue, forKey: "afterExtract") } }
    @Published var revealsResult: Bool { didSet { defaults.set(revealsResult, forKey: "revealsResult") } }
    @Published var showsPreview: Bool { didSet { defaults.set(showsPreview, forKey: "showsPreview") } }
    /// 壓縮檔內容用大圖示顯示。
    @Published var showsIcons: Bool { didSet { defaults.set(showsIcons, forKey: "showsIcons") } }
    /// 在選單列顯示檔案盒；開著時關掉所有視窗也不會結束。
    @Published var showsShelf: Bool { didSet { defaults.set(showsShelf, forKey: "showsShelf") } }
    var didOnboard: Bool { didSet { defaults.set(didOnboard, forKey: "didOnboard") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func value<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String { defaults.string(forKey: key).flatMap(T.init) ?? fallback }
        openAction = value("openAction", .extract)
        destination = value("destination", .beside)
        folder = defaults.string(forKey: "destinationFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        afterExtract = value("afterExtract", .keep)
        revealsResult = defaults.object(forKey: "revealsResult") as? Bool ?? true
        showsPreview = defaults.bool(forKey: "showsPreview")
        showsIcons = defaults.bool(forKey: "showsIcons")
        showsShelf = defaults.bool(forKey: "showsShelf")
        didOnboard = defaults.bool(forKey: "didOnboard")
    }

    /// 解壓縮要放的資料夾；選了「每次詢問」而使用者按取消時是 nil。
    func extractFolder(for archive: URL) -> URL? {
        switch destination {
        case .beside: return archive.deletingLastPathComponent()
        case .folder: return folder
        case .ask: return Self.chooseFolder(startingAt: archive.deletingLastPathComponent(), prompt: loc("解壓縮到這裡"))
        }
    }

    static func chooseFolder(startingAt folder: URL, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = prompt
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }
}
