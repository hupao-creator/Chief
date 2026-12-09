// Measure the ink in the badge's 21pt system glyph at 4×, in points.
import AppKit

var bounds: [String: [Double]] = [:]
while let glyph = readLine() {
    let side = 192
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bitmapFormat: [], bytesPerRow: side * 4, bitsPerPixel: 32)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.clear(CGRect(x: 0, y: 0, width: side, height: side))
    context.cgContext.scaleBy(x: 4, y: 4)
    let text = NSAttributedString(string: glyph, attributes: [.font: NSFont.systemFont(ofSize: 21)])
    let size = text.size()
    text.draw(at: NSPoint(x: (48 - size.width) / 2, y: (48 - size.height) / 2))
    NSGraphicsContext.restoreGraphicsState()
    var x0 = side, y0 = side, x1 = -1, y1 = -1
    for y in 0..<side {
        for x in 0..<side where rep.bitmapData![y * rep.bytesPerRow + 4 * x + 3] > 64 {
            x0 = min(x, x0); x1 = max(x, x1); y0 = min(y, y0); y1 = max(y, y1)
        }
    }
    precondition(x0 <= x1 && y0 <= y1, "Missing system ink for " + glyph)
    bounds[glyph] = [Double(x1 - x0 + 1) / 4, Double(y1 - y0 + 1) / 4]
}
FileHandle.standardOutput.write(try JSONEncoder().encode(bounds))
