import AppKit
@preconcurrency import UserNotifications

/// 做得比較久的工作完成或失敗時，用系統通知告訴正在用別的 App 的人。要不要顯示由「系統設定 → 通知」決定。
@MainActor
final class FinishNotice: NSObject, UNUserNotificationCenterDelegate {
    static let shared = FinishNotice()
    /// 這麼久才算久；很快做完的看進度小視窗就好。
    static let minimum: TimeInterval = 10

    func start() {
        UNUserNotificationCenter.current().delegate = self
        JobCenter.shared.onFinish = { job, seconds in
            guard Self.isNeeded(seconds: seconds, isActive: NSApp.isActive) else { return }
            let content = Self.content(job)
            // 第一次需要通知時才詢問；不允許就算了，工作本身不受影響。
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { isAllowed, _ in
                if isAllowed { UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) }
            }
        }
    }

    static func isNeeded(seconds: TimeInterval, isActive: Bool) -> Bool { seconds >= minimum && !isActive }

    static func content(_ job: Job) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        if case .problem(let title, _, _) = job.state { content.title = title } else { content.title = job.kind.done }
        content.body = job.title
        content.sound = .default
        content.userInfo = ["files": job.results.map(\.path)]
        return content
    }

    /// 點通知就在 Finder 顯示做好的檔案。
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let paths = response.notification.request.content.userInfo["files"] as? [String] ?? []
        DispatchQueue.main.async {
            let files = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
            AppDelegate.shared.quitIfIdle()
            done()
        }
    }
}
