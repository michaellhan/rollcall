// Draws Rollcall's app icon (light, dark and tinted) and the launch-screen mark with Core Graphics.
// Run: xcrun swift scripts/make-icon.swift   (writes into Rollcall/Assets.xcassets)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Palette {
    var bgTop: UInt32?, bgBottom: UInt32?  // nil = transparent
    var mat: UInt32, sky1: UInt32, sky2: UInt32, sun: UInt32, hillBack: UInt32, hillFront: UInt32, tape: UInt32
    var shadow: Double
    var bubble: UInt32 = 0xC2573A, dots: UInt32 = 0xFFF8F0
}

/// A speech bubble with three dots: asking about the photo.
func drawBubble(_ ctx: CGContext, center c: CGPoint, width w: CGFloat, p: Palette) {
    let h = w * 0.68
    let rect = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
    let path = CGMutablePath()
    path.addRoundedRect(in: rect, cornerWidth: h / 2, cornerHeight: h / 2)
    path.move(to: CGPoint(x: rect.minX + w * 0.2, y: rect.minY + h * 0.12))
    path.addLine(to: CGPoint(x: rect.minX + w * 0.08, y: rect.minY - h * 0.2))
    path.addLine(to: CGPoint(x: rect.minX + w * 0.42, y: rect.minY + h * 0.05))
    path.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -w * 0.03), blur: w * 0.08, color: color(0x3C2814, p.shadow * 0.9))
    ctx.setFillColor(color(p.bubble))
    ctx.addPath(path)
    ctx.fillPath()
    ctx.restoreGState()
    let r = w * 0.065
    ctx.setFillColor(color(p.dots))
    for i in -1...1 {
        ctx.fillEllipse(in: CGRect(x: c.x + CGFloat(i) * w * 0.22 - r, y: c.y - r, width: r * 2, height: r * 2))
    }
}

func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// A tilted print with tape: a sunset over two hills, in terracotta.
func drawPrint(_ ctx: CGContext, center: CGPoint, width w: CGFloat, tilt: CGFloat, p: Palette) {
    let h = w * 1.13
    let border = w * 0.065
    let bottom = w * 0.21
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: tilt * .pi / 180)
    let card = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -w * 0.03), blur: w * 0.07, color: color(0x3C2814, p.shadow))
    ctx.setFillColor(color(p.mat))
    ctx.addPath(CGPath(roundedRect: card, cornerWidth: w * 0.012, cornerHeight: w * 0.012, transform: nil))
    ctx.fillPath()
    ctx.restoreGState()

    let photo = CGRect(x: card.minX + border, y: card.minY + bottom, width: w - border * 2, height: h - border - bottom)
    ctx.saveGState()
    ctx.clip(to: photo)
    let sky = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(p.sky1), color(p.sky2)] as CFArray,
                         locations: [0, 1])!
    ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: photo.maxY), end: CGPoint(x: 0, y: photo.minY), options: [])
    // Sun
    let r = photo.width * 0.14
    ctx.setFillColor(color(p.sun))
    ctx.fillEllipse(in: CGRect(x: photo.midX + photo.width * 0.12 - r, y: photo.minY + photo.height * 0.52 - r,
                               width: r * 2, height: r * 2))
    // Hills
    func hill(_ base: CGFloat, _ peaks: [(CGFloat, CGFloat)], _ fill: UInt32) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: photo.minX - 10, y: photo.minY - 10))
        path.addLine(to: CGPoint(x: photo.minX - 10, y: photo.minY + photo.height * base))
        var last = CGPoint(x: photo.minX - 10, y: photo.minY + photo.height * base)
        for (x, y) in peaks {
            let pt = CGPoint(x: photo.minX + photo.width * x, y: photo.minY + photo.height * y)
            path.addCurve(to: pt, control1: CGPoint(x: (last.x + pt.x) / 2, y: last.y),
                          control2: CGPoint(x: (last.x + pt.x) / 2, y: pt.y))
            last = pt
        }
        path.addLine(to: CGPoint(x: photo.maxX + 10, y: photo.minY - 10))
        path.closeSubpath()
        ctx.setFillColor(color(fill))
        ctx.addPath(path)
        ctx.fillPath()
    }
    hill(0.42, [(0.3, 0.55), (0.62, 0.34), (1.05, 0.48)], p.hillBack)
    hill(0.22, [(0.35, 0.36), (0.75, 0.18), (1.05, 0.26)], p.hillFront)
    ctx.restoreGState()

    // Tape
    ctx.saveGState()
    ctx.translateBy(x: 0, y: card.maxY - w * 0.01)
    ctx.rotate(by: 5 * .pi / 180)
    ctx.setFillColor(color(p.tape, 0.92))
    ctx.fill(CGRect(x: -w * 0.19, y: -w * 0.055, width: w * 0.38, height: w * 0.11))
    ctx.restoreGState()
    ctx.restoreGState()
}

func render(size: Int, palette p: Palette, printWidth: CGFloat, withBubble: Bool = true, to url: URL) {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(size)
    if let top = p.bgTop, let bottom = p.bgBottom {
        let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(top), color(bottom)] as CFArray,
                            locations: [0, 1])!
        ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])
    }
    drawPrint(ctx, center: CGPoint(x: s * 0.46, y: s * 0.52), width: printWidth, tilt: -7, p: p)
    if withBubble { drawBubble(ctx, center: CGPoint(x: s * 0.69, y: s * 0.27), width: s * 0.33, p: p) }
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
}

let light = Palette(bgTop: 0xF7F0E4, bgBottom: 0xECE0CC, mat: 0xFFFFFF, sky1: 0xF0B48A, sky2: 0xDD7F55, sun: 0xFCF2E3,
                    hillBack: 0xB24E33, hillFront: 0x7E3220, tape: 0xE6D5AE, shadow: 0.32)
let dark = Palette(bgTop: 0x2A211C, bgBottom: 0x15100D, mat: 0xF1E8DA, sky1: 0xE9A57C, sky2: 0xD0714A, sun: 0xFAEEDD,
                   hillBack: 0xA64730, hillFront: 0x72301F, tape: 0xCDBE9C, shadow: 0.6)
let tinted = Palette(bgTop: 0x000000, bgBottom: 0x000000, mat: 0xFFFFFF, sky1: 0x9A9A9A, sky2: 0x7A7A7A, sun: 0xF2F2F2,
                     hillBack: 0x4C4C4C, hillFront: 0x2A2A2A, tape: 0xC8C8C8, shadow: 0.0,
                     bubble: 0xE6E6E6, dots: 0x1A1A1A)

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Rollcall/Assets.xcassets")
let icons = root.appendingPathComponent("AppIcon.appiconset")
render(size: 1024, palette: light, printWidth: 560, to: icons.appendingPathComponent("icon-light.png"))
render(size: 1024, palette: dark, printWidth: 560, to: icons.appendingPathComponent("icon-dark.png"))
render(size: 1024, palette: tinted, printWidth: 560, to: icons.appendingPathComponent("icon-tinted.png"))
var mark = light
mark.bgTop = nil
mark.bgBottom = nil
render(size: 420, palette: mark, printWidth: 250, withBubble: false, to: root.appendingPathComponent("LaunchMark.imageset/launch-mark.png"))
print("Wrote icons to \(icons.path)")
