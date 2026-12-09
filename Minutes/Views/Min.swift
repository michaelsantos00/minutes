import SwiftUI

/// Minutes' colors, from docs/brand.md. The app's controls follow the system
/// accent; these are for the welcome guide and Min.
enum Brand {
    static let coral = Color(red: 0.980, green: 0.451, blue: 0.271)
    static let raspberry = Color(red: 0.859, green: 0.180, blue: 0.361)
    static let ink = Color(red: 0.133, green: 0.102, blue: 0.133)
    static let softInk = Color(red: 0.420, green: 0.361, blue: 0.388)
    static let paper = Color(red: 0.984, green: 0.965, blue: 0.945)
    /// The mark's seven bars, tallest just left of center.
    static let bars: [CGFloat] = [0.22, 0.42, 0.62, 0.38, 0.54, 0.30, 0.18]

    static var gradient: LinearGradient {
        LinearGradient(colors: [coral, raspberry], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Between coral (0) and raspberry (1).
    static func blend(_ f: Double) -> Color {
        let f = min(max(f, 0), 1)
        return Color(red: 0.980 + (0.859 - 0.980) * f,
                     green: 0.451 + (0.180 - 0.451) * f,
                     blue: 0.271 + (0.361 - 0.271) * f)
    }
}

extension Font {
    /// Titles are set in New York, the system's serif; everything else is in
    /// the system font.
    static func display(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}

/// The measure and spacing of the main window's reading columns (notes,
/// transcript, answers).
enum Reading {
    /// The widest a column of text gets: about 75 characters at 15 pt.
    static let column: CGFloat = 700
    /// Space between a column and the window's edge.
    static let margin: CGFloat = 48
    /// A column with its margins.
    static let width = column + 2 * margin
    static let bodySize: CGFloat = 15
    /// Extra space between lines of body text (about 1.45× line height).
    static let lineSpacing: CGFloat = 5
}

/// Min, who shows people around in the welcome guide: the tallest bar of the
/// Minutes mark, come to life, with a pencil tucked behind its ear. A soft,
/// bendy bar with a small face. It stretches with your voice like a level
/// meter, leans toward what it's talking about and bounces when it's happy.
struct Min: View {
    enum Pose: CaseIterable, Equatable {
        /// Hello: bounces and sways.
        case wave
        /// Headphones on; stretches with `level`.
        case listen
        /// Leans back and looks up, with `thought` in a bubble.
        case think
        /// Watches its pencil write a page.
        case write
        /// Leans toward the page and talks.
        case point
        /// Jumps, eyes closed with joy.
        case celebrate
    }

    var pose: Pose
    /// 0…1: how loud the microphone is while Min listens.
    var level: Double = 0
    /// An SF Symbol shown in a thought bubble (with `.think`).
    var thought: String?
    /// When the pose last changed: Min hops.
    var since: Date = .distantPast
    var size: CGFloat = 180
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        // With Reduce Motion, Min holds still (but still stretches with the
        // level). So it does while its window is in the background, unless
        // it's listening to a recording.
        let still = reduceMotion || (!appearsActive && pose != .listen)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still)) { context in
            MinFigure(pose: pose, level: level, thought: thought,
                      t: reduceMotion ? 1.3 : context.date.timeIntervalSinceReferenceDate,
                      hop: reduceMotion ? 10 : context.date.timeIntervalSince(since), size: size)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Min with a few words, for the main window's empty and waiting moments.
struct MinCallout<Actions: View>: View {
    var pose: Min.Pose
    var level: Double = 0
    var thought: String?
    var size: CGFloat = 130
    var title: String?
    var message: String?
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 8) {
            Min(pose: pose, level: level, thought: thought, size: size)
                // The floor is a little above the bottom of Min's frame.
                .padding(.bottom, -size * 0.05 + 6)
            if let title {
                Text(title)
                    .font(.display(21, weight: .semibold))
                    .multilineTextAlignment(.center)
            }
            if let message {
                Text(message)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            actions()
                .padding(.top, 10)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
    }
}

extension MinCallout where Actions == EmptyView {
    init(pose: Min.Pose, level: Double = 0, thought: String? = nil, size: CGFloat = 130,
         title: String? = nil, message: String? = nil) {
        self.init(pose: pose, level: level, thought: thought, size: size, title: title, message: message) { EmptyView() }
    }
}

/// Min at one moment. Everything moves as a function of the time `t`, so a
/// still can be drawn for any moment.
///
/// The body is one thick, round-capped stroke along a curve from the floor
/// to the head, so leaning bends it like a stem, and stretching makes it
/// taller and thinner (squashing, shorter and wider).
struct MinFigure: View {
    let pose: Min.Pose
    var level: Double = 0
    var thought: String?
    /// Seconds, from any origin.
    let t: Double
    /// Seconds since the pose changed.
    var hop: Double = 10
    let size: CGFloat

    @Environment(\.colorScheme) private var scheme

    private var s: CGFloat { size }
    /// Headphones: ink on light backgrounds, light on dark ones.
    private var gear: Color { scheme == .dark ? Color(red: 0.95, green: 0.92, blue: 0.9) : Brand.ink }
    /// Where the floor is, down from the middle, as a share of the size.
    private static let floor: CGFloat = 0.42
    private static let restHeight = 0.30
    private static let restWidth = 0.38
    private static let blush = Color(red: 1, green: 0.70, blue: 0.72)

    /// Min's shape at this moment, in points from the middle of the frame.
    private struct Stance {
        var base: CGPoint
        var control: CGPoint
        var top: CGPoint
        var width: CGFloat
        /// The head's tilt, in degrees (clockwise).
        var angle: Double
        var lift: CGFloat
    }

    var body: some View {
        let stance = self.stance
        ZStack {
            Ellipse()
                .fill(scheme == .dark ? Color.black.opacity(0.35) : Brand.ink.opacity(0.13))
                .frame(width: stance.width * 1.25 * max(0.5, 1 - stance.lift / s * 3),
                       height: s * 0.045)
                .offset(x: stance.base.x, y: s * Self.floor)

            if pose == .write { page } else if pose != .listen { tuckedPencil(stance) }

            stem(stance)
                .stroke(LinearGradient(colors: [Brand.coral, Brand.blend(0.75)],
                                       startPoint: UnitPoint(x: 0.5, y: 0.2), endPoint: UnitPoint(x: 0.5, y: 0.92)),
                        style: StrokeStyle(lineWidth: stance.width, lineCap: .round))

            head(stance)

            if pose == .think, let thought {
                thoughtBubble(thought)
            }
        }
        .frame(width: s, height: s)
    }

    // MARK: Motion

    private var stance: Stance {
        // As shares of the size: from the bottom end of the stem to the top
        // end, how far the top leans right, where Min stands, how high it hops.
        var height = Self.restHeight
        var lean = 0.0
        var x = 0.0
        var lift = 0.0
        switch pose {
        case .wave:
            let bounce = abs(sin(t * 3.4))
            lift = bounce * 0.045
            height += bounce * 0.025 - (bounce < 0.2 ? (0.2 - bounce) * 0.3 : 0)
            lean = sin(t * 1.7) * 0.04
        case .listen:
            let loud = min(max(level, 0), 1)
            height += loud * 0.17 + sin(t * 13) * loud * 0.012 + sin(t * 2) * 0.006
            lean = sin(t * 1.3) * 0.03
        case .think:
            lean = -0.03 + sin(t * 1.1) * 0.01
            height += sin(t * 2.1) * 0.008
        case .write:
            x = -0.1
            lean = 0.05 + sin(t * 5) * 0.008
            height -= 0.015
        case .point:
            lean = 0.05 + sin(t * 1.5) * 0.008
            height += sin(t * 2.1) * 0.008
        case .celebrate:
            let jump = abs(sin(t * 4.6))
            lift = jump * 0.12
            height += jump * 0.05 - (jump < 0.25 ? (0.25 - jump) * 0.45 : 0)
            lean = sin(t * 4.6) * 0.035
        }
        if hop >= 0, hop < 0.45 { lift += sin(.pi * hop / 0.45) * 0.08 }

        // Stretched thinner, squashed wider.
        let width = Self.restWidth * (Self.restHeight / height).squareRoot()
        let bottom = Double(Self.floor) - width / 2 - lift
        let base = CGPoint(x: x * s, y: bottom * s)
        // The stem rises straight from the floor and bends toward the head.
        let control = CGPoint(x: x * s, y: (bottom - height * 0.5) * s)
        let top = CGPoint(x: (x + lean) * s, y: (bottom - height) * s)
        let angle = atan2(Double(top.x - control.x), Double(control.y - top.y)) * 180 / .pi * 0.6
        return Stance(base: base, control: control, top: top, width: width * s, angle: angle, lift: lift * s)
    }

    private var look: CGPoint {
        switch pose {
        case .point: return CGPoint(x: 1, y: 0.1)
        case .think: return CGPoint(x: 0.7, y: -1)
        case .write: return CGPoint(x: 0.8, y: 0.8)
        default: return CGPoint(x: sin(t * 0.7) * 0.5, y: cos(t * 0.5) * 0.25)
        }
    }

    /// The mouth's width (of the size) and how open it is, 0…1.
    private var mouthShape: (width: CGFloat, open: CGFloat) {
        switch pose {
        case .wave, .point:
            let talking = 0.5 + 0.5 * sin(t * 2.3)
            return (0.08, CGFloat(0.08 + 0.42 * talking * abs(sin(t * 9))))
        case .listen:
            return (0.075, CGFloat(min(max(level, 0), 1) * (0.35 + 0.15 * sin(t * 11))))
        case .think: return (0.045, 0)
        case .write: return (0.055, 0)
        case .celebrate: return (0.09, CGFloat(0.65 + 0.15 * abs(sin(t * 7))))
        }
    }

    // MARK: Parts

    private func stem(_ stance: Stance) -> Path {
        let middle = CGPoint(x: s / 2, y: s / 2)
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + middle.x, y: p.y + middle.y) }
        var path = Path()
        path.move(to: at(stance.base))
        path.addQuadCurve(to: at(stance.top), control: at(stance.control))
        return path
    }

    /// The face (and headphones), turned with the top of the stem.
    private func head(_ stance: Stance) -> some View {
        let w = stance.width
        let mouth = mouthShape
        return ZStack {
            if pose == .listen { headphones(w) }
            ForEach([true, false], id: \.self) { left in
                eye(left: left)
                Ellipse()
                    .fill(Self.blush.opacity(0.75))
                    .frame(width: s * 0.06, height: s * 0.032)
                    .offset(x: (left ? -1 : 1) * min(s * 0.115, w * 0.33), y: s * 0.06)
            }
            Mouth(open: mouth.open, width: mouth.width * s, line: s * 0.019)
                .offset(y: s * 0.055 + mouth.width * s / 2)
        }
        .frame(width: s * 0.6, height: s * 0.6)
        .rotationEffect(.degrees(stance.angle))
        .offset(x: stance.top.x, y: stance.top.y)
    }

    @ViewBuilder
    private func eye(left: Bool) -> some View {
        let x = (left ? -0.07 : 0.07) * s
        if pose == .celebrate {
            HappyEye()
                .stroke(Brand.ink, style: StrokeStyle(lineWidth: s * 0.022, lineCap: .round))
                .frame(width: s * 0.065, height: s * 0.032)
                .offset(x: x, y: s * 0.01)
        } else {
            let phase = (t + (left ? 0 : 0.02)).truncatingRemainder(dividingBy: 3.7)
            let open: CGFloat = phase < 0.14 ? 0.1 : 1
            Ellipse()
                .fill(Brand.ink)
                .overlay {
                    Circle().fill(.white)
                        .frame(width: s * 0.021, height: s * 0.021)
                        .offset(x: -s * 0.008, y: -s * 0.015)
                }
                .frame(width: s * 0.056, height: s * 0.072)
                .scaleEffect(x: 1, y: open)
                .offset(x: x + look.x * s * 0.014, y: s * 0.01 + look.y * s * 0.012)
        }
    }

    private func headphones(_ w: CGFloat) -> some View {
        ZStack {
            Circle()
                .trim(from: 0.5, to: 1)
                .stroke(gear, style: StrokeStyle(lineWidth: s * 0.026, lineCap: .round))
                .frame(width: w + s * 0.06, height: w + s * 0.06)
                .offset(y: s * 0.02)
            ForEach([true, false], id: \.self) { left in
                Capsule()
                    .fill(gear)
                    .frame(width: s * 0.06, height: s * 0.11)
                    .offset(x: (left ? -1 : 1) * (w / 2 + s * 0.012), y: s * 0.03)
            }
        }
    }

    /// The pencil, tucked behind Min's ear: drawn behind the stem, so only
    /// the end with the eraser shows.
    private func tuckedPencil(_ stance: Stance) -> some View {
        pencil
            .rotationEffect(.degrees(-32))
            .offset(x: -stance.width / 2 + s * 0.005, y: -s * 0.09)
            .frame(width: s * 0.6, height: s * 0.6)
            .rotationEffect(.degrees(stance.angle))
            .offset(x: stance.top.x, y: stance.top.y)
    }

    private var pencil: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color(red: 0.98, green: 0.6, blue: 0.64)).frame(height: s * 0.026)
            Rectangle().fill(Color(white: 0.78)).frame(height: s * 0.012)
            Rectangle().fill(Color(red: 0.99, green: 0.79, blue: 0.27))
            PencilTip().fill(Color(red: 0.96, green: 0.86, blue: 0.68)).frame(height: s * 0.036)
                .overlay(alignment: .bottom) {
                    PencilTip().fill(Brand.ink).frame(width: s * 0.012, height: s * 0.012)
                }
        }
        .frame(width: s * 0.034, height: s * 0.17)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: s * 0.01, topTrailingRadius: s * 0.01))
    }

    /// A page beside Min, written by its pencil: a coral heading, then lines.
    private var page: some View {
        let progress = t.truncatingRemainder(dividingBy: 5) / 5
        let lines: [(width: CGFloat, y: CGFloat)] = [(0.1, -0.075), (0.14, -0.03), (0.12, 0.005), (0.14, 0.04), (0.08, 0.075)]
        let steps = progress * Double(lines.count + 1)
        let current = min(Int(steps), lines.count - 1)
        let written = CGFloat(min(max(steps - Double(current), 0), 1))
        let tip = CGPoint(x: -s * 0.07 + lines[current].width * s * written,
                          y: lines[current].y * s - s * 0.008 + CGFloat(sin(t * 34)) * s * 0.004)
        return RoundedRectangle(cornerRadius: s * 0.02, style: .continuous)
            .fill(.white)
            .shadow(color: Brand.ink.opacity(0.16), radius: s * 0.012, y: s * 0.006)
            .frame(width: s * 0.2, height: s * 0.24)
            .overlay {
                ForEach(0..<lines.count, id: \.self) { i in
                    let done = CGFloat(min(max(progress * Double(lines.count + 1) - Double(i), 0), 1))
                    let width = max(s * 0.012, lines[i].width * s * done)
                    Capsule()
                        .fill(i == 0 ? Brand.coral : Brand.softInk.opacity(0.4))
                        .frame(width: width, height: s * (i == 0 ? 0.018 : 0.012))
                        .offset(x: -s * 0.07 + width / 2, y: lines[i].y * s)
                        .opacity(done > 0 ? 1 : 0)
                }
                pencil
                    .rotationEffect(.degrees(28), anchor: .bottom)
                    .offset(x: tip.x, y: tip.y - s * 0.085)
            }
            .rotationEffect(.degrees(6))
            .offset(x: s * 0.25, y: s * 0.26)
    }

    private func thoughtBubble(_ symbol: String) -> some View {
        let bob = CGFloat(sin(t * 2.2)) * s * 0.012
        return ZStack {
            Circle().fill(.white).frame(width: s * 0.04, height: s * 0.04)
                .offset(x: s * 0.13, y: -s * 0.2 + bob * 0.5)
            Circle().fill(.white).frame(width: s * 0.065, height: s * 0.065)
                .offset(x: s * 0.19, y: -s * 0.26 + bob * 0.7)
            Circle().fill(.white).frame(width: s * 0.2, height: s * 0.2)
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: s * 0.085, weight: .semibold))
                        .foregroundStyle(Brand.gradient)
                }
                .offset(x: s * 0.31, y: -s * 0.35 + bob)
        }
        .shadow(color: Brand.ink.opacity(0.12), radius: s * 0.02, y: s * 0.01)
    }
}

/// A smile that opens into a "D" (with a tongue) as `open` goes from 0 to 1.
private struct Mouth: View {
    var open: CGFloat
    var width: CGFloat
    var line: CGFloat

    var body: some View {
        let shape = MouthShape(open: open)
        let depth = 0.5 * (0.3 + open * 1.3) * width
        ZStack {
            shape.fill(Color(red: 0.36, green: 0.05, blue: 0.14))
            if open > 0.2 {
                Ellipse()
                    .fill(Color(red: 1, green: 0.52, blue: 0.56))
                    .frame(width: width * 0.55, height: width * 0.32)
                    .offset(y: depth - width * 0.08 - width * 0.16)
                    .frame(width: width, height: width, alignment: .top)
                    .clipShape(shape)
            }
            shape.stroke(Color(red: 0.36, green: 0.05, blue: 0.14),
                         style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
        }
        .frame(width: width, height: width)
    }
}

private struct MouthShape: Shape {
    var open: CGFloat

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.midX, y: rect.minY + w * 0.3))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY), control: CGPoint(x: rect.midX, y: rect.minY + w * (0.3 + open * 1.3)))
        p.closeSubpath()
        return p
    }
}

/// "^": a closed, smiling eye.
private struct HappyEye: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY), control: CGPoint(x: rect.midX, y: rect.minY - rect.height * 0.6))
        return p
    }
}

private struct PencilTip: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Confetti

/// A burst of confetti from `origin` (a unit point), then a gentle rain.
struct Confetti: View {
    var since: Date
    var origin = UnitPoint(x: 0.18, y: 0.62)

    var body: some View {
        TimelineView(.animation) { context in
            Canvas { ctx, size in
                Self.draw(in: ctx, size: size, origin: origin, elapsed: context.date.timeIntervalSince(since))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static let colors: [Color] = [Brand.coral, Brand.raspberry, .teal, .orange, .purple, .yellow, .mint, .pink]

    static func draw(in ctx: GraphicsContext, size: CGSize, origin: UnitPoint, elapsed: Double) {
        guard elapsed >= 0 else { return }
        let start = CGPoint(x: size.width * origin.x, y: size.height * origin.y)
        for i in 0..<150 {
            var rng = SplitMix(seed: UInt64(i + 1))
            let color = colors[Int(rng.next() * Double(colors.count)) % colors.count]
            let spin = (rng.next() - 0.5) * 14
            let flip = 4 + rng.next() * 8
            let round = rng.next() < 0.25
            var point: CGPoint
            var age: Double
            var alpha = 1.0
            if i < 80 {
                // The burst: up and out, then falling.
                age = elapsed - rng.next() * 0.15
                guard age > 0, age < 3.2 else { continue }
                let angle = (-90 + (rng.next() - 0.5) * 110) * .pi / 180
                let speed = 420 + rng.next() * 520
                let drag = exp(-age * 1.1)
                let travel = (1 - drag) / 1.1
                point = CGPoint(x: start.x + CGFloat(cos(angle) * speed * travel),
                                y: start.y + CGFloat(sin(angle) * speed * travel + 0.5 * 520 * age * age))
                alpha = min(1, (3.2 - age) / 0.6)
            } else {
                // The rain, from the top, looping.
                let life = 3.4 + rng.next() * 2.2
                let wait = 0.7 + rng.next() * life
                guard elapsed > wait else { continue }
                age = (elapsed - wait).truncatingRemainder(dividingBy: life)
                let x = rng.next() * size.width
                let sway = sin(age * (1.5 + rng.next() * 2) + rng.next() * 6) * 18
                point = CGPoint(x: x + sway, y: -16 + age / life * (size.height + 32))
            }
            var piece = ctx
            piece.translateBy(x: point.x, y: point.y)
            piece.rotate(by: .radians(spin * age))
            piece.scaleBy(x: 1, y: max(0.15, abs(cos(age * flip))))
            let rect = CGRect(x: -3.5, y: -5.5, width: 7, height: round ? 7 : 11)
            let path = round ? Path(ellipseIn: rect) : Path(roundedRect: rect, cornerRadius: 1.5)
            piece.fill(path, with: .color(color.opacity(alpha)))
        }
    }
}

/// A small, repeatable random number generator, so each piece of confetti
/// keeps its own path from frame to frame.
private struct SplitMix {
    var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(UInt64(1) << 53)
    }
}
