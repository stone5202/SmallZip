import SwiftUI

/// 新增或修改自己的卡片。只列出改過的項目，其他用預設值，畫面才不會一次擠滿所有選項。
struct PresetEditor: View {
    private enum Field: CaseIterable, Identifiable {
        case strength, windows, separate, date, encryption, split, excludes
        var id: Self { self }
        var title: LocalizedStringKey {
            switch self {
            case .strength: "壓縮強度"; case .windows: "檔名給 Windows 用"; case .separate: "每個項目各自壓縮"; case .date: "檔名加上今天日期"
            case .encryption: "加密方式"; case .split: "分卷"; case .excludes: "不要放進去"
            }
        }
        func applies(to format: CompressOptions.Format) -> Bool {
            switch self { case .strength: format != .tar; case .encryption: format == .zip; case .split: !format.isTar; default: true }
        }
    }

    @State private var name: String
    @State private var options: CompressOptions
    @State private var added: Set<Field>
    private let isNew: Bool
    private let save: (String, CompressOptions) -> Void
    private let cancel: () -> Void

    init(_ preset: Preset?, save: @escaping (String, CompressOptions) -> Void, cancel: @escaping () -> Void) {
        let options = preset?.options ?? CompressOptions(), normal = CompressOptions()
        var changed = Set<Field>()
        if options.strength != normal.strength { changed.insert(.strength) }
        if options.forWindows { changed.insert(.windows) }
        if options.separate { changed.insert(.separate) }
        if options.appendDate { changed.insert(.date) }
        if options.encryption != normal.encryption { changed.insert(.encryption) }
        if options.splitSize != 0 { changed.insert(.split) }
        if !options.excludes.isEmpty { changed.insert(.excludes) }
        _name = State(initialValue: preset?.name ?? "")
        _options = State(initialValue: options)
        _added = State(initialValue: changed)
        isNew = preset == nil
        self.save = save
        self.cancel = cancel
    }

    private var available: [Field] { Field.allCases.filter { !added.contains($0) && $0.applies(to: options.format) } }
    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "新增卡片" : "修改卡片").font(.headline)
            VStack(alignment: .leading, spacing: 11) {
                row("名稱") { TextField("名稱", text: $name).textFieldStyle(.roundedBorder).labelsHidden().frame(width: 220) }
                Divider()
                row("格式") {
                    Picker("格式", selection: $options.format) { ForEach(CompressOptions.Format.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) } }.labelsHidden().fixedSize()
                }
                ForEach(Field.allCases.filter { added.contains($0) && $0.applies(to: options.format) }) { field in
                    Divider()
                    HStack(spacing: 8) {
                        row(field.title) { control(field) }
                        Button { added.remove(field); reset(field) } label: { Image(systemName: "minus.circle.fill").symbolRenderingMode(.hierarchical) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("改回預設值").accessibilityLabel(Text("把「\(Text(field.title))」改回預設值"))
                    }
                }
            }
            .padding(14).cardSurface(cornerRadius: 12)
            HStack {
                Menu("加入設定") { ForEach(available) { field in Button { added.insert(field); turnOn(field) } label: { Text(field.title) } } }
                    .fixedSize().disabled(available.isEmpty)
                Spacer()
                Button("取消", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button("儲存") {
                    // 這個格式用不到的設定不要留著。
                    Field.allCases.filter { !$0.applies(to: options.format) }.forEach(reset)
                    save(trimmed, options)
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .padding(20).frame(width: 460)
        .tint(Theme.accent)
    }

    @ViewBuilder private func control(_ field: Field) -> some View {
        switch field {
        case .strength: Picker("壓縮強度", selection: $options.strength) { ForEach(CompressOptions.strengthTitles.indices, id: \.self) { Text(CompressOptions.strengthTitles[$0]).tag($0) } }.labelsHidden().fixedSize()
        case .windows: Image(systemName: "checkmark").accessibilityLabel("已開啟")
        case .separate: Image(systemName: "checkmark").accessibilityLabel("已開啟")
        case .date: Image(systemName: "checkmark").accessibilityLabel("已開啟")
        case .encryption: Text("傳統加密").help("傳統加密：檔案總管能直接開，容易被破解")
        case .split: Picker("分卷", selection: $options.splitSize) { ForEach(CompressOptions.splitSizes.filter { $0 > 0 }, id: \.self) { Text("每卷 \($0) MB").tag($0) } }.labelsHidden().fixedSize()
        case .excludes: TextField("不要放進去", text: $options.excludes, prompt: Text(verbatim: "node_modules, *.tmp")).textFieldStyle(.roundedBorder).labelsHidden().frame(width: 200)
        }
    }

    private func turnOn(_ field: Field) {
        switch field {
        case .strength: options.strength = 4
        case .windows: options.forWindows = true
        case .separate: options.separate = true
        case .date: options.appendDate = true
        case .encryption: options.encryption = .zipCrypto
        case .split: options.splitSize = 25
        case .excludes: break
        }
    }

    private func reset(_ field: Field) {
        let normal = CompressOptions()
        switch field {
        case .strength: options.strength = normal.strength
        case .windows: options.forWindows = normal.forWindows
        case .separate: options.separate = normal.separate
        case .date: options.appendDate = normal.appendDate
        case .encryption: options.encryption = normal.encryption
        case .split: options.splitSize = normal.splitSize
        case .excludes: options.excludes = normal.excludes
        }
    }

    private func row<Content: View>(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> Content) -> some View { HStack(spacing: 8) { Text(title); Spacer(minLength: 8); content() } }
}

/// 右鍵選單的項目：打勾決定要不要顯示，拖拉調整順序。
struct FinderMenuEditor: View {
    @ObservedObject var store: PresetStore
    @State private var config = MenuConfig(from: .standard)
    @State private var services = MenuConfig.activeServices()

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("選到壓縮檔時").font(.callout.weight(.semibold))
            list(.archives)
            Text("選到其他檔案時").font(.callout.weight(.semibold))
            list(.files)
            Divider()
            SettingRow("收進「小壓縮」子選單", "右鍵選單只多一行") {
                Toggle("收進「小壓縮」子選單", isOn: Binding(get: { config.usesSubmenu }, set: { config.usesSubmenu = $0; save() })).toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
            SettingRow("不和「服務」重複", "「服務」已經打開的動作，這裡就不再顯示") {
                Toggle("不和「服務」重複", isOn: Binding(get: { config.skipsServices == true }, set: { config.skipsServices = $0; save() })).toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
        }
        // 使用者可能剛從系統設定改完回來。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in services = MenuConfig.activeServices() }
    }

    private func list(_ group: MenuConfig.Group) -> some View {
        let items = config.items(group, presets: UserDefaults.standard.data(forKey: MenuConfig.presetsKey))
        return List {
            ForEach(items) { item in
                HStack(spacing: 8) {
                    Toggle(isOn: Binding(get: { item.isOn }, set: { config.shown[item.id] = $0; save() })) { Label { Text(verbatim: item.title) } icon: { Image(systemName: item.symbol) } }
                    Spacer()
                    if config.skipsServices == true, item.isOn, services.contains(item.id) { Text("改由「服務」顯示").font(.caption).foregroundStyle(.secondary) }
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                .frame(height: 24)
                .accessibilityAction(named: "上移") { move(items, item, by: -1) }
                .accessibilityAction(named: "下移") { move(items, item, by: 1) }
                .contextMenu {
                    Button("上移") { move(items, item, by: -1) }.disabled(item == items.first)
                    Button("下移") { move(items, item, by: 1) }.disabled(item == items.last)
                }
            }
            .onMove { from, to in
                var ids = items.map(\.id)
                ids.move(fromOffsets: from, toOffset: to)
                config.reorder(ids); save()
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).scrollDisabled(true)
        .frame(height: CGFloat(items.count) * 32 + 4)
    }

    private func move(_ items: [MenuConfig.Item], _ item: MenuConfig.Item, by step: Int) {
        var ids = items.map(\.id)
        guard let index = ids.firstIndex(of: item.id), ids.indices.contains(index + step) else { return }
        ids.swapAt(index, index + step)
        config.reorder(ids); save()
    }

    private func save() { config.save(to: .standard) }
}
