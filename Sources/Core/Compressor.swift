import Foundation

struct CompressOptions: Codable, Equatable {
    enum Format: String, Codable, CaseIterable { case zip, sevenZip, tar, tarGzip, tarBzip2, tarXz
        var title: String {
            switch self { case .zip: return "ZIP"; case .sevenZip: return "7z"; case .tar: return "TAR"; case .tarGzip: return "TAR.GZ"; case .tarBzip2: return "TAR.BZ2"; case .tarXz: return "TAR.XZ" }
        }
        var fileExtension: String { title.lowercased() }
        /// TAR 打包後再壓縮的格式；其他是 nil。
        var tarCompression: String? {
            switch self { case .tarGzip: return "gzip"; case .tarBzip2: return "bzip2"; case .tarXz: return "xz"; default: return nil }
        }
        /// 只有 ZIP 和 7z 有密碼與分卷。
        var isTar: Bool { self != .zip && self != .sevenZip }
    }
    enum Encryption: String, Codable, CaseIterable { case aes, zipCrypto }

    static let strengthTitles = [loc("不壓縮"), loc("較快"), loc("標準"), loc("較小"), loc("最小")]
    /// 分卷大小（MB）；0 是不分卷。25 是常見的郵件附件上限，4000 可以放進 FAT32 隨身碟。
    static let splitSizes = [0, 10, 25, 100, 700, 2000, 4000]

    var format = Format.zip
    var strength = 2
    var forWindows = false
    var separate = false
    var appendDate = false
    var encryption = Encryption.aes
    var splitSize = 0
    /// 不要放進去的檔名，用逗號分開，可以用 * 和 ?。
    var excludes = ""

    init(format: Format = .zip, strength: Int = 2, forWindows: Bool = false, separate: Bool = false, appendDate: Bool = false,
         encryption: Encryption = .aes, splitSize: Int = 0, excludes: String = "") {
        self.format = format; self.strength = strength; self.forWindows = forWindows; self.separate = separate
        self.appendDate = appendDate; self.encryption = encryption; self.splitSize = splitSize; self.excludes = excludes
    }

    /// 舊版存的卡片沒有新欄位，缺的用預設值，不能讓整份卡片讀不出來。
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? values.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        self.init(format: value(.format, .zip), strength: min(max(value(.strength, 2), 0), 4), forWindows: value(.forWindows, false), separate: value(.separate, false),
                  appendDate: value(.appendDate, false), encryption: value(.encryption, .aes), splitSize: value(.splitSize, 0), excludes: value(.excludes, ""))
    }

    var splits: Bool { splitSize > 0 && !format.isTar }
    var usesStrength: Bool { format != .tar }

    /// 7-Zip 建立 ZIP 時，密碼只接受英文、數字和符號。
    func accepts(password: String) -> Bool { format != .zip || password.utf8.allSatisfy { (0x20...0x7E).contains($0) } }

    /// 資料夾裡的這個名稱要不要排除。不分大小寫。
    var excludeFilter: (String) -> Bool {
        let patterns = excludes.components(separatedBy: CharacterSet(charactersIn: ",，、\n")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .map { $0.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[") }
        return { name in patterns.contains { fnmatch($0, name.precomposedStringWithCanonicalMapping, FNM_CASEFOLD) == 0 } }
    }
}

struct CompressRequest: @unchecked Sendable {
    let items: [URL]
    var destination: URL
    /// 不含副檔名；各自壓縮時不使用。
    let name: String
    let options: CompressOptions
    let password: String?
}

/// 來源的大小，以及要排除的 macOS 輔助檔。
struct CompressSource {
    var totalSize: Int64 = 0
    var fileCount = 0
    /// 不放進壓縮檔的路徑：「._檔名」（隨身碟、光碟上常見）和使用者排除的項目。
    var excluded: [String] = []

    /// 和「壓縮給Windows」快速動作略過的項目相同。
    private static let junk: Set<String> = [".DS_Store", "__MACOSX", ".Spotlight-V100", ".Trashes", ".fseventsd", ".TemporaryItems", "Icon\r"]
    static let junkNames = junk.sorted()
    static func isJunk(_ name: String) -> Bool { junk.contains(name) || name.hasPrefix("._") }

    init(_ items: [URL], options: CompressOptions, token: CancelToken) {
        let isExcluded = options.excludeFilter
        var queue = items.map { ($0, $0.lastPathComponent) }
        while let (url, path) = queue.popLast(), !token.isCancelled {
            // 使用者直接選的項目不套用排除規則，只看資料夾裡面的。
            if url.lastPathComponent.hasPrefix("._") || (path.contains("/") && isExcluded(url.lastPathComponent)) { excluded.append(path); continue }
            if Self.isJunk(url.lastPathComponent) { continue }
            var info = stat()
            guard lstat(url.path, &info) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFDIR {
                for name in (try? Extractor.names(in: url)) ?? [] { queue.append((url.appendingPathComponent(name), path + "/" + name)) }
            } else { totalSize += Int64(info.st_size); fileCount += 1 }
        }
    }
}

enum Compressor {
    /// 預設檔名：一個項目用它的名稱；多個先用名稱共同的開頭，再用所在資料夾的名稱，都不適合才用「壓縮檔」。
    static func defaultName(for items: [URL]) -> String {
        if items.count == 1 { return stem(of: items[0]) }
        guard let first = items.first else { return loc("壓縮檔") }
        if let shared = commonStart(items.map(stem)) { return shared }
        let folder = first.deletingLastPathComponent().standardizedFileURL, files = FileManager.default
        // 桌面、下載這類位置的名稱和內容無關。
        let general = [.desktopDirectory, .downloadsDirectory, .documentDirectory].flatMap { files.urls(for: $0, in: .userDomainMask) }.map(\.standardizedFileURL.path) + [files.homeDirectoryForCurrentUser.path, "/", "/Volumes"]
        guard items.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == folder }), !general.contains(folder.path) else { return loc("壓縮檔") }
        return folder.lastPathComponent.precomposedStringWithCanonicalMapping
    }

    /// 名稱共同的開頭，去掉切到一半的數字和英文字，以及結尾的符號。「報告1、報告2」→「報告」。太短就不用。
    static func commonStart(_ names: [String]) -> String? {
        guard var shared = names.first else { return nil }
        for name in names { shared = shared.commonPrefix(with: name) }
        let next = names.compactMap { $0.dropFirst(shared.count).first }
        for isPart in [{ (c: Character) in c.isASCII && c.isNumber }, { (c: Character) in c.isASCII && c.isLetter }] where shared.last.map(isPart) == true && next.contains(where: isPart) {
            while shared.last.map(isPart) == true { shared.removeLast() }
        }
        while let last = shared.last, last.isWhitespace || last.isPunctuation || last.isSymbol { shared.removeLast() }
        return shared.count >= 2 ? shared : nil
    }

    static func stem(of item: URL) -> String {
        let name = item.lastPathComponent.precomposedStringWithCanonicalMapping
        guard Extractor.itemType(item) != S_IFDIR else { return name }
        let stem = (name as NSString).deletingPathExtension
        return stem.isEmpty ? name : stem
    }

    static func fileName(_ name: String, options: CompressOptions, date: Date = Date()) -> String {
        var name = name.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: ":")
        if name.isEmpty { name = loc("壓縮檔") }
        if options.appendDate {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            name += "_" + formatter.string(from: date)
        }
        if options.forWindows { name = WindowsPlan.clean(name) }
        if name.hasPrefix(".") { name = "_" + name.dropFirst() }   // 避免產生看不到的隱藏檔
        return name + "." + options.format.fileExtension
    }

    static func compress(_ request: CompressRequest, engine: SevenZip, token: CancelToken, progress: @escaping (Double) -> Void) throws -> StagedFiles {
        let folder = try Extractor.makeStaging(in: request.destination)
        var handedOver = false
        defer { if !handedOver { Extractor.remove(folder) } }
        let content = folder.appendingPathComponent("內容", isDirectory: true)
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: false)

        let groups = request.options.separate ? request.items.map { ([$0], stem(of: $0)) } : [(request.items, request.name)]
        var problems: [String] = []
        for (index, group) in groups.enumerated() {
            let work = folder.appendingPathComponent("製作中." + request.options.format.fileExtension)
            let part: (Double) -> Void = { progress((Double(index) + $0) / Double(groups.count)) }
            problems += request.options.forWindows
                ? try compressForWindows(group.0, to: work, request, folder, engine, token, part)
                : try compressAsIs(group.0, to: work, request, folder, engine, token, part)
            let name = fileName(group.1, options: request.options)
            let volumes = Extractor.volumes(of: work.appendingPathExtension("001")).filter { Extractor.itemType($0) != nil }
            if volumes.count > 1 {
                // 分卷放在同一個資料夾，傳送和解開時才不會漏掉。
                let holder = try Extractor.uniqueFolder(in: content, named: String(name.dropLast(request.options.format.fileExtension.count + 1)))
                for volume in volumes { _ = try Extractor.move(volume, into: holder, as: name + "." + volume.pathExtension) }
            } else {
                // 比分卷大小還小時只有一卷，內容就是完整的壓縮檔。
                let result = volumes.first ?? work
                guard Extractor.itemType(result) != nil else { throw ArchiveError.failed(problems.first ?? loc("沒有可以壓縮的檔案。")) }
                _ = try Extractor.move(result, into: content, as: name)
            }
        }
        handedOver = true
        return StagedFiles(folder: folder, base: content, destination: request.destination, groupName: nil, problems: problems, droppedLinks: [])
    }

    /// 直接壓縮原始檔案，保留連結與執行權限（App 才不會壞）。
    private static func compressAsIs(_ items: [URL], to output: URL, _ request: CompressRequest, _ staging: URL, _ engine: SevenZip,
                                     _ token: CancelToken, _ progress: @escaping (Double) -> Void) throws -> [String] {
        let names = Dictionary(grouping: items) { $0.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() }
        if let same = names.values.first(where: { $0.count > 1 })?.first {
            throw ArchiveError.failed(loc("有兩個項目都叫「\(same.lastPathComponent)」，請先改名，或改用「每個項目各自壓縮」。"))
        }
        let source = CompressSource(items, options: request.options, token: token)
        return try engine.create(output, inputs: items.map(\.path), workingFolder: nil, followLinks: false,
                                 excludingNames: CompressSource.junkNames + [staging.lastPathComponent], excludingPaths: source.excluded,
                                 options: request.options, password: request.password, token: token, progress: progress)
    }

    /// 先用連結排出 Windows 能用的檔名，再壓縮這份替身。
    private static func compressForWindows(_ items: [URL], to output: URL, _ request: CompressRequest, _ staging: URL, _ engine: SevenZip,
                                           _ token: CancelToken, _ progress: @escaping (Double) -> Void) throws -> [String] {
        let plan = try WindowsPlan(items, options: request.options, token: token)
        guard !plan.items.isEmpty else { throw ArchiveError.failed(loc("選取的項目裡沒有可以壓縮的檔案。")) }
        let files = FileManager.default
        let tree = files.temporaryDirectory.appendingPathComponent("small-zip-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: tree, withIntermediateDirectories: true)
        defer { Extractor.remove(tree) }

        var names: [String: [UInt8]] = [:], sources: [String: String] = [:]
        // 分卷之後檔名分散在各卷，沒辦法改成 Big5。
        var useBig5 = plan.usesBig5 && request.options.format == .zip && !request.options.splits
        func build(_ items: [WindowsPlan.Item], in folder: URL, path: String, real: [UInt8]) throws {
            if token.isCancelled { throw ArchiveError.cancelled }
            var used = Set(items.map { $0.name.lowercased() }), counter = 0
            for item in items {
                var name = item.name
                let bytes = useBig5 ? WindowsPlan.big5(item.name)! : []
                if useBig5, !name.utf8.allSatisfy({ $0 < 0x80 }) {
                    repeat { name = try placeholder(counter, length: bytes.count); counter += 1 } while !used.insert(name).inserted
                }
                let url = folder.appendingPathComponent(name), itemPath = path + name
                let realPath = real + bytes
                if useBig5 { names[itemPath] = realPath }
                sources[url.path] = item.source.path
                if item.isFolder {
                    try files.createDirectory(at: url, withIntermediateDirectories: false)
                    try build(item.children, in: url, path: itemPath + "/", real: realPath + [UInt8(ascii: "/")])
                    let date = (try? files.attributesOfItem(atPath: item.source.path))?[.modificationDate]
                    if let date { try? files.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
                } else {
                    try files.createSymbolicLink(at: url, withDestinationURL: item.source.resolvingSymlinksInPath())
                }
            }
        }
        do { try build(plan.items, in: tree, path: "", real: []) } catch is PlaceholderOverflow {
            // 同一個資料夾有上千個極短的中文檔名，代號不夠用：改用 UTF-8。
            useBig5 = false; names = [:]; sources = [:]
            for item in try files.contentsOfDirectory(at: tree, includingPropertiesForKeys: nil) { Extractor.remove(item) }
            try build(plan.items, in: tree, path: "", real: [])
        }
        let inputs = try files.contentsOfDirectory(atPath: tree.path)
        let problems = try engine.create(output, inputs: inputs, workingFolder: tree, followLinks: true, excludingNames: [], excludingPaths: [],
                                         options: request.options, password: request.password, token: token, progress: progress)
        if useBig5, Extractor.itemType(output) != nil { try ZipNames.rewrite(output, names: names) }
        return problems.map { problem in
            // 錯誤訊息裡是替身的路徑，換回使用者看得懂的。
            sources.first { problem.hasSuffix($0.key) || problem.hasSuffix(String($0.key.dropFirst(tree.path.count + 1))) }.map { loc("讀不到：") + $0.value } ?? problem
        }
    }

    private struct PlaceholderOverflow: Error {}

    /// 固定長度的英數代號，和 Big5 檔名的位元組數相同。
    static func placeholder(_ number: Int, length: Int) throws -> String {
        let text = String(number, radix: 36)
        guard text.count <= length else { throw PlaceholderOverflow() }
        return String(repeating: "0", count: length - text.count) + text
    }
}

extension SevenZip {
    /// 建立壓縮檔；回傳讀不到、沒放進去的檔案。
    func create(_ output: URL, inputs: [String], workingFolder: URL?, followLinks: Bool, excludingNames: [String], excludingPaths: [String],
                options: CompressOptions, password: String?, hidesNames: Bool = true, isUpdate: Bool = false, token: CancelToken, progress: @escaping (Double) -> Void) throws -> [String] {
        let include = try Self.listFile(inputs)
        var exclude: URL?
        defer { try? FileManager.default.removeItem(at: include); if let exclude { try? FileManager.default.removeItem(at: exclude) } }

        let mx = "-mx=\([0, 1, 5, 7, 9][options.strength])", isPiped = options.format.tarCompression != nil
        var arguments = ["a", options.format == .zip ? "-tzip" : options.format == .sevenZip ? "-t7z" : "-ttar", "-spd", "-scsUTF-8", "-bso0", isPiped ? "-bsp2" : "-bsp1"]
        if !options.format.isTar { arguments.append(mx) }
        if !followLinks { arguments.append("-snl") }
        if options.splits { arguments.append("-v\(options.splitSize)m") }
        // 高強度會讓每個核心各用一大塊記憶體，限制同時執行的數量。
        let threads = options.strength >= 3 ? ["-mmt=\(min(ProcessInfo.processInfo.activeProcessorCount, 4))"] : []
        if options.format == .sevenZip { arguments += threads }
        if password != nil {
            arguments.append("-p")
            arguments.append(options.format == .sevenZip ? "-mhe=\(hidesNames ? "on" : "off")" : options.encryption == .aes ? "-mem=AES256" : "-mem=ZipCrypto")
        }
        arguments += excludingNames.map { "-xr!" + $0 }
        if !excludingPaths.isEmpty {
            let list = try Self.listFile(excludingPaths)
            exclude = list
            arguments.append("-x@" + list.path)
        }
        arguments.append("-i@" + include.path)
        var commands = [arguments + ["--", output.path]]
        if let type = options.format.tarCompression {
            // 先打包成 TAR，直接接給第二個 7zz 壓縮，不必先寫一份沒壓縮的到磁碟。
            commands = [arguments + ["-so", "--", "x.tar"], ["a", "-t" + type, mx, "-bso0", "-bsp0", "-sicontents.tar"] + (type == "xz" ? threads : []) + ["--", output.path]]
        }
        // 建立時會問兩次密碼；加進檔名也加密的壓縮檔時，還要先問一次才打得開。
        let result = try run(commands, password: password.map { [String](repeating: $0, count: isUpdate && hidesNames ? 3 : 2).joined(separator: "\n") }, token: token, workingFolder: workingFolder, progress: progress)
        if result.status == 0 { return [] }
        let text = result.errors.joined(separator: "\n")
        if text.contains("No space left") || text.contains("errno=28") { throw ArchiveError.failed(loc("磁碟空間不夠，沒有產生壓縮檔。")) }
        // 代碼 1 是警告：有檔案讀不到，但其他的已經壓好。
        guard result.status == 1 else { throw ArchiveError.failed(loc("壓縮沒有完成：") + (result.errors.first ?? loc("代碼 \(result.status)"))) }
        let files = result.errors.filter { $0.contains(" : errno=") }.map { loc("讀不到：") + ($0.components(separatedBy: " : errno=").first ?? $0) }
        return files.isEmpty ? [loc("有些檔案讀不到，沒有放進壓縮檔。")] : files
    }
}
