import FinderSync
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, extract, compress, finder, defaults, about
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self { case .general: "一般"; case .extract: "解壓縮"; case .compress: "壓縮"; case .finder: "Finder 右鍵"; case .defaults: "預設程式"; case .about: "關於" }
    }
    var symbol: String {
        switch self { case .general: "gearshape.fill"; case .extract: "arrow.up.bin.fill"; case .compress: "archivebox.fill"; case .finder: "cursorarrow.click.2"; case .defaults: "app.badge.checkmark.fill"; case .about: "info" }
    }
    var color: Color {
        switch self { case .general: .gray; case .extract: Theme.accent; case .compress: .indigo; case .finder: .blue; case .defaults: .green; case .about: .orange }
    }
}

@MainActor
final class SettingsRouter: ObservableObject { @Published var page = SettingsPage.general }

struct SettingsView: View {
    @ObservedObject var router: SettingsRouter
    @ObservedObject var settings: AppSettings
    @ObservedObject var store: PresetStore
    @ObservedObject var apps: DefaultApps
    let showOnboarding: () -> Void
    @State private var isMenuOn = FinderExtension.isEnabled

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsPage.allCases) { page in
                    Button { router.page = page } label: {
                        HStack(spacing: 9) { IconChip(symbol: page.symbol, color: page.color, size: 22); Text(page.title); Spacer(minLength: 0) }
                            .padding(.horizontal, 8).frame(height: 34)
                            .background(Theme.accent.opacity(router.page == page ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(router.page == page ? .isSelected : [])
                }
                Spacer()
            }
            .padding(10).padding(.top, 28)
            .frame(width: 172)
            .background(Color.secondary.opacity(0.06))
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(router.page.title).font(.system(size: 20, weight: .bold)).accessibilityAddTraits(.isHeader)
                    page
                }
                .padding(20).padding(.top, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: 660, height: 460)
        .ignoresSafeArea()
        .tint(Theme.accent)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in apps.refresh(); isMenuOn = FinderExtension.isEnabled }
    }

    @ViewBuilder private var page: some View {
        switch router.page {
        case .general: general
        case .extract: extract
        case .compress: compress
        case .finder: finder
        case .defaults: defaultApps
        case .about: AboutPage(updates: .shared)
        }
    }

    // MARK: 各頁

    private var general: some View {
        Group {
            card {
                SettingRow("完成後在 Finder 顯示", "解壓縮和壓縮都適用") { Toggle("完成後在 Finder 顯示", isOn: $settings.revealsResult).switchStyle() }
                Divider()
                SettingRow("介面語言", "依照系統設定，支援繁體中文和英文") { Button("更改…") { SystemSettings.open("com.apple.Localization-Settings.extension") }.tint(.primary) }
                Divider()
                SettingRow("最近打開的檔案", "只記在這台 Mac，顯示在「檔案」選單") { Button("清除") { NSDocumentController.shared.clearRecentDocuments(nil) }.tint(.primary) }
            }
            card { SettingRow("首次設定", "重新走一次第一次打開時的畫面") { Button("打開…", action: showOnboarding).tint(.primary) } }
        }
    }

    private var extract: some View {
        Group {
            card {
                SettingRow("按兩下壓縮檔時", "按住 Option 再按兩下，會改用另一種") {
                    Picker("按兩下壓縮檔時", selection: $settings.openAction) {
                        Text("直接解壓縮").tag(AppSettings.OpenAction.extract)
                        Text("打開視窗").tag(AppSettings.OpenAction.browse)
                    }
                    .menuStyle()
                }
                Divider()
                SettingRow("解壓縮到", settings.destination == .folder ? "\(settings.folder.path)" : nil) {
                    HStack(spacing: 8) {
                        if settings.destination == .folder {
                            Button("更改…") { if let folder = AppSettings.chooseFolder(startingAt: settings.folder, prompt: loc("選擇")) { settings.folder = folder } }.tint(.primary)
                        }
                        Picker("解壓縮到", selection: $settings.destination) {
                            Text("壓縮檔旁邊").tag(AppSettings.Destination.beside)
                            Text("固定的資料夾").tag(AppSettings.Destination.folder)
                            Text("每次詢問").tag(AppSettings.Destination.ask)
                        }
                        .menuStyle()
                    }
                }
                Divider()
                SettingRow("完成後的壓縮檔", "只有整包都成功解開才會處理，分卷會一起處理") { AfterExtractPicker(settings: settings) }
            }
            note("已有同名的檔案不會被覆蓋，新的會加上編號。")
        }
    }

    private var compress: some View {
        Group {
            card {
                ForEach(store.all) { preset in
                    if preset.id != store.all.first?.id { Divider() }
                    HStack(spacing: 10) {
                        IconChip(symbol: preset.symbol, color: preset.color, size: 26)
                        VStack(alignment: .leading, spacing: 1) { Text(preset.name); Text(preset.note).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if !preset.isBuiltIn {
                            Button(role: .destructive) { store.remove(preset.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless).help("刪除這張卡片").accessibilityLabel("刪除 \(preset.name)")
                        }
                        if preset.id == store.defaultID { Text("預設").font(.callout.weight(.semibold)).foregroundStyle(Theme.accent) }
                        else { Button("設為預設") { store.defaultID = preset.id }.tint(.primary) }
                    }
                }
            }
            note("在「建立壓縮檔」改好設定後，可以存成自己的卡片。")
        }
    }

    /// 和 Info.plist 的 NSServices 相同。
    private static let services: [LocalizedStringKey] = ["用小壓縮解壓縮到這裡", "用小壓縮壓縮…", "用小壓縮壓縮給 Windows"]

    private var finder: some View {
        Group {
            card {
                SettingRow("右鍵第一層選單", isMenuOn ? "已開啟，在 Finder 選取檔案按右鍵就看得到" : "在系統設定裡打開「小壓縮」") {
                    Button(isMenuOn ? "更改…" : "開啟…") { FinderExtension.openSettings() }.tint(.primary)
                }
            }
            card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("「服務」子選單裡也有這些項目：")
                    ForEach(Self.services.indices, id: \.self) { index in Label { Text(Self.services[index]) } icon: { Image(systemName: "checkmark").foregroundStyle(Theme.accent) } }
                }
                Divider()
                SettingRow("選擇要顯示的項目", "鍵盤 → 鍵盤快速鍵 → 服務") { Button("打開系統設定…") { SystemSettings.openServices() }.tint(.primary) }
            }
            note("在系統設定裡也可以替每個項目指定快速鍵。")
        }
    }

    private var defaultApps: some View {
        Group {
            if !DefaultApps.isInstalled { WarningBanner(text: loc("先把小壓縮移到「應用程式」資料夾，設定才不會失效。")) }
            card {
                HStack {
                    Text(apps.problem ?? loc("按兩下壓縮檔時用哪個程式打開")).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("全部改用小壓縮") { apps.useThisApp() }.disabled(apps.allMine || apps.isChanging)
                }
                ForEach(ArchiveFormat.all) { format in
                    Divider()
                    HStack {
                        Text(verbatim: format.title)
                        Spacer()
                        Menu {
                            ForEach(apps.choices(format)) { app in Button { apps.set(app.url, for: [format]) } label: { Text(verbatim: app.name) } }
                        } label: { Text(verbatim: apps.current[format.id]?.name ?? "—") }
                            .fixedSize().tint(.primary).disabled(apps.isChanging).accessibilityLabel("\(format.title) 的預設程式")
                    }
                }
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11, content: content).padding(14).frame(maxWidth: .infinity, alignment: .leading).cardSurface(cornerRadius: 12)
    }

    private func note(_ text: LocalizedStringKey) -> some View { Text(text).font(.callout).foregroundStyle(.secondary) }
}

struct AfterExtractPicker: View {
    @ObservedObject var settings: AppSettings
    var body: some View {
        Picker("完成後的壓縮檔", selection: $settings.afterExtract) {
            Text("保留").tag(AppSettings.AfterExtract.keep)
            Text("每次詢問").tag(AppSettings.AfterExtract.ask)
            Text("丟到垃圾桶").tag(AppSettings.AfterExtract.trash)
        }
        .menuStyle()
    }
}

/// 設定的一列：左邊名稱和說明，右邊控制項。
struct SettingRow<Control: View>: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey?
    let control: Control

    init(_ title: LocalizedStringKey, _ note: LocalizedStringKey? = nil, @ViewBuilder control: () -> Control) { self.title = title; self.note = note; self.control = control() }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            control.fixedSize()
        }
    }
}

private extension View {
    func switchStyle() -> some View { toggleStyle(.switch).controlSize(.small).labelsHidden() }
    func menuStyle() -> some View { pickerStyle(.menu).labelsHidden().tint(.primary) }
}

private struct AboutPage: View {
    @ObservedObject var updates: Updates

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("小壓縮").font(.title2.bold())
                    Text("版本 \(Updates.version)").foregroundStyle(.secondary).monospacedDigit().textSelection(.enabled)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                SettingRow("自動檢查新版本", "一天最多一次，只連到 GitHub 看版本號碼") { Toggle("自動檢查新版本", isOn: $updates.isAutomatic).switchStyle() }
                HStack {
                    Text(status).foregroundStyle(.secondary)
                    Spacer()
                    if case .available = updates.state { Button("下載頁面") { NSWorkspace.shared.open(Updates.page) } }
                    Button("立即檢查") { updates.check() }.disabled(updates.state == .checking)
                }
                .tint(.primary)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).cardSurface(cornerRadius: 12)
            VStack(alignment: .leading, spacing: 8) {
                Text("解壓縮引擎").font(.headline)
                Text("使用 7-Zip 26.06，版權屬於 Igor Pavlov，以 GNU LGPL 授權；RAR 的部分另有 unRAR 使用限制，只能解壓縮。").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("授權全文") { if let file = Bundle.main.url(forResource: "7-Zip-License", withExtension: "txt") { NSWorkspace.shared.open(file) } }
                    Button("7-Zip 原始碼") { NSWorkspace.shared.open(URL(string: "https://github.com/ip7z/7zip/tree/26.06")!) }
                }
                .tint(.primary)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).cardSurface(cornerRadius: 12)
        }
    }
}

private extension AboutPage {
    var status: LocalizedStringKey {
        switch updates.state {
        case .idle: ""
        case .checking: "正在檢查…"
        case .latest: "已經是最新版本"
        case .available(let version): "有新版本 \(version)"
        case .failed: "現在查不到，請稍後再試"
        }
    }
}

/// 右鍵第一層選單由系統的 Finder 擴充功能提供，要使用者自己在系統設定打開。
@MainActor
enum FinderExtension {
    static var isEnabled: Bool { FIFinderSyncController.isExtensionEnabled }
    static func openSettings() { FIFinderSyncController.showExtensionManagementInterface() }
}

@MainActor
enum SystemSettings {
    static func open(_ page: String) { if let url = URL(string: "x-apple.systempreferences:" + page) { NSWorkspace.shared.open(url) } }
    static func openServices() { open("com.apple.Keyboard-Settings.extension") }
}
