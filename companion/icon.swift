// Draws the app icon from the writewake symbol. Usage: swift companion/icon.swift OUTPUT.iconset
import AppKit

guard CommandLine.arguments.count == 2 else { fputs("Usage: swift icon.swift OUTPUT.iconset\n", stderr); exit(2) }
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(_ pixels: Int) throws -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let context = NSGraphicsContext.current!.cgContext
    // Work in a 1024-point square with the origin at the top left, like the SVG.
    context.translateBy(x: 0, y: Double(pixels))
    context.scaleBy(x: Double(pixels) / 1024, y: -Double(pixels) / 1024)
    context.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil))
    context.clip()
    // The sea of writewake.com: deep at the top, teal towards the shore.
    let colors = [CGColor(srgbRed: 0, green: 0.09, blue: 0.12, alpha: 1), CGColor(srgbRed: 0, green: 0.24, blue: 0.29, alpha: 1),
                  CGColor(srgbRed: 0, green: 0.43, blue: 0.49, alpha: 1)]
    context.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 0.6, 1])!,
                               start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    context.translateBy(x: 512, y: 512)
    context.scaleBy(x: 3.3, y: 3.3)
    // Small sizes need a heavier line to stay legible.
    context.setLineWidth(pixels <= 32 ? 14 : 10)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    func wave(_ side: Double, _ low: Double, _ peak: Double, _ control: (Double, Double), _ opacity: Double, stem: Bool = false) {
        context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: opacity))
        if stem { context.move(to: CGPoint(x: 0, y: -65)); context.addLine(to: CGPoint(x: 0, y: -34)) }
        context.move(to: CGPoint(x: -side, y: low))
        context.addQuadCurve(to: CGPoint(x: 0, y: peak), control: CGPoint(x: -control.0, y: control.1))
        context.addQuadCurve(to: CGPoint(x: side, y: low), control: CGPoint(x: control.0, y: control.1))
        context.strokePath()
    }
    wave(76, 8, -34, (32, 2), 1, stem: true)
    wave(76, 42, 2, (33, 36), 0.65)
    wave(52, 66, 36, (26, 59), 0.4)
    return image.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: folder.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: folder.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
