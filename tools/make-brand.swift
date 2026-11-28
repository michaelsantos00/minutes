// Renders the brand assets into Brand/:
//   swift tools/make-brand.swift Brand
//
// banner.png (1408×704), social-preview.png (1280×640), app-icon.png (1024),
// app-icon.svg, mark.svg, mark.png and wordmark.svg. The wordmark is set in
// Inter Bold (SIL Open Font License, https://rsms.me/inter) and written as
// outlines, so it looks the same everywhere. Install Inter before running.
import AppKit
import CoreText

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Brand")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

// MARK: Palette (keep in step with docs/brand.md)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
let coral = rgb(0xFA7345)
let raspberry = rgb(0xDB2E5C)
let ink = rgb(0x221A22)
let inkSoft = rgb(0x6B5C63)
let paper = rgb(0xFBF6F1)

/// The waveform in the mark: seven bars, tallest in the middle-left.
let barHeights: [CGFloat] = [0.22, 0.42, 0.62, 0.38, 0.54, 0.30, 0.18]

func font(_ name: String, _ size: CGFloat, fallback weight: NSFont.Weight) -> NSFont {
    NSFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
}
if NSFont(name: "Inter-Bold", size: 12) == nil {
    print("warning: Inter isn't installed; text falls back to the system font")
}

// MARK: Drawing

/// The app icon's squircle, gradient and white bars, filling `rect`.
func drawIcon(in rect: NSRect, shadow: Bool) {
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    if shadow {
        NSGraphicsContext.saveGraphicsState()
        let s = NSShadow()
        s.shadowColor = rgb(0x8A2440, 0.28)
        s.shadowBlurRadius = rect.width * 0.12
        s.shadowOffset = NSSize(width: 0, height: -rect.width * 0.05)
        s.set()
        raspberry.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    NSGradient(colors: [coral, raspberry])!.draw(in: path, angle: -60)
    drawBars(in: rect, color: .white)
}

func drawBars(in rect: NSRect, color: NSColor) {
    let barW = rect.width * 0.065, gap = rect.width * 0.045
    let total = CGFloat(barHeights.count) * barW + CGFloat(barHeights.count - 1) * gap
    var x = rect.midX - total / 2
    color.setFill()
    for h in barHeights {
        let bh = rect.height * h
        NSBezierPath(roundedRect: NSRect(x: x, y: rect.midY - bh / 2, width: barW, height: bh),
                     xRadius: barW / 2, yRadius: barW / 2).fill()
        x += barW + gap
    }
}

/// A faint timeline of thin bars across the field, fading at the edges.
func drawTimeline(width: CGFloat, centerY: CGFloat, maxHeight: CGFloat) {
    let step: CGFloat = 14, barW: CGFloat = 5
    var x: CGFloat = step / 2
    var i = 0.0
    while x < width {
        let t = x / width
        let fade = sin(.pi * t)                      // 0 at the edges, 1 in the middle
        let wave = 0.35 + 0.65 * abs(sin(i * 0.37) * cos(i * 0.11 + 1.3))
        let h = max(6, maxHeight * wave * (0.35 + 0.65 * fade))
        coral.withAlphaComponent(0.10 + 0.08 * fade).setFill()
        NSBezierPath(roundedRect: NSRect(x: x - barW / 2, y: centerY - h / 2, width: barW, height: h),
                     xRadius: barW / 2, yRadius: barW / 2).fill()
        x += step
        i += 1
    }
}

func drawText(_ string: String, font: NSFont, color: NSColor, kern: CGFloat, at point: NSPoint) {
    NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .kern: kern]).draw(at: point)
}

func textSize(_ string: String, font: NSFont, kern: CGFloat) -> NSSize {
    NSAttributedString(string: string, attributes: [.font: font, .kern: kern]).size()
}

func render(width: Int, height: Int, _ draw: (NSRect) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    draw(NSRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

/// Icon, name and tagline, centred; an optional line of features below.
func drawLockup(in canvas: NSRect, scale: CGFloat, features: String?) {
    paper.setFill()
    canvas.fill()
    drawTimeline(width: canvas.width, centerY: canvas.height * 0.17, maxHeight: 120 * scale)

    let iconSide = 196 * scale
    let nameFont = font("Inter-Bold", 136 * scale, fallback: .bold)
    let tagFont = font("Inter-Medium", 33 * scale, fallback: .medium)
    let name = "Minutes"
    let tagline = "Private meeting notes, written on your Mac."
    let nameSize = textSize(name, font: nameFont, kern: -3.5 * scale)
    let tagSize = textSize(tagline, font: tagFont, kern: -0.3 * scale)
    let gap = 46 * scale
    let textWidth = max(nameSize.width, tagSize.width)
    let groupWidth = iconSide + gap + textWidth
    let originX = canvas.midX - groupWidth / 2
    let midY = canvas.height * 0.56

    drawIcon(in: NSRect(x: originX, y: midY - iconSide / 2, width: iconSide, height: iconSide), shadow: true)
    let textX = originX + iconSide + gap
    // Cap height sits on the icon's upper half; the tagline below.
    drawText(name, font: nameFont, color: ink, kern: -3.5 * scale, at: NSPoint(x: textX - 4 * scale, y: midY - 18 * scale))
    drawText(tagline, font: tagFont, color: inkSoft, kern: -0.3 * scale, at: NSPoint(x: textX, y: midY - 70 * scale))

    if let features {
        let featureFont = font("Inter-SemiBold", 22 * scale, fallback: .semibold)
        let size = textSize(features, font: featureFont, kern: 0.2 * scale)
        drawText(features, font: featureFont, color: raspberry, kern: 0.2 * scale,
                 at: NSPoint(x: canvas.midX - size.width / 2, y: canvas.height * 0.27))
    }
}

// MARK: SVG

func svgPathData(_ path: CGPath) -> String {
    var d = ""
    func f(_ v: CGFloat) -> String { String(format: "%.2f", v) }
    path.applyWithBlock { element in
        let p = element.pointee.points
        switch element.pointee.type {
        case .moveToPoint: d += "M\(f(p[0].x)) \(f(p[0].y))"
        case .addLineToPoint: d += "L\(f(p[0].x)) \(f(p[0].y))"
        case .addQuadCurveToPoint: d += "Q\(f(p[0].x)) \(f(p[0].y)) \(f(p[1].x)) \(f(p[1].y))"
        case .addCurveToPoint: d += "C\(f(p[0].x)) \(f(p[0].y)) \(f(p[1].x)) \(f(p[1].y)) \(f(p[2].x)) \(f(p[2].y))"
        case .closeSubpath: d += "Z"
        @unknown default: break
        }
    }
    return d
}

/// "Minutes" in Inter Bold as outlines (y flipped for SVG).
func wordmarkSVG(color: String) -> String {
    let size: CGFloat = 200
    let ctFont = CTFontCreateWithName((NSFont(name: "Inter-Bold", size: size)?.fontName ?? "Helvetica-Bold") as CFString, size, nil)
    let attributed = NSAttributedString(string: "Minutes", attributes: [.font: ctFont, .kern: -5.0])
    let line = CTLineCreateWithAttributedString(attributed)
    let combined = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let count = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
        CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
        for i in 0..<count {
            guard let glyph = CTFontCreatePathForGlyph(ctFont, glyphs[i], nil) else { continue }
            combined.addPath(glyph, transform: CGAffineTransform(translationX: positions[i].x, y: positions[i].y))
        }
    }
    let box = combined.boundingBoxOfPath
    var flip = CGAffineTransform(translationX: -box.minX, y: box.maxY).scaledBy(x: 1, y: -1)
    let flipped = combined.copy(using: &flip)!
    return """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(Int(box.width.rounded(.up))) \(Int(box.height.rounded(.up)))" role="img" aria-label="Minutes">
      <path fill="\(color)" d="\(svgPathData(flipped))"/>
    </svg>

    """
}

func barsSVG(side: CGFloat, fill: String) -> String {
    let barW = side * 0.065, gap = side * 0.045
    let total = CGFloat(barHeights.count) * barW + CGFloat(barHeights.count - 1) * gap
    var x = side / 2 - total / 2
    var out = ""
    for h in barHeights {
        let bh = side * h
        out += "  <rect x=\"\(String(format: "%.1f", x))\" y=\"\(String(format: "%.1f", side / 2 - bh / 2))\" width=\"\(String(format: "%.1f", barW))\" height=\"\(String(format: "%.1f", bh))\" rx=\"\(String(format: "%.1f", barW / 2))\" fill=\"\(fill)\"/>\n"
        x += barW + gap
    }
    return out
}

let gradient = """
  <defs>
    <linearGradient id="g" x1="0.25" y1="0.07" x2="0.75" y2="0.93">
      <stop offset="0" stop-color="#FA7345"/>
      <stop offset="1" stop-color="#DB2E5C"/>
    </linearGradient>
  </defs>

"""

let iconSVG = """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" role="img" aria-label="Minutes app icon">
\(gradient)  <rect width="1024" height="1024" rx="230" fill="url(#g)"/>
\(barsSVG(side: 1024, fill: "#FFFFFF"))</svg>

"""

// The mark alone: the bars in the gradient, for light backgrounds.
let markSVG = """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="120 170 784 684" role="img" aria-label="Minutes mark">
  <defs>
    <linearGradient id="g" gradientUnits="userSpaceOnUse" x1="160" y1="190" x2="860" y2="830">
      <stop offset="0" stop-color="#FA7345"/>
      <stop offset="1" stop-color="#DB2E5C"/>
    </linearGradient>
  </defs>
\(barsSVG(side: 1024, fill: "url(#g)"))</svg>

"""

// MARK: Write

func write(_ data: Data, _ name: String) {
    try! data.write(to: outDir.appendingPathComponent(name))
    print("wrote Brand/\(name)")
}

write(render(width: 1408, height: 704) { drawLockup(in: $0, scale: 1.0, features: nil) }, "banner.png")
write(render(width: 1280, height: 640) {
    drawLockup(in: $0, scale: 0.86, features: "On-device transcription  ·  Speaker labels  ·  AI notes  ·  Dictation")
}, "social-preview.png")
write(render(width: 1024, height: 1024) { drawIcon(in: $0.insetBy(dx: 102, dy: 102), shadow: false) }, "app-icon.png")
write(render(width: 512, height: 512) { rect in
    let inset = rect.insetBy(dx: 0, dy: 0)
    let gradientImage = NSImage(size: inset.size, flipped: false) { r in
        NSGradient(colors: [coral, raspberry])!.draw(in: r, angle: -60)
        return true
    }
    // Bars cut from the gradient.
    NSGraphicsContext.saveGraphicsState()
    let clip = NSBezierPath()
    let barW = inset.width * 0.065, gap = inset.width * 0.045
    let total = CGFloat(barHeights.count) * barW + CGFloat(barHeights.count - 1) * gap
    var x = inset.midX - total / 2
    for h in barHeights {
        let bh = inset.height * h
        clip.append(NSBezierPath(roundedRect: NSRect(x: x, y: inset.midY - bh / 2, width: barW, height: bh), xRadius: barW / 2, yRadius: barW / 2))
        x += barW + gap
    }
    clip.addClip()
    gradientImage.draw(in: inset)
    NSGraphicsContext.restoreGraphicsState()
}, "mark.png")

try! iconSVG.write(to: outDir.appendingPathComponent("app-icon.svg"), atomically: true, encoding: .utf8)
try! markSVG.write(to: outDir.appendingPathComponent("mark.svg"), atomically: true, encoding: .utf8)
try! wordmarkSVG(color: "#221A22").write(to: outDir.appendingPathComponent("wordmark.svg"), atomically: true, encoding: .utf8)
print("wrote Brand/app-icon.svg, Brand/mark.svg, Brand/wordmark.svg")
