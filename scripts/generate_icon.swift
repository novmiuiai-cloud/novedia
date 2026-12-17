import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let width = CGFloat(size)
let height = CGFloat(size)
let colorSpace = CGColorSpaceCreateDeviceRGB()

guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fatalError("Gagal membuat CGContext")
}

// 1. Background gradient gelap elegan
let bgColors = [
    CGColor(red: 0.05, green: 0.09, blue: 0.18, alpha: 1.0),
    CGColor(red: 0.02, green: 0.03, blue: 0.07, alpha: 1.0)
] as CFArray
if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0), options: [])
}

// 2. Ambient glow cyan di tengah-atas
let glowColors = [
    CGColor(red: 0.0, green: 0.85, blue: 1.0, alpha: 0.30),
    CGColor(red: 0.0, green: 0.45, blue: 1.0, alpha: 0.0)
] as CFArray
if let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
    ctx.drawRadialGradient(
        glowGrad,
        startCenter: CGPoint(x: width * 0.5, y: height * 0.60),
        startRadius: 20,
        endCenter: CGPoint(x: width * 0.5, y: height * 0.60),
        endRadius: 440,
        options: []
    )
}

// 3. Bingkai luar tipis
let frameRect = CGRect(x: 90, y: 90, width: width - 180, height: height - 180)
let framePath = CGPath(roundedRect: frameRect, cornerWidth: 195, cornerHeight: 195, transform: nil)
ctx.addPath(framePath)
ctx.setStrokeColor(CGColor(red: 0.0, green: 0.88, blue: 1.0, alpha: 0.25))
ctx.setLineWidth(8)
ctx.strokePath()

// 4. Emblem Video Play + Ring Lensa di bagian atas
let emblemCenter = CGPoint(x: width * 0.5, y: 620)
let ringRect = CGRect(x: emblemCenter.x - 185, y: emblemCenter.y - 185, width: 370, height: 370)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 32, color: CGColor(red: 0.0, green: 0.85, blue: 1.0, alpha: 0.6))
ctx.setLineWidth(20)
ctx.addEllipse(in: ringRect)
ctx.replacePathWithStrokedPath()
ctx.clip()
let ringColors = [
    CGColor(red: 0.25, green: 0.96, blue: 1.0, alpha: 1.0),
    CGColor(red: 0.12, green: 0.50, blue: 1.0, alpha: 1.0)
] as CFArray
if let ringGrad = CGGradient(colorsSpace: colorSpace, colors: ringColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(ringGrad, start: CGPoint(x: ringRect.minX, y: ringRect.maxY), end: CGPoint(x: ringRect.maxX, y: ringRect.minY), options: [])
}
ctx.restoreGState()

// Segitiga Play di dalam ring
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 24, color: CGColor(red: 0.0, green: 0.88, blue: 1.0, alpha: 0.7))
let playPath = CGMutablePath()
playPath.move(to: CGPoint(x: emblemCenter.x - 55, y: emblemCenter.y + 85))
playPath.addLine(to: CGPoint(x: emblemCenter.x + 95, y: emblemCenter.y))
playPath.addLine(to: CGPoint(x: emblemCenter.x - 55, y: emblemCenter.y - 85))
playPath.closeSubpath()
ctx.addPath(playPath)
ctx.clip()
if let playGrad = CGGradient(colorsSpace: colorSpace, colors: ringColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(playGrad, start: CGPoint(x: emblemCenter.x - 60, y: emblemCenter.y + 90), end: CGPoint(x: emblemCenter.x + 100, y: emblemCenter.y - 90), options: [])
}
ctx.restoreGState()

// 5. Bintang kilau AI (sparkle)
func drawSparkle(center: CGPoint, radius: CGFloat, alpha: CGFloat) {
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 18, color: CGColor(red: 0.6, green: 0.98, blue: 1.0, alpha: alpha))
    let p = CGMutablePath()
    let r = radius
    let k = radius * 0.22
    p.move(to: CGPoint(x: center.x, y: center.y + r))
    p.addQuadCurve(to: CGPoint(x: center.x + r, y: center.y), control: CGPoint(x: center.x + k, y: center.y + k))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y - r), control: CGPoint(x: center.x + k, y: center.y - k))
    p.addQuadCurve(to: CGPoint(x: center.x - r, y: center.y), control: CGPoint(x: center.x - k, y: center.y - k))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y + r), control: CGPoint(x: center.x - k, y: center.y + k))
    p.closeSubpath()
    ctx.addPath(p)
    ctx.setFillColor(CGColor(red: 0.88, green: 0.99, blue: 1.0, alpha: alpha))
    ctx.fillPath()
    ctx.restoreGState()
}

drawSparkle(center: CGPoint(x: 735, y: 785), radius: 66, alpha: 0.98)
drawSparkle(center: CGPoint(x: 800, y: 710), radius: 28, alpha: 0.78)

// 6. Teks lengkap "NOVEDIA"
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 22, color: CGColor(red: 0.0, green: 0.85, blue: 1.0, alpha: 0.55))
let font = CTFontCreateWithName("AvenirNext-Heavy" as CFString, 134, nil)
let attrs: [NSAttributedString.Key: Any] = [
    NSAttributedString.Key(kCTFontAttributeName as String): font,
    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.95, green: 0.99, blue: 1.0, alpha: 1.0),
    NSAttributedString.Key(kCTKernAttributeName as String): 14.0
]
let attrStr = NSAttributedString(string: "NOVEDIA", attributes: attrs)
let line = CTLineCreateWithAttributedString(attrStr)
var ascent: CGFloat = 0
var descent: CGFloat = 0
var leading: CGFloat = 0
let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))

ctx.textMatrix = .identity
ctx.textPosition = CGPoint(x: (width - textWidth) / 2.0, y: 225)
CTLineDraw(line, ctx)
ctx.restoreGState()

// Garis aksen cyan halus di bawah teks
let barRect = CGRect(x: (width - 260) / 2.0, y: 175, width: 260, height: 10)
let barPath = CGPath(roundedRect: barRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
ctx.addPath(barPath)
ctx.setFillColor(CGColor(red: 0.15, green: 0.90, blue: 1.0, alpha: 0.85))
ctx.fillPath()

guard let image = ctx.makeImage() else { fatalError("Gagal render image") }
let outURL = URL(fileURLWithPath: "Sources/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fatalError("Gagal membuat destination PNG")
}
CGImageDestinationAddImage(dest, image, nil)
CGImageDestinationFinalize(dest)
print("Icon NOVEDIA lengkap 1024x1024 berhasil dibuat.")
