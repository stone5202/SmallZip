import AppKit

/// Finder 右鍵「服務」裡的項目；名稱與檔案類型寫在 Info.plist 的 NSServices。
@MainActor
final class FinderServices: NSObject, ObservableObject {
    static let shared = FinderServices()
    /// 正在讀取、還沒變成工作或視窗的壓縮檔；這段時間 App 不能自動結束。
    private(set) var pending: [ArchiveModel] = []
    private(set) var isPreparing = false
    @Published private(set) var asking: [(model: ArchiveModel, reason: ArchiveModel.PasswordReason)] = []
    private var passwordWindow: NSWindow?
    var isBusy: Bool { !pending.isEmpty || isPreparing || !asking.isEmpty || ShortcutWork.running > 0 || ArchiveModel.guessing > 0 }

    func register() { NSRegisterServicesProvider(self, "SmallZip") }

    private func files(_ pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// 不開視窗直接解到旁邊；要密碼或打不開時才顯示視窗。
    @objc func extractHere(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) { extract(files(pasteboard)) { $0.deletingLastPathComponent() } }

    /// 打開建立視窗，讓使用者挑設定。
    @objc func compress(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = files(pasteboard)
        if !urls.isEmpty { AppDelegate.shared.showCompress(urls) }
    }

    @objc func compressForWindows(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) { compressNow(files(pasteboard), .windows) }

    /// 從右鍵第一層的選單（Finder 擴充功能）來的。
    func perform(_ action: FinderBridge.Action, _ files: [URL], preset: String? = nil) {
        switch action {
        case .extract: extract(files) { $0.deletingLastPathComponent() }
        case .browse: AppDelegate.shared.open(files)
        case .zip: compressNow(files, .share)
        case .windows: compressNow(files, .windows)
        case .compress: AppDelegate.shared.showCompress(files)
        case .preset:
            // 卡片剛被刪掉時改成開視窗，讓使用者自己選。
            if let card = PresetStore.shared.all.first(where: { $0.id == preset }) { compressNow(files, card) } else { AppDelegate.shared.showCompress(files) }
        }
    }

    /// 不開視窗，用固定的卡片直接壓縮到旁邊。
    private func compressNow(_ urls: [URL], _ preset: Preset) {
        guard let first = urls.first else { return }
        isPreparing = true
        var options = preset.options
        options.separate = options.separate && urls.count > 1
        let request = CompressRequest(items: urls, destination: first.deletingLastPathComponent(), name: Compressor.defaultName(for: urls),
                                      options: options, password: nil)
        CompressModel.confirmAndRun(request) { [weak self] started in
            self?.isPreparing = false
            if !started { AppDelegate.shared.quitIfIdle() }
        }
    }

    /// 不開視窗直接解壓縮；destination 是每個壓縮檔要放的資料夾。
    func extract(_ urls: [URL], destination: (URL) -> URL) {
        for url in urls {
            let folder = destination(url)
            let model = ArchiveModel(url: url)
            pending.append(model)
            model.preferredFolder = folder
            model.onNeedPassword = { [weak self, weak model] reason in if let self, let model { self.ask(model, reason) } }
            model.onSettled = { [weak self, weak model] in
                guard let self, let model, model.state != .loading else { return }   // 還在等密碼
                model.onSettled = nil
                if model.state == .ready, model.encodingChoices.isEmpty { model.extract(nil) } else {
                    // 打不開，或檔名編碼沒有把握：開視窗讓使用者看。
                    model.onNeedPassword = nil
                    AppDelegate.shared.showArchive(model)
                }
                self.pending.removeAll { $0 === model }
            }
        }
    }

    // MARK: 密碼

    /// 一次只問一個；其他等著的可以一起套用。
    private func ask(_ model: ArchiveModel, _ reason: ArchiveModel.PasswordReason) {
        asking.append((model, reason))
        askNext()
    }

    private func askNext() {
        guard passwordWindow == nil, let next = asking.first else { return }
        passwordWindow = AppDelegate.shared.showPassword(PasswordSheet(name: next.model.url.lastPathComponent, isRetry: next.reason == .wrong, queue: self,
                                                                      submit: { [weak self] in self?.answer($0, all: $1, remember: $2) }, cancel: { [weak self] in self?.answer(nil, all: $0) }))
    }

    /// password 是 nil 時表示取消。密碼不對的會再排進來重新詢問。
    func answer(_ password: String?, all: Bool, remember: Bool = false) {
        guard !asking.isEmpty else { return }
        let answered = all ? asking : [asking[0]]
        asking.removeFirst(answered.count)
        passwordWindow?.orderOut(nil)
        passwordWindow = nil
        for (index, (model, _)) in answered.enumerated() {
            if let password { model.submit(password: password, remember: remember && index == 0) } else {
                model.onSettled = nil
                model.cancelPassword()
                pending.removeAll { $0 === model }
            }
        }
        askNext()
        if password == nil { AppDelegate.shared.quitIfIdle() }
    }
}
