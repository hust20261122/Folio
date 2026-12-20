// Draws the app icon: a sheet folded once — a folio — standing on cinnabar, its right leaf cut into the bars of an F.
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
func shape(_ p: [(Double, Double)], _ r: [Double]) -> CGPath {
    let path = CGMutablePath(), n = p.count, pts = p.map { CGPoint(x: $0.0, y: $0.1) }
    path.move(to: CGPoint(x: (pts[0].x + pts[n - 1].x) / 2, y: (pts[0].y + pts[n - 1].y) / 2))
    for i in 0..<n { path.addArc(tangent1End: pts[i], tangent2End: pts[(i + 1) % n], radius: r[i]) }
    path.closeSubpath()
    return path
}

// Ground: cinnabar, lit from above
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let ground = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
c.saveGState()
c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0, 0.30))
c.addPath(ground); c.setFillColor(rgb(0xB8432C)); c.fillPath()
c.restoreGState()
c.saveGState()
c.addPath(ground); c.clip()
gradient([rgb(0xD65A3C), rgb(0xA93722)], CGPoint(x: 512, y: 100), CGPoint(x: 512, y: 924))

// Right leaf: two bars growing out of the fold, rising to the right like a page being opened
let fold = 432.0
func bar(_ y: Double, _ h: Double, _ w: Double) -> CGPath {
    let rise = w * 0.15
    return shape([(fold - 20, y + 3), (fold + w, y - rise), (fold + w, y - rise + h), (fold - 20, y + h + 3)], [2, 30, 30, 2])
}
let bars = [(bar(296, 150, 324), 324.0), (bar(500, 138, 232), 232.0)]
for (b, w) in bars {
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -16), blur: 34, color: rgb(0x4A0F05, 0.42))
    c.addPath(b); c.setFillColor(rgb(0xF6EBD8)); c.fillPath()
    c.restoreGState()
    c.saveGState(); c.addPath(b); c.clip()
    gradient([rgb(0xE2CFB1), rgb(0xFBF4E6), rgb(0xFFFDF7)], CGPoint(x: fold, y: 0), CGPoint(x: fold + w * 0.9, y: 0))
    c.restoreGState()
}

// Left leaf: the whole height, in front, turned towards the light
let leaf = shape([(268, 244), (fold, 292), (fold, 786), (268, 738)], [34, 10, 10, 34])
c.saveGState()
c.setShadow(offset: CGSize(width: 10, height: -20), blur: 40, color: rgb(0x4A0F05, 0.46))
c.addPath(leaf); c.setFillColor(rgb(0xFFFBF2)); c.fillPath()
c.restoreGState()
c.saveGState(); c.addPath(leaf); c.clip()
gradient([rgb(0xFFFDF8), rgb(0xFBF3E4), rgb(0xF0E2CA)], CGPoint(x: 268, y: 0), CGPoint(x: fold, y: 0))
c.restoreGState()

// A rim of light
c.addPath(CGPath(roundedRect: tile.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184.5, cornerHeight: 184.5, transform: nil))
c.setStrokeColor(rgb(0xFFFFFF, 0.16)); c.setLineWidth(3); c.strokePath()
c.restoreGState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
