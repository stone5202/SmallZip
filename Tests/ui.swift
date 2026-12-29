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

    func tag(_ t: String) -> String? { Updates.version(in: Data("{\"tag_name\":\"\(t)\"}".utf8)) }
    check(tag("v1.2") == "1.2" && tag("1.0.3") == "1.0.3" && tag("v1.0-beta") == nil && Updates.version(in: Data("x".utf8)) == nil, "讀取版本號碼")
    check(Updates.isNewer("1.10", than: "1.9") && !Updates.isNewer("1.0", than: "1.0") && !Updates.isNewer("0.9", than: "1.0"), "比較版本")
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

@MainActor func tests() async {
    AppSettings.shared.revealsResult = false   // 測試時不要打開 Finder 視窗
    defer { UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName) }
    await searchTests()
    await batchTests()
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
    k.add([b, a]); check(k.items.count == 2 && k.name == "壓縮檔", "加入不重複，檔名更新")
    k.options.appendDate = true; check(k.isModified && Preset.share.options.appendDate == false, "改設定只用這一次")
    k.saveAsNew("交接"); check(!k.isModified && store.custom.count == 1, "存成卡片"); store.defaultID = k.presetID
    check(PresetStore(defaults: defaults).defaultPreset.name == "交接", "卡片與預設重開後還在")
    k.options.strength = 0; k.updatePreset(); check(!k.isModified && store.custom[0].options.strength == 0, "更新卡片")
    k.usesPassword = true; check(k.blocker != nil, "沒填密碼不能開始"); k.password = "密碼"; k.passwordAgain = "密碼"; check(k.blocker?.contains("英文") == true, "ZIP 中文密碼有說明")
    k.password = "abc"; k.passwordAgain = "abd"; check(k.blocker?.contains("不一樣") == true, "兩次密碼不同"); k.passwordAgain = "abc"; check(k.blocker == nil, "可以開始")
    k.remove(store.custom[0]); check(k.preset == .share && store.defaultID == "share", "刪除卡片回到一般分享")
    k.usesPassword = false; k.choose(.windows)
    var started = false; k.onStart = { started = true }; k.start(); await wait("開始壓縮") { started }
    let made = o5.appendingPathComponent("壓縮檔.zip"); await wait("壓縮完成") { FileManager.default.fileExists(atPath: made.path) }
    let back = ArchiveModel(url: made); await wait("讀回來") { back.state == .ready }
    check(back.tree.encoding == .big5 && back.tree.root.fileCount == 2, "給 Windows 的 ZIP 是 Big5")
    print(failures == 0 ? "全部通過" : "\(failures) 項失敗"); exit(failures == 0 ? 0 : 1)
}
MainActor.assumeIsolated { NSApplication.shared.setActivationPolicy(.prohibited); Task { await tests() }; NSApplication.shared.run() }
