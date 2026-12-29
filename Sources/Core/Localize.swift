import Foundation

/// 介面文字。鍵就是繁體中文原文，英文在 Resources/Localizable.xcstrings。
/// SwiftUI 的 Text("…") 等會自動查表，其他地方的文字才需要包這個。
func loc(_ key: String.LocalizationValue) -> String { String(localized: key) }
