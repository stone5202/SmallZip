import AppKit

// 7zz 提早結束時，寫入它的標準輸入不能讓整個 App 跟著結束。
signal(SIGPIPE, SIG_IGN)
MainActor.assumeIsolated {
    NSApplication.shared.delegate = AppDelegate.shared
    NSApplication.shared.setActivationPolicy(.regular)
    NSApplication.shared.run()
}
