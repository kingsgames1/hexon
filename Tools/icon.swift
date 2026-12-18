// Renders the Hexon app icon (1024×1024 PNG) to the path given as the first argument.
import Cocoa

let S = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: S, pixelsHigh: S, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
NSColor.black.setFill(); tile.fill()
NSColor(white: 0.16, alpha: 1).setStroke(); tile.lineWidth = 4; tile.stroke()

func hexagon(radius r: Double) -> NSBezierPath {
    let p = NSBezierPath()
    for k in 0..<6 {
        let a = (90.0 + 60.0 * Double(k)) * .pi / 180
        let pt = NSPoint(x: 512 + r * cos(a), y: 512 + r * sin(a))
        k == 0 ? p.move(to: pt) : p.line(to: pt)
    }
    p.close()
    p.lineJoinStyle = .round
    return p
}
let outer = hexagon(radius: 270); outer.lineWidth = 36
NSColor.white.setStroke(); outer.stroke()
NSColor.white.setFill(); hexagon(radius: 112).fill()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
