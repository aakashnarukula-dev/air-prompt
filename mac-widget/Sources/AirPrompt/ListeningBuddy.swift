import SwiftUI

/// A tiny listener drawn in a 64 by 56 coordinate system. All moving parts
/// share the same pose so the glove stays cupped against the ear as it tilts.
struct ListeningBuddy: View {
    @ObservedObject var meter: WaveformMeter
    enum Phase { case sleeping, listening, thinking, celebrating }
    let phase: Phase
    let tap: BuddyTap?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let listening = phase == .listening
        let celebrating = phase == .celebrating && tap == nil
        let sleeping = phase == .sleeping && tap == nil
        let frameInterval = sleeping ? 1.0 / 8 : (tap == nil && !celebrating ? 1.0 / 15 : 1.0 / 30)
        let level = listening && !reduceMotion ? CGFloat(meter.levels.bars.max()) : 0
        TimelineView(.animation(minimumInterval: frameInterval, paused: reduceMotion)) { tick in
            let time = tick.date.timeIntervalSinceReferenceDate
            let breathing = listening && !reduceMotion ? sin(time * 3.3) : 0
            let blink = !sleeping && !reduceMotion && time.truncatingRemainder(dividingBy: 3.7) < 0.13
            let age = tap.map { max(0, ProcessInfo.processInfo.systemUptime - $0.time) } ?? 0
            BuddyPose(lift: listening ? 1 : 0, thought: phase == .thinking ? 1 : 0,
                      cycle: reduceMotion ? 0 : time * 2 * .pi, energy: level, bob: breathing,
                      blink: blink, sleeping: sleeping, still: reduceMotion, cheer: celebrating ? 1 : 0,
                      mood: tap?.mood, age: reduceMotion ? 0 : age)
                .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.71), value: phase)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: level)
        }
        .aspectRatio(64.0 / 56, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

private struct BuddyPose: View, Animatable {
    var lift: CGFloat
    var thought: CGFloat
    let cycle: Double
    var energy: CGFloat
    let bob: CGFloat
    let blink: Bool
    let sleeping: Bool
    let still: Bool
    var cheer: CGFloat
    let mood: BuddyTap.Mood?
    let age: TimeInterval
    typealias Pair = AnimatablePair<CGFloat, CGFloat>
    var animatableData: AnimatablePair<Pair, Pair> {
        get { .init(.init(lift, thought), .init(energy, cheer)) }
        set {
            lift = newValue.first.first
            thought = newValue.first.second
            energy = newValue.second.first
            cheer = newValue.second.second
        }
    }

    // The character is 24 pt tall. Allow the sprout and reaction marks to
    // bounce past the drawing bounds without changing the button layout.
    private let margin: CGFloat = 3
    private let ink = Color(red: 0.18, green: 0.08, blue: 0.08)
    private let peach = Color(red: 1, green: 0.47, blue: 0.31)
    private let gold = Color(red: 1, green: 0.70, blue: 0.15)
    private let lemon = Color(red: 1, green: 0.91, blue: 0.38)

    var body: some View {
        Canvas { ctx, size in
            ctx.translateBy(x: margin, y: margin)
            ctx.scaleBy(x: (size.width - 2 * margin) / 64, y: (size.height - 2 * margin) / 56)
            let pose = min(1, max(0, lift))
            let thinking = min(1, max(0, thought))
            let nod = thinking * sin(cycle)
            let mint = Color(red: 0.33, green: 0.96, blue: 0.75)
            let jade = Color(red: 0.06, green: 0.67, blue: 0.58)
            let teal = Color(red: 0.03, green: 0.37, blue: 0.39)
            func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: x-rx, y: y-ry, width: 2*rx, height: 2*ry))
            }
            func curve(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Path {
                var path = Path()
                path.move(to: a)
                path.addQuadCurve(to: c, control: b)
                return path
            }
            let pen = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            // Bounce on a friendly tap, recoil on a double tap, then shake.
            if let mood {
                let wave = sin(age * 2 * .pi * 3) * exp(-age * 4)
                let shake = sin(age * 2 * .pi * 8) * exp(-age * 2.5)
                let irritated = mood == .irritated
                let jump = mood == .surprised ? 5.0 : 3.5
                ctx.translateBy(x: 32 + (irritated ? 4 * shake : 0), y: 28 - (irritated ? 0 : jump * wave))
                ctx.rotate(by: .degrees(irritated ? shake * 9 : wave * 9))
                ctx.translateBy(x: -32, y: -28)
            }
            // Two little hops during the success glow. With Reduce Motion
            // the cycle stays at zero, leaving a still hands-up pose.
            let joy = mood == nil ? min(1, max(0, cheer)) : 0
            let hop = joy * (1 - cos(cycle * 1.5)) / 2
            ctx.translateBy(x: 0, y: 3 * joy - 5 * hop)
            // Keep the crossed legs planted as the upper body leans in.
            ctx.fill(oval(32, 40, 11, 11), with: .color(mint))
            ctx.fill(oval(32, 47, 12, 3), with: .color(teal))
            for side: CGFloat in [-1, 1] {
                let leg = curve(.init(x: 32+side*15, y: 46.5), .init(x: 32+side*21, y: 53.5),
                                .init(x: 32-side*7, y: 48))
                ctx.stroke(leg, with: .color(teal), style: .init(lineWidth: 9, lineCap: .round))
                ctx.stroke(leg, with: .color(side > 0 ? jade : teal), style: .init(lineWidth: 6, lineCap: .round))
            }
            for side: CGFloat in [-1, 1] {
                ctx.fill(oval(32+side*7.5, 47.6, 4.1, 2.9), with: .color(gold))
            }
            // The palms rest on the knees. Swing the elbow out to cup the ear.
            let handX = 49 + 6 * pose + 5 * sin(.pi * pose) - 11 * thinking
            let handY = 42 - 21 * pose - energy - 7 * thinking - nod
            for side: CGFloat in [-1, 1] {
                let raised = side > 0 ? pose : 0
                var palm = side > 0 ? CGPoint(x: handX, y: handY+5*pose) : CGPoint(x: 15, y: 42)
                palm.x += side * 11 * joy
                palm.y -= 23 * joy + 5 * hop
                if sleeping {
                    // Let the head rest on the gloves beside the knee.
                    palm = CGPoint(x: side < 0 ? 17 : 27, y: 41)
                }
                let elbow = CGPoint(x: 32+side*(12+10*raised+12*joy), y: 46-9*joy)
                let arm = curve(.init(x: 32+side*7, y: 37), elbow, palm)
                ctx.stroke(arm, with: .color(mint), style: .init(lineWidth: 6.5, lineCap: .round))
                if side < 0 || raised + thinking < 0.45 {
                    ctx.fill(oval(palm.x, palm.y, 5, 3+2*joy), with: .color(.white))
                    ctx.stroke(oval(palm.x+side*2.6, palm.y-2.3, 2.2, 2.1),
                               with: .color(.white), style: pen)
                }
            }

            var head = ctx
            let headX = sleeping ? 25 : 32 - 3 * lift - 3 * thinking
            let headY = sleeping ? 39 : 31 - energy - bob * 0.45 - nod
            let tilt = sleeping ? -22 : -10 * lift + 4 * energy + 1.8 * bob + 7 * thinking + 3 * nod
            head.translateBy(x: headX, y: headY)
            head.rotate(by: .degrees(tilt))
            head.translateBy(x: -32, y: -31)
            // Two leaflets and a big, soft-cheeked face.
            for side: CGFloat in [-1, 1] {
                var leaf = head
                leaf.translateBy(x: 32, y: 8)
                leaf.rotate(by: .degrees(side * 57))
                leaf.fill(oval(0, -5, 3.2, 6), with: .color(side > 0 ? mint : jade))
                let ear = side > 0 ? 1 + 0.48 * pose + 0.08 * energy : 1
                let x = 32 + side * 18
                head.fill(oval(x, 22, 5.6*ear, 6.2*ear), with: .color(gold))
                head.fill(oval(x, 22, 3.8*ear, 4.4*ear), with: .color(peach))
            }
            head.fill(oval(32, 21.5, 18, 15.6), with: .linearGradient(
                Gradient(colors: mood == .irritated ? [.red, peach, gold] : [lemon, gold]), startPoint: CGPoint(x: 32, y: 10), endPoint: CGPoint(x: 32, y: 37)))
            if let mood {
                drawReaction(mood, in: &head)
            } else if sleeping {
                for x: CGFloat in [25, 39] {
                    let eyelid = curve(.init(x: x-3.8, y: 21), .init(x: x, y: 26), .init(x: x+3.8, y: 21))
                    head.stroke(eyelid, with: .color(ink), style: pen)
                }
                head.fill(oval(31, 29, 2.7, 2.9), with: .color(ink))
                // The puffs start at the mouth and drift past the cheek.
                let breath = cycle / (2 * .pi * 2.8)
                for offset: Double in still ? [0.52] : [0, 0.5] {
                    let progress = still ? offset : (breath + offset).truncatingRemainder(dividingBy: 1)
                    let radius = 2.4 + 3.2 * progress
                    let puff = oval(34 + 33 * progress, 29 - 7 * progress * progress, radius, radius * 0.82)
                    var air = head
                    air.opacity = min(1, progress * 8) * (1 - progress * progress)
                    air.fill(puff, with: .color(.mint.opacity(0.22)))
                    air.stroke(puff, with: .color(.mint), style: .init(lineWidth: 2.3))
                }
                // Use drawn marks for a legible silhouette at 24 pt.
                let sleepMarks: [(CGFloat, CGFloat, CGFloat)] = [(45, 16, 7), (54, 4, 11)]
                for (x, y, width) in sleepMarks {
                    var z = Path()
                    z.move(to: CGPoint(x: x, y: y))
                    z.addLine(to: CGPoint(x: x+width, y: y))
                    z.addLine(to: CGPoint(x: x, y: y+width))
                    z.addLine(to: CGPoint(x: x+width, y: y+width))
                    ctx.stroke(z, with: .color(.mint), style: .init(lineWidth: 2.8, lineCap: .round, lineJoin: .round))
                }
            } else if joy > 0.5 {
                // A broad grin and two mint twinkles read even at 24 points.
                for side: CGFloat in [-1, 1] {
                    let x = 32 + 7 * side
                    head.stroke(curve(.init(x: x-4, y: 21), .init(x: x, y: 13), .init(x: x+4, y: 21)),
                                with: .color(ink), style: .init(lineWidth: 3, lineCap: .round))
                    head.fill(oval(32+12*side, 26, 3.8, 2.6), with: .color(peach))
                    var star = ctx
                    star.translateBy(x: 32+side*20, y: 7)
                    let radius = 4.5 + side * (hop - 0.5) * 3
                    star.scaleBy(x: radius, y: radius)
                    var sparkle = Path()
                    sparkle.move(to: .init(x: 0, y: -1))
                    for point in [CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: -1, y: 0), CGPoint(x: 0, y: -1)] {
                        sparkle.addQuadCurve(to: point, control: .zero)
                    }
                    star.fill(sparkle, with: .color(.mint))
                }
                head.fill(curve(.init(x: 25, y: 25), .init(x: 32, y: 42), .init(x: 39, y: 25)), with: .color(ink))
                head.fill(oval(32, 31, 3.4, 1.8), with: .color(.pink))
            } else {
                for side: CGFloat in [-1, 1] {
                    let x = 32 + side * 7 - pose * 1.6
                    head.fill(oval(32+side*12, 26.5, 3.6, 2.2), with: .color(peach))
                    if max(pose, thinking) < 0.15 || blink {
                        head.stroke(curve(.init(x: x-3.4, y: 20.5), .init(x: x, y: 25),
                                          .init(x: x+3.4, y: 20.5)), with: .color(ink), style: pen)
                    } else {
                        let r = (5.7 + side * 0.45) * min(1, max(pose, thinking) * 1.8)
                        head.fill(oval(x, 20.7, r, r+0.65), with: .color(.white))
                        let gazeX = x + 1 + thinking * (1 + sin(cycle) * 0.8)
                        let gazeY = 20.7 - 2 * thinking
                        head.fill(oval(gazeX, gazeY, r*0.69, r*0.83), with: .color(ink))
                        head.fill(oval(gazeX-0.8, gazeY-1.9, 1.4, 1.4), with: .color(.white))
                        let y = 12.7 - energy * 1.7 - side
                        head.stroke(curve(.init(x: x-2.4, y: y), .init(x: x, y: y-1.7),
                                          .init(x: x+2.3, y: y+0.2)), with: .color(ink), style: pen)
                    }
                }
                if pose > 0.5 {
                    head.fill(oval(30, 30, 2.3 + energy, 2.5 + 1.3*energy), with: .color(ink))
                } else {
                    head.stroke(curve(.init(x: 28, y: 27.5), .init(x: 32, y: 32),
                                      .init(x: 36, y: 27.5)), with: .color(ink), style: pen)
                }
            }
            // Tap the chin and follow three bouncing dots during cleanup.
            if thinking > 0 {
                var thoughtLayer = ctx
                thoughtLayer.opacity = thinking
                for index in 0..<3 {
                    let wave = max(0, sin(cycle - Double(index) * 0.95))
                    let x = 46 + CGFloat(index) * 7
                    let dot = oval(x, 8 - wave * 4, 2.6, 2.6)
                    thoughtLayer.fill(dot, with: .color(index == 1 ? .white : mint))
                }
                thoughtLayer.fill(oval(handX, handY, 5.5, 4.3), with: .color(.white))
                let finger = curve(.init(x: handX+2, y: handY), .init(x: handX, y: handY-4),
                                   .init(x: handX-4, y: handY-6))
                thoughtLayer.stroke(finger, with: .color(.white), style: .init(lineWidth: 4, lineCap: .round))
            }
            // A white glove makes the listening gesture visible at menu-bar size.
            ctx.translateBy(x: handX, y: handY)
            ctx.rotate(by: .degrees(55 * (1-lift)))
            ctx.opacity = pose
            var hand = Path()
            hand.move(to: .init(x: -4.6, y: 10))
            hand.addCurve(to: .init(x: -7, y: 5.8), control1: .init(x: -5, y: 8), control2: .init(x: -9, y: 7.4))
            hand.addQuadCurve(to: .init(x: -2.8, y: 6), control: .init(x: -5.8, y: 4.3))
            hand.addCurve(to: .init(x: -3, y: -7), control1: .init(x: 0, y: 1), control2: .init(x: -1, y: -3))
            hand.addQuadCurve(to: .init(x: -0.4, y: -8.6), control: .init(x: -3.6, y: -10.5))
            hand.addLine(to: .init(x: 1.7, y: -4))
            hand.addQuadCurve(to: .init(x: 3.9, y: -6), control: .init(x: 1.5, y: -9))
            hand.addLine(to: .init(x: 4.6, y: -1.6))
            hand.addQuadCurve(to: .init(x: 6.7, y: -2), control: .init(x: 6.8, y: -5.7))
            hand.addQuadCurve(to: .init(x: 1.4, y: 10.7), control: .init(x: 7.2, y: 6.8))
            hand.closeSubpath()
            ctx.stroke(hand, with: .color(ink), style: pen)
            ctx.fill(hand, with: .color(.white))
        }
        .padding(-margin)
    }
}

private extension BuddyPose {
    func drawReaction(_ mood: BuddyTap.Mood, in face: inout GraphicsContext) {
        func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Color) {
            let rect = CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r)
            face.fill(Path(ellipseIn: rect), with: .color(color))
        }
        func stroke(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ color: Color = .black, width: CGFloat = 3) {
            var path = Path()
            path.move(to: a)
            path.addQuadCurve(to: c, control: b)
            face.stroke(path, with: .color(color), style: .init(lineWidth: width, lineCap: .round))
        }
        func eye(_ x: CGFloat, radius: CGFloat) {
            dot(x, 20, radius, .white)
            dot(x, 20, radius * 0.65, ink)
            dot(x-1, 18, 1.5, .white)
        }

        switch mood {
        case .delighted:
            for x: CGFloat in [20, 44] { dot(x, 26, 3.4, peach) }
            eye(24.5, radius: 5.7)
            stroke(.init(x: 35, y: 21), .init(x: 39, y: 15), .init(x: 43, y: 21), ink)
            stroke(.init(x: 26, y: 27), .init(x: 32, y: 36), .init(x: 38, y: 27), ink, width: 4)
            var heart = Path()
            heart.move(to: .init(x: 11, y: 15))
            heart.addCurve(to: .init(x: 11, y: 5), control1: .init(x: -5, y: 5), control2: .init(x: 7, y: -2))
            heart.addCurve(to: .init(x: 11, y: 15), control1: .init(x: 16, y: -2), control2: .init(x: 26, y: 5))
            face.fill(heart, with: .color(.pink))
        case .surprised:
            eye(24, radius: 7)
            eye(40, radius: 7.8)
            dot(32, 31, 3.8, ink)
            stroke(.init(x: 7, y: 2), .init(x: 8, y: 5), .init(x: 9, y: 9), .white, width: 4)
            dot(10, 14, 2, .white)
        case .irritated:
            for side: CGFloat in [-1, 1] {
                let x = 32 + 7 * side
                dot(x, 22, 4.6, .white)
                dot(x - side, 22, 2.7, ink)
                stroke(.init(x: x+side*6, y: 14), .init(x: x, y: 18),
                       .init(x: x-side*4, y: 20), ink, width: 4)
            }
            stroke(.init(x: 26, y: 32), .init(x: 32, y: 26), .init(x: 38, y: 32), ink)
            // Four inward corners make a little comic anger symbol.
            for dx: CGFloat in [-1, 1] {
                for dy: CGFloat in [-1, 1] {
                    stroke(.init(x: 11+dx*7, y: 8+dy*2.4), .init(x: 11+dx*2, y: 8+dy*2),
                           .init(x: 11+dx*2.4, y: 8+dy*7), .red, width: 2.7)
                }
            }
        }
    }
}
