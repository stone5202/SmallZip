import Foundation

/// 壓縮檔裡的舊式檔名編碼。
///
/// 7zz 遇到不是 UTF-8 的檔名時，會把看不懂的位元組 0x80～0xFF 放進 U+EF80～U+EFFF，
/// 其餘照原樣輸出，所以可以完整還原成原始位元組，再用正確的編碼重新解讀。
/// （7zz 的 -mcp 參數在 macOS 版沒有作用，2026-12-29 實測。）
enum NameEncoding: String, CaseIterable, Identifiable {
    case utf8, big5, gbk, shiftJIS
    var id: String { rawValue }

    var title: String {
        switch self {
        case .utf8: return "UTF-8"
        case .big5: return loc("繁體中文（Big5）")
        case .gbk: return loc("簡體中文（GBK）")
        case .shiftJIS: return loc("日文（Shift-JIS）")
        }
    }

    private var foundation: String.Encoding {
        func cf(_ e: CFStringEncodings) -> String.Encoding {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue)))
        }
        switch self {
        case .utf8: return .utf8
        case .big5: return cf(.dosChineseTrad)
        case .gbk: return cf(.GB_18030_2000)
        case .shiftJIS: return cf(.dosJapanese)
        }
    }

    func decode(_ bytes: [UInt8]) -> String? { String(bytes: bytes, encoding: foundation) }

    /// 轉過去再轉回來要完全相同，否則回傳 nil（系統會把沒有的字偷換成形似字）。
    func encode(_ name: String) -> [UInt8]? {
        guard let data = name.data(using: foundation), let back = decode([UInt8](data)), back.unicodeScalars.elementsEqual(name.unicodeScalars) else { return nil }
        return [UInt8](data)
    }

    static func hasEscapes(_ name: String) -> Bool {
        name.unicodeScalars.contains { (0xEF80...0xEFFF).contains($0.value) }
    }

    static func rawBytes(_ name: String) -> [UInt8] {
        var out: [UInt8] = []
        for scalar in name.unicodeScalars {
            if (0xEF80...0xEFFF).contains(scalar.value) { out.append(UInt8(scalar.value & 0xFF)) }
            else { out.append(contentsOf: Array(String(scalar).utf8)) }
        }
        return out
    }

    /// 用指定編碼重新解讀一段檔名；解不出來就保留原樣，不丟掉檔案。
    func reinterpret(_ name: String) -> String {
        if name.utf8.allSatisfy({ $0 < 0x80 }) { return name }
        guard let text = decode(Self.rawBytes(name)), !text.isEmpty, !text.contains("/"), !text.contains("\0") else { return name }
        return text
    }

    // MARK: 自動判斷

    /// 沒有標示 UTF-8 的檔名是哪種編碼。全部都是合法 UTF-8 就當 UTF-8（Mac 內建壓縮就是這樣）。
    static func detect(_ names: [String]) -> NameEncoding { plausible(names)[0] }

    /// 可能的編碼，最像的在前面。只有一個時表示很有把握。
    static func plausible(_ names: [String]) -> [NameEncoding] {
        let samples = names.filter { hasEscapes($0) }.prefix(400).map(rawBytes)
        guard !samples.isEmpty else { return [.utf8] }
        // 使用者在台灣：分不出來時偏向 Big5。
        let scores: [(NameEncoding, Double)] = [
            (.big5, 3 + samples.reduce(0) { $0 + big5Score($1) }),
            (.gbk, samples.reduce(0) { $0 + gbkScore($1) }),
            (.shiftJIS, samples.reduce(0) { $0 + shiftJISScore($1) }),
        ]
        let ranked = scores.sorted { $0.1 > $1.1 }
        // 差距 3 是用常見的繁中、簡中、日文檔名量出來的：判錯的都會落在這個範圍，繁體中文很少多問。
        return ranked.filter { ranked[0].1 - $0.1 < 3 }.map(\.0)
    }

    private static let invalid = -30.0

    /// 逐字累加「這個字在該編碼裡有多常見」的對數機率：常用字區的機率高，罕用區低，不合法的重罰。
    private static func score(_ bytes: [UInt8], isLead: (UInt8) -> Bool, single: (UInt8) -> Double, pair: (Int, UInt8) -> Double) -> Double {
        var total = 0.0, i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b < 0x80 { i += 1; continue }
            guard isLead(b) else { total += single(b); i += 1; continue }
            guard i + 1 < bytes.count else { return total + invalid }
            total += pair(Int(b) << 8 | Int(bytes[i + 1]), bytes[i + 1])
            i += 2
        }
        return total
    }

    private static func big5Score(_ bytes: [UInt8]) -> Double {
        score(bytes, isLead: { (0x81...0xFE).contains($0) }, single: { _ in invalid }) { code, trail in
            guard (0x40...0x7E).contains(trail) || (0xA1...0xFE).contains(trail) else { return invalid }
            switch code {
            case 0xA440...0xC67E: return log(0.95 / 5401)
            case 0xA140...0xA3BF: return log(0.02 / 408)
            case 0xC940...0xF9D5: return log(0.03 / 7652)
            default: return log(0.0005 / 6000)
            }
        }
    }

    private static func gbkScore(_ bytes: [UInt8]) -> Double {
        score(bytes, isLead: { (0x81...0xFE).contains($0) }, single: { _ in invalid }) { code, trail in
            guard trail >= 0x40, trail != 0x7F, trail != 0xFF else { return invalid }
            let lead = code >> 8
            if trail >= 0xA1 {
                switch lead {
                case 0xB0...0xD7: return log(0.95 / 3755)
                case 0xD8...0xF7: return log(0.03 / 3008)
                case 0xA1...0xA9: return log(0.02 / 700)
                default: break
                }
            }
            return log(0.002 / 14000)
        }
    }

    private static func shiftJISScore(_ bytes: [UInt8]) -> Double {
        score(bytes, isLead: { (0x81...0x9F).contains($0) || (0xE0...0xFC).contains($0) },
              single: { (0xA1...0xDF).contains($0) ? log(0.01 / 63) : invalid }) { code, trail in
            guard trail >= 0x40, trail != 0x7F, trail <= 0xFC else { return invalid }
            switch code {
            case 0x829F...0x8396: return log(0.5 / 169)
            case 0x889F...0x9872: return log(0.4 / 2965)
            case 0x8140...0x829E: return log(0.05 / 200)
            case 0x989F...0xEAA4: return log(0.02 / 3390)
            default: return log(0.0005 / 2000)
            }
        }
    }
}
