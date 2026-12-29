import SwiftUI
import UniformTypeIdentifiers

struct WelcomeView: View {
    @ObservedObject var updates: Updates
    let open: ([URL]) -> Void
    let choose: () -> Void
    let compress: () -> Void
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 52, height: 52).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("小壓縮").font(.system(size: 26, weight: .bold))
                    Text("ZIP、7z、RAR、TAR 都能打開，中文檔名不亂碼").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if case .available(let version, _) = updates.state { Button("有新版本 \(version)") { AppDelegate.shared.showSettings(.about) }.tint(.primary) }
            }
            VStack(spacing: 14) {
                Image(systemName: isTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(isTargeted ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
                Text("把檔案拖到這裡").font(.headline)
                Text("壓縮檔會打開，其他檔案和資料夾會拿來壓縮").font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button("建立壓縮檔…", action: compress).tint(.primary)
                    Button("打開壓縮檔…", action: choose).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
                .controlSize(.large)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cardSurface(fill: isTargeted ? 0.16 : 0.08)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.panelRadius, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [7, 5])).opacity(isTargeted ? 1 : 0)
            )
        }
        .padding([.horizontal, .bottom], 24)
        .padding(.top, 4)
        .frame(width: 480, height: 300)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            open(files)
            return !files.isEmpty
        } isTargeted: { isTargeted = $0 }
        .tint(Theme.accent)
    }
}
