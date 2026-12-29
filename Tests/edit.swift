import Foundation
// 修改壓縮檔的測試。由 Tests/run-edit.sh 執行。
signal(SIGPIPE, SIG_IGN)
let dir = URL(fileURLWithPath: CommandLine.arguments[1]), engine = SevenZip(executable: URL(fileURLWithPath: CommandLine.arguments[2]))
let fm = FileManager.default
var failures = 0
let lock = NSLock()
func check(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> Any = "") { let text = ok ? "" : "\(detail())"; lock.withLock { if !ok { failures += 1 }; print(ok ? "  ok  " : " FAIL ", what, text) } }
func same<T: Equatable>(_ a: T, _ b: T, _ what: String) { check(a == b, what, "得到 \(a)，應為 \(b)") }
let backups = dir.appendingPathComponent("backups"); try! fm.createDirectory(at: backups, withIntermediateDirectories: true)

/// 每項測試用自己的副本。
func copy(_ name: String) -> URL { let f = dir.appendingPathComponent("w-\(UUID().uuidString.prefix(6))"); try! fm.createDirectory(at: f, withIntermediateDirectories: true); let u = f.appendingPathComponent(name); try! fm.copyItem(at: dir.appendingPathComponent(name), to: u); return u }
func open(_ u: URL, _ password: String? = nil, _ encoding: NameEncoding? = nil) throws -> (ArchiveListing, ArchiveTree) { let l = try engine.list(u, password: password, token: CancelToken()); return (l, ArchiveTree(l.entries, encoding: encoding ?? .detect(ArchiveTree.undeclaredNames(l.entries)))) }
func paths(_ n: ArchiveNode, _ p: String = "") -> [String] { n.children.flatMap { [p + $0.name] + paths($0, p + $0.name + "/") }.map(\.precomposedStringWithCanonicalMapping).sorted() }
func find(_ n: ArchiveNode, _ path: String) -> ArchiveNode { path.split(separator: "/").reduce(n) { a, c in a.children.first { $0.name.precomposedStringWithCanonicalMapping == String(c) }! } }
func new(_ s: String) -> URL { dir.appendingPathComponent("new/" + s) }
@discardableResult
func edit(_ u: URL, _ password: String? = nil, stamp: FileStamp? = nil, token: CancelToken = CancelToken(), _ change: (ArchiveNode) -> ArchiveChange) throws -> URL? {
    let (l, t) = try open(u, password)
    return try ArchiveEditor.apply(EditRequest(archive: u, listing: l, change: change(t.root), password: password, stamp: stamp ?? FileStamp(u)), keepingPreviousIn: backups, engine: engine, token: token) { _ in }
}
/// 全部解開，回傳「路徑=內容」。
func contents(_ u: URL, _ password: String? = nil) throws -> [String] {
    let (l, t) = try open(u, password), out = u.deletingLastPathComponent().appendingPathComponent("out-\(UUID().uuidString.prefix(4))"); try fm.createDirectory(at: out, withIntermediateDirectories: true)
    let s = try Extractor.extract(ExtractRequest(archive: u, listing: l, tree: t, selection: t.root.children, password: password, destination: out), engine: engine, token: CancelToken()) { _ in }
    guard s.problems.isEmpty else { return s.problems }
    _ = try s.deliver()
    return (fm.enumerator(atPath: out.path)!.allObjects as! [String]).compactMap { p in
        let f = out.appendingPathComponent(p); guard Extractor.itemType(f) != S_IFDIR else { return nil }
        return p.precomposedStringWithCanonicalMapping + "=" + (Extractor.itemType(f) == S_IFLNK ? "→" + ((try? fm.destinationOfSymbolicLink(atPath: f.path)) ?? "") : ((try? String(contentsOf: f, encoding: .utf8)) ?? "?").trimmingCharacters(in: .newlines)) }.sorted()
}
func leftovers(_ u: URL) -> [String] { try! Extractor.names(in: u.deletingLastPathComponent()).filter { $0 != u.lastPathComponent && !$0.hasPrefix("out-") } }
let base = ["@-怪*名?.txt=d", "top.txt=c", "夾/子/乙.txt=b", "夾/甲.txt=a"]

let kinds = [("n.zip", nil), ("n.7z", nil), ("long.tar", nil), ("h.7z", "secret"), ("p.7z", "secret"), ("p.zip", "secret"), ("c.zip", "secret")] as [(String, String?)]
DispatchQueue.concurrentPerform(iterations: kinds.count) { index in
    let (name, pw) = kinds[index]
    func same<T: Equatable>(_ a: T, _ b: T, _ what: String) { check(a == b, name + " " + what, "得到 \(a)，應為 \(b)") }
    do {
        var u = copy(name)
        same(try contents(u, pw), base.sorted(), "原本的內容")
        try edit(u, pw) { .delete([find($0, "@-怪*名?.txt")]) }; same(try contents(u, pw), base.filter { !$0.hasPrefix("@") }.sorted(), "刪除含特殊字元的檔案")
        u = copy(name); try edit(u, pw) { .delete([find($0, "夾"), find($0, "夾/甲.txt")]) }; same(try contents(u, pw), ["@-怪*名?.txt=d", "top.txt=c"], "刪除資料夾")
        u = copy(name); try edit(u, pw) { .rename(find($0, "夾"), to: "改 名") }; same(try contents(u, pw), ["@-怪*名?.txt=d", "top.txt=c", "改 名/子/乙.txt=b", "改 名/甲.txt=a"].sorted(), "資料夾改名")
        same(try open(u, pw).0.entries.filter { $0.rawPath.contains("夾") }.count, 0, "舊的資料夾名稱沒有留下")
        u = copy(name); try edit(u, pw) { .rename(find($0, "夾/子/乙.txt"), to: "丙.txt") }; same(try contents(u, pw), ["@-怪*名?.txt=d", "top.txt=c", "夾/子/丙.txt=b", "夾/甲.txt=a"].sorted(), "檔案改名")
        u = copy(name); try edit(u, pw) { .add([new("新增.txt"), new("新夾")], into: find($0, "夾/子"), replacing: []) }
        same(try contents(u, pw), (base + ["夾/子/新增.txt=n", "夾/子/新夾/內.txt=m", "夾/子/新夾/link=→內.txt"]).sorted(), "加到子資料夾，不夾帶輔助檔")
        try edit(u, pw) { .add([new("甲.txt")], into: find($0, "夾"), replacing: [find($0, "夾/甲.txt")]) }; check(try contents(u, pw).contains("夾/甲.txt=C2"), "取代同名檔案")
        try edit(u, pw) { .add([new("新增.txt")], into: $0, replacing: []) }; check(try contents(u, pw).contains("新增.txt=n"), "加到最上層")
        same(leftovers(u), [], "沒有留下暫存檔")
        let l = try open(u, pw).0
        if pw != nil { check(l.entries.allSatisfy { $0.isFolder || $0.size == 0 || $0.isEncrypted }, "加入的檔案也有加密", l.entries.map { ($0.rawPath, $0.isEncrypted) }) }
        if name == "c.zip" { check(l.entries.allSatisfy { !$0.isEncrypted || $0.method.contains("ZipCrypto") }, "沿用原本的加密方式", l.entries.map(\.method)) }
        same(l.hidesNames, name == "h.7z", "檔名加密的狀態不變")
    } catch { check(false, name, error) }
}

print("Big5 檔名")
do {
    let u = copy("big5.zip"), before = try contents(u)
    try edit(u) { .add([new("新增.txt")], into: find($0, "測試資料"), replacing: []) }
    let (l, t) = try open(u); same(t.encoding, .big5, "還是判斷成 Big5"); same(try contents(u), (before + ["測試資料/新增.txt=n"]).sorted(), "加入後其他檔名不變，資料夾不會變兩個")
    try edit(u) { .add([new("新夾")], into: find($0, "測試資料/子層"), replacing: []) }; same(try contents(u), (before + ["測試資料/新增.txt=n", "測試資料/子層/新夾/內.txt=m", "測試資料/子層/新夾/link=→內.txt"]).sorted(), "兩層資料夾也合併")
    do { let (l, t) = try open(u), out = u.deletingLastPathComponent().appendingPathComponent("out-選"); try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let s = try Extractor.extract(ExtractRequest(archive: u, listing: l, tree: t, selection: [find(t.root, "測試資料/新增.txt")], password: nil, destination: out), engine: engine, token: CancelToken()) { _ in }
        same(try s.deliver().map(\.lastPathComponent), ["新增.txt"], "只選新加的檔案也解得出來") }
    check(l.entries.filter { !$0.isMarkedUTF8 && !$0.isFolder }.count >= before.count, "原本的檔名位元組沒有改寫", l.entries.map(\.isMarkedUTF8))
    try edit(u) { .rename(find($0, "測試資料/報告許功蓋.txt"), to: "許功蓋.txt") }; check(paths(try open(u).1.root).contains("測試資料/許功蓋.txt"), "Big5 檔案改名")
    try edit(u) { .delete([find($0, "測試資料/子層")]) }; check(!paths(try open(u).1.root).contains { $0.contains("子層") }, "Big5 資料夾刪除")
} catch { check(false, "big5.zip", error) }

print("安全")
func fails(_ what: String, _ u: URL, _ body: () throws -> Void) { let before = try! Data(contentsOf: u); do { try body(); check(false, what, "沒有丟出錯誤") } catch { check(true, what); print("        ", error.localizedDescription) }; check(try! Data(contentsOf: u) == before, what + "：原檔不變"); same(leftovers(u), [], what + "：沒有暫存檔") }
do { let u = copy("n.zip"); fails("有檔案讀不到", u) { try edit(u) { .add([new("新增.txt"), new("讀不到.txt")], into: $0, replacing: []) } }; fails("子資料夾也一樣", u) { try edit(u) { .add([new("讀不到.txt")], into: find($0, "夾"), replacing: []) } } }
do { let u = copy("n.zip"), old = FileStamp(u)!; try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 50)], ofItemAtPath: u.path); fails("別的程式改過", u) { try edit(u, stamp: old) { .delete([find($0, "top.txt")]) } } }
do { let u = copy("n.zip"), t = CancelToken(); t.cancel(); fails("取消", u) { try edit(u, token: t) { .delete([find($0, "top.txt")]) } } }
do { let u = copy("n.zip"), f = u.deletingLastPathComponent(); chmod(f.path, 0o555); defer { chmod(f.path, 0o755) }; fails("資料夾不能寫入", u) { try edit(u) { .delete([find($0, "top.txt")]) } } }
do { let u = copy("p.zip"), l = try open(u).0; do { try engine.verify("wrong", for: l, in: u, token: CancelToken()); check(false, "驗證錯的密碼") } catch { same(error as? ArchiveError, .wrongPassword, "驗證錯的密碼") }; do { try engine.verify("secret", for: l, in: u, token: CancelToken()); check(true, "驗證對的密碼") } catch { check(false, "驗證對的密碼", error) } }
do {
    let u = copy("n.zip"), v = Array("0083;00000000;Safari;".utf8), before = try Data(contentsOf: u); setxattr(u.path, "com.apple.quarantine", v, v.count, 0, 0); setxattr(u.path, "com.apple.metadata:test", v, v.count, 0, 0); chmod(u.path, 0o640)
    let previous = try edit(u) { .delete([find($0, "top.txt")]) }
    check(getxattr(u.path, "com.apple.quarantine", nil, 0, 0, 0) > 0 && getxattr(u.path, "com.apple.metadata:test", nil, 0, 0, 0) > 0, "下載標記和標籤還在")
    var i = stat(); stat(u.path, &i); same(i.st_mode & 0o777, 0o640, "權限不變")
    if let previous { same(try Data(contentsOf: previous), before, "留有舊版"); _ = try ArchiveEditor.replace(u, with: previous, keepingPreviousIn: nil, stamp: FileStamp(u)); same(try Data(contentsOf: u), before, "可以復原") } else { check(false, "留有舊版") }
}
do { let u = copy("n.zip"), link = u.deletingLastPathComponent().appendingPathComponent("捷徑.zip"); try fm.createSymbolicLink(at: link, withDestinationURL: u); try edit(link) { .delete([find($0, "top.txt")]) }; same(Extractor.itemType(link), S_IFLNK, "經由連結打開時改的是本尊"); check(!(try contents(u).contains("top.txt=c")), "本尊有改到") }
do { for (n, ok) in [("n.zip", true), ("n.7z", true), ("n.tar", false), ("long.tar", true), ("n.epub", false), ("evil.zip", true)] { let u = dir.appendingPathComponent(n); same(ArchiveEditor.canEdit(u, try open(u).0), ok, "\(n) \(ok ? "可以" : "不能")修改") }
    let v = dir.appendingPathComponent("vol.zip.001"); if fm.fileExists(atPath: v.path) { same(ArchiveEditor.canEdit(v, try open(v).0), false, "分卷不能修改") } }
do { let r = try open(dir.appendingPathComponent("n.zip")).1.root; for (n, bad) in [("", true), ("..", true), ("a/b", true), ("TOP.txt", true), ("新的.txt", false), ("__MACOSX", true)] { same(ArchiveEditor.problem(withName: n, in: r) != nil, bad, "名稱「\(n)」") }; same(ArchiveEditor.problem(withName: "Top.txt", in: r, renaming: find(r, "top.txt")), nil, "只改大小寫可以") }
print("Finder 預覽的清單（libarchive）")
func peek(_ name: String) -> (ArchivePeek.Result, ArchiveTree) {
    let done = DispatchSemaphore(value: 0); nonisolated(unsafe) var r = ArchivePeek.Result()
    Task.detached { r = await ArchivePeek.read(dir.appendingPathComponent(name), seconds: 10); done.signal() }; done.wait()
    return (r, ArchiveTree(r.entries, encoding: .detect(ArchiveTree.undeclaredNames(r.entries))))
}
for name in ["big5.zip", "gbk.zip", "sjis.zip", "utf8.zip", "n.zip", "n.7z", "n.tar", "p.zip", "p.7z"] { let (r, t) = peek(name), real = try open(dir.appendingPathComponent(name)).1
    same(paths(t.root), paths(real.root), "\(name) 和主程式列出的一樣"); check(!r.isPartial && t.root.size == real.root.size && t.root.isEncrypted == real.root.isEncrypted, "\(name) 大小與密碼標示") }
do { let r = peek("h.7z").0; check(r.needsPassword && r.entries.isEmpty, "檔名加密的會說明") }
do { let r = peek("讀不到的檔案.zip").0; check(r.entries.isEmpty && !r.needsPassword, "讀不到時不會出錯") }
print(failures == 0 ? "全部通過" : "\(failures) 項失敗"); exit(failures == 0 ? 0 : 1)
