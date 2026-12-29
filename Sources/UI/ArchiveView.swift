import SwiftUI

struct ArchiveView: View {
    @ObservedObject var model: ArchiveModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            switch model.state {
            case .loading: placeholder { ProgressView("正在讀取壓縮檔…") }
            case .failed(let message):
                placeholder {
                    Image(systemName: "doc.questionmark").font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
                    Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
                    Button("再試一次") { model.retry() }
                }
            case .ready: content
            }
        }
        .padding([.horizontal, .bottom], 20)
        .padding(.top, 4)
        .frame(minWidth: 560, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity, alignment: .topLeading)
        .tint(Theme.accent)
        .sheet(isPresented: Binding(get: { model.passwordPrompt != nil }, set: { if !$0, model.passwordPrompt != nil { model.cancelPassword() } })) {
            PasswordSheet(name: model.url.lastPathComponent, isRetry: model.passwordPrompt == .wrong, submit: { password, _, remember in model.submit(password: password, remember: remember) }, cancel: { _ in model.cancelPassword() })
        }
    }

    // MARK: 頁首

    private var header: some View {
        HStack(spacing: 14) {
            HStack(spacing: 14) {
                IconChip(symbol: "archivebox.fill", size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.url.lastPathComponent).font(.system(size: 20, weight: .bold)).lineLimit(1).truncationMode(.middle)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .contentShape(Rectangle())
            // 看過內容後可以直接把整個壓縮檔拖給別人。
            .onDrag { NSItemProvider(object: model.url as NSURL) }
            .help("拖曳這裡可以傳送整個壓縮檔")
            Spacer(minLength: 8)
            if model.state == .ready {
                SearchField(model: model).frame(minWidth: 110, idealWidth: 180, maxWidth: 180)
                Picker("顯示方式", selection: $settings.showsIcons) {
                    Image(systemName: "list.bullet").help("列表").accessibilityLabel("列表").tag(false)
                    Image(systemName: "square.grid.2x2").help("圖示").accessibilityLabel("圖示").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Button { AppDelegate.shared.togglePin() } label: { Image(systemName: model.isPinned ? "pin.fill" : "pin") }
                    .buttonStyle(.borderless).tint(model.isPinned ? Theme.accent : .primary)
                    .help(model.isPinned ? "取消固定在最上層" : "固定在最上層").accessibilityLabel("固定在最上層").accessibilityAddTraits(model.isPinned ? .isSelected : [])
                Button { settings.showsPreview.toggle() } label: { Image(systemName: "sidebar.right") }
                    .buttonStyle(.borderless).tint(.primary)
                    .help(settings.showsPreview ? "隱藏預覽欄" : "顯示預覽欄").accessibilityLabel(settings.showsPreview ? "隱藏預覽欄" : "顯示預覽欄")
            }
        }
    }

    private var subtitle: String {
        guard model.state == .ready else { return loc("壓縮檔") }
        let root = model.tree.root
        var parts = [typeName, loc("\(root.fileCount) 個檔案"), loc("解開後 \(formatBytes(root.size))")]
        if root.isEncrypted || model.password != nil { parts.append(loc("有密碼保護")) }
        return parts.joined(separator: " · ")
    }

    private var typeName: String {
        let type = model.listing.type
        switch type {
        case "tar.gzip": return "TAR.GZ"
        case "tar.bzip2": return "TAR.BZ2"
        case "Rar5": return "RAR"
        default: return type.isEmpty ? loc("壓縮檔") : type.uppercased()
        }
    }

    private var encodingMenu: some View {
        Menu {
            Picker("檔名編碼", selection: Binding(get: { model.tree.encoding }, set: { model.choose($0) })) {
                ForEach(NameEncoding.allCases) { Text($0 == model.detected ? loc("\($0.title)－自動判斷") : $0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Text("檔名：\(model.tree.encoding.title)")
        }
        .tint(.primary)
        .fixedSize()
        .help("檔名是亂碼時，換一種編碼試試")
    }

    // MARK: 內容

    private var content: some View {
        Group {
            OpenedFilesBanner(opened: model.opened)
            if !model.listing.warnings.isEmpty { WarningBanner(text: loc("這個壓縮檔不完整或有損壞，可能只解得出一部分。")) }
            if !model.encodingChoices.isEmpty { EncodingQuestion(model: model) }
            HStack(spacing: 12) {
                VStack(spacing: 0) {
                    if let results = model.results { resultBar(results.count) } else { pathBar }
                    Divider().opacity(0.6)
                    Group { if settings.showsIcons { FileGrid(model: model) } else { FileTable(model: model) } }.overlay {
                        // 沒有檔案時清單還在，才能把檔案拖進來。
                        if (model.results ?? model.folder.children).isEmpty {
                            Text(model.results == nil ? "沒有檔案" : "找不到「\(model.query)」").foregroundStyle(.secondary).allowsHitTesting(false)
                        }
                    }
                }
                .cardSurface()
                if settings.showsPreview { PreviewPane(model: model) }
            }
            footer
        }
    }

    private func resultBar(_ count: Int) -> some View {
        HStack {
            Text("找到 \(count) 項").font(.callout.weight(.semibold)).monospacedDigit()
            Spacer()
            Button("清除搜尋") { model.query = "" }.buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
        }
        .frame(height: 22)
        .padding(.horizontal, 12).padding(.vertical, 7)
    }

    private var pathBar: some View {
        HStack(spacing: 6) {
            Button { model.goUp() } label: { Image(systemName: "chevron.left").fontWeight(.semibold).frame(width: 22, height: 22).contentShape(Rectangle()) }
                .buttonStyle(.plain).disabled(model.folder.parent == nil).help("回上一層（⌘↑）").accessibilityLabel("回上一層")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    crumb(model.url.lastPathComponent, model.tree.root)
                    ForEach(model.folder.ancestry, id: \.self.objectID) { node in
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
                        crumb(node.name, node)
                    }
                }
            }
            Button { model.addChosenFiles() } label: { Image(systemName: "plus").fontWeight(.semibold).frame(width: 22, height: 22).contentShape(Rectangle()) }
                .buttonStyle(.plain).disabled(model.editBlocker != nil).help(model.editBlocker ?? loc("加入檔案到這個資料夾，也可以直接拖進來")).accessibilityLabel("加入檔案")
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
    }

    private func crumb(_ title: String, _ node: ArchiveNode) -> some View {
        let isCurrent = node === model.folder
        return Button { if !isCurrent { model.enter(node) } } label: {
            Text(title).font(.callout.weight(isCurrent ? .semibold : .regular)).foregroundStyle(isCurrent ? .primary : .secondary).lineLimit(1)
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if model.canChooseEncoding { encodingMenu }
            Text(status).font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Button(model.selection.isEmpty ? "解壓縮到…" : "解壓縮選取的 \(model.selection.count) 項…") { model.extractToChosenFolder() }
                .tint(.primary)
            Button { model.extract(nil) } label: { Label("全部解壓縮", systemImage: "arrow.up.bin.fill") }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .help("位置可以在設定裡更改（Return）")
        }
        .controlSize(.large)
        .disabled(model.tree.root.children.isEmpty || model.isEditing)
    }

    private var status: String {
        model.selection.isEmpty
            ? (model.tree.hiddenCount > 0 ? loc("不含 \(model.tree.hiddenCount) 個 macOS 輔助檔") : "")
            : loc("已選 \(model.selection.count) 項，\(formatBytes(model.selection.reduce(0) { $0 + $1.size }))")
    }

    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 12, content: content).frame(maxWidth: .infinity, maxHeight: .infinity).cardSurface()
    }
}

private extension ArchiveNode { var objectID: ObjectIdentifier { ObjectIdentifier(self) } }

struct PasswordSheet: View {
    let name: String
    let isRetry: Bool
    /// 一次解好幾個壓縮檔時，還在等密碼的清單。
    var queue: FinderServices?
    /// 密碼、套用到全部、要不要記住。
    let submit: (String, Bool, Bool) -> Void
    let cancel: (Bool) -> Void
    @State private var appliesToAll = true
    @State private var remembers = false
    @State private var password = ""
    @State private var isVisible = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconChip(symbol: "lock.fill", color: .orange, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isRetry ? "密碼不對，再試一次" : "需要密碼").font(.headline)
                    Text(name).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            HStack {
                Group {
                    if isVisible { TextField("密碼", text: $password) } else { SecureField("密碼", text: $password) }
                }
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                Button { isVisible.toggle(); isFocused = true } label: { Image(systemName: isVisible ? "eye.slash" : "eye") }
                    .buttonStyle(.borderless).help(isVisible ? "隱藏密碼" : "顯示密碼").accessibilityLabel(isVisible ? "隱藏密碼" : "顯示密碼")
                VaultButton { submit($0, appliesToAll, false) }
            }
            Toggle("記在密碼本，下次可以直接選", isOn: $remembers)
            if let queue { ApplyToAll(queue: queue, isOn: $appliesToAll) }
            HStack {
                Text(remembers ? "確認密碼正確後才會記住" : queue == nil ? "密碼只留在這個視窗，關掉就清除" : "密碼用完就清除").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("取消", role: .cancel) { cancel(appliesToAll) }.keyboardShortcut(.cancelAction)
                Button("確定") { submit(password, appliesToAll, remembers) }.keyboardShortcut(.defaultAction).disabled(password.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 330)
        .tint(Theme.accent)
        .onAppear { isFocused = true }
    }
}

/// 後面的壓縮檔可能比較慢讀完，數量會變，所以另外觀察。
private struct ApplyToAll: View {
    @ObservedObject var queue: FinderServices
    @Binding var isOn: Bool
    var body: some View {
        if queue.asking.count > 1 { Toggle("套用到其他 \(queue.asking.count - 1) 個要密碼的壓縮檔", isOn: $isOn).tint(Theme.accent) }
    }
}

/// 檔名編碼沒有把握時，讓使用者看著檔名選。
private struct EncodingQuestion: View {
    @ObservedObject var model: ArchiveModel
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("這個檔名有不同的讀法，選看起來正確的：").font(.callout)
            HStack(spacing: 8) {
                ForEach(model.encodingChoices) { encoding in
                    Button { model.choose(encoding) } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: model.sample(encoding)).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                            Text(encoding.title).font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                    .tint(.primary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
