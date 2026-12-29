import AppIntents
import AppKit
import UniformTypeIdentifiers

// 系統「捷徑」App 裡的動作。不開視窗，做好的檔案交給下一個動作。

struct ExtractIntent: AppIntent {
    static let title: LocalizedStringResource = "解壓縮檔案"
    static let description = IntentDescription("解開壓縮檔，交出裡面的檔案和資料夾。中文檔名會自動判斷編碼。")

    @Parameter(title: "壓縮檔") var archive: IntentFile
    @Parameter(title: "密碼") var password: String?

    static var parameterSummary: some ParameterSummary { Summary("解壓縮\(\.$archive)") { \.$password } }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let password = password.flatMap { $0.isEmpty ? nil : $0 }
        return .result(value: try await ShortcutWork.run([archive]) { files, folder, token in
            let engine = try SevenZip.bundled(), url = files[0]
            let listing = try engine.list(url, password: password, token: token)
            let tree = ArchiveTree(listing.entries, encoding: .detect(ArchiveTree.undeclaredNames(listing.entries)))
            let staged = try Extractor.extract(ExtractRequest(archive: url, listing: listing, tree: tree, selection: nil, password: password, destination: folder), engine: engine, token: token) { _ in }
            // 自動執行時沒有人看警告，不完整就當成失敗。
            if let problem = staged.problems.first { throw ArchiveError.failed(problem) }
            return try staged.deliver()
        })
    }
}

struct CompressIntent: AppIntent {
    enum Format: String, AppEnum {
        case zip, sevenZip
        static let typeDisplayRepresentation: TypeDisplayRepresentation = "格式"
        static let caseDisplayRepresentations: [Format: DisplayRepresentation] = [.zip: "ZIP", .sevenZip: "7z"]
    }

    static let title: LocalizedStringResource = "壓縮檔案"
    static let description = IntentDescription("把檔案和資料夾壓縮成一個壓縮檔。")

    @Parameter(title: "檔案") var files: [IntentFile]
    @Parameter(title: "格式", default: .zip) var format: Format
    @Parameter(title: "檔名") var name: String?
    @Parameter(title: "密碼") var password: String?

    static var parameterSummary: some ParameterSummary { Summary("把\(\.$files)壓縮成\(\.$format)") { \.$name; \.$password } }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: try await ShortcutWork.compress(files, name, CompressOptions(format: format == .zip ? .zip : .sevenZip), password))
    }
}

struct CompressForWindowsIntent: AppIntent {
    static let title: LocalizedStringResource = "壓縮給 Windows"
    static let description = IntentDescription("壓縮成 ZIP，在 Windows 解開時中文檔名不會亂碼，不能用的字元會自動換掉。")

    @Parameter(title: "檔案") var files: [IntentFile]
    @Parameter(title: "檔名") var name: String?

    static var parameterSummary: some ParameterSummary { Summary("把\(\.$files)壓縮給 Windows") { \.$name } }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: try await ShortcutWork.compress(files, name, CompressOptions(forWindows: true), nil))
    }
}

@MainActor
enum ShortcutWork {
    /// 正在執行的動作數；不是 0 時 App 不能自動結束。
    private(set) static var running = 0
    private static var tokens: [UUID: CancelToken] = [:]
    private static var whenIdle: (() -> Void)?

    /// 結束 App 前停下來，等暫存檔清乾淨再繼續。
    static func cancelAll(then finished: @escaping () -> Void) {
        tokens.values.forEach { $0.cancel() }
        if running == 0 { finished() } else { whenIdle = finished }
    }

    static func compress(_ files: [IntentFile], _ name: String?, _ options: CompressOptions, _ password: String?) async throws -> [IntentFile] {
        let password = password.flatMap { $0.isEmpty ? nil : $0 }
        if let password, !options.accepts(password: password) { throw ArchiveError.failed(loc("ZIP 的密碼只能用英文、數字和符號")) }
        guard !files.isEmpty else { throw ArchiveError.failed(loc("先加入要壓縮的檔案")) }
        return try await run(files) { urls, folder, token in
            let request = CompressRequest(items: urls, destination: folder, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? Compressor.defaultName(for: urls), options: options, password: password)
            let staged = try Compressor.compress(request, engine: .bundled(), token: token) { _ in }
            if let problem = staged.problems.first { throw ArchiveError.failed(problem) }
            return try staged.deliver()
        }
    }

    /// 在背景處理；成品放在暫存資料夾，由「捷徑」交給下一個動作，下次啟動 App 時清掉。
    static func run(_ files: [IntentFile], _ work: @escaping @Sendable ([URL], URL, CancelToken) throws -> [URL]) async throws -> [IntentFile] {
        let id = UUID(), token = CancelToken()
        running += 1
        tokens[id] = token
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "SmallZip")
        defer {
            running -= 1
            tokens[id] = nil
            ProcessInfo.processInfo.endActivity(activity)
            if running == 0, let done = whenIdle { whenIdle = nil; done() }
            // 等結果交出去再結束，不要留在 Dock。
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { AppDelegate.shared.quitIfIdle() }
        }
        let folder = try TemporaryFiles.newFolder(), input = try TemporaryFiles.newFolder()
        // 上一個動作交來的可能只有內容、沒有檔案，先寫出來。
        let urls = try files.map { file -> URL in
            if let url = file.fileURL { return url }
            let url = try Extractor.uniqueFolder(in: input, named: "input").appendingPathComponent((file.filename as NSString).lastPathComponent)
            try file.data.write(to: url)
            return url
        }
        let results = try await Task.detached(priority: .userInitiated) {
            let access = files.compactMap(\.fileURL).filter { $0.startAccessingSecurityScopedResource() }
            defer { access.forEach { $0.stopAccessingSecurityScopedResource() } }
            return try work(urls, folder, token)
        }.value
        return results.map { IntentFile(fileURL: $0, filename: $0.lastPathComponent, type: (try? $0.resourceValues(forKeys: [.contentTypeKey]))?.contentType) }
    }
}
