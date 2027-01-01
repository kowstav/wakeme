// Draws the app icons from the brand duck, the same drawing as Android's launcher icon
// (apps/android/.../ic_launcher_foreground.xml), so both stores show one mark.
//   swift apps/ios/tools/make-app-icons.swift <repo>/apps/ios/AppIcon
// iPhone: one 1024 px square per appearance (iOS rounds it). Mac: a rounded tile on Apple's grid
// (824 px of 1024) with transparent margins, at every size the Finder and Dock use.
import AppKit
import Foundation

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let lime = CGColor(srgbRed: 0x9F / 255, green: 0xE8 / 255, blue: 0x70 / 255, alpha: 1)
let forest = CGColor(srgbRed: 0x16 / 255, green: 0x33 / 255, blue: 0x00 / 255, alpha: 1)
let night = CGColor(srgbRed: 0x10 / 255, green: 0x1D / 255, blue: 0x06 / 255, alpha: 1)

/// The duck in its 24-unit drawing: M9.5,4 a3.5,3.5 0,0 1,3.45 4.1 l2.55,-0.6 … z
func duck() -> CGPath {
    let p = CGMutablePath()
    var at = CGPoint(x: 9.5, y: 4)
    func line(_ dx: CGFloat, _ dy: CGFloat) { at = CGPoint(x: at.x + dx, y: at.y + dy); p.addLine(to: at) }
    func cubic(_ a: CGPoint, _ b: CGPoint, _ e: CGPoint) {
        p.addCurve(to: CGPoint(x: at.x + e.x, y: at.y + e.y), control1: CGPoint(x: at.x + a.x, y: at.y + a.y), control2: CGPoint(x: at.x + b.x, y: at.y + b.y))
        at = CGPoint(x: at.x + e.x, y: at.y + e.y)
    }
    /// An SVG arc (small, clockwise on screen) as a circle segment through both ends.
    func arc(_ r: CGFloat, _ dx: CGFloat, _ dy: CGFloat) {
        let end = CGPoint(x: at.x + dx, y: at.y + dy)
        // As in SVG, a radius too small to reach both ends grows until it does.
        let d = hypot(dx, dy), r = max(r, d / 2), h = sqrt(max(0, r * r - d * d / 4))
        let mid = CGPoint(x: (at.x + end.x) / 2, y: (at.y + end.y) / 2)
        let centre = CGPoint(x: mid.x - h * dy / d, y: mid.y + h * dx / d)
        p.addArc(center: centre, radius: r, startAngle: atan2(at.y - centre.y, at.x - centre.x), endAngle: atan2(end.y - centre.y, end.x - centre.x), clockwise: false)
        at = end
    }
    p.move(to: at)
    arc(3.5, 3.45, 4.1)
    line(2.55, -0.6)
    arc(0.9, 0.6, 1.7)
    line(-2.4, 1.1)
    cubic(CGPoint(x: 3.3, y: 0.3), CGPoint(x: 6.3, y: 1.3), CGPoint(x: 6.3, y: 4.2))
    cubic(CGPoint(x: 0, y: 3.1), CGPoint(x: -3.8, y: 5.5), CGPoint(x: -9, y: 5.5))
    p.addCurve(to: CGPoint(x: 2, y: 14.6), control1: CGPoint(x: 5, y: 20.1), control2: CGPoint(x: 2, y: 17.6)); at = CGPoint(x: 2, y: 14.6)
    cubic(CGPoint(x: 0, y: -2), CGPoint(x: 1.6, y: -3.4), CGPoint(x: 3.9, y: -4.1))
    let end = CGPoint(x: 9.5, y: 4)
    arc(3.5, end.x - at.x, end.y - at.y)
    p.closeSubpath()
    return p
}

func png(_ size: Int, opaque: Bool, _ draw: (CGContext) -> Void) -> Data {
    let info = opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info.rawValue)!
    c.interpolationQuality = .high
    c.translateBy(x: 0, y: CGFloat(size)); c.scaleBy(x: CGFloat(size) / 1024, y: -CGFloat(size) / 1024)
    draw(c)
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

/// The duck centred in `rect`, `share` of its width.
func drawDuck(_ c: CGContext, in rect: CGRect, share: CGFloat, color: CGColor) {
    let path = duck(), box = path.boundingBoxOfPath
    let scale = rect.width * share / box.width
    c.saveGState()
    c.translateBy(x: rect.midX - box.midX * scale, y: rect.midY - box.midY * scale)
    c.scaleBy(x: scale, y: scale)
    c.addPath(path); c.setFillColor(color); c.fillPath()
    c.restoreGState()
}

func write(_ data: Data, _ path: String) throws {
    let url = out.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}
func json(_ images: [[String: Any]]) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["images": images, "info": ["author": "xcode", "version": 1]], options: [.prettyPrinted, .sortedKeys])
}
let full = CGRect(x: 0, y: 0, width: 1024, height: 1024)
let root = Data("{\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n".utf8)

// iPhone and iPad
let ios = "iOS.xcassets/AppIcon.appiconset/"
let looks: [(String, CGColor, CGColor, String?)] = [
    ("light", lime, forest, nil), ("dark", night, lime, "dark"),
    ("tinted", CGColor(gray: 0, alpha: 1), CGColor(gray: 1, alpha: 1), "tinted"),
]
var images: [[String: Any]] = []
for (name, back, front, appearance) in looks {
    try write(png(1024, opaque: true) { c in c.setFillColor(back); c.fill(full); drawDuck(c, in: full, share: 0.60, color: front) }, ios + "\(name).png")
    var entry: [String: Any] = ["filename": "\(name).png", "idiom": "universal", "platform": "ios", "size": "1024x1024"]
    if let appearance { entry["appearances"] = [["appearance": "luminosity", "value": appearance]] }
    images.append(entry)
}
try write(json(images), ios + "Contents.json")
try write(root, "iOS.xcassets/Contents.json")

// Mac
let mac = "Mac.xcassets/AppIcon.appiconset/"
images = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)@\(scale)x.png"
        try write(png(points * scale, opaque: false) { c in
            let tile = full.insetBy(dx: 100, dy: 100)
            c.addPath(CGPath(roundedRect: tile, cornerWidth: 185.4, cornerHeight: 185.4, transform: nil)); c.setFillColor(lime); c.fillPath()
            drawDuck(c, in: tile, share: points <= 32 ? 0.72 : 0.62, color: forest)
        }, mac + name)
        images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
try write(json(images), mac + "Contents.json")
try write(root, "Mac.xcassets/Contents.json")
print("Icons written to \(out.path)")
