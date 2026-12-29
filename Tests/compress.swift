import Foundation
// 壓縮測試：建立後再解開比對，並用 Python 直接檢查 ZIP 裡的檔名位元組。由 Tests/run-compress.sh 執行。
signal(SIGPIPE, SIG_IGN)
let dir = URL(fileURLWithPath: CommandLine.arguments[1]), engine = SevenZip(executable: URL(fileURLWithPath: CommandLine.arguments[2]))
let fm = FileManager.default
var failures = 0
func check(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> Any = "") { if !ok { failures += 1 }; print(ok ? "  ok  " : " FAIL ", what, ok ? "" : detail()) }
func same<T: Equatable>(_ a: T, _ b: T, _ what: String) { check(a == b, what, "得到 \(a)，應為 \(b)") }
func newOut() -> URL { let u = dir.appendingPathComponent("out-\(UUID().uuidString.prefix(6))"); try! fm.createDirectory(at: u, withIntermediateDirectories: true); return u }
func files(_ u: URL) -> [String] { (fm.enumerator(atPath: u.path)?.allObjects as? [String] ?? []).map(\.precomposedStringWithCanonicalMapping).sorted() }
func src(_ s: String) -> URL { dir.appendingPathComponent("src").appendingPathComponent(s) }
@discardableResult
func compress(_ items: [String], _ o: CompressOptions, name: String = "成品", password: String? = nil, to out: URL, token: CancelToken = CancelToken(), progress: @escaping (Double) -> Void = { _ in }) throws -> (URL, [String]) {
    let s = try Compressor.compress(CompressRequest(items: items.map(src), destination: out, name: name, options: o, password: password), engine: engine, token: token, progress: progress)
    return (try s.deliver()[0], s.problems)
}
/// ZIP 目錄的內容：[(檔名位元組, 有沒有 UTF-8 旗標, 建立系統)]，並確認每個檔案都讀得出來。
func inspect(_ zip: URL, _ encoding: String, _ password: String = "") -> [String] {
    let p = Process(), pipe = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); p.standardOutput = pipe
    p.arguments = ["-I", "-c", """
    import zipfile,sys
    z=zipfile.ZipFile(sys.argv[1]); z.setpassword(sys.argv[3].encode() or None)
    for i in z.infolist():
        utf8=bool(i.flag_bits&0x800); n=i.filename if utf8 else i.filename.encode('cp437').decode(sys.argv[2])
        try: d='-' if i.is_dir() or i.compress_type==99 else str(len(z.read(i)))
        except Exception as e: d='ERR '+repr(e)
        print(n,'utf8' if utf8 else 'raw',i.create_system,hex(i.external_attr),d,sep='|')
    """, zip.path, encoding, password]
    try! p.run(); let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return String(decoding: d, as: UTF8.self).split(separator: "\n").map(String.init).sorted()
}
func unpack(_ a: URL, _ password: String? = nil) throws -> URL {
    let l = try engine.list(a, password: password, token: CancelToken()), o = newOut()
    let t = ArchiveTree(l.entries, encoding: .detect(ArchiveTree.undeclaredNames(l.entries)))
    _ = try Extractor.extract(ExtractRequest(archive: a, listing: l, tree: t, selection: nil, password: password, destination: o), engine: engine, token: CancelToken()) { _ in }.deliver()
    return o
}

print("一般")
let general = ["資料夾", "資料夾/.env", "資料夾/dirlink", "資料夾/link", "資料夾/sub", "資料夾/sub/run", "資料夾/報告許功蓋.txt"].sorted()
for f in CompressOptions.Format.allCases {
    let o = newOut(), (a, p) = try compress(["資料夾"], CompressOptions(format: f), to: o); same(p, [], "\(f.title) 沒有問題"); same(a.lastPathComponent, "成品." + f.fileExtension, "檔名")
    let u = try unpack(a); same(files(u), general, "\(f.title) 內容相同，不含輔助檔"); same(try fm.contentsOfDirectory(atPath: o.path), [a.lastPathComponent], "沒有殘留")
    check(Extractor.itemType(u.appendingPathComponent("資料夾/dirlink")) == S_IFLNK && fm.isExecutableFile(atPath: u.appendingPathComponent("資料夾/sub/run").path), "\(f.title) 保留連結與執行權限")
}
do { let o = newOut(); try compress(["資料夾"], .init(), to: o); let (b, _) = try compress(["資料夾"], .init(), to: o); same(b.lastPathComponent, "成品 2.zip", "同名自動編號") }
do { let o = newOut(); try compress(["資料夾", "a.txt", "a.csv"], .init(separate: true), to: o); same(files(o), ["a 2.zip", "a.zip", "資料夾.zip"], "各自壓縮") }
do { let t = Compressor.fileName("報告", options: .init(appendDate: true), date: Date(timeIntervalSince1970: 1_798_516_800)); check(t.hasPrefix("報告_2026-12-2") && t.hasSuffix(".zip"), "加日期", t) }
do { let o = src("資料夾"); let (a, _) = try compress(["資料夾"], .init(), name: "放在來源裡", to: o); let u = try unpack(a); same(files(u), general, "存在來源資料夾裡，不會把自己包進去"); try fm.removeItem(at: a) }
do { _ = try compress(["資料夾", "other/資料夾"], .init(), to: newOut()); check(false, "同名項目") } catch { check(error.localizedDescription.contains("都叫"), "不同位置的同名項目有說明", error) }
do { let o = newOut(); let (a, p) = try compress(["noread"], .init(), to: o); check(p.count == 1 && p[0].hasSuffix("noread/secret"), "讀不到的檔案有回報", p); check(files(try unpack(a)).contains("noread/ok"), "其他檔案還在") }

print("給 Windows")
var w = CompressOptions(forWindows: true)
do {
    let (a, p) = try compress(["資料夾", "壞檔名", "a.txt"], w, to: newOut()); same(p, [], "沒有問題")
    let i = inspect(a, "cp950"); print(i.map { "        " + $0 }.joined(separator: "\n"))
    check(i.allSatisfy { $0.contains("|raw|0|") && !$0.contains("ERR") }, "Big5、標成 Windows 建立、內容讀得出來")
    let n = i.map { String($0.split(separator: "|")[0]) }.sorted()
    same(n, ["a.txt", "壞檔名/", "壞檔名/_CON.txt", "壞檔名/a_b_.txt", "壞檔名/結尾_", "資料夾/", "資料夾/.env", "資料夾/link", "資料夾/sub/", "資料夾/sub/run", "資料夾/報告許功蓋.txt"].sorted(), "檔名規則")
    same(files(try unpack(a)).count, 12, "自己也解得開")
    let plan = try WindowsPlan([src("資料夾"), src("壞檔名")], options: w, token: CancelToken()); same(plan.renamed.count, 3, "改名要告知"); same(plan.skipped, ["dirlink"], "略過的連結要告知"); same(plan.notes.count, 2, "兩段說明")
}
do { let (a, _) = try compress(["特殊"], w, to: newOut()); check(inspect(a, "cp950").filter { !$0.hasPrefix("plain") }.allSatisfy { $0.contains("|utf8|") }, "有 Big5 沒有的字：改用 UTF-8", inspect(a, "cp950")) }
for (e, m) in [(CompressOptions.Encryption.zipCrypto, "ZipCrypto"), (.aes, "AES")] {
    w.encryption = e; let (a, _) = try compress(["資料夾"], w, password: "Pa ss1!", to: newOut())
    let i = inspect(a, "cp950", "Pa ss1!"); check(i.contains { $0.hasPrefix("資料夾/報告許功蓋.txt|raw") } && !i.contains { $0.contains("ERR") }, "\(m) 加密的 Big5 ZIP", i)
    check(files(try unpack(a, "Pa ss1!")).contains("資料夾/報告許功蓋.txt"), "\(m) 解得開")
    do { _ = try unpack(a, "bad"); check(false, "錯密碼") } catch { same(error as? ArchiveError, .wrongPassword, "\(m) 錯密碼會擋") }
}
do { let (a, _) = try compress(["壞檔名"], .init(format: .sevenZip, forWindows: true), to: newOut()); check(files(try unpack(a)).contains("壞檔名/a_b_.txt"), "7z 也套用檔名規則") }
do { let (a, _) = try compress(["資料夾"], .init(format: .sevenZip), password: "密碼", to: newOut()); do { _ = try engine.list(a, password: nil, token: CancelToken()); check(false, "7z 檔名加密") } catch { same(error as? ArchiveError, .needPassword, "7z 連檔名也加密") }; check(files(try unpack(a, "密碼")).count == general.count, "7z 中文密碼") }
check(!CompressOptions().accepts(password: "密碼") && CompressOptions(format: .sevenZip).accepts(password: "密碼"), "ZIP 不接受中文密碼")
do { let (a, _) = try compress(["many"], .init(strength: 0, forWindows: true), to: newOut()); let i = inspect(a, "cp950"); same(i.count, 3001, "三千個中文檔名"); check(i.contains { $0.hasPrefix("many/檔2999.txt|raw|0|0x20|4") }, "大量檔名對應正確", i.suffix(2)) }

print("TAR、分卷、排除、檢驗")
do { let o = newOut(); try compress(["資料夾"], .init(format: .tarGzip), to: o); let (b, _) = try compress(["資料夾"], .init(format: .tarGzip), to: o); same(b.lastPathComponent, "成品 2.tar.gz", "TAR.GZ 同名編號") }
do { let (a, _) = try compress(["壞檔名"], .init(format: .tarXz, forWindows: true), to: newOut()); check(files(try unpack(a)).contains("壞檔名/a_b_.txt"), "TAR 也套用檔名規則") }
for f in [CompressOptions.Format.zip, .sevenZip] {
    let o = newOut(); let (a, _) = try compress(["random.bin", "a.txt"], .init(format: f, splitSize: 10), password: "pw", to: o)
    same(files(a), ["成品.\(f.fileExtension).001", "成品.\(f.fileExtension).002", "成品.\(f.fileExtension).003"], "\(f.title) 分卷放在資料夾")
    let u = try unpack(a.appendingPathComponent("成品.\(f.fileExtension).001"), "pw"); check(fm.contentsEqual(atPath: src("random.bin").path, andPath: u.appendingPathComponent("成品/random.bin").path), "\(f.title) 分卷解開後相同", files(u))
}
do { let (a, _) = try compress(["資料夾"], .init(splitSize: 10), to: newOut()); same(a.lastPathComponent, "成品.zip", "不到一卷就是一般的 ZIP"); same(files(try unpack(a)), general, "內容正常") }
do { let (a, _) = try compress(["資料夾"], .init(forWindows: true, splitSize: 10), to: newOut()); check(inspect(a, "cp950").contains { $0.hasPrefix("資料夾/報告許功蓋.txt|utf8") }, "分卷的 Windows ZIP 用 UTF-8 檔名", inspect(a, "cp950")) }
for windows in [false, true] {
    let e = CompressOptions(forWindows: windows, excludes: "SUB, *蓋.txt、[x]"); let (a, _) = try compress(["資料夾"], e, to: newOut()); let left = files(try unpack(a))
    check(!left.contains { $0.contains("sub") || $0.contains("蓋") } && left.contains("資料夾/.env"), "排除檔案（給 Windows：\(windows)）", left)
}
check(CompressSource([src("資料夾")], options: .init(excludes: "sub"), token: CancelToken()).fileCount == CompressSource([src("資料夾")], options: .init(), token: CancelToken()).fileCount - 1, "大小不含排除的檔案")
do { let (a, _) = try compress(["random.bin"], .init(strength: 0), to: newOut()); var bytes = try Data(contentsOf: a)
    same(try engine.test(a, compressedTar: false, password: nil, token: CancelToken()) { _ in }, [], "檢驗正常的檔案")
    bytes[1_000_000] ^= 0xFF; try bytes.write(to: a); let broken = try engine.test(a, compressedTar: false, password: nil, token: CancelToken()) { _ in }; check(!broken.isEmpty, "檢驗找得出損壞") }
do { let (a, _) = try compress(["資料夾"], .init(format: .tarBzip2), to: newOut()); same(try engine.test(a, compressedTar: true, password: nil, token: CancelToken()) { _ in }, [], "檢驗 TAR.BZ2") }
do { let old = Data(#"[{"format":"sevenZip","strength":4,"forWindows":false,"separate":true,"appendDate":false,"encryption":"aes"}]"#.utf8); let o = try JSONDecoder().decode([CompressOptions].self, from: old); check(o[0].format == .sevenZip && o[0].separate && o[0].splitSize == 0, "讀得懂 0.2 存的卡片") }

do { let d = src("附屬"); try fm.createDirectory(at: d, withIntermediateDirectories: true); for n in ["a.txt", "._a.txt"] { try Data("x".utf8).write(to: d.appendingPathComponent(n)) }
    for f in [CompressOptions.Format.zip, .tar] { let (a, _) = try compress(["附屬"], .init(format: f), to: newOut()); let l = try engine.list(a, password: nil, token: CancelToken()); check(!l.entries.contains { $0.rawPath.contains("._") }, "\(f.title) 不放進資料夾裡的附屬檔", l.entries.map(\.rawPath)) }
    try fm.removeItem(at: d) }

print("預設檔名")
for (names, expected) in [(["報告1", "報告2"], "報告"), (["IMG_001", "IMG_002"], "IMG"), (["2026-12-01 甲", "2026-12-02 乙"], "2026-12"), (["會議紀錄", "會議通知"], "會議"), (["apple", "apricot"], nil), (["甲", "乙"], nil), (["report2025a", "report2025b"], "report2025"), (["值班表（一）", "值班表（二）"], "值班表"), (["data", "data"], "data")] as [([String], String?)] { same(Compressor.commonStart(names), expected, names.joined(separator: "、")) }
same(Compressor.defaultName(for: [URL(fileURLWithPath: "/tmp/交班/甲.txt"), URL(fileURLWithPath: "/tmp/交班/乙.txt")]), "交班", "沒有共同開頭就用資料夾名稱")
do { let d = fm.urls(for: .desktopDirectory, in: .userDomainMask)[0]; same(Compressor.defaultName(for: [d.appendingPathComponent("甲.txt"), d.appendingPathComponent("乙.txt")]), "壓縮檔", "桌面不當成檔名") }
print("取消與進度")
do { let o = newOut(), t = CancelToken(); DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { t.cancel() }
    do { try compress(["big.bin"], .init(format: .sevenZip, strength: 4), to: o, token: t); check(false, "取消") } catch { same(error as? ArchiveError, .cancelled, "取消") }; same(try fm.contentsOfDirectory(atPath: o.path), [], "取消後沒有殘留") }
do { var seen: [Double] = []; try compress(["big.bin", "a.txt"], .init(strength: 4, separate: true), to: newOut()) { seen.append($0) }; check(seen.count > 2 && seen == seen.sorted(), "進度遞增", seen) }
print(failures == 0 ? "全部通過" : "\(failures) 項失敗"); exit(failures == 0 ? 0 : 1)
