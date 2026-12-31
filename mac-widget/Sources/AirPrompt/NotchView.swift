import SwiftUI

struct NotchView: View {
    @ObservedObject var store: WidgetStore
    let layout: NotchLayout
    @StateObject private var reactions = BuddyReactions()
    private static let waveformScale: CGFloat = 0.74
    private var buddyHeight: CGFloat { min(24, layout.height - 2) }

    var phase: ListeningBuddy.Phase {
        switch store.waveformState {
        case .recording: return .listening
        case .processing: return .thinking
        case .success: return .celebrating
        case .idle, .warning: return .sleeping
        }
    }

    private var actionLabel: String {
        if store.isFinalizingSpeech { return "Finishing dictation" }
        if phase == .thinking { return "Cleaning transcript" }
        return store.isRecording ? "Stop recording" : "Start recording"
    }

    private var status: String {
        guard phase == .sleeping else { return actionLabel }
        return store.cleanupNotice ?? store.fallbackReason ?? actionLabel
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                reactions.tap(recording: store.isRecording)
            } label: {
                ListeningBuddy(meter: store.meter, phase: phase, tap: reactions.current)
                    .frame(width: buddyHeight * 64 / 56, height: buddyHeight)
                    .offset(x: layout.gap == 0 ? 0 : 3)
                    .frame(width: layout.wing, height: layout.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Tap character")
            .onChange(of: store.isRecording) { _, _ in reactions.reset() }
            .onChange(of: phase) { _, next in
                if next == .celebrating { reactions.reset() }
            }
            .onDisappear { reactions.reset() }

            // Keep the entire camera region free of controls.
            Color.clear.frame(width: layout.gap, height: layout.height)

            Button { store.toggleRecording() } label: {
                WaveformIcon(meter: store.meter, state: store.displayedWaveformState)
                    .scaleEffect(Self.waveformScale)
                    .offset(x: layout.gap == 0 ? 0 : -3)
                    .frame(width: layout.wing, height: layout.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(NotchWaveformStyle())
            .disabled(phase == .thinking)
            .accessibilityLabel(actionLabel)
            .help(status)
        }
        .background(NotchShape().fill(.black))
        .ignoresSafeArea()
    }
}

// Keep the processing indicator legible while the button is disabled.
private struct NotchWaveformStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct NotchShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let lip: CGFloat = 7
        let r = min(13, max(0, h - lip))
        var path = Path()
        path.move(to: .zero)
        path.addQuadCurve(to: CGPoint(x: lip, y: lip), control: CGPoint(x: lip, y: 0))
        path.addLine(to: CGPoint(x: lip, y: h - r))
        path.addQuadCurve(to: CGPoint(x: lip + r, y: h), control: CGPoint(x: lip, y: h))
        path.addLine(to: CGPoint(x: w - lip - r, y: h))
        path.addQuadCurve(to: CGPoint(x: w - lip, y: h - r), control: CGPoint(x: w - lip, y: h))
        path.addLine(to: CGPoint(x: w - lip, y: lip))
        path.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w - lip, y: 0))
        path.closeSubpath()
        return path
    }
}
