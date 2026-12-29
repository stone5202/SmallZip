import Foundation

enum ArchiveError: LocalizedError, Equatable {
    case engineMissing
    case needPassword
    case wrongPassword
    case cancelled
    case noSpace(need: Int64, free: Int64)
    case notWritable(folder: String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .engineMissing: return loc("App 裡的解壓縮引擎不見了，請重新安裝小壓縮。")
        case .needPassword: return loc("這個壓縮檔需要密碼。")
        case .wrongPassword: return loc("密碼不對，或加密的內容已損壞。")
        case .cancelled: return loc("已取消。")
        case .noSpace(let need, let free):
            return loc("空間不夠：解開後需要 \(formatBytes(need))，這個磁碟只剩 \(formatBytes(free))。")
        case .notWritable(let folder): return loc("「\(folder)」不能寫入，請選別的位置。")
        case .failed(let message): return message
        }
    }
}

func formatBytes(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

/// 取消時結束正在執行的 7zz。
final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [Process] = []
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func attach(_ process: Process) {
        lock.withLock {
            processes.append(process)
            if cancelled { process.terminate() }
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            processes.filter(\.isRunning).forEach { $0.terminate() }
        }
    }
}

/// 壓縮檔裡的一筆資料；rawPath 是 7zz 輸出的原樣（檔名可能還沒解碼）。
struct ArchiveEntry {
    var rawPath = ""
    var isFolder = false
    var size: Int64 = 0
    var modified = ""
    var isEncrypted = false
    var isMarkedUTF8 = false
    var method = ""
}

struct ArchiveListing {
    var type = ""
    var entries: [ArchiveEntry] = []
    /// 檔案本身有損壞，但還讀得到部分內容。
    var warnings: [String] = []
    /// .tar.gz 這類：先解外層，再直接把 tar 接給第二個 7zz 讀。
    var isCompressedTar = false
    /// 連檔名都加密，沒有密碼看不到內容（7z）。
    var hidesNames = false
    /// Mac 內建的 tar 用的 PAX 格式；引擎讀得到，但不能修改。
    var isPAX = false
}

/// 呼叫 App 內附的 7zz。這裡的函式都會等到結束才返回，要在背景執行緒呼叫。
struct SevenZip {
    let executable: URL

    static func bundled() throws -> SevenZip {
        guard let url = Bundle.main.url(forResource: "7zz", withExtension: nil) else { throw ArchiveError.engineMissing }
        return SevenZip(executable: url)
    }

    struct Output {
        var stdout: [UInt8] = []
        var errors: [String] = []
        var status: Int32 = 0
    }

    // MARK: 讀取內容

    func list(_ archive: URL, password: String?, token: CancelToken) throws -> ArchiveListing {
        let arguments = ["l", "-slt", "-spd", "-sccUTF-8", "--", archive.path]
        let output = try run([arguments], password: password, token: token)
        var listing = Self.parse(output.stdout)
        if listing.entries.isEmpty, output.status != 0 {
            let isVolume = archive.lastPathComponent.range(of: #"\.\d{3}$"#, options: .regularExpression) != nil
            throw Self.error(from: output.errors, fallback: isVolume
                ? loc("分卷打不開：請把所有分卷（.001、.002…）放在同一個資料夾，再打開 .001。")
                : loc("打不開這個檔案。它可能不是壓縮檔，或已經損壞。"))
        }
        if password != nil, listing.type == "7z" {
            do { _ = try run([arguments], password: nil, token: token) } catch ArchiveError.needPassword { listing.hidesNames = true }
        }
        // .Z、.lzma 這類單一檔案的格式不記檔名，照 7zz 的規則用壓縮檔的名稱去掉副檔名。
        if listing.entries.isEmpty, output.status == 0, Self.streamTypes.contains(listing.type) {
            var entry = ArchiveEntry(rawPath: archive.deletingPathExtension().lastPathComponent)
            entry.isMarkedUTF8 = true
            listing.entries = [entry]
        }
        if Self.isCompressedTar(archive, listing) {
            let inner = try run([Self.unwrap(archive), ["l", "-slt", "-si", "-ttar", "-sccUTF-8"]], password: nil, token: token)
            var tar = Self.parse(inner.stdout)
            guard !tar.entries.isEmpty || inner.status == 0 else {
                throw Self.error(from: inner.errors, fallback: loc("壓縮檔裡的 TAR 讀不出來，檔案可能已損壞。"))
            }
            tar.type = "tar." + listing.type
            tar.isCompressedTar = true
            if inner.status != 0 { tar.warnings = inner.errors.isEmpty ? [loc("檔案不完整")] : inner.errors }
            return tar
        }
        if output.status != 0 { listing.warnings = output.errors.isEmpty ? [loc("檔案不完整")] : output.errors }
        return listing
    }

    private static func unwrap(_ archive: URL) -> [String] { ["x", "-so", "-spd", "-bsp2", "--", archive.path] }

    /// 只壓縮一個檔案的格式。
    private static let streamTypes: Set<String> = ["gzip", "bzip2", "xz", "zstd", "lzma", "lzma86", "Z"]

    private static func isCompressedTar(_ archive: URL, _ listing: ArchiveListing) -> Bool {
        guard streamTypes.contains(listing.type), listing.entries.count <= 1 else { return false }
        let name = archive.lastPathComponent.lowercased()
        return (listing.entries.first?.rawPath.lowercased().hasSuffix(".tar") ?? false)
            || name.range(of: #"\.(tar\.[a-z0-9]+|tgz|tbz2?|txz|tzst|taz)$"#, options: .regularExpression) != nil
    }

    static func parse(_ bytes: [UInt8]) -> ArchiveListing {
        var listing = ArchiveListing()
        var inEntries = false, inBlock = false
        var current: ArchiveEntry?
        for line in bytes.split(separator: 10, omittingEmptySubsequences: false) {
            let text = String(decoding: line, as: UTF8.self)
            // 多行的註解會用大括號包起來，整段略過。
            if inBlock { if text == "}" { inBlock = false }; continue }
            if text == "{" { inBlock = true; continue }
            if !inEntries {
                if text == "----------" { inEntries = true }
                else if text.hasPrefix("Type = ") { listing.type = String(text.dropFirst(7)) }
                else if text.hasPrefix("Characteristics = ") { listing.isPAX = text.contains(" PAX") }
                continue
            }
            guard let mark = text.range(of: " = ") else {
                if text.isEmpty, let entry = current { listing.entries.append(entry); current = nil }
                continue
            }
            let key = text[..<mark.lowerBound], value = String(text[mark.upperBound...])
            if key == "Path", current == nil { current = ArchiveEntry(rawPath: value); continue }
            switch key {
            case "Folder": if value == "+" { current?.isFolder = true }
            case "Attributes": if value.hasPrefix("D") { current?.isFolder = true }
            case "Size": current?.size = Int64(value) ?? 0
            case "Modified": current?.modified = String(value.prefix(16))
            case "Encrypted": current?.isEncrypted = value == "+"
            case "Method": current?.method = value
            case "Characteristics": current?.isMarkedUTF8 = value.contains("UTF8")
            default: break
            }
        }
        if let entry = current { listing.entries.append(entry) }
        return listing
    }

    // MARK: 解壓縮

    /// 解到 folder（要是空的）。paths 是 nil 時解全部；回傳 7zz 回報的問題。
    func extract(_ archive: URL, compressedTar: Bool, paths: [String]?, excluding: [String], to folder: URL,
                 password: String?, token: CancelToken, progress: @escaping (Double) -> Void) throws -> [String] {
        var options = ["x", "-y", "-aou", "-spd", "-snl", "-bso0", "-o" + folder.path]
        options += excluding.map { "-xr!" + $0 }
        var listFile: URL?
        defer { if let listFile { try? FileManager.default.removeItem(at: listFile) } }
        if let paths {
            let url = try Self.listFile(paths)
            listFile = url
            options += ["-scsUTF-8", "-i@" + url.path]
        }
        let commands = compressedTar
            ? [Self.unwrap(archive), options + ["-bsp0", "-si", "-ttar"]]
            : [options + ["-bsp1", "--", archive.path]]
        let output = try run(commands, password: password, token: token, progress: progress)
        if output.status == 0 { return [] }
        let problem = Self.error(from: output.errors, fallback: loc("解壓縮沒有完成。"))
        if problem == .wrongPassword || problem == .needPassword { throw ArchiveError.wrongPassword }
        return output.errors.isEmpty ? [loc("解壓縮引擎回報錯誤（代碼 \(output.status)）")] : output.errors
    }

    /// 不解出來，只檢查內容有沒有損壞；回傳有問題的項目。
    func test(_ archive: URL, compressedTar: Bool, password: String?, token: CancelToken, progress: @escaping (Double) -> Void) throws -> [String] {
        let commands = compressedTar ? [Self.unwrap(archive), ["t", "-bso0", "-bsp0", "-si", "-ttar"]] : [["t", "-bso0", "-bsp1", "-spd", "--", archive.path]]
        let output = try run(commands, password: password, token: token, progress: progress)
        if output.status == 0 { return [] }
        if Self.error(from: output.errors, fallback: "") == .wrongPassword { throw ArchiveError.wrongPassword }
        return output.errors.isEmpty ? [loc("解壓縮引擎回報錯誤（代碼 \(output.status)）")] : output.errors
    }

    // MARK: 執行

    /// 路徑寫在清單檔裡交給引擎，一行一個；檔名本身有換行就沒辦法表示，先擋下來說清楚。
    static func listFile(_ lines: [String]) throws -> URL {
        // Finder 的自訂圖示檔就叫「Icon\r」，很常見，也不是使用者的資料，不為了它停下來。
        if let bad = lines.first(where: { !$0.hasSuffix("Icon\r") && $0.unicodeScalars.contains { $0 == "\n" || $0 == "\r" } }) {
            let name = (bad as NSString).lastPathComponent.split(whereSeparator: \.isNewline).joined(separator: " ")
            throw ArchiveError.failed(loc("「\(name)」的檔名裡有換行，沒辦法單獨處理。請先改名，或改用「全部解壓縮」。"))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("small-zip-\(UUID().uuidString).txt")
        try Data(lines.joined(separator: "\n").utf8).write(to: url)
        return url
    }

    static func error(from errors: [String], fallback: String) -> ArchiveError {
        let text = errors.joined(separator: "\n")
        if text.contains("Wrong password") || text.contains("encrypted archive") { return .wrongPassword }
        if text.contains("Missing volume") { return .failed(loc("分卷不齊：請把所有分卷放在同一個資料夾再打開。")) }
        if text.contains("No space left") { return .failed(loc("磁碟空間不夠。")) }
        return .failed(fallback)
    }

    /// 一個指令，或兩個指令接在一起（前一個的輸出接到後一個）。
    func run(_ commands: [[String]], password: String?, token: CancelToken, workingFolder: URL? = nil, progress: ((Double) -> Void)? = nil) throws -> Output {
        if token.isCancelled { throw ArchiveError.cancelled }
        let processes = commands.map { arguments -> Process in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = workingFolder ?? FileManager.default.temporaryDirectory
            return process
        }
        let input = Pipe(), result = Pipe()
        processes.first?.standardInput = input
        if processes.count == 2 {
            let link = Pipe()
            processes[0].standardOutput = link
            processes[1].standardInput = link
        }
        processes.last?.standardOutput = result

        let group = DispatchGroup(), lock = NSLock()
        var errorTexts = [String](repeating: "", count: processes.count)
        for (index, process) in processes.enumerated() {
            let pipe = Pipe()
            process.standardError = pipe
            do { try process.run() } catch {
                token.cancel()
                throw ArchiveError.failed(loc("解壓縮引擎無法啟動：\(error.localizedDescription)"))
            }
            token.attach(process)
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let bytes = Self.read(pipe.fileHandleForReading, keep: true, progress: processes.count == 2 && index == 0 ? progress : nil)
                lock.withLock { errorTexts[index] = String(decoding: bytes, as: UTF8.self) }
                group.leave()
            }
        }
        // 密碼從標準輸入送，不放在命令列參數（別的程式看得到）。沒有密碼時直接關閉，7zz 才不會停著等。
        if let password { try? input.fileHandleForWriting.write(contentsOf: Data((password + "\n").utf8)) }
        try? input.fileHandleForWriting.close()

        var output = Output()
        output.stdout = Self.read(result.fileHandleForReading, keep: progress == nil, progress: processes.count == 1 ? progress : nil)
        group.wait()
        processes.forEach { $0.waitUntilExit() }
        if token.isCancelled { throw ArchiveError.cancelled }

        output.status = processes.map(\.terminationStatus).max() ?? 0
        output.errors = lock.withLock { errorTexts }.flatMap(Self.errorLines)
        // 需要密碼卻沒給：7zz 讀不到輸入，會以 Break signaled 結束。
        if output.errors.contains("Break signaled") { throw ArchiveError.needPassword }
        return output
    }

    private static func read(_ handle: FileHandle, keep: Bool, progress: ((Double) -> Void)?) -> [UInt8] {
        var all: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 65536)
        // 用系統的 read：FileHandle.read(upToCount:) 會等到讀滿才返回，進度就不會動。
        while true {
            let count = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            if keep { all.append(contentsOf: buffer[0..<count]) }
            if let progress, let percent = lastPercent(Array(buffer[0..<count])) { progress(percent) }
        }
        return all
    }

    /// 進度輸出像「 45% 12 - 檔名」，用倒退字元覆寫；取這一段最後一個百分比。
    static func lastPercent(_ bytes: [UInt8]) -> Double? {
        guard let sign = bytes.lastIndex(of: UInt8(ascii: "%")) else { return nil }
        var digits: [UInt8] = [], i = sign
        while i > 0, (48...57).contains(bytes[i - 1]), digits.count < 3 { i -= 1; digits.insert(bytes[i], at: 0) }
        guard let value = Int(String(decoding: digits, as: UTF8.self)), value <= 100 else { return nil }
        return Double(value) / 100
    }

    private static func errorLines(_ text: String) -> [String] {
        var lines: [String] = []
        let pieces = text.split { $0 == "\n" || $0 == "\r" || $0 == "\u{8}" }.map { $0.trimmingCharacters(in: .whitespaces) }
        for piece in pieces where !piece.isEmpty && !piece.hasPrefix("Enter password") && piece.range(of: #"^\d+%"#, options: .regularExpression) == nil {
            let line = piece.hasPrefix("ERROR: ") ? String(piece.dropFirst(7)) : piece
            if line != "ERRORS:", line != "0M Scan", !lines.contains(line) { lines.append(line) }
        }
        return lines
    }
}
