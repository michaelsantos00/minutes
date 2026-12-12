import AppKit

let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let width = 680
let height = 380

func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

let paper = color(0xFBF6F1)
let ink = color(0x221A22)
let softInk = color(0x6B5C63)
let coral = color(0xFA7345)
let raspberry = color(0xDB2E5C)

func centerText(_ text: String, top: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
    let label = NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: color,
    ])
    let bounds = label.size()
    label.draw(at: NSPoint(x: (CGFloat(width) - bounds.width) / 2,
                           y: CGFloat(height) - top - bounds.height))
}

func drawLayout() {
    NSGradient(colors: [paper, color(0xF9E8E4)])!.draw(
        in: NSRect(x: 0, y: 0, width: width, height: height), angle: -25)

    let waveform: [CGFloat] = [5, 9, 17, 13, 24, 39, 27, 48, 35, 21, 32, 26, 16, 20, 11, 6, 9, 5]
    for (index, barHeight) in waveform.enumerated() {
        let offset = CGFloat(index) * 13 + 229
        coral.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: NSRect(x: offset, y: 26 - barHeight / 2, width: 4, height: barHeight),
                     xRadius: 2, yRadius: 2).fill()
    }

    centerText("Install Minutes", top: 30, size: 33, weight: .bold, color: ink)
    centerText("Drag Minutes to Applications.", top: 77, size: 16, weight: .medium, color: softInk)

    let appWell = NSBezierPath(roundedRect: NSRect(x: 89, y: 67, width: 170, height: 177),
                               xRadius: 28, yRadius: 28)
    color(0xFFFFFF, alpha: 0.64).setFill()
    appWell.fill()
    color(0xE4CBC9).setStroke()
    appWell.lineWidth = 1
    appWell.stroke()

    let folder = NSBezierPath()
    folder.move(to: NSPoint(x: 418, y: 89))
    folder.line(to: NSPoint(x: 418, y: 218))
    folder.curve(to: NSPoint(x: 439, y: 240), controlPoint1: NSPoint(x: 418, y: 231),
                 controlPoint2: NSPoint(x: 427, y: 240))
    folder.line(to: NSPoint(x: 471, y: 240))
    folder.curve(to: NSPoint(x: 495, y: 223), controlPoint1: NSPoint(x: 482, y: 240),
                 controlPoint2: NSPoint(x: 488, y: 232))
    folder.line(to: NSPoint(x: 570, y: 223))
    folder.curve(to: NSPoint(x: 594, y: 199), controlPoint1: NSPoint(x: 583, y: 223),
                 controlPoint2: NSPoint(x: 594, y: 212))
    folder.line(to: NSPoint(x: 594, y: 89))
    folder.curve(to: NSPoint(x: 571, y: 67), controlPoint1: NSPoint(x: 594, y: 76),
                 controlPoint2: NSPoint(x: 584, y: 67))
    folder.line(to: NSPoint(x: 441, y: 67))
    folder.curve(to: NSPoint(x: 418, y: 89), controlPoint1: NSPoint(x: 428, y: 67),
                 controlPoint2: NSPoint(x: 418, y: 76))
    folder.close()
    NSGradient(colors: [color(0xFFE4D8), color(0xF7D6DF)])!.draw(in: folder, angle: -65)
    raspberry.withAlphaComponent(0.45).setStroke()
    folder.lineWidth = 1.25
    folder.stroke()

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 302, y: 168))
    arrow.line(to: NSPoint(x: 376, y: 168))
    arrow.move(to: NSPoint(x: 361, y: 182))
    arrow.line(to: NSPoint(x: 376, y: 168))
    arrow.line(to: NSPoint(x: 361, y: 154))
    arrow.lineWidth = 4
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    raspberry.setStroke()
    arrow.stroke()
}

for scale in [1, 2] {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale,
                                 pixelsHigh: height * scale, bitsPerSample: 8, samplesPerPixel: 4,
                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                 bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    drawLayout()
    NSGraphicsContext.restoreGraphicsState()

    image.size = NSSize(width: width, height: height)
    let filename = scale == 1 ? "background.tiff" : "background@2x.tiff"
    try image.tiffRepresentation(using: .lzw, factor: 1)!.write(to: destination.appendingPathComponent(filename))
}
