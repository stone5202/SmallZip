import SwiftUI

/// 第一次打開時的設定；每一項都可以略過。
struct OnboardingView: View {
    @ObservedObject var apps: DefaultApps
    @ObservedObject var settings: AppSettings
    @ObservedObject var updates: Updates
    @State private var isMenuOn = FinderExtension.isEnabled
    let finish: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 52, height: 52).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("歡迎使用小壓縮").font(.system(size: 24, weight: .bold))
                    Text("設定好這幾項，之後大多不用打開視窗").font(.callout).foregroundStyle(.secondary)
                }
            }
            if !DefaultApps.isInstalled { WarningBanner(text: loc("先把小壓縮移到「應用程式」資料夾，設定才不會失效。")) }
            VStack(spacing: 13) {
                row("doc.zipper", .green, "按兩下就解壓縮", "用小壓縮打開 ZIP、7z、RAR、TAR") {
                    if apps.allMine { Label("已設定", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    else { Button("設為預設") { apps.useThisApp() }.disabled(apps.isChanging) }
                }
                if let problem = apps.problem { Text(problem).font(.caption).foregroundStyle(.secondary) }
                Divider()
                row("cursorarrow.click.2", .blue, "在 Finder 按右鍵", "選單第一層就有壓縮和解壓縮") {
                    if isMenuOn { Label("已開啟", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    else { Button("開啟…") { FinderExtension.openSettings() } }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in isMenuOn = FinderExtension.isEnabled }
                Divider()
                row("trash.fill", .orange, "解開後的壓縮檔", "全部成功才會處理") { AfterExtractPicker(settings: settings) }
                Divider()
                row("arrow.triangle.2.circlepath", .indigo, "檢查新版本", "只連到 GitHub 看版本號碼，不傳送任何資料") { Toggle("檢查新版本", isOn: $updates.isAutomatic).toggleStyle(.switch).controlSize(.small).labelsHidden().tint(Theme.accent) }
            }
            .padding(16).cardSurface()
            HStack {
                Text("之後都能在設定裡更改").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("開始使用", action: finish).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding([.horizontal, .bottom], 24).padding(.top, 4)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .tint(Theme.accent)
    }

    private func row<Control: View>(_ symbol: String, _ color: Color, _ title: LocalizedStringKey, _ note: LocalizedStringKey, @ViewBuilder _ control: () -> Control) -> some View {
        HStack(spacing: 12) { IconChip(symbol: symbol, color: color, size: 30); SettingRow(title, note, control: control).tint(.primary) }
    }
}
