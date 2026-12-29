import Foundation
// 核心測試：用真的 7zz 解真的壓縮檔。由 Tests/run.sh 執行。
signal(SIGPIPE, SIG_IGN)
let dir = URL(fileURLWithPath: CommandLine.arguments[1]), engine = SevenZip(executable: URL(fileURLWithPath: CommandLine.arguments[2]))
let fm = FileManager.default
var failures = 0
func check(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> Any = "") { if !ok { failures += 1 }; print(ok ? "  ok  " : " FAIL ", what, ok ? "" : detail()) }
func same<T: Equatable>(_ a: T, _ b: T, _ what: String) { check(a == b, what, "得到 \(a)，應為 \(b)") }

func open(_ name: String, _ password: String? = nil, _ encoding: NameEncoding? = nil) throws -> (ArchiveListing, ArchiveTree) {
    let l = try engine.list(dir.appendingPathComponent(name), password: password, token: CancelToken())
    return (l, ArchiveTree(l.entries, encoding: encoding ?? .detect(ArchiveTree.undeclaredNames(l.entries))))
}
func newOut() -> URL { let u = dir.appendingPathComponent("out-\(UUID().uuidString.prefix(6))"); try! fm.createDirectory(at: u, withIntermediateDirectories: true); return u }
func files(_ u: URL, _ prefix: String = "") -> [String] {
    (try! Extractor.names(in: u)).flatMap { n -> [String] in let i = u.appendingPathComponent(n); return [prefix + n] + (Extractor.itemType(i) == S_IFDIR ? files(i, prefix + n + "/") : []) }.map(\.precomposedStringWithCanonicalMapping).sorted()
}
func find(_ n: ArchiveNode, _ path: String) -> ArchiveNode? { path.split(separator: "/").reduce(n as ArchiveNode?) { a, c in a?.children.first { $0.name == String(c) } } }
@discardableResult
func extract(_ name: String, password: String? = nil, select: [String]? = nil, to out: URL, token: CancelToken = CancelToken(), listPassword: String? = nil) throws -> StagedFiles {
    let (l, t) = try open(name, listPassword)
    let nodes = select?.map { find(t.root, $0)! }
    let staged = try Extractor.extract(ExtractRequest(archive: dir.appendingPathComponent(name), listing: l, tree: t, selection: nodes, password: password, destination: out), engine: engine, token: token) { _ in }
    _ = try staged.deliver()
    return staged
}
func expect(_ error: ArchiveError, _ what: String, _ body: () throws -> Void) { do { try body(); check(false, what, "沒有丟出錯誤") } catch let e as ArchiveError { same(e, error, what) } catch { check(false, what, error) } }

let tw = ["測試資料", "測試資料/報告許功蓋.txt", "測試資料/子層", "測試資料/子層/閱讀說明.txt", "測試資料/影像檢查.csv"].sorted()
print("編碼")
for (name, enc) in [("big5.zip", NameEncoding.big5), ("utf8.zip", .utf8), ("mac.zip", .utf8)] {
    let (_, t) = try open(name); same(t.encoding, enc, "\(name) 判斷為 \(enc)")
    let o = newOut(); try extract(name, to: o); same(files(o), tw, "\(name) 解出的檔名")
    same(try String(contentsOf: o.appendingPathComponent("測試資料/報告許功蓋.txt"), encoding: .utf8), "測試資料/報告許功蓋.txt", "\(name) 內容對應正確")
}
do { let (_, t) = try open("gbk.zip"); same(t.encoding, .gbk, "gbk.zip"); let o = newOut(); try extract("gbk.zip", to: o); check(files(o).contains("测试资料/图像检查.csv"), "GBK 檔名", files(o)) }
do { let (_, t) = try open("sjis.zip"); same(t.encoding, .shiftJIS, "sjis.zip"); let o = newOut(); try extract("sjis.zip", to: o); check(files(o).contains("テスト/ソフト一覧表.txt"), "Shift-JIS 檔名", files(o)) }
func raw(_ s: String, _ e: CFStringEncodings) -> String { s.data(using: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue))))!.map { $0 < 0x80 ? String(UnicodeScalar($0)) : String(UnicodeScalar(0xEF00 + UInt32($0))!) }.joined() }
for s in ["報告.docx", "會議紀錄.pdf", "台北.txt", "值班表.xlsx", "放射科", "照片", "收據", "體檢車", "一月", "新增資料夾", "圖片", "中文"] { same(NameEncoding.detect([raw(s, .dosChineseTrad)]), .big5, "短檔名 Big5：\(s)") }
for s in ["会议记录.pdf", "报告说明书.docx", "测试文件夹", "新建文件夹", "项目资料"] { same(NameEncoding.detect([raw(s, .GB_18030_2000)]), .gbk, "短檔名 GBK：\(s)") }
for s in ["写真データ", "テスト.txt", "会議の記録"] { same(NameEncoding.detect([raw(s, .dosJapanese)]), .shiftJIS, "短檔名 SJIS：\(s)") }

print("選取")
do { let o = newOut(); try extract("big5.zip", select: ["測試資料/子層"], to: o); same(files(o), ["子層", "子層/閱讀說明.txt"], "選資料夾") }
do { let o = newOut(); try extract("big5.zip", select: ["測試資料/報告許功蓋.txt", "測試資料/影像檢查.csv"], to: o); same(files(o), ["報告許功蓋.txt", "影像檢查.csv"].sorted(), "選兩個檔案") }

print("安全")
do { let o = newOut(); try extract("evil.zip", to: o); same(files(o), ["evil", "evil/a", "evil/a/evil3.txt", "evil/evil1.txt", "evil/ok.txt", "evil/tmp", "evil/tmp/evil2.txt"], "../ 和絕對路徑留在資料夾內"); check(!fm.fileExists(atPath: "/tmp/evil2.txt"), "沒有寫到 /tmp") }
do { let o = newOut(); let s = try extract("links.zip", to: o); let f = files(o); check(f.contains("links/dir/good"), "保留正常連結", f); same(f, ["links", "links/dir", "links/dir/f.txt", "links/dir/good", "links/ok.txt"], "拿掉繞出去的連結，不留空檔"); same(s.droppedLinks.sorted(), ["dir/bad", "up"], "有回報拿掉的連結"); same(s.problems, [], "links.zip 沒有其他問題") }
do { let o = newOut(); let s = try extract("abs.tar", to: o); same(files(o), ["abs", "abs/r.txt", "abs/ro", "abs/ro/f.txt"], "拿掉絕對路徑連結、保留唯讀資料夾"); same(s.droppedLinks, ["abs"], "回報絕對路徑連結"); same(s.problems, [], "abs.tar 沒有其他問題") }
do {
    let a = dir.appendingPathComponent("abs.tar").path, v = Array("0083;00000000;Safari;".utf8); setxattr(a, "com.apple.quarantine", v, v.count, 0, 0)
    let o = newOut(); try extract("abs.tar", to: o); check(getxattr(o.appendingPathComponent("abs/ro/f.txt").path, "com.apple.quarantine", nil, 0, 0, 0) > 0, "下載標記有帶到唯讀檔案")
    var i = stat(); stat(o.appendingPathComponent("abs/ro/f.txt").path, &i); same(i.st_mode & 0o222, 0, "唯讀權限有還原")
}

do { let o = newOut(); let s = try extract("dot.tar", to: o); same(s.problems, [], "Mac 用「tar .」打包的不會誤報少檔案"); check(!files(o).contains { $0.contains("._") }, "沒有留下 ._.", files(o)) }
print("密碼")
expect(.wrongPassword, "ZIP 沒給密碼／錯密碼") { try extract("enc.zip", password: "bad", to: newOut()) }
do { let o = newOut(); try extract("enc.zip", password: "pass 1", to: o); check(files(o).contains { $0.hasSuffix("a.txt") }, "ZIP 正確密碼", files(o)) }
expect(.needPassword, "7z 檔名也加密：要求密碼") { _ = try open("enc.7z") }
expect(.wrongPassword, "7z 檔名也加密：錯密碼") { _ = try open("enc.7z", "bad") }
do { let o = newOut(); try extract("enc.7z", password: "密碼 1", to: o, listPassword: "密碼 1"); check(files(o).contains { $0.hasSuffix("a.txt") }, "7z 正確密碼") }

print("位置與同名")
do { let o = newOut(); try extract("one.zip", to: o); try extract("one.zip", to: o); same(files(o), ["only 2.txt", "only.txt"], "同名自動編號，不覆蓋") }
do { let o = newOut(); try extract("evil.zip", to: o); try extract("evil.zip", to: o); check(files(o).contains("evil 2/ok.txt"), "資料夾同名自動編號", files(o)) }
do { let o = newOut(); try extract("dup.zip", to: o); same(files(o).count, 4, "壓縮檔內重複檔名都保留") }
do { let (_, t) = try open("junk.zip"); same(t.hiddenCount, 2, "略過系統輔助檔"); let o = newOut(); try extract("junk.zip", to: o); same(files(o), ["doc", "doc/.env", "doc/a.txt"], "使用者的隱藏檔保留") }
do { let o = newOut(); try extract("[特殊]*? 名.zip", to: o); same(files(o), ["only.txt"], "壓縮檔名有特殊字元") }

print("格式")
for e in ["gz", "bz2", "xz"] { let o = newOut(); try extract("包.tar.\(e)", to: o); same(files(o), ["夾", "夾/b.txt", "夾/內容.txt"].sorted(), "tar.\(e)"); let p = newOut(); try extract("包.tar.\(e)", select: ["夾/內容.txt"], to: p); same(files(p), ["內容.txt"], "tar.\(e) 選取") }
do { let o = newOut(); try extract("vol.7z.001", to: o); check(files(o).contains("src/big.bin"), "分卷", files(o)); same(Extractor.groupName(for: URL(fileURLWithPath: "/x/報告.7z.001")), "報告", "分卷資料夾名稱"); same(Extractor.groupName(for: URL(fileURLWithPath: "/x/v1.2.tar.gz")), "v1.2", "tar.gz 資料夾名稱") }

print("失敗與取消")
do { let o = newOut(); let s = try extract("crc.zip", to: o); check(!s.problems.isEmpty, "內容損壞有回報", s.problems); print("       ", s.problems) }
do { let l = try engine.list(dir.appendingPathComponent("cut.zip"), password: nil, token: CancelToken()); check(!l.warnings.isEmpty, "截斷的檔案有警告"); print("       ", l.warnings) }
do { _ = try open("no.zip"); check(false, "不是壓縮檔") } catch { check(error.localizedDescription.contains("打不開"), "不是壓縮檔", error) }
do { _ = try open("miss.7z.001"); check(false, "缺分卷") } catch { check(error.localizedDescription.contains("分卷"), "缺分卷", error); print("       ", error.localizedDescription) }
do {
    let o = newOut(), t = CancelToken(); DispatchQueue.global().asyncAfter(deadline: .now() + 0.12) { t.cancel() }
    expect(.cancelled, "取消") { try extract("slow.7z", to: o, token: t) }; same((try? fm.contentsOfDirectory(atPath: o.path)) ?? ["?"], [], "取消後沒有殘留")
}
do { let o = newOut(); _ = try? extract("enc.zip", password: "bad", to: o); same(try fm.contentsOfDirectory(atPath: o.path), [], "失敗後沒有殘留") }
do {
    let (l, t) = try open("slow.7z"); var seen: [Double] = []; let o = newOut()
    _ = try Extractor.extract(ExtractRequest(archive: dir.appendingPathComponent("slow.7z"), listing: l, tree: t, selection: nil, password: nil, destination: o), engine: engine, token: CancelToken()) { seen.append($0) }
    check(seen.count > 2 && seen == seen.sorted(), "進度遞增", seen); print("        進度回報 \(seen.count) 次"); same(try fm.contentsOfDirectory(atPath: o.path), [], "沒交出去的暫存會自動清掉")
}
print("Mac 附屬檔、更多格式、唯讀位置、編碼把握度")
func tag(_ u: URL) -> String { var b = [UInt8](repeating: 0, count: 64); let n = getxattr(u.path, "com.apple.metadata:test", &b, 64, 0, 0); return n < 0 ? "沒有" : String(decoding: b[..<n], as: UTF8.self) }
for name in ["mac.tar", "mac.taz", "mac.tar.lzma"] {
    let (_, t) = try open(name), o = newOut(); try extract(name, to: o); let m = o.appendingPathComponent("mac")
    check(find(t.root, "mac/夾")!.children.map(\.name).sorted() == ["._孤兒.txt", "a.txt", "a2.txt", "a3.txt"], "\(name) 清單不列附屬檔，孤兒保留", find(t.root, "mac/夾")!.children.map(\.name))
    same(files(o), ["mac", "mac/報告.txt", "mac/夾", "mac/夾/._a3.txt", "mac/夾/._孤兒.txt", "mac/夾/a.txt", "mac/夾/a2.txt", "mac/夾/a3.txt"].sorted(), "\(name) 只刪真的附屬檔")
    same([tag(m.appendingPathComponent("報告.txt")), tag(m.appendingPathComponent("夾")), tag(m.appendingPathComponent("夾/a.txt"))], ["標籤", "夾標籤", "唯讀"], "\(name) 附加資料合併回去")
    var info = stat(); stat(m.appendingPathComponent("夾/a.txt").path, &info); same(info.st_mode & 0o777, 0o444, "\(name) 權限不變")
}
for name in ["fmt.zipx", "fmt.jar", "fmt.cbz", "fmt.wim", "fmt.cpio"] { let o = newOut(); try extract(name, to: o); check(files(o).contains { $0.hasSuffix("a.txt") }, "解開 \(name)", files(o)) }
do { let (_, t) = try open("單檔.txt.Z"), o = newOut(); same(t.root.children.map(\.name), ["單檔.txt"], "單一檔案的 .Z 看得到檔名"); try extract("單檔.txt.Z", select: ["單檔.txt"], to: o); same(try String(contentsOf: o.appendingPathComponent("單檔.txt"), encoding: .utf8), "hello\n", "可以選取解開") }
do { let ro = dir.appendingPathComponent("ro-out"); chmod(ro.path, 0o555); defer { chmod(ro.path, 0o755) }; expect(.notWritable(folder: "ro-out"), "不能寫入的位置") { try extract("one.zip", to: ro) } }
do { let one = NameEncoding.plausible([raw("报告.txt", .GB_18030_2000)]); check(one.count > 1 && one.contains(.gbk) && one.contains(.big5), "短的簡體檔名會問", one)
    same(NameEncoding.plausible([raw("會議紀錄.pdf", .dosChineseTrad)]), [.big5], "有把握就不問"); same(NameEncoding.plausible(["a.txt"]), [.utf8], "英文不問") }

print(failures == 0 ? "全部通過" : "\(failures) 項失敗"); exit(failures == 0 ? 0 : 1)
