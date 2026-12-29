// 產生 App 圖示：swiftc 編譯後執行，輸出 1024px PNG。圖案是打開的收納箱加一條拉鍊。
import AppKit
let size = 1024.0
let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
func color(_ hex: Int, _ a: Double = 1) -> NSColor { NSColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: a) }
func rounded(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> NSBezierPath { NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r) }
func shadow(_ blur: Double, _ dy: Double, _ a: Double) { let s = NSShadow(); s.shadowBlurRadius = blur; s.shadowOffset = NSSize(width: 0, height: -dy); s.shadowColor = NSColor.black.withAlphaComponent(a); s.set() }
func isolated(_ body: () -> Void) { NSGraphicsContext.saveGraphicsState(); body(); NSGraphicsContext.restoreGraphicsState() }

let plate = rounded(100, 100, 824, 824, 186)
isolated { shadow(24, 10, 0.28); color(0xEAF6F6).setFill(); plate.fill() }
NSGradient(colors: [color(0xFFFFFF), color(0xD5ECEE)])!.draw(in: plate, angle: -90)
// 箱身與箱蓋
let body = rounded(262, 236, 500, 400, 62), lid = rounded(226, 588, 572, 164, 54)
isolated { shadow(34, 16, 0.22); color(0x1FA7B0).setFill(); body.fill() }
NSGradient(colors: [color(0x3CC8CF), color(0x178E99)])!.draw(in: body, angle: -90)
isolated { shadow(18, 8, 0.25); color(0x2BB9C2).setFill(); lid.fill() }
NSGradient(colors: [color(0x6ADFE2), color(0x2BB5BF)])!.draw(in: lid, angle: -90)
// 拉鍊：左右交錯的齒，下面是拉頭
isolated {
    color(0xFFFFFF, 0.95).setFill()
    for i in 0..<9 { rounded(i % 2 == 0 ? 462 : 512, 712 - Double(i) * 34, 50, 20, 7).fill() }
}
isolated { shadow(10, 5, 0.25); color(0xFFFFFF).setFill(); rounded(467, 300, 90, 130, 34).fill() }
color(0x1A97A2).setFill(); rounded(497, 322, 30, 54, 15).fill()
try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
