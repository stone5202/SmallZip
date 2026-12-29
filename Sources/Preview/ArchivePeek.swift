import Foundation

// 系統的「快速查看」不准擴充功能執行別的程式，用不了 7zz，所以改用 macOS 內建的 libarchive 讀清單。
// SDK 沒有它的標頭檔，只宣告用到的幾個函式。
@_silgen_name("archive_read_new") private func archive_read_new() -> OpaquePointer?
@_silgen_name("archive_read_support_filter_all") private func archive_read_support_filter_all(_ archive: OpaquePointer) -> Int32
@_silgen_name("archive_read_support_format_all") private func archive_read_support_format_all(_ archive: OpaquePointer) -> Int32
@_silgen_name("archive_read_open_filename") private func archive_read_open_filename(_ archive: OpaquePointer, _ path: UnsafePointer<CChar>, _ blockSize: Int) -> Int32
@_silgen_name("archive_read_next_header") private func archive_read_next_header(_ archive: OpaquePointer, _ entry: UnsafeMutablePointer<OpaquePointer?>) -> Int32
@_silgen_name("archive_read_free") private func archive_read_free(_ archive: OpaquePointer) -> Int32
@_silgen_name("archive_error_string") private func archive_error_string(_ archive: OpaquePointer) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_pathname") private func archive_entry_pathname(_ entry: OpaquePointer) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_size") private func archive_entry_size(_ entry: OpaquePointer) -> Int64
@_silgen_name("archive_entry_filetype") private func archive_entry_filetype(_ entry: OpaquePointer) -> mode_t
@_silgen_name("archive_entry_is_encrypted") private func archive_entry_is_encrypted(_ entry: OpaquePointer) -> Int32

/// 給「快速查看」用的清單，只讀名稱和大小。
final class ArchivePeek: @unchecked Sendable {
    struct Result: Sendable {
        var entries: [ArchiveEntry] = []
        /// 太大或太多，只讀到前面一部分。
        var isPartial = false
        /// 連檔名都加密。
        var needsPassword = false
    }

    private let lock = NSLock()
    private var result = Result()
    private var stopped = false
    static let limit = 20_000

    /// 最多等 seconds 秒，時間到就用已經讀到的部分。
    static func read(_ url: URL, seconds: Double) async -> Result {
        let peek = ArchivePeek()
        return await withCheckedContinuation { done in
            let finished = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async { peek.read(url); finished.signal() }
            DispatchQueue.global(qos: .userInitiated).async {
                let timedOut = finished.wait(timeout: .now() + seconds) == .timedOut
                done.resume(returning: peek.lock.withLock {
                    peek.stopped = true
                    if timedOut { peek.result.isPartial = true }
                    return peek.result
                })
            }
        }
    }

    private func read(_ url: URL) {
        setlocale(LC_CTYPE, "UTF-8")   // 有標示 UTF-8 的檔名才轉得出來；沒標示的會原樣給位元組
        guard let archive = archive_read_new() else { return }
        defer { _ = archive_read_free(archive) }
        _ = archive_read_support_filter_all(archive)
        _ = archive_read_support_format_all(archive)
        let ok: Int32 = 0, warning: Int32 = -20
        guard archive_read_open_filename(archive, url.path, 65536) >= warning else { return }
        var entry: OpaquePointer?
        while true {
            let status = archive_read_next_header(archive, &entry)
            guard status == ok || status == warning, let entry else {
                let message = archive_error_string(archive).map { String(cString: $0) } ?? ""
                lock.withLock { if status != 1 { result.needsPassword = message.contains("encrypted"); result.isPartial = !result.entries.isEmpty } }
                return
            }
            guard let name = archive_entry_pathname(entry) else { continue }
            var new = ArchiveEntry()
            if let text = String(validatingCString: name) { new.rawPath = text; new.isMarkedUTF8 = true }
            else { new.rawPath = Self.escaped(name) }
            new.isFolder = archive_entry_filetype(entry) == S_IFDIR
            new.size = max(0, archive_entry_size(entry))
            new.isEncrypted = archive_entry_is_encrypted(entry) > 0
            let goOn = lock.withLock { () -> Bool in
                if stopped { return false }
                if result.entries.count >= Self.limit { result.isPartial = true; return false }
                result.entries.append(new)
                return true
            }
            guard goOn else { return }
        }
    }

    /// 和 7zz 一樣，把不是英文的位元組換成 U+EF80～U+EFFF，後面才能用同一套方法判斷編碼。
    private static func escaped(_ name: UnsafePointer<CChar>) -> String {
        var text = String.UnicodeScalarView()
        for byte in UnsafeBufferPointer(start: name, count: strlen(name)).map({ UInt8(bitPattern: $0) }) {
            text.append(byte < 0x80 ? UnicodeScalar(byte) : UnicodeScalar(0xEF00 + UInt32(byte))!)
        }
        return String(text)
    }
}
