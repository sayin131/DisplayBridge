// Draws the DisplayBridge icon with CoreGraphics only and writes a 1024 px PNG.
// Usage: swift assets/make-icon.swift <out.png>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255,
                                         CGFloat(hex & 255) / 255, a])!
}
func grad(_ colors: [CGColor], _ locs: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!
}
func rr(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil) }
func clip(_ p: CGPath, _ draw: () -> Void) { ctx.saveGState(); ctx.addPath(p); ctx.clip(); draw(); ctx.restoreGState() }

// 1. Squircle body with deep gradient and soft glows.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = rr(body, 186)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: c(0x000000, 0.45))
ctx.addPath(bodyPath); ctx.setFillColor(c(0x1A1240)); ctx.fillPath()
ctx.restoreGState()
clip(bodyPath) {
    ctx.drawLinearGradient(grad([c(0x6A5CFF), c(0x3A1D8F), c(0x140B33)], [0, 0.55, 1]),
                           start: CGPoint(x: 300, y: 924), end: CGPoint(x: 724, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.drawRadialGradient(grad([c(0xFF5FD2, 0.55), c(0xFF5FD2, 0)]), startCenter: CGPoint(x: 800, y: 260), startRadius: 0,
                           endCenter: CGPoint(x: 800, y: 260), endRadius: 420, options: [])
    ctx.drawRadialGradient(grad([c(0x38E1FF, 0.45), c(0x38E1FF, 0)]), startCenter: CGPoint(x: 230, y: 800), startRadius: 0,
                           endCenter: CGPoint(x: 230, y: 800), endRadius: 380, options: [])
    // faint grid lines for a "display" feel
    ctx.setStrokeColor(c(0xFFFFFF, 0.05)); ctx.setLineWidth(2)
    for i in stride(from: 100, through: 924, by: 64) {
        ctx.move(to: CGPoint(x: CGFloat(i), y: 100)); ctx.addLine(to: CGPoint(x: CGFloat(i), y: 924))
        ctx.move(to: CGPoint(x: 100, y: CGFloat(i))); ctx.addLine(to: CGPoint(x: 924, y: CGFloat(i)))
    }
    ctx.strokePath()
}
// rim highlight
ctx.saveGState(); ctx.addPath(rr(body.insetBy(dx: 2, dy: 2), 184)); ctx.setStrokeColor(c(0xFFFFFF, 0.18)); ctx.setLineWidth(4); ctx.strokePath(); ctx.restoreGState()

// Shared "desktop wallpaper" drawn in global coordinates so both screens read as one desktop.
func wallpaper() {
    ctx.drawLinearGradient(grad([c(0x22D3EE), c(0x6366F1), c(0xEC4899), c(0xFB923C)], [0, 0.35, 0.7, 1]),
                           start: CGPoint(x: 200, y: 700), end: CGPoint(x: 860, y: 330), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    // flowing wave across both screens
    let wave = CGMutablePath()
    wave.move(to: CGPoint(x: 150, y: 470))
    wave.addCurve(to: CGPoint(x: 560, y: 560), control1: CGPoint(x: 300, y: 650), control2: CGPoint(x: 430, y: 420))
    wave.addCurve(to: CGPoint(x: 880, y: 600), control1: CGPoint(x: 680, y: 690), control2: CGPoint(x: 780, y: 470))
    wave.addLine(to: CGPoint(x: 880, y: 250)); wave.addLine(to: CGPoint(x: 150, y: 250)); wave.closeSubpath()
    ctx.addPath(wave); ctx.setFillColor(c(0xFFFFFF, 0.16)); ctx.fillPath()
    // one window spanning the seam: it lives on the laptop and continues on the phone
    let win = CGRect(x: 470, y: 520, width: 260, height: 140)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: c(0x000000, 0.35))
    ctx.addPath(rr(win, 14)); ctx.setFillColor(c(0xFFFFFF, 0.92)); ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(rr(CGRect(x: win.minX, y: win.maxY - 30, width: win.width, height: 30), 14)); ctx.setFillColor(c(0xE8E6FF)); ctx.fillPath()
    for (i, col) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
        ctx.setFillColor(c(UInt32(col))); ctx.fillEllipse(in: CGRect(x: win.minX + 14 + CGFloat(i) * 22, y: win.maxY - 22, width: 13, height: 13))
    }
    ctx.setFillColor(c(0x6366F1, 0.55))
    for (j, w) in [180.0, 130.0, 200.0].enumerated() {
        ctx.fill(rr(CGRect(x: win.minX + 20, y: win.maxY - 60 - CGFloat(j) * 26, width: CGFloat(w), height: 12), 6).boundingBox)
    }
}

// 2. Laptop
let lid = CGRect(x: 150, y: 400, width: 470, height: 320)
ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: c(0x000000, 0.5))
ctx.addPath(rr(lid, 30)); ctx.setFillColor(c(0x0D0F1E)); ctx.fillPath(); ctx.restoreGState()
let lscreen = lid.insetBy(dx: 16, dy: 16)
clip(rr(lscreen, 16)) { wallpaper() }
// menu bar
ctx.setFillColor(c(0xFFFFFF, 0.35)); ctx.fill(CGRect(x: lscreen.minX, y: lscreen.maxY - 18, width: lscreen.width, height: 18))
// notch
ctx.addPath(rr(CGRect(x: lid.midX - 40, y: lid.maxY - 30, width: 80, height: 26), 10)); ctx.setFillColor(c(0x0D0F1E)); ctx.fillPath()
// base
let base = CGMutablePath()
base.move(to: CGPoint(x: 110, y: 400)); base.addLine(to: CGPoint(x: 660, y: 400))
base.addLine(to: CGPoint(x: 640, y: 368)); base.addQuadCurve(to: CGPoint(x: 620, y: 360), control: CGPoint(x: 636, y: 360))
base.addLine(to: CGPoint(x: 150, y: 360)); base.addQuadCurve(to: CGPoint(x: 130, y: 368), control: CGPoint(x: 134, y: 360))
base.closeSubpath()
clip(base) { ctx.drawLinearGradient(grad([c(0xE7E9F5), c(0x9AA0BC)]), start: CGPoint(x: 0, y: 400), end: CGPoint(x: 0, y: 360), options: []) }
ctx.setFillColor(c(0x6B7090)); ctx.fill(CGRect(x: 330, y: 392, width: 110, height: 8))

// 3. Unfolded phone, in front, to the right
let phone = CGRect(x: 560, y: 250, width: 310, height: 420)
ctx.saveGState(); ctx.setShadow(offset: CGSize(width: -8, height: -16), blur: 34, color: c(0x000000, 0.6))
ctx.addPath(rr(phone, 40)); ctx.setFillColor(c(0x0B0C18)); ctx.fillPath(); ctx.restoreGState()
ctx.addPath(rr(phone.insetBy(dx: 1, dy: 1), 39)); ctx.setStrokeColor(c(0xB8BEE0, 0.7)); ctx.setLineWidth(3); ctx.strokePath()
let pscreen = phone.insetBy(dx: 14, dy: 14)
clip(rr(pscreen, 28)) {
    wallpaper()
    // hinge crease
    ctx.drawLinearGradient(grad([c(0x000000, 0), c(0x000000, 0.35), c(0xFFFFFF, 0.25), c(0x000000, 0)], [0, 0.45, 0.55, 1]),
                           start: CGPoint(x: phone.midX - 12, y: 0), end: CGPoint(x: phone.midX + 12, y: 0), options: [])
    // glass sheen
    ctx.drawLinearGradient(grad([c(0xFFFFFF, 0.22), c(0xFFFFFF, 0)]), start: CGPoint(x: pscreen.minX, y: pscreen.maxY),
                           end: CGPoint(x: pscreen.midX, y: pscreen.midY), options: [])
}
// punch-hole camera
ctx.setFillColor(c(0x05060D)); ctx.fillEllipse(in: CGRect(x: phone.maxX - 70, y: phone.maxY - 52, width: 16, height: 16))

// 4. Light streak: desktop "flowing" from Mac to phone
let arc = CGMutablePath()
arc.move(to: CGPoint(x: 300, y: 790)); arc.addCurve(to: CGPoint(x: 800, y: 700), control1: CGPoint(x: 480, y: 900), control2: CGPoint(x: 720, y: 860))
ctx.saveGState()
ctx.setLineCap(.round)
ctx.setShadow(offset: .zero, blur: 26, color: c(0x7DF9FF, 0.95))
ctx.addPath(arc); ctx.setStrokeColor(c(0xBFFBFF, 0.95)); ctx.setLineWidth(10); ctx.strokePath()
ctx.restoreGState()
// arrow head at the phone end
ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 20, color: c(0x7DF9FF, 0.95))
let head = CGMutablePath()
head.move(to: CGPoint(x: 822, y: 676)); head.addLine(to: CGPoint(x: 770, y: 690)); head.addLine(to: CGPoint(x: 806, y: 728)); head.closeSubpath()
ctx.addPath(head); ctx.setFillColor(c(0xBFFBFF)); ctx.fillPath(); ctx.restoreGState()
// sparkles
for (p, r) in [(CGPoint(x: 540, y: 868), 14.0), (CGPoint(x: 250, y: 760), 9.0), (CGPoint(x: 860, y: 790), 11.0)] {
    let s = CGMutablePath(); let R = CGFloat(r)
    s.move(to: CGPoint(x: p.x, y: p.y + R * 2)); s.addQuadCurve(to: CGPoint(x: p.x + R * 2, y: p.y), control: p)
    s.addQuadCurve(to: CGPoint(x: p.x, y: p.y - R * 2), control: p); s.addQuadCurve(to: CGPoint(x: p.x - R * 2, y: p.y), control: p)
    s.addQuadCurve(to: CGPoint(x: p.x, y: p.y + R * 2), control: p)
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 12, color: c(0xFFFFFF, 0.9))
    ctx.addPath(s); ctx.setFillColor(c(0xFFFFFF)); ctx.fillPath(); ctx.restoreGState()
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
CGImageDestinationFinalize(dest)
