// 產生各格式的檔案圖示：文件外形、拉鍊、下方色帶寫格式名稱。用法：doc-icons <輸出資料夾>
import AppKit
func color(_ hex: Int, _ a: Double = 1) -> NSColor { NSColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: a) }
let kinds: [(String, String, Int, Int)] = [("zip", "ZIP", 0x2BB5BF, 0x128089), ("sevenzip", "7Z", 0x6C7BE8, 0x4450BF), ("rar", "RAR", 0xB06AD8, 0x7F3BAA), ("tar", "TAR", 0xF0A03C, 0xBE6B12), ("other", "", 0x8D9AA3, 0x5E6A73)]
for (file, label, light, dark) in kinds {
    let folder = CommandLine.arguments[1] + "/doc-\(file).iconset"
    try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
        let pixels = points * scale, k = Double(pixels) / 512
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        let t = NSAffineTransform(); t.scale(by: k); t.concat()
        // 文件外形，右上角摺起來
        let page = NSBezierPath(), l = 84.0, r = 428.0, b = 24.0, top = 488.0, f = 92.0, c = 26.0
        page.move(to: NSPoint(x: l + c, y: b)); page.line(to: NSPoint(x: r - c, y: b)); page.appendArc(withCenter: NSPoint(x: r - c, y: b + c), radius: c, startAngle: -90, endAngle: 0)
        page.line(to: NSPoint(x: r, y: top - f)); page.line(to: NSPoint(x: r - f, y: top)); page.line(to: NSPoint(x: l + c, y: top))
        page.appendArc(withCenter: NSPoint(x: l + c, y: top - c), radius: c, startAngle: 90, endAngle: 180); page.line(to: NSPoint(x: l, y: b + c)); page.appendArc(withCenter: NSPoint(x: l + c, y: b + c), radius: c, startAngle: 180, endAngle: 270); page.close()
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow(); shadow.shadowBlurRadius = 12 * k; shadow.shadowOffset = NSSize(width: 0, height: -5 * k); shadow.shadowColor = .black.withAlphaComponent(0.3); shadow.set()
        NSColor.white.setFill(); page.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(colors: [color(0xFFFFFF), color(0xECF1F2)])!.draw(in: page, angle: -90)
        NSGraphicsContext.saveGraphicsState(); page.addClip()
        NSGradient(colors: [color(light), color(dark)])!.draw(in: NSRect(x: l, y: b, width: r - l, height: 150), angle: -90)
        color(light, 0.9).setFill()
        for i in 0..<8 { NSBezierPath(roundedRect: NSRect(x: i % 2 == 0 ? 222 : 256, y: 456 - Double(i) * 34, width: 34, height: 18), xRadius: 5, yRadius: 5).fill() }
        NSGraphicsContext.restoreGraphicsState()
        let fold = NSBezierPath(); fold.move(to: NSPoint(x: r - f, y: top)); fold.line(to: NSPoint(x: r - f, y: top - f + 18)); fold.appendArc(withCenter: NSPoint(x: r - f + 18, y: top - f + 18), radius: 18, startAngle: 180, endAngle: 270); fold.line(to: NSPoint(x: r, y: top - f)); fold.close()
        color(0xD3DCDE).setFill(); fold.fill()
        // 很小的尺寸字會糊，只留色帶
        if pixels >= 32, !label.isEmpty {
            let text = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 104, weight: .heavy), .foregroundColor: NSColor.white]), size = text.size()
            text.draw(at: NSPoint(x: 256 - size.width / 2, y: 99 - size.height / 2))
        }
        NSGraphicsContext.current!.flushGraphics()
        try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
    }
}
