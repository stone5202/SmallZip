import SwiftUI

struct CompressView: View {
    @ObservedObject var model: CompressModel
    @ObservedObject var store: PresetStore
    let chooseItems: () -> Void
    @State private var isTargeted = false
    @State private var isNaming = false
    @State private var newName = ""
    @State private var showsPassword = false
    /// 內容的高度改變時（展開更多選項、加入項目），視窗跟著變高或變矮。
    let onHeight: (CGFloat) -> Void
    @State private var footerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @AppStorage("showsCompressOptions") private var showsOptions = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    itemList
                    cards
                    basics
                    options
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0; onHeight($0 + footerHeight) }
            }
            .scrollBounceBehavior(.basedOnSize)
            footer.padding(.horizontal, 20).padding(.vertical, 14)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0; onHeight(contentHeight + $0) }
        }
        .frame(minWidth: 560, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls.filter(\.isFileURL))
            return true
        } isTargeted: { isTargeted = $0 }
        .tint(Theme.accent)
        .alert("存成我的卡片", isPresented: $isNaming) {
            TextField("名稱，例如：交接資料", text: $newName)
            Button("儲存") { model.saveAsNew(newName.trimmingCharacters(in: .whitespaces)) }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("取消", role: .cancel) {}
        } message: { Text("會記住格式、強度和其他選項，不會記住密碼。") }
    }

    // MARK: 項目

    private var header: some View {
        HStack(spacing: 14) {
            IconChip(symbol: "shippingbox.fill", size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text("建立壓縮檔").font(.system(size: 20, weight: .bold))
                Text(model.source.map { "\($0.fileCount) 個檔案 · \(formatBytes($0.totalSize))" } ?? "正在計算大小…").font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            Button("加入…", systemImage: "plus", action: chooseItems).tint(.primary)
        }
    }

    private var itemList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.items, id: \.self) { url in
                    HStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
                        Text(FileManager.default.displayName(atPath: url.path)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Button { model.remove(url) } label: { Image(systemName: "minus.circle.fill").symbolRenderingMode(.hierarchical) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("不要壓縮這個項目").accessibilityLabel("移除 \(url.lastPathComponent)")
                    }
                    .padding(.horizontal, 12).frame(height: 28)
                }
            }
            .padding(.vertical, 6)
        }
        .frame(height: min(128, max(40, CGFloat(model.items.count) * 28 + 12)))
        .overlay { if model.items.isEmpty { Text("把檔案或資料夾拖到這裡").foregroundStyle(.secondary) } }
        .cardSurface(cornerRadius: 12, fill: isTargeted ? 0.16 : 0.08)
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [7, 5])).opacity(isTargeted ? 1 : 0))
    }

    // MARK: 用途卡片

    private var cards: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 10)], spacing: 10) {
            ForEach(store.all) { preset in
                PresetCard(preset: preset, isSelected: preset.id == model.presetID, isDefault: preset.id == store.defaultID) { model.choose(preset) }
                    .contextMenu {
                        Button("設為預設") { store.defaultID = preset.id }.disabled(preset.id == store.defaultID)
                        if !preset.isBuiltIn { Button("刪除這張卡片", role: .destructive) { model.remove(preset) } }
                    }
            }
        }
    }

    // MARK: 平常只需要的

    private var basics: some View {
        VStack(alignment: .leading, spacing: 12) {
            row("檔名") {
                if model.separates { Text("用各個項目自己的名稱").foregroundStyle(.secondary) } else {
                    TextField("檔名", text: $model.name).textFieldStyle(.roundedBorder).labelsHidden().frame(maxWidth: 320)
                    Text(verbatim: "." + model.options.format.fileExtension).foregroundStyle(.secondary)
                }
            }
            Divider()
            row("存到") {
                Label(FileManager.default.displayName(atPath: model.destination.path), systemImage: "folder").lineLimit(1).truncationMode(.middle).help(model.destination.path)
                Button("更改…") { if let folder = AppSettings.chooseFolder(startingAt: model.destination, prompt: loc("存到這裡")) { model.destination = folder } }.tint(.primary)
            }
            Divider()
            toggle("用密碼保護", model.options.format.isTar ? "TAR 不支援密碼，請改用 ZIP 或 7z" : nil, $model.usesPassword).disabled(model.options.format.isTar)
            if model.usesPassword, !model.options.format.isTar { passwordFields }
        }
        .padding(16)
        .cardSurface()
    }

    // MARK: 更多選項

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { showsOptions.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.caption.weight(.bold)).rotationEffect(.degrees(showsOptions ? 90 : 0))
                    Text("更多選項")
                    Spacer()
                    Text(PresetStore.describe(model.options)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsOptions ? "已展開" : "已收合")
            if showsOptions {
                Divider()
                row("格式") {
                    Picker("格式", selection: $model.options.format) { ForEach(CompressOptions.Format.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) } }
                        .labelsHidden().tint(.primary).fixedSize()
                }
                row("壓縮強度") {
                    if model.options.usesStrength {
                        Slider(value: Binding(get: { Double(model.options.strength) }, set: { model.options.strength = Int($0.rounded()) }), in: 0...4, step: 1)
                            .frame(width: 130).accessibilityLabel("壓縮強度").accessibilityValue(CompressOptions.strengthTitles[model.options.strength])
                        Text(CompressOptions.strengthTitles[model.options.strength]).font(.callout.weight(.medium)).frame(width: 64, alignment: .trailing)
                    } else { Text("TAR 只打包，不壓縮").font(.callout).foregroundStyle(.secondary) }
                }
                row("分卷") {
                    if model.options.format.isTar { Text("只有 ZIP 和 7z 可以分卷").font(.callout).foregroundStyle(.secondary) } else {
                        if model.options.splits, model.options.forWindows, model.options.format == .zip { Text("分卷時中文檔名改用 UTF-8").font(.caption).foregroundStyle(.secondary) }
                        Picker("分卷", selection: $model.options.splitSize) { ForEach(CompressOptions.splitSizes, id: \.self) { Text($0 == 0 ? loc("不分卷") : loc("每卷 \($0) MB")).tag($0) } }
                            .labelsHidden().tint(.primary).fixedSize()
                    }
                }
                row("不要放進去") {
                    TextField("不要放進去", text: $model.options.excludes, prompt: Text(verbatim: "node_modules, *.tmp")).textFieldStyle(.roundedBorder).labelsHidden().frame(maxWidth: 260)
                        .help("檔案或資料夾的名稱，用逗號分開，可以用 * 代表任何文字")
                }
                Divider()
                toggle("檔名給 Windows 用", "換掉不能用的字元，ZIP 的中文檔名用 Big5", $model.options.forWindows)
                toggle("每個項目各自壓縮", model.items.count > 1 ? "做成 \(model.items.count) 個壓縮檔" : "只有一個項目，用不到", $model.options.separate).disabled(model.items.count < 2)
                toggle("檔名加上今天日期", nil, $model.options.appendDate)
            }
        }
        .padding(16)
        .cardSurface()
    }

    private var passwordFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Group {
                    if showsPassword { TextField("密碼", text: $model.password); TextField("再輸入一次", text: $model.passwordAgain) }
                    else { SecureField("密碼", text: $model.password); SecureField("再輸入一次", text: $model.passwordAgain) }
                }
                .textFieldStyle(.roundedBorder)
                Button { showsPassword.toggle() } label: { Image(systemName: showsPassword ? "eye.slash" : "eye") }
                    .buttonStyle(.borderless).tint(.primary).help(showsPassword ? "隱藏密碼" : "顯示密碼").accessibilityLabel(showsPassword ? "隱藏密碼" : "顯示密碼")
                VaultButton { model.password = $0; model.passwordAgain = $0 }
            }
            Toggle("記在密碼本，下次可以直接選", isOn: $model.remembersPassword)
            if model.options.format == .zip {
                Picker("加密方式", selection: $model.options.encryption) {
                    Text("AES-256：安全，Windows 要用 7-Zip 開").tag(CompressOptions.Encryption.aes)
                    Text("傳統加密：檔案總管能直接開，容易被破解").tag(CompressOptions.Encryption.zipCrypto)
                }
                .pickerStyle(.radioGroup).labelsHidden().font(.callout)
                Text("ZIP 只加密內容，檔名仍看得到").font(.caption).foregroundStyle(.secondary)
            } else { Text("AES-256，連檔名也會加密").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func row<Content: View>(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) { Text(title); Spacer(minLength: 8); content() }
    }

    private func toggle(_ title: LocalizedStringKey, _ note: LocalizedStringKey?, _ value: Binding<Bool>) -> some View {
        Toggle(isOn: value) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).controlSize(.small)
    }

    // MARK: 底部

    private var footer: some View {
        HStack(spacing: 10) {
            if model.isModified {
                Text("設定改過，只用這一次").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Menu("更多") {
                    Button("存成我的卡片…") { newName = ""; isNaming = true }
                    if let preset = model.preset, !preset.isBuiltIn { Button("更新「\(preset.name)」") { model.updatePreset() } }
                    Button("還原") { model.resetToPreset() }
                }
                .fixedSize().tint(.primary)
            }
            Spacer(minLength: 8)
            if let blocker = model.blocker { Text(blocker).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
            Button { model.start() } label: { Label("開始壓縮", systemImage: "archivebox.fill") }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(model.blocker != nil || model.isChecking)
        }
        .controlSize(.large)
    }
}

private struct PresetCard: View {
    let preset: Preset
    let isSelected: Bool
    let isDefault: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconChip(symbol: preset.symbol, color: preset.color, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(preset.name).font(.callout.weight(.semibold)).lineLimit(1)
                        if isDefault { Text("預設").font(.caption2.weight(.semibold)).foregroundStyle(.secondary) }
                    }
                    Text(preset.note).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(cornerRadius: 12, fill: isSelected || isHovering ? 0.14 : 0.08)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.accent, lineWidth: 2).opacity(isSelected ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(preset.note)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
