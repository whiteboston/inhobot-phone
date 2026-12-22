// Draws the home-screen icon from Main's "Dot" face (App-Faces/SVG/Dot.svg, same shapes and colours).
// Run: swiftc -O Scripts/make_app_icon.swift -o /tmp/make_app_icon && /tmp/make_app_icon App/InhoBotPhone/Assets.xcassets/AppIcon.appiconset
import AppKit

func color(_ hex: UInt32) -> CGColor {
    CGColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
let mint = color(0x47D1B7), ink = color(0x18181D)

/// The Dot's eyes and smile, in SVG units centred on the icon, on a flat background.
func icon(_ file: String, background: CGColor, face: CGColor, size: Int = 1024) {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(background)
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    let scale = CGFloat(size) / 150          // the face fills about a third of the icon
    ctx.translateBy(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
    ctx.scaleBy(x: scale, y: -scale)         // SVG y runs down
    ctx.setFillColor(face)
    for x in [-25.0, 15.0] {
        ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: -18, width: 10, height: 22), cornerWidth: 5, cornerHeight: 5, transform: nil))
    }
    ctx.fillPath()
    let smile = CGMutablePath()
    smile.move(to: CGPoint(x: -12, y: 12))
    smile.addQuadCurve(to: CGPoint(x: 12, y: 12), control: CGPoint(x: -1, y: 26))
    ctx.addPath(smile)
    ctx.setStrokeColor(face)
    ctx.setLineWidth(5.3)
    ctx.setLineCap(.round)
    ctx.strokePath()
    let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(file))
}

icon("AppIcon-1024.png", background: mint, face: ink)                         // the Dot itself
icon("AppIcon-Dark-1024.png", background: color(0x101013), face: mint)       // dark Home Screen
icon("AppIcon-Tinted-1024.png", background: color(0x000000), face: color(0xFFFFFF))  // tinted: iOS colours the face
