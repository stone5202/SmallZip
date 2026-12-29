import AppIntents
import AppKit
// 介面流程測試：不開視窗，直接走清單、拖放、密碼的程式路徑。由 Tests/run-ui.sh 執行。
signal(SIGPIPE, SIG_IGN)
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
var failures = 0
func check(_ ok: Bool, _ what: String, _ detail: Any = "") { if !ok { failures += 1 }; print(ok ? "  ok  " : " FAIL ", what, ok ? "" : detail) }
func files(_ u: URL) -> [String] { (FileManager.default.enumerator(atPath: u.path)?.allObjects as? [String] ?? []).map(\.precomposedStringWithCanonicalMapping).sorted() }

@MainActor func wait(_ what: String, _ ok: () -> Bool) async { for _ in 0..<200 { if ok() { return }; try? await Task.sleep(for: .milliseconds(50)) }; check(false, "等不到：\(what)") }
@MainActor func newOut(_ n: String) -> URL { let u = dir.appendingPathComponent(n); try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }

/// 模擬 Finder：先拿拖放物件，再逐一要求寫出。
@MainActor func drag(_ model: ArchiveModel, rows: IndexSet, to out: URL) async -> [Error?] {
    let c = FileTable.Coordinator(model), table = NSTableView()
    table.dataSource = c; c.table = table; c.update()
    table.allowsMultipleSelection = true; table.delegate = c; table.addTableColumn(NSTableColumn(identifier: .init("name"))); table.selectRowIndexes(rows, byExtendingSelection: false)
    let providers = rows.compactMap { c.tableView(table, pasteboardWriterForRow: $0) as? NSFilePromiseProvider }
    c.tableView(table, draggingSession: NSDraggingSession(), willBeginAt: .zero, forRowIndexes: rows)
    var results: [Error?] = []
    for p in providers {
        let name = c.filePromiseProvider(p, fileNameForType: "")
        results.append(await withCheckedContinuation { done in
            c.operationQueue(for: p).addOperation { c.filePromiseProvider(p, writePromiseTo: out.appendingPathComponent(name)) { done.resume(returning: $0) } }
        })
    }
    return results
}

@MainActor func searchTests() async {
    let m = ArchiveModel(url: dir.appendingPathComponent("tree.zip")); await wait("讀取 tree") { m.state == .ready }
    let c = FileTable.Coordinator(m), table = NSTableView(); table.allowsMultipleSelection = true; table.dataSource = c; table.delegate = c; c.table = table; c.update()
    m.query = "報告"; await wait("搜尋") { m.results != nil }; c.update()
    check(m.results!.count == 4 && c.numberOfRows(in: table) == 4, "搜尋所有資料夾，資料夾也找得到", m.results!.map(\.name))
    let same = m.results!.filter { $0.name == "報告.txt" }
    check(ArchiveNode.outputNames(same) == ["報告.txt", "報告 2.txt"], "不同資料夾的同名檔案加編號", ArchiveNode.outputNames(same))
    let out = newOut("s1")
    let staged = try! Extractor.extract(m.request(m.results!, to: out), engine: .bundled(), token: CancelToken()) { _ in }; _ = try! staged.deliver()
    check(files(out) == ["報告 2.txt", "報告.txt", "報告夾", "報告夾/報告清單.txt"].sorted(), "跨資料夾解壓縮，包在資料夾裡的不重複", files(out))
    let o2 = newOut("s2"), rows = IndexSet(0..<4), errors = await drag(m, rows: rows, to: o2)
    check(errors.allSatisfy { $0 == nil } && files(o2).filter { $0.hasSuffix(".txt") }.count >= 3, "搜尋結果可以拖出", (errors, files(o2)))
    m.query = "找不到的字"; await wait("沒有結果") { m.results?.isEmpty == true }; m.query = ""; check(m.results == nil, "清除搜尋回到資料夾")
    let node = same[1]; m.enter(node.parent!, selecting: node); c.update(); check(m.folder === node.parent && m.focus === node, "顯示所在資料夾")

    // 預覽用的暫存副本
    var file: URL?, again: URL?
    m.temporaryCopy(of: node, quietly: true) { file = try? $0.get() }; m.temporaryCopy(of: node, quietly: true) { again = try? $0.get() }
    await wait("預覽副本") { file != nil && again != nil }
    check(file == again && !FileManager.default.isWritableFile(atPath: file!.path), "同一個檔案只解一次、唯讀")
    m.close(); check(!FileManager.default.fileExists(atPath: file!.path), "關視窗就刪掉預覽副本")

    let suite = "small-zip-set-\(UUID().uuidString)", d = UserDefaults(suiteName: suite)!; defer { d.removePersistentDomain(forName: suite) }
    let s = AppSettings(defaults: d); check(s.openAction == .extract && s.afterExtract == .keep && s.revealsResult && !s.showsPreview, "設定的預設值")
    s.afterExtract = .ask; s.destination = .folder; s.folder = out
    let t = AppSettings(defaults: d); check(t.afterExtract == .ask && t.extractFolder(for: dir.appendingPathComponent("a.zip"))?.path == out.path, "設定重開後還在")

    let v = newOut("v"); for n in ["a.7z.001", "a.7z.002", "b.7z.001", "c.part1.rar", "c.part2.rar", "d.zip", "d.z01", "d.zipx", "d2.zip", "e.zip"] { try! Data().write(to: v.appendingPathComponent(n)) }
    func vol(_ n: String) -> [String] { Extractor.volumes(of: v.appendingPathComponent(n)).map(\.lastPathComponent) }
    check(vol("a.7z.001") == ["a.7z.001", "a.7z.002"] && vol("c.part1.rar") == ["c.part1.rar", "c.part2.rar"] && vol("d.zip") == ["d.z01", "d.zip"] && vol("e.zip") == ["e.zip"], "分卷只算同一組")

    // 右鍵橋接：網址本身不能指定檔案，剪貼板的內容只能取一次
    let board = NSPasteboard(name: .init("net.yuchenhome.smallzip.finder")), link = URL(string: "smallzip://finder/zip")!
    board.clearContents(); check(FinderBridge.receive(link) == nil, "只有網址、沒有檔案時不動作")
    board.clearContents(); board.setPropertyList([v.path, "/不存在的檔案"], forType: .init("net.yuchenhome.smallzip.paths"))
    let got = FinderBridge.receive(link); check(got?.0 == .zip && got?.1.map(\.path) == [v.path] && FinderBridge.receive(link) == nil, "取得存在的檔案，而且只能取一次")
    board.setPropertyList([v.path], forType: .init("net.yuchenhome.smallzip.paths")); check(FinderBridge.receive(URL(string: "smallzip://finder/delete?path=/")!) == nil, "不認得的動作不理會"); board.clearContents()

    let bad = Job(.extract, title: "王小明.zip", totalSize: 10, format: "zip"); bad.state = .problem(title: "x", details: ["CRC Failed : 病歷/王小明.txt"], canKeep: false)
    let report = Diagnostics.text(for: bad); check(report.contains("- CRC Failed") && !report.contains("王小明") && !report.contains("病歷"), "診斷資訊不含檔名", report)

    // 解開後詢問：完成後留在小視窗等使用者決定
    AppSettings.shared.afterExtract = .ask
    let k = ArchiveModel(url: dir.appendingPathComponent("tree.zip")); await wait("讀取") { k.state == .ready }
    k.extract([k.tree.root.children[0]], to: newOut("t0")); await wait("只解一部分") { JobCenter.shared.jobs.first?.state == .done }
    check(JobCenter.shared.jobs[0].trashOffer.isEmpty, "只解一部分時不問要不要丟掉"); JobCenter.shared.remove(JobCenter.shared.jobs[0])
    k.extract(nil, to: newOut("t1")); await wait("詢問") { JobCenter.shared.jobs.first?.trashOffer.isEmpty == false }
    check(JobCenter.shared.jobs[0].trashOffer == [k.url], "整包解開才問"); JobCenter.shared.keepArchive(JobCenter.shared.jobs[0])
    check(FileManager.default.fileExists(atPath: k.url.path), "選保留就不動原檔"); AppSettings.shared.afterExtract = .keep
}

/// 一次解好幾個：密碼一起套用、不能寫入時換位置。
@MainActor func batchTests() async {
    let services = FinderServices.shared, out = newOut("b1")
    services.extract(["p1.zip", "p2.zip", "p3.zip", "p4.7z", "p5.zip", "tree.zip"].map { dir.appendingPathComponent($0) }) { _ in out }
    await wait("五個都在等密碼") { services.asking.count == 5 }
    services.answer("same", all: true)
    await wait("只剩密碼不同的") { files(out).filter { $0.hasPrefix("p") }.count == 4 && services.asking.count == 1 && !JobCenter.shared.isWorking }
    check(services.asking[0].model.url.lastPathComponent == "p5.zip" && services.asking[0].reason == .wrong, "套用到全部，不對的再問一次")
    check(services.isBusy, "等密碼時 App 不會自己結束")
    services.answer("other", all: true); await wait("最後一個") { !services.isBusy && !JobCenter.shared.isWorking && files(out).contains("p2 2.txt") }
    check(services.asking.isEmpty, "全部解開", files(out))

    let o2 = newOut("b2")
    services.extract(["p1.zip", "p2.zip"].map { dir.appendingPathComponent($0) }) { _ in o2 }
    await wait("兩個在等") { services.asking.count == 2 }
    let second = services.asking[1].model.url.deletingPathExtension().lastPathComponent
    services.answer(nil, all: false); check(services.asking.count == 1, "取消一個，繼續問下一個")
    services.answer("same", all: false); await wait("解開第二個") { files(o2) == [second + ".txt"] && !JobCenter.shared.isWorking }

    let ro = newOut("ro"), o3 = newOut("b3"); chmod(ro.path, 0o555); defer { chmod(ro.path, 0o755) }
    let m = ArchiveModel(url: dir.appendingPathComponent("tree.zip")); await wait("讀取") { m.state == .ready }
    var updates = 0; let watch = JobCenter.shared.objectWillChange.sink { updates += 1 }; defer { watch.cancel() }
    m.extract(nil, to: ro); await wait("不能寫入") { JobCenter.shared.jobs.contains { $0.relocate != nil } }
    check(updates >= 3, "狀態改變時清單會更新", updates)
    JobCenter.shared.relocate(JobCenter.shared.jobs.first { $0.relocate != nil }!, to: o3)
    await wait("換位置解開") { !files(o3).isEmpty && !JobCenter.shared.isWorking }; check(files(ro).isEmpty, "原位置沒有留下東西")
    let o4 = newOut("b4"); JobCenter.shared.compress(CompressRequest(items: [dir.appendingPathComponent("a.txt")], destination: ro, name: "壓", options: .init(), password: nil), totalSize: 6)
    await wait("壓縮不能寫入") { JobCenter.shared.jobs.contains { $0.relocate != nil } }
    JobCenter.shared.relocate(JobCenter.shared.jobs.first { $0.relocate != nil }!, to: o4); await wait("壓縮換位置") { files(o4) == ["壓.zip"] }

    let g = ArchiveModel(url: dir.appendingPathComponent("short.zip")); await wait("讀取短檔名") { g.state == .ready }
    check(g.encodingChoices.count > 1 && g.encodingChoices.map(g.sample).contains("报告.txt"), "沒把握時列出讀法", g.encodingChoices.map(g.sample))
    g.choose(.gbk); check(g.encodingChoices.isEmpty && g.tree.root.children.map(\.name) == ["报告.txt"], "選了就換", g.tree.root.children.map(\.name))
}

@MainActor func shortcutTests() async {
    do {
        var c = CompressForWindowsIntent(); c.files = [IntentFile(fileURL: dir.appendingPathComponent("a.txt")), IntentFile(data: Data("資料".utf8), filename: "記事.txt")]; c.name = "給你"
        let zip = try await c.perform().value![0]; check(zip.filename == "給你.zip" && zip.fileURL != nil, "捷徑：壓縮給 Windows，只有內容的檔案也可以", zip.filename)
        var e = ExtractIntent(); e.archive = zip; let out = try await e.perform().value!; let u = out[0].fileURL!
        check(out.count == 1 && files(u) == ["a.txt", "記事.txt"], "捷徑：解壓縮", files(u)); check((try? String(contentsOf: u.appendingPathComponent("記事.txt"), encoding: .utf8)) == "資料", "內容正確")
        var p = CompressIntent(); p.files = [IntentFile(fileURL: dir.appendingPathComponent("a.txt"))]; p.format = .sevenZip; p.password = "密碼"; let locked = try await p.perform().value![0]
        e.archive = locked; e.password = nil; do { _ = try await e.perform(); check(false, "捷徑：沒給密碼要失敗") } catch { check(true, "捷徑：沒給密碼要失敗") }
        e.password = "密碼"; check(try await e.perform().value!.map(\.filename) == ["a.txt"], "捷徑：7z 加密再解開"); check(ShortcutWork.running == 0, "做完會歸零")
    } catch { check(false, "捷徑", error) }
    let s = Shelf.shared; s.add([dir.appendingPathComponent("a.txt"), dir.appendingPathComponent("a.txt"), dir.appendingPathComponent("tree.zip")]); check(s.files.count == 2, "檔案盒不重複放"); s.remove(s.files[0]); check(s.files.map(\.lastPathComponent) == ["tree.zip"], "檔案盒拿掉一個"); s.clear()
}

@MainActor func vaultTests() async {
    let suite = "small-zip-vault-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite); SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: suite] as CFDictionary) }
    var allows = true, asked = 0
    func new() -> PasswordVault { PasswordVault(service: suite, defaults: defaults) { asked += 1; if !allows { throw CancellationError() } } }
    let v = new(); check(!v.hasItems && v.items == nil, "密碼本一開始是空的、鎖著")
    allows = false; check(await v.add(name: "甲", password: "一") == false && v.items == nil, "沒有解鎖不能存"); allows = true
    check(await v.add(name: "甲", password: "密碼 1"), "解鎖後可以存"); _ = await v.add(name: "乙", password: "密碼 1"); _ = await v.add(name: "丙", password: "two")
    check(v.items?.map(\.name) == ["甲", "丙"] && asked == 2, "一樣的密碼不重複存，解鎖後不再問", v.items?.count ?? -1)
    let w = new(); check(w.hasItems && w.items == nil, "重開後要重新解鎖"); check(await w.unlock() && w.items == v.items, "重開後密碼還在")
    w.remove(w.items![0].id); let x = new(); _ = await x.unlock(); check(x.items?.map(\.password) == ["two"], "刪除有存回去"); x.lock(); check(x.items == nil, "鎖上")
}

@MainActor func editTests() async {
    let u = newOut("edit").appendingPathComponent("tree.zip"), extra = dir.appendingPathComponent("a.txt")
    try! FileManager.default.copyItem(at: dir.appendingPathComponent("tree.zip"), to: u)
    let original = try! Data(contentsOf: u), m = ArchiveModel(url: u); await wait("讀取") { m.state == .ready }
    check(m.editBlocker == nil, "可以修改", m.editBlocker ?? "")
    func idle(_ what: String) async { await wait(what) { !m.isEditing && !JobCenter.shared.isWorking } }
    m.enter(m.tree.root.children.first { $0.name == "甲" }!)
    m.add([extra], to: m.folder); check(m.isEditing && m.editBlocker != nil, "修改中不接受其他修改"); await idle("加入")
    check(m.folder.name == "甲" && m.focus?.name == "a.txt", "加入後留在原資料夾並選取新檔案", m.folder.name)
    let renamed = m.folder.children.first { $0.name == "報告夾" }!
    m.rename(renamed, to: "新報告"); await idle("改名")
    check(m.focus?.name == "新報告" && m.focus?.children.map(\.name) == ["報告清單.txt"], "資料夾改名，內容還在")
    m.undoManager.undo(); await idle("還原"); check(m.folder.children.contains { $0.name == "報告夾" } && m.undoManager.canRedo && m.folder.children.contains { $0.name == "a.txt" }, "還原改名，只退一步")
    m.undoManager.undo(); await idle("還原"); check(try! Data(contentsOf: u) == original && !m.undoManager.canUndo, "全部還原後和原檔完全相同")
    m.undoManager.redo(); await idle("重做"); check(m.folder.children.contains { $0.name == "a.txt" }, "重做加入", m.folder.children.map(\.name))
    let e = ArchiveModel(url: { let f = newOut("edit2").appendingPathComponent("enc.zip"); try! FileManager.default.copyItem(at: dir.appendingPathComponent("enc.zip"), to: f); return f }())
    await wait("讀取加密檔") { e.state == .ready }
    let more = dir.appendingPathComponent("p1.txt")
    e.add([more], to: e.tree.root); check(e.passwordPrompt == .first, "加進加密檔先問密碼")
    e.submit(password: "bad"); await wait("密碼不對再問") { e.passwordPrompt == .wrong }; check(!e.isEditing && e.tree.root.children.count == 1, "錯的密碼沒有混進去")
    e.submit(password: "pass 1"); await wait("加入") { !e.isEditing && e.tree.root.children.count == 2 }; check(e.tree.root.children.allSatisfy(\.isEncrypted), "新檔案也有加密")
    // 拖放判斷
    let c = FileTable.Coordinator(m), table = NSTableView(); table.dataSource = c; c.table = table; c.update()
    let copy = try! TemporaryFiles.newFolder().appendingPathComponent("n.zip"); try! original.write(to: copy); let t = ArchiveModel(url: copy); await wait("讀副本") { t.state == .ready }; check(t.editBlocker != nil, "壓縮檔裡打開的副本不能改")
    m.close(); e.close()
}

/// 從壓縮檔打開、改過再存回去。
@MainActor func openedTests() async {
    let u = newOut("opened").appendingPathComponent("tree.zip"); try! FileManager.default.copyItem(at: dir.appendingPathComponent("tree.zip"), to: u)
    let original = try! Data(contentsOf: u), m = ArchiveModel(url: u); await wait("讀取") { m.state == .ready }
    func node(_ folder: String, _ name: String) -> ArchiveNode { m.tree.root.children.first { $0.name == folder }!.children.first { $0.name == name }! }
    func openCopy(_ n: ArchiveNode) async -> URL { var f: URL?; m.temporaryCopy(of: n, quietly: false) { f = try? $0.get() }; await wait("副本") { f != nil }; m.handOver(n, f!); return f! }
    func content(_ archive: URL, _ name: String) async -> String { let x = ArchiveModel(url: archive); await wait("重讀") { x.state == .ready }; var f: URL?; x.temporaryCopy(of: x.tree.root.children.first { $0.name == "甲" }!.children.first { $0.name == name }!, quietly: true) { f = try? $0.get() }; await wait("內容") { f != nil }; defer { x.close() }; return try! String(contentsOf: f!, encoding: .utf8) }
    func perm(_ f: URL) -> Int { (try! FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as! NSNumber).intValue }
    let file = await openCopy(node("甲", "報告.txt"))
    check(FileManager.default.isWritableFile(atPath: file.path) && m.opened.file(for: node("甲", "報告.txt")) == file, "可以存回去的才可以寫入，再打開是同一份")
    m.opened.check(); m.opened.check(); check(m.opened.changed.isEmpty, "沒改過不會問")
    try! "改過一".write(to: file, atomically: true, encoding: .utf8)
    await wait("發現改過") { !m.opened.changed.isEmpty }; check(try! Data(contentsOf: u) == original, "沒答應之前不動壓縮檔")
    check(m.opened.canChange([m.tree.root.children.first { $0.name == "乙" }!]), "別的資料夾不受影響")
    let marker = URL(fileURLWithPath: file.deletingLastPathComponent().path + ".changed"); check(FileManager.default.fileExists(atPath: marker.path), "有記下還沒存回")
    m.opened.save(m.opened.changed[0].id); await wait("存回") { m.opened.changed.isEmpty && !m.isEditing && m.opened.saving == nil }
    check(await content(u, "報告.txt") == "改過一" && !FileManager.default.fileExists(atPath: marker.path), "存回壓縮檔", await content(u, "報告.txt")); check(m.tree.root.fileCount == 4, "其他檔案都還在", m.tree.root.fileCount)
    try! "改過二".write(to: file, atomically: false, encoding: .utf8); await wait("自動存回") { !m.isEditing && m.undoManager.canUndo && m.opened.changed.isEmpty && (try? Data(contentsOf: u)) != nil && m.opened.saving == nil && (FileStamp(file) == m.opened.entries[0].saved) }
    check(await content(u, "報告.txt") == "改過二", "答應過的檔案自動存回", await content(u, "報告.txt"))
    m.undoManager.undo(); await wait("還原") { !m.isEditing }; check(await content(u, "報告.txt") == "改過一", "還原一步"); check(m.opened.file(for: node("甲", "報告.txt")) == nil && m.opened.entries.isEmpty, "還原後重新打開會重新解開")
    check(!FileManager.default.isWritableFile(atPath: file.path) && perm(file.deletingLastPathComponent()) == 0o500, "放掉的副本變唯讀，不會白改")

    // 壓縮檔被別的程式改過：不能蓋掉，也不能丟掉修改
    let second = await openCopy(node("乙", "報告.txt")); try! "我的修改".write(to: second, atomically: true, encoding: .utf8); await wait("發現改過") { !m.opened.changed.isEmpty }
    try! original.write(to: u); m.opened.save(m.opened.changed[0].id); await wait("存不回去") { m.opened.saving == nil && !m.isEditing }
    check(try! Data(contentsOf: u) == original && m.opened.changed.count == 1, "別的程式改過就不蓋掉，修改還留著"); JobCenter.shared.jobs.forEach(JobCenter.shared.remove)
    // 意外結束：下次啟動要救得回來
    let rescue = newOut("rescue"), saved = TemporaryFiles.clean(rescuingTo: rescue); check(saved.count == 1 && files(rescue) == ["報告.txt"] && (try? String(contentsOf: saved[0], encoding: .utf8)) == "我的修改", "沒存回的檔案救回來", files(rescue))
    m.close()

    // 不能修改的壓縮檔打開的是唯讀副本
    let t = newOut("ro7").appendingPathComponent("x.jar"); try! original.write(to: t); let j = ArchiveModel(url: t); await wait("讀取") { j.state == .ready }
    let jn = j.tree.root.children.first { !$0.isFolder }!; var jf: URL?; j.temporaryCopy(of: jn, quietly: false) { jf = try? $0.get() }; await wait("副本") { jf != nil }; j.handOver(jn, jf!)
    check(j.opened.entries.isEmpty && !FileManager.default.isWritableFile(atPath: jf!.path), "存不回去的維持唯讀"); j.close()

    // 自動試密碼本
    let suite = "small-zip-guess-\(UUID().uuidString)", d = UserDefaults(suiteName: suite)!; defer { d.removePersistentDomain(forName: suite); SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: suite] as CFDictionary) }
    var asked = 0, allows = true; let vault = PasswordVault(service: suite, defaults: d) { asked += 1; try? await Task.sleep(for: .milliseconds(100)); if !allows { throw CancellationError() } }
    _ = await vault.add(name: "錯的", password: "wrong"); _ = await vault.add(name: "對的", password: "pass 1"); vault.lock(); asked = 0
    let a = ArchiveModel(url: dir.appendingPathComponent("enc.zip"), vault: vault), b = ArchiveModel(url: dir.appendingPathComponent("enc.7z"), vault: vault)
    await wait("連檔名加密的自動打開") { b.state == .ready }; await wait("讀取") { a.state == .ready }; var went = false; a.withPassword(for: [a.tree.root]) { went = true }
    await wait("自動試出密碼") { went }; check(a.password == "pass 1" && b.password == "pass 1" && a.passwordPrompt == nil && asked == 1 && ArchiveModel.guessing == 0, "密碼本自動試，只解鎖一次", asked)
    let n = ArchiveModel(url: dir.appendingPathComponent("p4.7z"), vault: vault); await wait("試不出來就問") { n.passwordPrompt == .first }; check(n.password == nil && n.state == .loading, "試不出來就問使用者")
    vault.lock(); allows = false; asked = 0; let q = ArchiveModel(url: dir.appendingPathComponent("enc.7z"), vault: vault); await wait("取消就問") { q.passwordPrompt == .first }
    let r = ArchiveModel(url: dir.appendingPathComponent("enc.7z"), vault: vault); await wait("取消就問") { r.passwordPrompt == .first }; check(asked == 1, "按過取消就不再一直跳 Touch ID", asked); [a, b, n, q, r].forEach { $0.close() }

    // 圖示顯示
    let img = newOut("img"); for i in 1...3 { let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!; try! r.representation(using: .png, properties: [:])!.write(to: img.appendingPathComponent("圖\(i).png")) }
    let g = ArchiveModel(url: u); await wait("讀取") { g.state == .ready }; g.add(files(img).map { img.appendingPathComponent($0) }, to: g.tree.root); await wait("加入圖片") { !g.isEditing && g.tree.root.children.count == 6 }
    let gc = FileTable.Coordinator(g), grid = FileGrid.KeyGrid(frame: NSRect(x: 0, y: 0, width: 600, height: 400)); grid.collectionViewLayout = NSCollectionViewFlowLayout(); grid.isSelectable = true; grid.allowsMultipleSelection = true; grid.register(FileGrid.GridItem.self, forItemWithIdentifier: FileGrid.GridItem.id); grid.dataSource = gc; grid.delegate = gc; gc.grid = grid; gc.update()
    check(gc.collectionView(grid, numberOfItemsInSection: 0) == 6, "圖示數量"); let pics = g.tree.root.children.filter { $0.name.hasSuffix("png") }; pics.forEach { _ = g.thumbnails.image($0) }
    await wait("縮圖") { pics.allSatisfy { g.thumbnails.image($0) != nil } }; check(g.thumbnails.image(g.tree.root.children.first { $0.isFolder }!) == nil, "資料夾沒有縮圖")
    grid.selectionIndexPaths = [IndexPath(item: 5, section: 0), IndexPath(item: 4, section: 0)]; gc.collectionView(grid, didSelectItemsAt: grid.selectionIndexPaths); check(g.selection.count == 2, "圖示可以多選", g.selection.count)
    let ps = (4...5).compactMap { gc.collectionView(grid, pasteboardWriterForItemAt: IndexPath(item: $0, section: 0)) as? NSFilePromiseProvider }; gc.collectionView(grid, draggingSession: NSDraggingSession(), willBeginAt: .zero, forItemsAt: grid.selectionIndexPaths); let gout = newOut("gout")
    for p in ps { let name = gc.filePromiseProvider(p, fileNameForType: ""); let e: Error? = await withCheckedContinuation { done in gc.operationQueue(for: p).addOperation { gc.filePromiseProvider(p, writePromiseTo: gout.appendingPathComponent(name)) { done.resume(returning: $0) } } }; check(e == nil, "從圖示拖出 \(name)", e ?? "") }
    check(files(gout).count == 2, "拖出兩個檔案", files(gout)); await wait("空下來") { !JobCenter.shared.isWorking }; g.close()

    // 排隊順序：第一件還沒做完時，把最後一件排到前面
    let big = newOut("big"); for i in 0..<4 { try! Data((0..<30_000_000).map { _ in UInt8.random(in: 0...255) }).write(to: big.appendingPathComponent("f\(i)")) }
    let slow = newOut("order"), center = JobCenter.shared; JobCenter.shared.jobs.forEach(center.remove)
    for (i, item) in files(big).enumerated() { center.compress(CompressRequest(items: [big.appendingPathComponent(item)], destination: slow, name: "o\(i)", options: CompressOptions(format: .sevenZip), password: nil), totalSize: 1) }
    let last = center.jobs[3], dropped = center.jobs[2]; check(center.jobs[0].state == .running && last.state == .waiting, "一次只做一件"); center.prioritize(last); check(center.jobs[1] === last, "排到下一個", center.jobs.map(\.title)); center.prioritize(center.jobs[0]); center.cancel(dropped)
    check(!center.jobs.contains { $0 === dropped }, "取消等待中的"); var finished: [String] = []; await wait("全部做完") { for f in files(slow) where f.hasPrefix("o") && !finished.contains(f) { finished.append(f) }; return !center.isWorking }
    for f in files(slow) where f.hasPrefix("o") && !finished.contains(f) { finished.append(f) }; check(finished == ["o0.7z", "o3.7z", "o1.7z"], "照新的順序做完", finished)
}

@MainActor func tests() async {
    AppSettings.shared.revealsResult = false   // 測試時不要打開 Finder 視窗
    defer { UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName) }
    await searchTests()
    await batchTests()
    await editTests()
    await vaultTests()
    await openedTests()
    await shortcutTests()
    let m = ArchiveModel(url: dir.appendingPathComponent("big5.zip"))
    await wait("讀取") { m.state == .ready }
    check(m.folder.name == "測試資料" && m.canChooseEncoding, "自動進入唯一的資料夾、可換編碼")
    let o1 = newOut("d1"), r1 = await drag(m, rows: IndexSet(0..<3), to: o1)
    check(r1.count == 3 && r1.allSatisfy { $0 == nil }, "拖出三項", r1)
    check(files(o1) == ["報告許功蓋.txt", "子層", "子層/閱讀說明.txt", "影像檢查.csv"].sorted(), "拖出的內容，暫存已清掉", files(o1))
    m.choose(.gbk); check(m.tree.encoding == .gbk && m.folder.name != "測試資料", "手動換編碼立即更新"); m.choose(.big5)

    let e = ArchiveModel(url: dir.appendingPathComponent("enc.zip"))
    await wait("讀取加密檔") { e.state == .ready }
    let r2 = await drag(e, rows: [0], to: newOut("d2"))
    try? await Task.sleep(for: .milliseconds(100))
    check(r2.isEmpty && e.passwordPrompt == .first, "拖加密檔會先問密碼")
    e.submit(password: "bad")
    let o3 = newOut("d3"), r3 = await drag(e, rows: [0], to: o3)
    check(r3.count == 1 && r3[0] != nil && files(o3).isEmpty, "錯密碼不會留下檔案", r3)
    await wait("忘掉錯的密碼") { e.password == nil }
    e.submit(password: "pass 1")
    let o4 = newOut("d4"); _ = await drag(e, rows: [0], to: o4)
    check(files(o4) == ["a.txt"], "正確密碼可以拖出", files(o4))

    let h = ArchiveModel(url: dir.appendingPathComponent("enc.7z"))
    await wait("要求密碼") { h.passwordPrompt == .first }
    h.submit(password: "bad"); await wait("錯密碼再問") { h.passwordPrompt == .wrong }
    h.submit(password: "pass 1"); await wait("看到內容") { h.state == .ready }
    check(h.tree.root.fileCount == 1, "檔名加密的 7z")
    let n = ArchiveModel(url: dir.appendingPathComponent("no.zip")); await wait("失敗訊息") { if case .failed = n.state { return true }; return false }

    // 壓縮視窗：卡片、只用這一次、密碼檢查、實際壓縮
    let suite = "small-zip-test-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = PresetStore(defaults: defaults), o5 = newOut("d5"), a = o5.appendingPathComponent("一.txt"), b = o5.appendingPathComponent("二.txt")
    try! Data("1".utf8).write(to: a); try! Data("22".utf8).write(to: b)
    let k = CompressModel([a], store: store)
    check(k.name == "一" && !k.isModified && k.preset == .share, "預設用一般分享、檔名跟著項目")
    k.add([b, a]); check(k.items.count == 2 && k.name == "d5", "加入不重複，檔名改用資料夾名稱", k.name)
    k.options.appendDate = true; check(k.isModified && Preset.share.options.appendDate == false, "改設定只用這一次")
    k.saveAsNew("交接"); check(!k.isModified && store.custom.count == 1, "存成卡片"); store.defaultID = k.presetID
    check(PresetStore(defaults: defaults).defaultPreset.name == "交接", "卡片與預設重開後還在")
    k.options.strength = 0; k.updatePreset(); check(!k.isModified && store.custom[0].options.strength == 0, "更新卡片")
    k.usesPassword = true; check(k.blocker != nil, "沒填密碼不能開始"); k.password = "密碼"; k.passwordAgain = "密碼"; check(k.blocker?.contains("英文") == true, "ZIP 中文密碼有說明")
    k.password = "abc"; k.passwordAgain = "abd"; check(k.blocker?.contains("不一樣") == true, "兩次密碼不同"); k.passwordAgain = "abc"; check(k.blocker == nil, "可以開始")
    store.update(k.presetID, name: "交班", options: .init(format: .sevenZip)); check(store.custom[0].name == "交班" && store.custom[0].note.contains("7z"), "編輯卡片的名稱和設定")
    do { let data = defaults.data(forKey: "presets"), id = "preset:" + store.custom[0].id; var c = MenuConfig()
        check(c.items(.archives, presets: data).map(\.id) == ["extract", "browse"] && c.items(.files, presets: data).map(\.isOn) == [true, true, true, false], "右鍵預設項目，自己的卡片先不顯示")
        c.shown[id] = true; c.shown["zip"] = false; c.reorder([id, "compress", "zip", "windows"]); c.usesSubmenu = true; c.save(to: defaults)
        let back = MenuConfig(from: defaults); check(back == c && back.items(.files, presets: data).filter(\.isOn).map(\.id) == [id, "compress", "windows"], "右鍵順序與顯示存得回來", back.items(.files, presets: data).map(\.id))
        check(back.items(.files, presets: data)[0].preset == store.custom[0].id && back.items(.archives, presets: nil).count == 2, "認得是哪張卡片")
        let off: [String: Any] = ["presentation_modes": ["ContextMenu": false, "ServicesMenu": false]], key = "net.yuchenhome.smallzip - 用小壓縮壓縮… - compress"
        check(MenuConfig.activeServices(nil).count == 3 && MenuConfig.activeServices(["(null) - 壓縮 - compress": off]).count == 3, "沒有紀錄的服務就是打開，別的程式的不算")
        check(MenuConfig.activeServices([key: off]) == ["extract", "windows"] && MenuConfig.activeServices([key: ["enabled_context_menu": false]]) == ["extract", "windows"], "關掉的服務認得出來")
        let old = UserDefaults(suiteName: "small-zip-old-\(UUID().uuidString)")!; old.set(Data(#"{"order":["zip"],"shown":{},"usesSubmenu":true}"#.utf8), forKey: MenuConfig.key); check(MenuConfig(from: old).order == ["zip"] && MenuConfig(from: old).skipsServices == nil, "舊版存的右鍵設定還讀得到"); old.removeObject(forKey: MenuConfig.key)
        FinderBridge.put([dir.appendingPathComponent("a.txt")], preset: "x"); let r = FinderBridge.receive(URL(string: "smallzip://finder/preset")!); check(r?.preset == "x" && r?.files.count == 1, "卡片代號有傳到主程式") }
    k.remove(store.custom[0]); check(k.preset == .share && store.defaultID == "share", "刪除卡片回到一般分享")
    k.usesPassword = false; k.choose(.windows)
    var started = false; k.onStart = { started = true }; k.start(); await wait("開始壓縮") { started }
    let made = o5.appendingPathComponent("d5.zip"); await wait("壓縮完成") { FileManager.default.fileExists(atPath: made.path) }
    let back = ArchiveModel(url: made); await wait("讀回來") { back.state == .ready }
    check(back.tree.encoding == .big5 && back.tree.root.fileCount == 2, "給 Windows 的 ZIP 是 Big5")
    // 視窗高度跟著內容，不留空白也不用捲動。測試程式不會搶走鍵盤，視窗設成透明。
    func outerScroll(_ view: NSView) -> NSScrollView? { if let s = view as? NSScrollView { return s }; for v in view.subviews { if let s = outerScroll(v) { return s } }; return nil }
    func slack(_ window: NSWindow) -> CGFloat { guard let s = outerScroll(window.contentView!), let d = s.documentView else { return -999 }; return s.contentView.bounds.height - d.frame.height }
    func window(_ title: String) -> NSWindow { let w = NSApp.windows.last { $0.title == title && $0.isVisible }!; w.alphaValue = 0; return w }
    UserDefaults.standard.set(false, forKey: "showsCompressOptions")
    AppDelegate.shared.showCompress([a]); let cw = window(loc("建立壓縮檔")), short = cw.frame, limit = (cw.screen ?? NSScreen.main!).visibleFrame.height
    let bar = cw.frame.height - cw.contentLayoutRect.height   // 內容從標題列下方開始
    await wait("建立視窗剛好") { abs(slack(cw) - bar) < 1.5 }
    UserDefaults.standard.set(true, forKey: "showsCompressOptions"); await wait("展開後變高") { cw.frame.height > short.height + 100 && (abs(slack(cw) - bar) < 1.5 || cw.frame.height >= limit) }
    check(abs(cw.frame.maxY - short.maxY) < 1 || cw.frame.height >= limit - 1 || cw.frame.minY <= cw.screen!.visibleFrame.minY + 1, "上緣不動")
    UserDefaults.standard.set(false, forKey: "showsCompressOptions"); await wait("收合後變回來") { abs(cw.frame.height - short.height) < 1.5 }
    cw.setContentSize(NSSize(width: 640, height: 600)); let mine = cw.frame.height; UserDefaults.standard.set(true, forKey: "showsCompressOptions"); try? await Task.sleep(for: .milliseconds(500))
    check(cw.frame.height == mine, "自己拉過大小就不再改", "\(cw.frame.height) \(mine)"); UserDefaults.standard.removeObject(forKey: "showsCompressOptions"); cw.close()
    for page in SettingsPage.allCases {
        AppDelegate.shared.showSettings(page); let w = window(loc("設定")); try? await Task.sleep(for: .milliseconds(600))
        check(w.frame.size == SettingsView.size, "設定 \(page.rawValue) 大小固定", w.frame.size)
        check(page == .finder || slack(w) >= -0.5, "設定 \(page.rawValue) 不用捲動", slack(w))
    }
    window(loc("設定")).close()
    TemporaryFiles.clean(rescuingTo: dir)
    print(failures == 0 ? "全部通過" : "\(failures) 項失敗"); exit(failures == 0 ? 0 : 1)
}
MainActor.assumeIsolated { NSApplication.shared.setActivationPolicy(.prohibited); Task { await tests() }; NSApplication.shared.run() }
