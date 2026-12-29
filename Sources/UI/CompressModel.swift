import AppKit
import SwiftUI

/// 一張用途卡片。
struct Preset: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var note: String
    var options: CompressOptions

    static let share = Preset(id: "share", name: loc("一般分享"), note: loc("ZIP，大家都打得開"), options: .init())
    static let windows = Preset(id: "windows", name: loc("給 Windows"), note: loc("中文檔名不亂碼"), options: .init(forWindows: true))
    static let small = Preset(id: "small", name: loc("盡可能小"), note: loc("7z，對方要有 7-Zip"), options: .init(format: .sevenZip, strength: 4))
    static let builtIn = [share, windows, small]

    var isBuiltIn: Bool { Self.builtIn.contains { $0.id == id } }
    var symbol: String { switch id { case "share": return "person.2.fill"; case "windows": return "pc"; case "small": return "leaf.fill"; default: return "star.fill" } }
    var color: Color { switch id { case "share": return .blue; case "windows": return .indigo; case "small": return .green; default: return .orange } }
}

/// 使用者自己存的卡片和預設卡片。
@MainActor
final class PresetStore: ObservableObject {
    static let shared = PresetStore()
    private let defaults: UserDefaults

    @Published private(set) var custom: [Preset]
    @Published var defaultID: String { didSet { defaults.set(defaultID, forKey: "defaultPreset") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        custom = defaults.data(forKey: "presets").flatMap { try? JSONDecoder().decode([Preset].self, from: $0) } ?? []
        defaultID = defaults.string(forKey: "defaultPreset") ?? Preset.share.id
        // 說明照目前的介面語言重寫，不用存檔時的。
        for index in custom.indices { custom[index].note = Self.describe(custom[index].options) }
    }

    var all: [Preset] { Preset.builtIn + custom }
    var defaultPreset: Preset { all.first { $0.id == defaultID } ?? .share }

    func add(name: String, options: CompressOptions) -> Preset {
        let preset = Preset(id: UUID().uuidString, name: name, note: Self.describe(options), options: options)
        custom.append(preset)
        save()
        return preset
    }

    func update(_ id: String, name: String? = nil, options: CompressOptions) {
        guard let index = custom.firstIndex(where: { $0.id == id }) else { return }
        if let name { custom[index].name = name }
        custom[index].options = options
        custom[index].note = Self.describe(options)
        save()
    }

    func remove(_ id: String) {
        custom.removeAll { $0.id == id }
        if defaultID == id { defaultID = Preset.share.id }
        save()
    }

    private func save() { defaults.set(try? JSONEncoder().encode(custom), forKey: "presets") }

    static func describe(_ options: CompressOptions) -> String {
        ([options.format.title] + (options.usesStrength ? [CompressOptions.strengthTitles[options.strength]] : [])
            + (options.forWindows ? [loc("給 Windows")] : []) + (options.separate ? [loc("各自壓縮")] : []) + (options.appendDate ? [loc("加日期")] : [])
            + (options.splits ? [loc("分卷 \(options.splitSize) MB")] : []) + (options.excludes.isEmpty ? [] : [loc("排除檔案")])).joined(separator: loc("、"))
    }
}

/// 建立壓縮檔視窗的狀態。
@MainActor
final class CompressModel: ObservableObject {
    @Published private(set) var items: [URL] = []
    @Published private(set) var source: CompressSource?
    @Published private(set) var presetID: String
    @Published var options: CompressOptions { didSet { if options.excludes != oldValue.excludes { scanItems() } } }
    @Published var name = "" { didSet { if name != oldValue, !isSettingName { isNameEdited = true } } }
    @Published var destination: URL
    @Published var usesPassword = false
    @Published var password = ""
    @Published var passwordAgain = ""
    @Published var remembersPassword = false
    @Published private(set) var isChecking = false
    /// 開始壓縮後關閉視窗。
    var onStart: (() -> Void)?

    let store: PresetStore
    private var isNameEdited = false, isSettingName = false
    private var scan = CancelToken()

    init(_ urls: [URL], store: PresetStore? = nil) {
        self.store = store ?? .shared
        let preset = self.store.defaultPreset
        presetID = preset.id
        options = preset.options
        destination = urls.first?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser
        add(urls)
    }

    func close() { scan.cancel() }

    // MARK: 項目

    func add(_ urls: [URL]) {
        // 已經加入的項目、和已加入資料夾裡面的東西不重複放。
        for url in urls.map(\.standardizedFileURL) where !items.contains(where: { url.path == $0.path || url.path.hasPrefix($0.path + "/") }) {
            items.removeAll { $0.path.hasPrefix(url.path + "/") }
            items.append(url)
        }
        itemsChanged()
    }

    func remove(_ url: URL) { items.removeAll { $0 == url }; itemsChanged() }

    private func itemsChanged() {
        if !isNameEdited { isSettingName = true; name = Compressor.defaultName(for: items); isSettingName = false }
        scanItems()
    }

    private func scanItems() {
        scan.cancel()
        let token = CancelToken(), items = items, options = options
        scan = token
        source = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = CompressSource(items, options: options, token: token)
            DispatchQueue.main.async { if !token.isCancelled { self.source = result } }
        }
    }

    // MARK: 用途卡片

    var preset: Preset? { store.all.first { $0.id == presetID } }
    /// 這次改過設定；不會動到卡片，除非使用者另外儲存。
    var isModified: Bool { preset.map { $0.options != options } ?? true }

    func choose(_ preset: Preset) { presetID = preset.id; options = preset.options }
    func resetToPreset() { if let preset { options = preset.options } }
    func saveAsNew(_ name: String) { presetID = store.add(name: name, options: options).id }
    func updatePreset() { store.update(presetID, options: options) }
    func remove(_ preset: Preset) { store.remove(preset.id); if presetID == preset.id { choose(store.defaultPreset) } }

    // MARK: 開始

    var separates: Bool { options.separate && items.count > 1 }

    /// 不能開始的原因；nil 就是可以。
    var blocker: String? {
        if items.isEmpty { return loc("先加入要壓縮的檔案") }
        guard usesPassword, !options.format.isTar else { return nil }
        if password.isEmpty { return loc("請輸入密碼") }
        if !options.accepts(password: password) { return loc("ZIP 的密碼只能用英文、數字和符號") }
        if password != passwordAgain { return loc("兩次輸入的密碼不一樣") }
        return nil
    }

    var outputName: String { separates ? loc("\(items.count) 個壓縮檔") : Compressor.fileName(name, options: options) }

    func start() {
        guard blocker == nil, !isChecking else { return }
        var options = options
        options.separate = separates
        let request = CompressRequest(items: items, destination: destination, name: name, options: options, password: usesPassword && !options.format.isTar ? password : nil)
        isChecking = true
        let remembers = remembersPassword, name = outputName
        Self.confirmAndRun(request, totalSize: source?.totalSize) { [weak self] started in
            self?.isChecking = false
            if started { self?.onStart?() }
        } onDone: { urls in
            // 真的做好了才記住密碼。
            if remembers, let password = request.password { Task { await PasswordVault.shared.add(name: urls.count == 1 ? urls[0].lastPathComponent : name, password: password) } }
        }
    }

    /// 給 Windows 用的先檢查檔名，有要改名或略過的就讓使用者確認，再交給背景壓縮。
    static func confirmAndRun(_ request: CompressRequest, totalSize: Int64? = nil, completion: @escaping @MainActor (Bool) -> Void, onDone: (([URL]) -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let notes = Result { request.options.forWindows ? try WindowsPlan(request.items, options: request.options, token: CancelToken()).notes : [] }
            let size = totalSize ?? CompressSource(request.items, options: request.options, token: CancelToken()).totalSize
            DispatchQueue.main.async {
                switch notes {
                case .failure(let error):
                    NSApp.activate()
                    NSAlert(error: error).runModal()
                    completion(false)
                case .success(let notes):
                    if !notes.isEmpty {
                        let alert = NSAlert()
                        alert.messageText = loc("壓縮給 Windows 之前")
                        alert.informativeText = notes.joined(separator: "\n\n")
                        alert.addButton(withTitle: loc("繼續壓縮"))
                        alert.addButton(withTitle: loc("取消"))
                        NSApp.activate()
                        guard alert.runModal() == .alertFirstButtonReturn else { completion(false); return }
                    }
                    JobCenter.shared.compress(request, totalSize: size, onDone: onDone)
                    completion(true)
                }
            }
        }
    }
}
