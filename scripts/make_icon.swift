// Draws the app icon: an open folio on an ink ground, its heading mark in cinnabar.
// usage: swift make_icon.swift out.png
import AppKit

let size = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let c = NSGraphicsContext.current!.cgContext
c.translateBy(x: 0, y: size); c.scaleBy(x: 1, y: -1)
func rgb(_ h: UInt32, _ a: Double = 1) -> CGColor { CGColor(srgbRed: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255, alpha: a) }
func gradient(_ colors: [CGColor], _ a: CGPoint, _ b: CGPoint) {
    c.drawLinearGradient(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

// Ground
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let ground = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
c.saveGState()
c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0, 0.32))
c.addPath(ground); c.setFillColor(rgb(0x23273A)); c.fillPath()
c.restoreGState()
c.saveGState()
c.addPath(ground); c.clip()
gradient([rgb(0x3B4263), rgb(0x191B28)], CGPoint(x: 512, y: 100), CGPoint(x: 512, y: 924))
c.drawRadialGradient(CGGradient(colorsSpace: nil, colors: [rgb(0x8C97D8, 0.38), rgb(0x8C97D8, 0)] as CFArray, locations: nil)!,
                     startCenter: CGPoint(x: 512, y: 250), startRadius: 0, endCenter: CGPoint(x: 512, y: 250), endRadius: 520, options: [])

// Two leaves meeting at the fold
func leaf(_ p: [CGPoint]) -> CGPath {
    let path = CGMutablePath(), r = 26.0
    path.move(to: CGPoint(x: (p[0].x + p[1].x) / 2, y: (p[0].y + p[1].y) / 2))
    for i in 1...4 { path.addArc(tangent1End: p[i % 4], tangent2End: p[(i + 1) % 4], radius: i % 4 == 0 || i % 4 == 3 ? r : r) }
    path.closeSubpath()
    return path
}
let left = leaf([CGPoint(x: 236, y: 296), CGPoint(x: 514, y: 342), CGPoint(x: 514, y: 776), CGPoint(x: 236, y: 730)])
let right = leaf([CGPoint(x: 510, y: 342), CGPoint(x: 788, y: 296), CGPoint(x: 788, y: 730), CGPoint(x: 510, y: 776)])
c.saveGState()
c.setShadow(offset: CGSize(width: 0, height: -22), blur: 46, color: rgb(0x05060C, 0.55))
c.beginTransparencyLayer(auxiliaryInfo: nil)
for p in [left, right] { c.addPath(p); c.setFillColor(rgb(0xF7F1E4)); c.fillPath() }
c.endTransparencyLayer()
c.restoreGState()
for (p, from, to) in [(left, [rgb(0xFBF7EE), rgb(0xE3D9C4)], (236.0, 514.0)), (right, [rgb(0xEFE7D6), rgb(0xFEFBF4)], (510.0, 720.0))] {
    c.saveGState(); c.addPath(p); c.clip()
    gradient(from, CGPoint(x: to.0, y: 500), CGPoint(x: to.1, y: 500))
    c.restoreGState()
}

// "#", sheared with the left leaf
c.saveGState()
c.addPath(left); c.clip()
c.concatenate(CGAffineTransform(a: 1, b: 46.0 / 278, c: 0, d: 1, tx: 0, ty: -62))
c.setStrokeColor(rgb(0xB8432C)); c.setLineWidth(27); c.setLineCap(.round)
for x in [338.0, 410.0] { c.move(to: CGPoint(x: x + 14, y: 430)); c.addLine(to: CGPoint(x: x - 14, y: 626)) }
for y in [494.0, 562.0] { c.move(to: CGPoint(x: 290, y: y)); c.addLine(to: CGPoint(x: 458, y: y)) }
c.strokePath()
c.restoreGState()

// Text lines, sheared with the right leaf
c.saveGState()
c.addPath(right); c.clip()
c.concatenate(CGAffineTransform(a: 1, b: -46.0 / 278, c: 0, d: 1, tx: 0, ty: 106))
c.setLineCap(.round); c.setLineWidth(19)
for (i, w) in [176.0, 176, 132, 176, 96].enumerated() {
    c.setStrokeColor(rgb(0x3A3F57, i == 0 ? 0.80 : 0.34))
    c.move(to: CGPoint(x: 562, y: 414 + Double(i) * 58)); c.addLine(to: CGPoint(x: 562 + w, y: 414 + Double(i) * 58)); c.strokePath()
}
c.restoreGState()

// Fold shade and a rim of light
c.saveGState()
c.addPath(left); c.addPath(right); c.clip()
gradient([rgb(0x5C4A2C, 0), rgb(0x5C4A2C, 0.20), rgb(0x5C4A2C, 0)], CGPoint(x: 476, y: 0), CGPoint(x: 548, y: 0))
c.restoreGState()
c.addPath(CGPath(roundedRect: tile.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184.5, cornerHeight: 184.5, transform: nil))
c.setStrokeColor(rgb(0xFFFFFF, 0.13)); c.setLineWidth(3); c.strokePath()
c.restoreGState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
