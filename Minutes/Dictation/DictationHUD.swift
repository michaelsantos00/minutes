import SwiftUI
import AppKit

/// The floating bar at the bottom of the screen while dictating. It never
/// takes focus, so the app you're typing in keeps it.
@MainActor
final class DictationHUD {
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    static let size = NSSize(width: 560, height: 72)

    func show(_ controller: DictationController) {
        hideTask?.cancel()
        let panel = self.panel ?? makePanel(controller)
        self.panel = panel
        place(panel)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    func hide(after delay: Double = 0, then done: @escaping () -> Void = {}) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            self?.panel?.orderOut(nil)
            done()
        }
    }

    private func makePanel(_ controller: DictationController) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                            styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: DictationHUDView(dictation: controller))
        host.frame = NSRect(origin: .zero, size: Self.size)
        panel.contentView = host
        return panel
    }

    /// Bottom centre of the screen the pointer is on.
    private func place(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        panel.setFrameOrigin(NSPoint(x: frame.midX - Self.size.width / 2, y: frame.minY + 64))
    }
}

struct DictationHUDView: View {
    let dictation: DictationController

    var body: some View {
        HStack(spacing: 12) {
            icon
                .frame(width: 26, height: 22)
            Text(dictation.message)
                .font(.system(size: 13.5))
                .lineLimit(1)
                .truncationMode(.head)
                .foregroundStyle(isQuiet ? .secondary : .primary)
            if dictation.phase == .listening || dictation.phase == .starting {
                Text("esc")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary.opacity(0.5)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: DictationHUD.size.width - 24)
        .fixedSize(horizontal: true, vertical: false)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.10)))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        .frame(width: DictationHUD.size.width, height: DictationHUD.size.height)
        .animation(.easeOut(duration: 0.15), value: dictation.message)
    }

    private var isQuiet: Bool {
        dictation.liveText.isEmpty && dictation.phase == .listening
    }

    @ViewBuilder private var icon: some View {
        switch dictation.phase {
        case .listening:
            LevelBars(level: dictation.level)
        case .starting, .finishing, .polishing:
            Spinner()
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.system(size: 17))
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 16))
        case .idle:
            Image(systemName: "mic.fill").foregroundStyle(.secondary)
        }
    }
}

/// A small turning arc (drawn in SwiftUI, so it looks the same everywhere).
struct Spinner: View {
    var body: some View {
        TimelineView(.animation) { context in
            let angle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
            Circle()
                .trim(from: 0.15, to: 0.85)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .frame(width: 15, height: 15)
                .rotationEffect(.degrees(angle))
        }
    }
}

/// Five bars that follow the microphone level.
struct LevelBars: View {
    let level: Float
    private let shape: [CGFloat] = [0.55, 0.85, 1.0, 0.8, 0.5]

    var body: some View {
        // Speech RMS is small; lift it into a visible range.
        let loudness = CGFloat(min(1, sqrt(max(0, level)) * 3.2))
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(shape.indices, id: \.self) { i in
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 3, height: 4 + 16 * loudness * shape[i])
            }
        }
        .animation(.easeOut(duration: 0.08), value: level)
    }
}
