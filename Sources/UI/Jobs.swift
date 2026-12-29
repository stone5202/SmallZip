import AppKit
import Combine
import SwiftUI

/// 一件解壓縮或壓縮工作。
@MainActor
final class Job: ObservableObject, Identifiable {
    enum State: Equatable {
        case waiting, running, done
        /// 失敗，或有檔案損壞；canKeep 表示還有解出來的檔案可以留下。
        case problem(title: String, details: [String], canKeep: Bool)
    }

    enum Kind {
        case extract, compress, test, edit
        var running: String { switch self { case .extract: return loc("正在解壓縮"); case .compress: return loc("正在壓縮"); case .test: return loc("正在檢驗"); case .edit: return loc("正在修改壓縮檔") } }
        var done: String { switch self { case .extract: return loc("解壓縮完成"); case .compress: return loc("壓縮完成"); case .test: return loc("沒有損壞"); case .edit: return loc("壓縮檔已更新") } }
        var failed: String { switch self { case .extract: return loc("沒有解開"); case .compress: return loc("沒有壓縮成功"); case .test: return loc("沒有檢驗完成"); case .edit: return loc("壓縮檔沒有修改") } }
    }

    nonisolated let id = UUID()
    let kind: Kind
    let title: String
    let totalSize: Int64
    /// 壓縮檔格式，只用在診斷資訊。
    let format: String
    let token = CancelToken()
    @Published var state = State.waiting
    @Published var fraction = 0.0
    fileprivate var staged: StagedFiles?
    fileprivate var started: Date?
    fileprivate var stateChanges: AnyCancellable?
    /// 做好的檔案，完成後可以按「顯示」。
    @Published fileprivate(set) var results: [URL] = []
    /// 目的地不能寫入時，換個位置重做。
    @Published fileprivate(set) var relocate: ((URL) -> Void)?
    /// 解開後詢問要不要丟到垃圾桶的壓縮檔（含分卷）。
    @Published fileprivate(set) var trashOffer: [URL] = []

    init(_ kind: Kind, title: String, totalSize: Int64, format: String) { self.kind = kind; self.title = title; self.totalSize = totalSize; self.format = format }
}

/// 排隊逐件執行；進度顯示在螢幕右上角的小視窗。
@MainActor
final class JobCenter: ObservableObject {
    static let shared = JobCenter()

    @Published private(set) var jobs: [Job] = []
    private let queue = DispatchQueue(label: "extract", qos: .userInitiated)
    /// 還沒輪到的工作；順序看 jobs。cancel 會通知等結果的人。
    private var waiting: [UUID: (run: () -> Void, cancel: () -> Void)] = [:]
    private var isRunning = false
    private lazy var panel = ProgressPanel(center: self)

    /// 所有工作都處理完、小視窗也收起來之後。
    var onIdle: (() -> Void)?

    /// 部分損壞的壓縮檔解出來的檔案，還在等使用者決定要不要保留。
    var hasLeftovers: Bool { jobs.contains { $0.staged != nil } }
    /// 工作做完或失敗時通知；參數是花了幾秒。
    var onFinish: ((Job, TimeInterval) -> Void)?

    var isWorking: Bool { jobs.contains { $0.state == .running || $0.state == .waiting } }

    /// 解壓縮並放到目的地。密碼不對時不留下紀錄，改由 onWrongPassword 重新詢問。
    func extract(_ request: ExtractRequest, onWrongPassword: @escaping () -> Void) {
        let job = Job(.extract, title: request.archive.lastPathComponent, totalSize: request.totalSize, format: request.listing.type)
        start(job, { try Extractor.extract(request, engine: .bundled(), token: $0, progress: $1) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let staged) where staged.problems.isEmpty:
                // 整包都完整解開，才談得上處理原本的壓縮檔。
                self.finish(job, staged, source: request.selection == nil && request.listing.warnings.isEmpty ? request.archive : nil)
            case .success(let staged):
                job.staged = staged
                job.state = .problem(title: loc("有些檔案沒有完整解開"), details: staged.problems, canKeep: true)
            case .failure(ArchiveError.wrongPassword):
                // 先排進詢問再移除工作，App 才不會以為沒事做而結束。
                onWrongPassword()
                self.remove(job)
            case .failure(let error):
                self.fail(job, error) { folder in
                    var request = request
                    request.destination = folder
                    self.extract(request, onWrongPassword: onWrongPassword)
                }
            }
        }
    }

    /// 壓縮並放到目的地。
    func compress(_ request: CompressRequest, totalSize: Int64, onDone: (([URL]) -> Void)? = nil) {
        let title = request.options.separate ? loc("\(request.items.count) 個壓縮檔") : Compressor.fileName(request.name, options: request.options)
        let job = Job(.compress, title: title, totalSize: totalSize, format: request.options.format.title)
        start(job, { try Compressor.compress(request, engine: .bundled(), token: $0, progress: $1) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let staged) where staged.problems.isEmpty:
                self.finish(job, staged)
                if !job.results.isEmpty { onDone?(job.results) }
            case .success(let staged):
                job.staged = staged
                job.state = .problem(title: loc("有些檔案沒有壓進去"), details: staged.problems, canKeep: true)
            case .failure(let error):
                self.fail(job, error) { folder in
                    var request = request
                    request.destination = folder
                    self.compress(request, totalSize: totalSize, onDone: onDone)
                }
            }
        }
    }

    /// 只檢查壓縮檔有沒有損壞，不留下檔案。
    func test(_ request: ExtractRequest, onWrongPassword: @escaping () -> Void) {
        let job = Job(.test, title: request.archive.lastPathComponent, totalSize: request.totalSize, format: request.listing.type)
        start(job, { try SevenZip.bundled().test(request.archive, compressedTar: request.listing.isCompressedTar, password: request.password, token: $0, progress: $1) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success([]): self.complete(job)
            case .success(let problems): job.state = .problem(title: loc("壓縮檔有損壞"), details: problems.map(request.tree.readable), canKeep: false)
            case .failure(ArchiveError.wrongPassword): self.remove(job); onWrongPassword()
            case .failure(let error): self.fail(job, error)
            }
        }
    }

    /// 直接修改壓縮檔；成功時交回修改前的版本。
    func edit(_ request: EditRequest, size: Int64, keepingPreviousIn backup: URL?, completion: @escaping (Result<URL?, Error>) -> Void) {
        let job = Job(.edit, title: request.archive.lastPathComponent, totalSize: size, format: request.listing.type)
        start(job, { try ArchiveEditor.apply(request, keepingPreviousIn: backup, engine: .bundled(), token: $0, progress: $1) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success: self.complete(job)
            case .failure(ArchiveError.wrongPassword): self.remove(job)
            case .failure(let error): self.fail(job, error)
            }
            completion(result)
        }
    }

    /// 拖放用：解好先放著，由 Finder 一個一個來拿。在背景執行緒呼叫，會等到解完。
    nonisolated static func stage(_ request: ExtractRequest) throws -> StagedFiles {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var outcome: Result<StagedFiles, Error> = .failure(ArchiveError.cancelled)
        DispatchQueue.main.async {
            let job = Job(.extract, title: request.archive.lastPathComponent, totalSize: request.totalSize, format: request.listing.type)
            let center = shared
            center.start(job, { try Extractor.extract(request, engine: .bundled(), token: $0, progress: $1) }) { result in
                outcome = result
                switch result {
                case .success(let staged) where staged.problems.isEmpty: center.complete(job)
                case .success(let staged): job.state = .problem(title: loc("有些檔案沒有完整解開"), details: staged.problems, canKeep: false)
                case .failure(let error): center.fail(job, error)
                }
                done.signal()
            }
        }
        done.wait()
        return try outcome.get()
    }

    private func start<Output>(_ job: Job, _ work: @escaping @Sendable (CancelToken, @escaping (Double) -> Void) throws -> Output, completion: @escaping @MainActor (Result<Output, Error>) -> Void) {
        // 整張清單也要跟著狀態更新：失敗時收起「收合」，縮成膠囊時自動展開。
        job.stateChanges = job.$state.dropFirst().sink { [weak self, weak job] state in
            self?.objectWillChange.send()
            // 之後按「保留」又變成完成時不用再通知一次。
            guard state != .running, state != .waiting, let job, let started = job.started else { return }
            job.started = nil
            DispatchQueue.main.async { self?.onFinish?(job, Date().timeIntervalSince(started)) }
        }
        jobs.append(job)
        panel.show()
        let token = job.token
        waiting[job.id] = ({ [queue] in
            queue.async {
                // 工作中不讓 Mac 因為閒置而睡眠；螢幕還是可以關。
                let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "SmallZip")
                defer { ProcessInfo.processInfo.endActivity(activity) }
                let result = Result {
                    try work(token) { value in DispatchQueue.main.async { job.fraction = max(job.fraction, value) } }
                }
                DispatchQueue.main.async {
                    self.isRunning = false
                    completion(result)
                    self.runNext()
                }
            }
        }, { completion(.failure(ArchiveError.cancelled)) })
        runNext()
    }

    private func runNext() {
        guard !isRunning, let job = jobs.first(where: { waiting[$0.id] != nil }), let next = waiting.removeValue(forKey: job.id) else { return }
        isRunning = true
        job.started = Date()
        job.state = .running
        next.run()
    }

    /// 排到其他等待中的工作前面。
    func prioritize(_ job: Job) {
        guard job.state == .waiting, let old = jobs.firstIndex(where: { $0 === job }), let first = jobs.firstIndex(where: { $0.state == .waiting }), first < old else { return }
        jobs.insert(jobs.remove(at: old), at: first)
    }

    private func finish(_ job: Job, _ staged: StagedFiles, source: URL? = nil) {
        do {
            let urls = try staged.deliver()
            job.results = urls
            if AppSettings.shared.revealsResult { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            if staged.droppedLinks.isEmpty { handle(source, job) } else {
                job.state = .problem(title: loc("已解壓縮，但有連結沒有保留"),
                                     details: [loc("這些連結指向壓縮檔以外的位置，為了安全已略過：")] + staged.droppedLinks, canKeep: false)
            }
        } catch { fail(job, error) }
    }

    /// 解開之後依設定處理原本的壓縮檔。
    private func handle(_ archive: URL?, _ job: Job) {
        // 唯讀的磁碟上本來就刪不掉，不用再提醒一次。
        guard let archive, FileManager.default.isDeletableFile(atPath: archive.path) else { return complete(job) }
        switch AppSettings.shared.afterExtract {
        case .keep: complete(job)
        case .trash: moveToTrash(Extractor.volumes(of: archive), job)
        case .ask:
            job.trashOffer = Extractor.volumes(of: archive)
            job.fraction = 1
            job.state = .done
        }
    }

    /// 只丟到垃圾桶，不會直接刪除；沒有垃圾桶的磁碟就保留原檔並說明。
    func moveToTrash(_ files: [URL], _ job: Job) {
        job.trashOffer = []
        do {
            for file in files { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
            complete(job)
        } catch { job.state = .problem(title: loc("已解壓縮，但壓縮檔還在原處"), details: [loc("沒有辦法丟到垃圾桶：\(error.localizedDescription)")], canKeep: false) }
    }

    private func complete(_ job: Job) {
        job.trashOffer = []
        job.fraction = 1
        job.state = .done
        // 沒有自動打開 Finder 時多留幾秒，讓使用者按「顯示」。
        let seconds = job.kind == .test || !(job.results.isEmpty || AppSettings.shared.revealsResult) ? 6.0 : 2.0
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { self.remove(job) }
    }

    func reveal(_ job: Job) { NSWorkspace.shared.activateFileViewerSelecting(job.results); if job.trashOffer.isEmpty { remove(job) } }
    func keepArchive(_ job: Job) { complete(job) }

    private func fail(_ job: Job, _ error: Error, relocate: ((URL) -> Void)? = nil) {
        if case ArchiveError.cancelled = error { remove(job); return }
        if case ArchiveError.notWritable = error { job.relocate = relocate }
        job.state = .problem(title: job.kind.failed, details: [error.localizedDescription], canKeep: false)
    }

    // MARK: 使用者操作

    /// 換個位置重做；先開始新的，舊的才移除。
    func relocate(_ job: Job, to folder: URL) {
        guard let relocate = job.relocate else { return }
        job.relocate = nil
        relocate(folder)
        remove(job)
    }

    func relocateToChosenFolder(_ job: Job) {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        if let folder = AppSettings.chooseFolder(startingAt: desktop, prompt: loc("存到這裡")) { relocate(job, to: folder) }
    }

    func cancel(_ job: Job) { job.token.cancel(); waiting.removeValue(forKey: job.id)?.cancel() }

    func cancelActive() { jobs.filter { $0.state == .running || $0.state == .waiting }.forEach(cancel) }

    /// 保留損壞壓縮檔裡已經解出來的檔案。
    func keep(_ job: Job) {
        guard let staged = job.staged else { return }
        job.staged = nil
        do {
            NSWorkspace.shared.activateFileViewerSelecting(try staged.deliver())
            remove(job)
        } catch { fail(job, error) }
    }

    func remove(_ job: Job) {
        job.staged = nil
        jobs.removeAll { $0.id == job.id }
        if jobs.isEmpty { panel.hide(); onIdle?() }
    }

    /// 結束 App 前停止所有工作，等暫存檔清乾淨再繼續。
    func cancelAll(then finished: @escaping () -> Void) {
        onIdle = nil   // 已經在結束了，不要再觸發一次
        jobs.forEach { $0.token.cancel(); $0.staged = nil }
        // 還沒輪到的也要通知，不然等結果的人（例如拖到 Finder）會一直等。
        let cancelled = waiting.values.map(\.cancel)
        waiting = [:]
        cancelled.forEach { $0() }
        queue.async { DispatchQueue.main.async(execute: finished) }
    }
}

// MARK: - 進度小視窗

@MainActor
final class ProgressPanel {
    private let window: NSPanel

    init(center: JobCenter) {
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 100),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = true
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.title = loc("小壓縮進度")
        let view = NSHostingView(rootView: ProgressList(center: center) { [weak self] in self?.resize(to: $0) })
        view.sizingOptions = []
        window.contentView = view
    }

    func show() {
        guard !window.isVisible else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x: area.maxX - window.frame.width - 16, y: area.maxY - 12))
        }
        window.orderFrontRegardless()
    }

    func hide() { window.orderOut(nil) }

    /// 內容增減時固定右上角，不會跳動。
    private func resize(to size: CGSize) {
        guard size.height > 0, abs(window.frame.height - size.height) > 0.5 || abs(window.frame.width - size.width) > 0.5 else { return }
        var frame = window.frame
        frame.origin.y += frame.height - size.height
        frame.origin.x += frame.width - size.width
        frame.size = size
        window.setFrame(frame, display: true)
        window.invalidateShadow()
    }
}

struct ProgressList: View {
    @ObservedObject var center: JobCenter
    let onSize: (CGSize) -> Void
    @State private var isCollapsed = false
    /// 超過四件時，展開看全部。
    @State private var showsAll = false

    private var active: [Job] { center.jobs.filter { $0.state == .running || $0.state == .waiting } }
    /// 收合時如果有失敗或要回答的事，自動展開。
    private var showsCapsule: Bool { isCollapsed && active.count == center.jobs.count && !active.isEmpty }

    var body: some View {
        Group {
            if showsCapsule, let job = active.first { CapsuleRow(job: job, count: active.count) { isCollapsed = false } } else { list }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { geo in
            Color.clear.onAppear { onSize(geo.size) }.onChange(of: geo.size) { _, size in onSize(size) }
        })
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .tint(Theme.accent)
    }

    private var list: some View {
        VStack(spacing: 10) {
            if showsAll, center.jobs.count > 4 {
                ScrollView { LazyVStack(spacing: 10) { ForEach(center.jobs) { JobRow(job: $0, center: center) } } }.frame(height: 380)
            } else { ForEach(center.jobs.prefix(4)) { JobRow(job: $0, center: center) } }
            if !active.isEmpty {
                HStack(spacing: 12) {
                    if center.jobs.count > 4 { Button(showsAll ? "只顯示前幾件" : "還有 \(center.jobs.count - 4) 件…") { showsAll.toggle() } }
                    Spacer()
                    if active.count > 1 { Button("全部取消") { center.cancelActive() } }
                    Button("收合") { isCollapsed = true }.help("縮成小膠囊，工作繼續進行")
                }
                .buttonStyle(.plain).font(.callout).padding(.horizontal, 6)
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

/// 收合後的小膠囊，按一下展開。
private struct CapsuleRow: View {
    @ObservedObject var job: Job
    let count: Int
    let expand: () -> Void

    var body: some View {
        Button(action: expand) {
            HStack(spacing: 9) {
                RingGauge(fraction: job.fraction, lineWidth: 4) { EmptyView() }.frame(width: 20, height: 20)
                Text("\(Int(job.fraction * 100))%").font(.callout.weight(.semibold)).monospacedDigit()
                if count > 1 { Text("共 \(count) 件").font(.callout).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 14).frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
        .accessibilityLabel("展開進度")
    }
}

private struct JobRow: View {
    @ObservedObject var job: Job
    let center: JobCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                gauge.frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(heading).font(.headline).lineLimit(2)
                    Text(job.title).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if case .running = job.state {
                        Text("\(formatBytes(Int64(Double(job.totalSize) * job.fraction)))／\(formatBytes(job.totalSize))")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                // 修改壓縮檔要照原本的順序，不能插隊。
                if job.state == .waiting, job.kind != .edit, center.jobs.first(where: { $0.state == .waiting }) !== job {
                    Button { center.prioritize(job) } label: { Image(systemName: "arrow.up.circle.fill").font(.title3).symbolRenderingMode(.hierarchical) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("下一個先做").accessibilityLabel("下一個先做 \(job.title)")
                }
                if job.state == .running || job.state == .waiting {
                    Button { center.cancel(job) } label: { Image(systemName: "xmark.circle.fill").font(.title3).symbolRenderingMode(.hierarchical) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("取消").accessibilityLabel("取消 \(job.title)")
                } else if job.state == .done, !job.results.isEmpty, !AppSettings.shared.revealsResult {
                    Button("顯示") { center.reveal(job) }.controlSize(.small).tint(.primary).accessibilityLabel("在 Finder 顯示 \(job.title)")
                }
            }
            if !job.trashOffer.isEmpty {
                HStack {
                    Text("原本的壓縮檔？").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("保留") { center.keepArchive(job) }
                    Button("丟到垃圾桶") { center.moveToTrash(job.trashOffer, job) }
                }
                .controlSize(.small).tint(.primary)
            }
            if case .problem(_, let details, let canKeep) = job.state {
                Text((details.prefix(5) + (details.count > 5 ? [loc("…共 \(details.count) 個問題")] : [])).joined(separator: "\n"))
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if job.relocate != nil {
                    HStack {
                        Spacer()
                        Button("取消") { center.remove(job) }
                        Button("其他位置…") { center.relocateToChosenFolder(job) }
                        Button("存到桌面") { center.relocate(job, to: FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]) }
                    }
                    .controlSize(.small)
                } else { HStack {
                    Button("複製診斷資訊") { Diagnostics.copy(job) }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).help("回報問題時可以貼上，不含檔名和密碼")
                    Spacer()
                    if canKeep {
                        Button("不要保留") { center.remove(job) }
                        Button(job.kind == .extract ? "保留已解出的檔案" : "仍然保留壓縮檔") { center.keep(job) }
                    } else {
                        Button("好") { center.remove(job) }
                    }
                }
                .controlSize(.small) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(cornerRadius: 14)
    }

    private var heading: String {
        switch job.state {
        case .waiting: return loc("等待中")
        case .running: return job.kind.running
        case .done: return job.kind.done
        case .problem(let title, _, _): return title
        }
    }

    @ViewBuilder private var gauge: some View {
        switch job.state {
        case .done:
            RingGauge(fraction: 1, color: .green, lineWidth: 5) { Image(systemName: "checkmark").font(.headline).foregroundStyle(.green) }
        case .problem:
            RingGauge(fraction: 1, color: .orange, lineWidth: 5) { Image(systemName: "exclamationmark").font(.headline).foregroundStyle(.orange) }
        default:
            RingGauge(fraction: job.fraction, lineWidth: 5) {
                Text("\(Int(job.fraction * 100))%").font(.system(size: 11, weight: .bold, design: .rounded)).monospacedDigit()
            }
        }
    }
}
