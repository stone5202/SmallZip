import AppKit
import Sparkle

/// 檢查和安裝新版本，用 Sparkle 下載、核對簽名、替換 App。
/// 檢查預設關閉；找到新版本也只是告知，使用者按「更新」才會下載安裝。
@MainActor
final class Updates: NSObject, ObservableObject {
    static let shared = Updates()
    enum State: Equatable {
        case idle, checking, latest
        case available(version: String, notes: String)
        /// 還不知道檔案大小時是 nil。
        case downloading(Double?)
        /// 已經下載好，等其他工作做完。
        case waiting
        case installing
        case failed(String)
    }

    @Published private(set) var state = State.idle
    @Published var isAutomatic = false { didSet { if isAutomatic != oldValue { updater.automaticallyChecksForUpdates = isAutomatic; if isAutomatic { start() } } } }

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// 正在下載或安裝；這時不能因為沒有視窗就自動結束。
    var isUpdating: Bool { switch state { case .downloading, .waiting, .installing: return true; default: return false } }

    private lazy var updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
    private var isStarted = false
    private var expected: UInt64 = 0, received: UInt64 = 0
    /// Sparkle 等著我們回答的事：要不要安裝、要不要取消。
    private var install: ((SPUUserUpdateChoice) -> Void)?
    private var stop: (() -> Void)?

    private override init() {
        super.init()
        // 0.9.1 用自己的設定名稱，沿用使用者選過的。
        let defaults = UserDefaults.standard
        if let old = defaults.object(forKey: "checksUpdates") as? Bool {
            updater.automaticallyChecksForUpdates = old
            defaults.removeObject(forKey: "checksUpdates")
            defaults.removeObject(forKey: "lastUpdateCheck")
        }
        isAutomatic = updater.automaticallyChecksForUpdates
    }

    /// 有開自動檢查時，啟動後交給 Sparkle 安排，一天最多一次。
    func startIfAutomatic() { if isAutomatic { start() } }

    @discardableResult
    private func start() -> Bool {
        if isStarted { return true }
        do { try updater.start(); isStarted = true } catch { state = .failed(Self.explain(error)) }
        return isStarted
    }

    func check() {
        guard !isUpdating, state != .checking, install == nil, start() else { return }
        updater.checkForUpdates()
    }

    /// 使用者按了「更新」。
    func update() {
        guard case .available = state, let install else { return }
        self.install = nil
        state = .downloading(nil)
        install(.install)
    }

    func cancelDownload() { if case .downloading = state { stop?() } }

    /// Sparkle 的訊息有些沒有中文，常見的換成自己的說明；底層原因可能包在裡面。
    private static func explain(_ error: Error) -> String {
        var codes: Set<SUError> = [], next: NSError? = error as NSError
        while let current = next {
            if current.domain == SUSparkleErrorDomain, let code = SUError(rawValue: OSStatus(current.code)) { codes.insert(code) }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        if !codes.isDisjoint(with: [.signatureError, .validationError]) { return loc("更新檔沒有通過簽名核對，所以沒有安裝。") }
        if !codes.isDisjoint(with: [.runningFromDiskImageError, .runningTranslocated]) { return loc("請先把小壓縮移到「應用程式」資料夾，再更新。") }
        if codes.contains(.downloadError) { return loc("現在連不上 GitHub，請稍後再試。") }
        return error.localizedDescription
    }

    /// 還有工作、沒存回的修改或還沒決定的檔案就先等，不能中途換掉 App。
    private func installWhenIdle(_ reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard !AppDelegate.shared.isBusy else {
            state = .waiting
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.installWhenIdle(reply) }
            return
        }
        state = .installing
        reply(.install)
    }

    /// 要結束時又有新的工作而沒結束成，等做完再請 Sparkle 試一次，不會一直停在「正在安裝」。
    private func retryWhenIdle(_ retry: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            guard self.isUpdating else { return }
            if AppDelegate.shared.isBusy { self.state = .waiting } else { self.state = .installing; retry() }
            self.retryWhenIdle(retry)
        }
    }
}

// Sparkle 都在主執行緒呼叫。
extension Updates: SPUUserDriver, SPUUpdaterDelegate {
    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) { reply(.init(automaticUpdateChecks: isAutomatic, sendSystemProfile: false)) }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) { state = .checking }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        install = reply
        self.state = .available(version: item.displayVersionString, notes: (item.itemDescription ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) { state = .latest; acknowledgement() }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        install = nil
        state = .failed(Self.explain(error))
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) { stop = cancellation; expected = 0; received = 0; state = .downloading(nil) }
    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) { expected = length }
    func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        if expected > 0 { state = .downloading(min(1, Double(received) / Double(expected))) }
    }

    func showDownloadDidStartExtractingUpdate() { stop = nil; state = .installing }
    func showExtractionReceivedProgress(_ progress: Double) {}
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) { installWhenIdle(reply) }
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        state = .installing
        if !applicationTerminated { retryWhenIdle(retryTerminatingApplication) }
    }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }

    func dismissUpdateInstallation() {
        install = nil
        stop = nil
        switch state { case .latest, .failed: break; default: state = .idle }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}
}
