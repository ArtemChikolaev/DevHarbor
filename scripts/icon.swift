import AppKit

let directory = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
func color(_ r: Double, _ g: Double, _ b: Double) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
}

func render(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    let factor = CGFloat(pixels) / 1024
    ctx.cgContext.scaleBy(x: factor, y: factor)
    let square = NSBezierPath(roundedRect: NSRect(x: 82, y: 82, width: 860, height: 860),
                              xRadius: 198, yRadius: 198)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.shadowBlurRadius = 20 * factor
    shadow.shadowColor = .black.withAlphaComponent(0.30)
    shadow.set()
    color(16, 43, 143).setFill()
    square.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [color(45, 202, 249), color(23, 105, 232), color(38, 35, 155)])!
        .draw(in: square, angle: -72)
    square.addClip()
    let sail = NSBezierPath()
    sail.move(to: NSPoint(x: 511, y: 804))
    sail.curve(to: NSPoint(x: 229, y: 398), controlPoint1: NSPoint(x: 443, y: 654),
               controlPoint2: NSPoint(x: 349, y: 518))
    sail.curve(to: NSPoint(x: 511, y: 437), controlPoint1: NSPoint(x: 345, y: 452),
               controlPoint2: NSPoint(x: 403, y: 457))
    sail.close()
    NSGradient(starting: color(171, 249, 253), ending: .white)!.draw(in: sail, angle: 90)
    let jib = NSBezierPath()
    jib.move(to: NSPoint(x: 557, y: 759))
    jib.line(to: NSPoint(x: 557, y: 427))
    jib.curve(to: NSPoint(x: 797, y: 382), controlPoint1: NSPoint(x: 657, y: 392),
              controlPoint2: NSPoint(x: 726, y: 376))
    jib.curve(to: NSPoint(x: 557, y: 759), controlPoint1: NSPoint(x: 733, y: 550),
              controlPoint2: NSPoint(x: 650, y: 684))
    NSColor.white.setFill()
    jib.fill()
    let wave = NSBezierPath()
    wave.move(to: NSPoint(x: 170, y: 298))
    wave.curve(to: NSPoint(x: 862, y: 335), controlPoint1: NSPoint(x: 436, y: 551),
               controlPoint2: NSPoint(x: 604, y: 226))
    wave.curve(to: NSPoint(x: 170, y: 298), controlPoint1: NSPoint(x: 695, y: 114),
               controlPoint2: NSPoint(x: 468, y: 404))
    NSGradient(starting: .white, ending: color(39, 253, 229))!.draw(in: wave, angle: -33)
    ctx.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let file = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try render(size * scale).write(to: directory.appending(path: file))
    }
}
