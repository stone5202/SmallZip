import AppIntents
import AppKit
import Combine
// 資料安全測試：存回、還原、結束、意外結束時不能弄丟使用者的修改。由 Tests/run-ui.sh safety 執行。
// 對話框會自動回答：replies 是接下來要按第幾個按鈕，沒指定就按第二個（取消）。
signal(SIGPIPE, SIG_IGN)
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
let engine = Bundle.main.resourceURL!.appendingPathComponent("7zz")
var failures = 0, asked: [String] = [], replies: [Int] = []
func check(_ ok: Bool, _ what: String, _ detail: Any = "") { if !ok { failures += 1 }; print(ok ? "  ok  " : " FAIL ", what, ok ? "" : detail) }
func files(_ u: URL) -> [String] { (FileManager.default.enumerator(atPath: u.path)?.allObjects as? [String] ?? []).map(\.precomposedStringWithCanonicalMapping).sorted() }
@discardableResult func tool(_ path: String, _ arguments: [String], in folder: URL? = nil) -> String {
    let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: path); p.arguments = arguments; p.currentDirectoryURL = folder ?? dir; p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
    try! p.run(); let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return String(decoding: data, as: UTF8.self)
}
func content(_ archive: URL, _ path: String, _ password: String = "") -> String { tool(engine.path, ["x", "-so", "-spd", "-p" + password, archive.path, path]) }
func write(_ text: String, _ file: URL) { do { try text.write(to: file, atomically: false, encoding: .utf8) } catch { check(false, "寫不進副本", error.localizedDescription) } }

@MainActor func wait(_ what: String, _ ok: () -> Bool) async { for _ in 0..<160 { if ok() { return }; try? await Task.sleep(for: .milliseconds(50)) }; check(false, "等不到：\(what)") }
@MainActor func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
@MainActor func newOut(_ n: String) -> URL { let u = dir.appendingPathComponent(n); try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }
@MainActor func answerDialogs() {
    func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
    let timer = Timer(timeInterval: 0.03, repeats: true) { _ in MainActor.assumeIsolated {
        guard let window = NSApp.modalWindow, window.isVisible, let view = window.contentView else { return }
        asked.append(texts(view).joined(separator: "\n"))
        window.orderOut(nil)
        NSApp.stopModal(withCode: .init(replies.isEmpty ? 1001 : 999 + replies.removeFirst()))
        NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: false)
    } }
    RunLoop.main.add(timer, forMode: .common)
}
@MainActor func make(_ name: String, _ items: [String: String], _ options: [String] = []) -> URL {
    let src = newOut("src-" + name), u = dir.appendingPathComponent(name)
    for (path, text) in items { let f = src.appendingPathComponent(path); try! FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true); write(text, f) }
    tool(engine.path, ["a"] + options + [u.path, "."], in: src); return u
}
@MainActor func load(_ u: URL) async -> ArchiveModel { let m = ArchiveModel(url: u); await wait("讀取 \(u.lastPathComponent)") { m.state == .ready }; return m }
@MainActor func node(_ m: ArchiveModel, _ name: String) -> ArchiveNode { m.tree.root.children.first { $0.name == name }! }
@MainActor func openCopy(_ m: ArchiveModel, _ name: String) async -> URL { let n = node(m, name); if let f = m.opened.file(for: n) { return f }; var f: URL?; m.temporaryCopy(of: n, quietly: false) { f = try? $0.get() }; await wait("副本") { f != nil }; m.handOver(n, f!); return f! }
@MainActor func show(_ m: ArchiveModel) -> NSWindow { AppDelegate.shared.showArchive(m); let w = NSApp.windows.last { $0.title == m.url.lastPathComponent && $0.isVisible }!; w.alphaValue = 0; return w }
@MainActor func idle(_ m: ArchiveModel) -> Bool { !m.isEditing && m.opened.saving == nil && !JobCenter.shared.isWorking }

@MainActor func tests() async {
    answerDialogs()
    let app = AppDelegate.shared

    // 剛存檔就關視窗
    var u = make("close.zip", ["a.txt": "原本", "b.txt": "B"]), m = await load(u), w = show(m), f = await openCopy(m, "a.txt")
    write("剛改的", f); asked = []
    check(!app.windowShouldClose(w) && asked.count == 1 && asked[0].contains("a.txt"), "剛存檔就關視窗會提醒", asked)
    asked = []; check(app.applicationShouldTerminate(NSApp) == .terminateCancel && asked.count == 1, "剛存檔就結束也會提醒", asked)
    // 存回期間又存了一次
    replies = [1]; var closed = false; let watch = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: nil) { _ in closed = true }
    var again = false; let saving = m.opened.$saving.sink { if $0 != nil, !again { again = true; write("最後一次", f) } }
    _ = app.windowShouldClose(w)
    await wait("關閉") { closed }; saving.cancel(); NotificationCenter.default.removeObserver(watch)
    check(content(u, "a.txt") == "最後一次" && content(u, "b.txt") == "B", "存回期間又改的，關閉前也存進去", content(u, "a.txt"))

    // 隱藏檔、名稱和記號一樣的檔案
    u = make("hidden.zip", [".env": "舊", ".changed": "舊", "c.txt": "C"]); m = await load(u)
    let env = await openCopy(m, ".env"), odd = await openCopy(m, ".changed"); write("新設定", env); write("新內容", odd)
    await wait("發現改過") { m.opened.changed.count == 2 }
    check((try? String(contentsOf: odd, encoding: .utf8)) == "新內容", "檔名叫 .changed 也不會被清空")
    let rescue = newOut("rescue"); TemporaryFiles.clean(rescuingTo: rescue); let saved = files(rescue).compactMap { try? String(contentsOf: rescue.appendingPathComponent($0), encoding: .utf8) }
    check(Set(saved) == ["新設定", "新內容"] && files(rescue).allSatisfy { !$0.hasPrefix(".") }, "意外結束後隱藏檔救得回來，也看得到", files(rescue)); m.close()

    // 只差大小寫的兩個檔案
    u = make("case.zip", ["Report.txt": "大寫"]); let low = newOut("low"); write("小寫", low.appendingPathComponent("report.txt")); tool(engine.path, ["a", u.path, "report.txt"], in: low)
    m = await load(u); f = await openCopy(m, "Report.txt"); write("大寫改過", f); await wait("發現改過") { !m.opened.changed.isEmpty }; m.opened.save(m.opened.changed[0].id); await pause(0.1); await wait("存回") { idle(m) }
    check(content(u, "Report.txt") == "大寫改過" && content(u, "report.txt") == "小寫", "只差大小寫的另一個檔案不受影響", tool(engine.path, ["l", "-ba", u.path])); m.close()

    // 還原之後，舊的副本不能自動蓋回去
    u = make("undo.zip", ["a.txt": "一", "z.txt": "Z"]); m = await load(u); f = await openCopy(m, "a.txt"); write("二", f); await wait("發現改過") { !m.opened.changed.isEmpty }; m.opened.save(m.opened.changed[0].id); await pause(0.1); await wait("存回") { idle(m) }
    m.undoManager.undo(); await wait("還原") { idle(m) }; write("三", f); await pause(3.2); await wait("停下來") { idle(m) }
    check(content(u, "a.txt") == "一" && m.opened.changed.count == 1, "還原後再改過會重新問，不自動蓋掉", content(u, "a.txt"))
    // 不存之後再打開
    if let e = m.opened.changed.first { m.opened.release(e.id) }; f = await openCopy(m, "a.txt"); check((try? String(contentsOf: f, encoding: .utf8)) == "一", "按「不存」後再打開是壓縮檔裡的內容", (try? String(contentsOf: f, encoding: .utf8)) ?? "")
    // 取消刪除：還能存回
    m.selection = [node(m, "a.txt")]; asked = []; replies = [2]; m.deleteSelection(); check(asked.count == 1 && FileManager.default.isWritableFile(atPath: f.path), "取消刪除後副本還可以存檔")
    try? "取消刪除後改的".write(to: f, atomically: false, encoding: .utf8); await pause(2.3); check(m.opened.changed.count == 1, "取消刪除後改過仍會提醒"); m.close()

    // 密碼：取代唯一的加密檔時打錯，不能接受；取消後不能一直重問
    u = make("only.zip", ["a.txt": "機密"], ["-pright", "-mem=AES256"]); let new = newOut("new"); write("新的", new.appendingPathComponent("a.txt")); let before = try! Data(contentsOf: u)
    let listing = try! SevenZip.bundled().list(u, password: nil, token: CancelToken()), tree = ArchiveTree(listing.entries, encoding: .utf8)
    var failure: Error?; do { _ = try ArchiveEditor.apply(EditRequest(archive: u, listing: listing, change: .add([new.appendingPathComponent("a.txt")], into: tree.root, replacing: tree.root.children), password: "wrong", stamp: FileStamp(u)), keepingPreviousIn: nil, engine: .bundled(), token: CancelToken()) { _ in } } catch { failure = error }
    check(failure as? ArchiveError == .wrongPassword && (try! Data(contentsOf: u)) == before, "取代唯一的加密檔也要密碼正確", failure ?? "接受了錯的密碼")
    m = await load(u); m.submit(password: "right"); f = await openCopy(m, "a.txt"); write("改", f); await wait("發現改過") { !m.opened.changed.isEmpty }
    m.forgetPassword(after: ArchiveError.wrongPassword); var stopped = false; m.opened.saveAll { stopped = true }; await wait("問密碼") { m.passwordPrompt != nil }; m.cancelPassword(); await pause(2.3)
    check(m.passwordPrompt == nil && !stopped && m.opened.changed.count == 1, "取消密碼後不會一直重問，修改還在"); m.cancelPassword(); m.close()

    // 外接磁碟不能還原，刪除前要說清楚
    let image = dir.appendingPathComponent("disk.dmg"), mount = dir.appendingPathComponent("mnt"); tool("/usr/bin/hdiutil", ["create", "-size", "8m", "-fs", "HFS+", "-volname", "SZTest", image.path]); tool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-mountpoint", mount.path, image.path])
    let far = mount.appendingPathComponent("far.zip"); try! FileManager.default.copyItem(at: dir.appendingPathComponent("undo.zip"), to: far); m = await load(far); m.selection = [node(m, "z.txt")]; asked = []; m.deleteSelection()
    check(asked.count == 1 && asked[0].contains("沒辦法還原"), "不能還原時刪除前會說", asked); m.close(); tool("/usr/bin/hdiutil", ["detach", "-force", mount.path])

    // 切換清單和圖示
    m = await load(dir.appendingPathComponent("undo.zip")); m.selection = [node(m, "z.txt")]; let c = FileTable.Coordinator(m), table = NSTableView(); table.addTableColumn(NSTableColumn(identifier: .init("name"))); table.dataSource = c; table.delegate = c; c.table = table; c.update()
    check(table.selectedRowIndexes == [1] && m.selection.count == 1, "切換顯示方式後，畫面和實際選取一致", "畫面 \(Array(table.selectedRowIndexes)) 實際 \(m.selection.map(\.name))"); m.close()

    // 自訂卡片說明照目前的語言
    let suite = "small-zip-note-\(UUID().uuidString)", d = UserDefaults(suiteName: suite)!; d.set(try! JSONEncoder().encode([Preset(id: "x", name: "我的", note: "Other language", options: .init())]), forKey: "presets"); check(PresetStore(defaults: d).custom[0].note == PresetStore.describe(.init()), "卡片說明不沿用存檔時的語言"); d.removePersistentDomain(forName: suite)

    // 部分損壞的壓縮檔等使用者決定時結束
    let broken = make("broken.zip", ["好.txt": "好", "壞.txt": "BADBADBAD"], ["-mx=0"]); var bytes = try! Data(contentsOf: broken); let spot = bytes.range(of: Data("BADBADBAD".utf8))!; bytes[spot.lowerBound] = 0x58; try! bytes.write(to: broken)
    m = await load(broken); m.extract(nil, to: newOut("half")); await wait("有損壞") { if case .problem(_, _, true)? = JobCenter.shared.jobs.last?.state { return true }; return false }; asked = []; replies = [1]
    check(app.applicationShouldTerminate(NSApp) == .terminateCancel && asked.count == 1, "還沒決定要不要保留時，結束前會問", asked); JobCenter.shared.jobs.forEach(JobCenter.shared.remove); replies = []; m.close()

    // 「捷徑」還在做的時候結束
    #if BEFORE
    let slow = Task { try await ShortcutWork.run([]) { _, _ in Thread.sleep(forTimeInterval: 1.5); return [] } }
    #else
    let slow = Task { try await ShortcutWork.run([]) { _, _, _ in Thread.sleep(forTimeInterval: 1.5); return [] } }
    #endif
    await wait("捷徑開始") { ShortcutWork.running == 1 }; asked = []; replies = [1]; check(app.applicationShouldTerminate(NSApp) == .terminateCancel && asked.count == 1, "捷徑還在做時，結束前會問", asked); _ = try? await slow.value; replies = []

    #if !BEFORE
    // 換檔前最後再核對一次；失敗時不留下多餘的舊版
    u = make("last.zip", ["a.txt": "1"]); let old = FileStamp(u), other = dir.appendingPathComponent("other.zip"); try! FileManager.default.copyItem(at: u, to: other); let handle = try! FileHandle(forWritingTo: u); try! handle.seekToEnd(); try! handle.write(contentsOf: Data("別人寫的".utf8)); try! handle.close()
    let now = try! Data(contentsOf: u), backup = newOut("backup"); var refused = false; do { _ = try ArchiveEditor.replace(u, with: other, keepingPreviousIn: backup, stamp: old) } catch { refused = true }; check(refused && (try! Data(contentsOf: u)) == now && files(backup).isEmpty, "換檔前被別的程式改過就不蓋掉", files(backup))
    let token = CancelToken(); token.cancel(); refused = false; do { _ = try ArchiveEditor.replace(u, with: other, keepingPreviousIn: backup, stamp: FileStamp(u), token: token) } catch { refused = true }; check(refused && (try! Data(contentsOf: u)) == now, "換檔前取消就不換")
    // 檔名有換行：說清楚；Mac 的自訂圖示檔不受影響
    do { _ = try SevenZip.listFile(["夾/a\nb.txt"]); check(false, "換行檔名要擋下") } catch { check(error.localizedDescription.contains("換行"), "換行檔名說清楚原因", error) }
    check((try? SevenZip.listFile(["夾/Icon\r", "x"])) != nil, "自訂圖示檔不會擋住")
    // 記住密碼要等真的做好
    var done: [[URL]] = []; let item = new.appendingPathComponent("a.txt"), locked = newOut("locked"); chmod(locked.path, 0o500)
    JobCenter.shared.compress(CompressRequest(items: [item], destination: locked, name: "n", options: .init(), password: nil), totalSize: 1) { done.append($0) }; await wait("不能寫入") { !JobCenter.shared.isWorking }; check(done.isEmpty, "沒做成不會記住密碼"); JobCenter.shared.jobs.forEach(JobCenter.shared.remove)
    JobCenter.shared.compress(CompressRequest(items: [item], destination: newOut("ok"), name: "n", options: .init(), password: nil), totalSize: 1) { done.append($0) }; await wait("做好") { !JobCenter.shared.isWorking }; check(done.map { $0.map(\.lastPathComponent) } == [["n.zip"]], "做好才記住", done)
    // 密碼的剪貼板
    let board = NSPasteboard(name: .init("sz-\(UUID().uuidString)")); PasswordVault.copy("p", to: board, clearingAfter: 0.3); check(board.string(forType: .string) == "p", "拷貝密碼"); await pause(0.6); check(board.string(forType: .string) == nil, "時間到自動清掉")
    PasswordVault.copy("p", to: board, clearingAfter: 0.3); board.clearContents(); board.setString("別的", forType: .string); await pause(0.6); check(board.string(forType: .string) == "別的", "不清掉後來拷貝的東西"); board.releaseGlobally()
    // 做完通知、工作中不睡眠
    check(FinishNotice.isNeeded(seconds: 12, isActive: false) && !FinishNotice.isNeeded(seconds: 12, isActive: true) && !FinishNotice.isNeeded(seconds: 3, isActive: false), "夠久、而且在用別的 App 才通知")
    var finished: [String] = []; JobCenter.shared.onFinish = { job, seconds in finished.append(FinishNotice.content(job).title + "|" + FinishNotice.content(job).body); check(seconds >= 0, "有算時間") }
    let big = newOut("big").appendingPathComponent("f"); try! Data((0..<40_000_000).map { _ in UInt8.random(in: 0...255) }).write(to: big)
    JobCenter.shared.compress(CompressRequest(items: [big], destination: newOut("awake"), name: "大", options: .init(format: .sevenZip), password: nil), totalSize: 1); await pause(0.25)
    func awake() -> Bool { tool("/usr/bin/pmset", ["-g", "assertions"]).split(separator: "\n").contains { $0.contains("pid \(getpid())(") && $0.contains("SystemSleep") } }
    check(JobCenter.shared.isWorking && awake(), "工作中不讓 Mac 睡眠"); await wait("做完") { !JobCenter.shared.isWorking }; await pause(0.3); check(!awake(), "做完就放開"); check(finished.count == 1 && finished[0].hasSuffix("|大.7z"), "做完通知一次", finished); JobCenter.shared.onFinish = nil
    #endif

    // 結束時停掉全部工作：排隊中、有人在等的也要收到結果
    let much = newOut("much").appendingPathComponent("f"); try! Data((0..<40_000_000).map { _ in UInt8.random(in: 0...255) }).write(to: much)
    JobCenter.shared.compress(CompressRequest(items: [much], destination: newOut("q"), name: "大", options: .init(format: .sevenZip), password: nil), totalSize: 1)
    m = await load(dir.appendingPathComponent("undo.zip")); let request = m.request(nil, to: newOut("staged")); var result: String?
    Thread.detachNewThread { let text = Result { try JobCenter.stage(request) }.map { _ in "成功" }.mapError { $0 as NSError }; DispatchQueue.main.async { result = "\(text)" } }
    await wait("排隊") { JobCenter.shared.jobs.count == 2 }; var ended = false; JobCenter.shared.cancelAll { ended = true }; await wait("停下來") { ended }; await pause(0.3); check(result != nil, "等待中的拖放也收到取消"); check(!JobCenter.shared.isWorking, "全部停下來"); m.close()

    // 兩個壓縮檔都有未存回的修改時結束：全部列出，全部存回後才結束
    let x = make("one.zip", ["一.txt": "舊"]), y = make("two.zip", ["二.txt": "舊"]), mx = await load(x), my = await load(y); _ = show(mx); _ = show(my)
    write("新一", await openCopy(mx, "一.txt")); write("新二", await openCopy(my, "二.txt")); await wait("發現改過") { mx.opened.changed.count == 1 && my.opened.changed.count == 1 }
    asked = []; replies = [2, 2]; _ = app.applicationShouldTerminate(NSApp); check(asked.count == 1 && asked[0].contains("一.txt") && asked[0].contains("二.txt"), "結束前列出全部沒存回的檔案", asked)
    #if !BEFORE
    NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
        check(content(x, "一.txt") == "新一" && content(y, "二.txt") == "新二", "全部存回後才結束"); MainActor.assumeIsolated { _ = TemporaryFiles.clean(rescuingTo: dir) }; print(failures == 0 ? "全部通過" : "\(failures) 項失敗"); fflush(stdout); _exit(failures == 0 ? 0 : 1)
    }
    replies = [1]; check(app.applicationShouldTerminate(NSApp) == .terminateCancel, "先存回，還不結束"); await pause(20); check(false, "存回後沒有結束")
    #endif
    print("\(failures) 項失敗"); exit(1)
}
setlinebuf(stdout)
MainActor.assumeIsolated { NSApplication.shared.setActivationPolicy(.prohibited); Task { await tests() }; NSApplication.shared.run() }
