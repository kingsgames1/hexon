// Draws Hexon's web-app icons. Usage: web-icons <out.png> <size> <any|maskable>
import Cocoa

let out = CommandLine.arguments[1]
let S = Double(CommandLine.arguments[2])!
let maskable = CommandLine.arguments[3] == "maskable"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

NSColor.black.setFill()
if maskable {
    NSRect(x: 0, y: 0, width: S, height: S).fill()          // full bleed: the launcher crops it
} else {
    NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: S, height: S), xRadius: S * 0.22, yRadius: S * 0.22).fill()
}

func hexagon(_ r: Double) -> NSBezierPath {
    let p = NSBezierPath()
    for k in 0..<6 {
        let a = (90.0 + 60.0 * Double(k)) * .pi / 180
        let pt = NSPoint(x: S / 2 + r * cos(a), y: S / 2 + r * sin(a))
        k == 0 ? p.move(to: pt) : p.line(to: pt)
    }
    p.close(); p.lineJoinStyle = .round
    return p
}
let k = maskable ? 0.25 : 0.31          // keep the mark inside the maskable safe zone
let outer = hexagon(S * k); outer.lineWidth = S * 0.04
NSColor.white.setStroke(); outer.stroke()
NSColor.white.setFill(); hexagon(S * k * 0.42).fill()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
