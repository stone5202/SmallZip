import SwiftUI

// 設計元件沿用 MyNetBatt（DesignSystem.swift、CommonUI.swift），兩個 App 看起來才是一家的。

enum Theme {
    /// 比系統的 teal 深，按鈕上的白字才看得清楚（對比約 4.9:1）。
    static let accent = Color(red: 0.04, green: 0.50, blue: 0.55)
    static let panelRadius: CGFloat = 16
}

/// 彩色圓角方塊上放白色圖示。
struct IconChip: View {
    let symbol: String
    var color: Color = Theme.accent
    var size: CGFloat = 26

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                color.gradient,
                in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            )
            .shadow(color: color.opacity(0.25), radius: 2, y: 1)
            .accessibilityHidden(true)
    }
}

extension View {
    /// 半透明灰底加一條細邊線的卡片。
    func cardSurface(cornerRadius: CGFloat = Theme.panelRadius, fill: Double = 0.08) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(Color.secondary.opacity(fill), in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
            .clipShape(shape)
    }
}

/// 圓環儀表；中央可放任意內容。
struct RingGauge<Center: View>: View {
    let fraction: Double
    var color: Color = Theme.accent
    var lineWidth: CGFloat = 6
    @ViewBuilder var center: () -> Center
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.16), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.002, min(1, fraction)))
                .stroke(color.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: fraction)
            center()
        }
    }
}

/// 黃底的提醒列。
struct WarningBanner: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .symbolRenderingMode(.multicolor)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
