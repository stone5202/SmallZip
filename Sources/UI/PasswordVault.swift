import LocalAuthentication
import SwiftUI

/// 記住的壓縮檔密碼。存在這台 Mac 的鑰匙圈，用 Touch ID 或登入密碼解鎖後才讀得到。
/// 全部放在同一筆項目：App 更新後，系統最多只會再問一次能不能使用。
@MainActor
final class PasswordVault: ObservableObject {
    struct Item: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        var name: String
        var password: String
    }

    static let shared = PasswordVault()

    /// nil 表示還沒解鎖。
    @Published private(set) var items: [Item]?
    @Published private(set) var problem: String?
    /// 不解鎖就能知道有沒有存過密碼，只用來決定要不要顯示按鈕。
    @Published private(set) var hasItems: Bool

    private let service: String
    private let defaults: UserDefaults
    private let authenticate: () async throws -> Void
    private var relock: Task<Void, Never>?
    private var unlocking: Task<Bool, Never>?
    private var declined: Date?

    init(service: String = "net.yuchenhome.smallzip.passwords", defaults: UserDefaults = .standard, authenticate: (() async throws -> Void)? = nil) {
        self.service = service
        self.defaults = defaults
        self.authenticate = authenticate ?? { try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: loc("查看和使用記住的密碼")) }
        hasItems = defaults.bool(forKey: "hasPasswords")
    }

    /// 自動試密碼時用。剛剛按過取消就不再打擾，讓使用者自己輸入。
    func unlockForGuessing() async -> Bool {
        if items == nil, let declined, Date().timeIntervalSince(declined) < 60 { return false }
        let isOpen = await unlock()
        declined = isOpen ? nil : Date()
        return isOpen
    }

    /// 解鎖後五分鐘自動鎖上。使用者取消或讀不到時回傳 false，不會動到已經存的密碼。
    /// 同時要求好幾次時只問使用者一次。
    func unlock() async -> Bool {
        if items != nil { return true }
        if let unlocking { return await unlocking.value }
        let task = Task { await open() }
        unlocking = task
        defer { unlocking = nil }
        return await task.value
    }

    private func open() async -> Bool {
        problem = nil
        do { try await authenticate() } catch {
            if (error as? LAError)?.code != .userCancel, (error as? LAError)?.code != .appCancel, (error as? LAError)?.code != .systemCancel { problem = error.localizedDescription }
            return false
        }
        let query = query
        let (status, data) = await Task.detached { () -> (OSStatus, Data?) in
            var query = query, result: CFTypeRef?
            query[kSecReturnData as String] = true
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, result as? Data)
        }.value
        switch status {
        case errSecItemNotFound: items = []
        case errSecSuccess:
            guard let data, let saved = try? JSONDecoder().decode([Item].self, from: data) else { problem = loc("密碼本的內容讀不出來。"); return false }
            items = saved
        default: problem = Self.message(status); return false
        }
        setHasItems(items?.isEmpty == false)
        relock?.cancel()
        relock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            if !Task.isCancelled { self?.lock() }
        }
        return true
    }

    func lock() { relock?.cancel(); items = nil }

    /// 已經有一樣的密碼時不重複存。
    @discardableResult
    func add(name: String, password: String) async -> Bool {
        guard !password.isEmpty, await unlock(), let items else { return false }
        return items.contains { $0.password == password } || save(items + [Item(name: name, password: password)])
    }

    func rename(_ id: UUID, to name: String) {
        guard var items, let index = items.firstIndex(where: { $0.id == id }), !name.isEmpty, items[index].name != name else { return }
        items[index].name = name
        save(items)
    }

    func remove(_ id: UUID) { if let items { save(items.filter { $0.id != id }) } }

    // MARK: 拷貝

    private static var copied: (board: NSPasteboard, count: Int)?

    /// 標示成密碼，剪貼板管理程式才不會記下來；只留在這台 Mac，過一段時間自動清掉。
    static func copy(_ password: String, to board: NSPasteboard = .general, clearingAfter seconds: Double = 60) {
        board.prepareForNewContents(with: .currentHostOnly)
        board.setString(password, forType: .string)
        board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        let count = board.changeCount
        copied = (board, count)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { if copied?.count == count { clearCopied() } }
    }

    /// 剪貼板還是剛才的密碼才清，不會清掉使用者後來拷貝的東西。
    static func clearCopied() {
        if let copied, copied.board.changeCount == copied.count { copied.board.clearContents() }
        copied = nil
    }

    // MARK: 鑰匙圈

    private var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "vault"] }

    /// 先存進鑰匙圈，成功了才更新畫面。
    @discardableResult
    private func save(_ new: [Item]) -> Bool {
        guard let data = try? JSONEncoder().encode(new) else { return false }
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = loc("小壓縮的密碼本")
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { problem = Self.message(status); return false }
        problem = nil
        items = new
        setHasItems(!new.isEmpty)
        return true
    }

    private func setHasItems(_ value: Bool) { hasItems = value; defaults.set(value, forKey: "hasPasswords") }

    private static func message(_ status: OSStatus) -> String {
        loc("鑰匙圈沒有開放使用：\(SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")")
    }
}

/// 密碼欄旁邊的按鈕：解鎖後從密碼本挑一個。
struct VaultButton: View {
    @ObservedObject var vault: PasswordVault = .shared
    let choose: (String) -> Void
    @State private var isShown = false

    var body: some View {
        if vault.hasItems {
            Button { Task { isShown = await vault.unlock() } } label: { Image(systemName: "key.fill") }
                .buttonStyle(.borderless).tint(.primary).help("從密碼本選").accessibilityLabel("從密碼本選")
                .popover(isPresented: $isShown, arrowEdge: .bottom) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(vault.items ?? []) { item in
                                Button { choose(item.password); isShown = false } label: {
                                    Text(verbatim: item.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).frame(height: 28).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                    }
                    .frame(width: 240, height: min(260, CGFloat(vault.items?.count ?? 0) * 30 + 16))
                }
        }
    }
}

/// 設定裡的「密碼本」。
struct VaultPage: View {
    @ObservedObject var vault: PasswordVault = .shared
    @State private var shown: UUID?
    @State private var removing: PasswordVault.Item?
    @State private var isAdding = false
    @State private var newName = ""
    @State private var newPassword = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let problem = vault.problem { WarningBanner(text: problem) }
            VStack(alignment: .leading, spacing: 11) {
                if let items = vault.items {
                    if items.isEmpty { Text("還沒有記住的密碼").foregroundStyle(.secondary) }
                    ForEach(items) { item in
                        row(item)
                        Divider()
                    }
                    HStack {
                        Button("新增…") { newName = ""; newPassword = ""; isAdding = true }
                        Spacer()
                        Button("鎖上") { shown = nil; vault.lock() }
                    }
                    .tint(.primary)
                } else {
                    SettingRow("已鎖上", "用 Touch ID 或登入密碼打開") { Button("解鎖…") { Task { _ = await vault.unlock() } } }
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).cardSurface(cornerRadius: 12)
            Text("密碼存在這台 Mac 的鑰匙圈，不會上傳，也不會同步到其他裝置。更新小壓縮之後，系統可能會再問一次能不能使用。").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onDisappear { shown = nil }
        // 時間到自動鎖上時也要收起來，下次解鎖才不會直接看到密碼。
        .onChange(of: vault.items == nil) { _, isLocked in if isLocked { shown = nil; removing = nil } }
        .alert("新增密碼", isPresented: $isAdding) {
            TextField("名稱", text: $newName)
            SecureField("密碼", text: $newPassword)
            Button("儲存") { let name = newName.trimmingCharacters(in: .whitespaces), password = newPassword; newPassword = ""; Task { await vault.add(name: name.isEmpty ? loc("未命名") : name, password: password) } }
            Button("取消", role: .cancel) { newPassword = "" }
        }
        .alert("要刪除「\(removing?.name ?? "")」嗎？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button("刪除", role: .destructive) { vault.remove(item.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("刪除後沒辦法復原，請先確定你還記得這個密碼。") }
    }

    private func row(_ item: PasswordVault.Item) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: item.name).lineLimit(1).truncationMode(.middle)
                Text(verbatim: shown == item.id ? item.password : "••••••••").font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                    .accessibilityHidden(shown != item.id)
            }
            Spacer(minLength: 8)
            Button { shown = shown == item.id ? nil : item.id } label: { Image(systemName: shown == item.id ? "eye.slash" : "eye") }
                .help(shown == item.id ? "隱藏密碼" : "顯示密碼").accessibilityLabel(shown == item.id ? "隱藏密碼" : "顯示密碼")
            Button { PasswordVault.copy(item.password) } label: { Image(systemName: "doc.on.doc") }.help("拷貝密碼（一分鐘後自動清除）").accessibilityLabel("拷貝密碼")
            Button { removing = item } label: { Image(systemName: "trash") }.help("刪除").accessibilityLabel("刪除 \(item.name)")
        }
        .buttonStyle(.borderless).tint(.primary)
    }
}
