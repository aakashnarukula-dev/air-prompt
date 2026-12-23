import SwiftUI

/// A tiny listener drawn in a 64 by 56 coordinate system. All moving parts
/// share the same pose so the glove stays cupped against the ear as it tilts.
struct ListeningBuddy: View {
    @ObservedObject var meter: WaveformMeter
    let listening: Bool
    let happy: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = listening && !reduceMotion ? CGFloat(meter.levels.bars.max()) : 0
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !listening || reduceMotion)) { tick in
            let time = tick.date.timeIntervalSinceReferenceDate
            let breathing = listening && !reduceMotion ? sin(time * 3.3) : 0
            let blink = listening && !reduceMotion && time.truncatingRemainder(dividingBy: 3.7) < 0.13
            BuddyPose(lift: listening ? 1 : 0, energy: level, bob: breathing,
                      blink: blink, happy: happy)
                .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.71), value: listening)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: level)
        }
        .aspectRatio(64.0 / 56, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

private struct BuddyPose: View, Animatable {
    var lift: CGFloat
    var energy: CGFloat
    let bob: CGFloat
    let blink: Bool
    let happy: Bool
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(lift, energy) }
        set { lift = newValue.first; energy = newValue.second }
    }

    private let ink = Color(red: 0.18, green: 0.08, blue: 0.08)
    private let peach = Color(red: 1, green: 0.47, blue: 0.31)
    private let gold = Color(red: 1, green: 0.70, blue: 0.15)
    private let lemon = Color(red: 1, green: 0.91, blue: 0.38)

    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 64, y: size.height / 56)
            let pose = min(1, max(0, lift))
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
            let handX = 49 + 6 * pose + 5 * sin(.pi * pose)
            let handY = 42 - 21 * lift - energy
            for side: CGFloat in [-1, 1] {
                let raised = side > 0 ? pose : 0
                let palm = side > 0 ? CGPoint(x: handX, y: handY+5*pose) : CGPoint(x: 15, y: 42)
                let arm = curve(.init(x: 32+side*7, y: 37), .init(x: 32+side*(12+10*raised), y: 46), palm)
                ctx.stroke(arm, with: .color(mint), style: .init(lineWidth: 6.5, lineCap: .round))
                if raised < 0.45 {
                    ctx.fill(oval(palm.x, palm.y, 5, 3), with: .color(.white))
                    ctx.stroke(oval(palm.x+side*2.6, palm.y-2.3, 2.2, 2.1),
                               with: .color(.white), style: pen)
                }
            }

            var head = ctx
            head.translateBy(x: 32 - 3 * lift, y: 31 - energy - bob * 0.45)
            head.rotate(by: .degrees(-10 * lift + 4 * energy + 1.8 * bob))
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
                Gradient(colors: [lemon, gold]), startPoint: CGPoint(x: 32, y: 10), endPoint: CGPoint(x: 32, y: 37)))
            for side: CGFloat in [-1, 1] {
                let x = 32 + side * 7 - pose * 1.6
                head.fill(oval(32+side*12, 26.5, 3.6, 2.2), with: .color(peach))
                if pose < 0.15 || blink {
                    head.stroke(curve(.init(x: x-3.4, y: 20.5), .init(x: x, y: happy ? 15 : 25),
                                      .init(x: x+3.4, y: 20.5)), with: .color(ink), style: pen)
                } else {
                    let r = (5.7 + side * 0.45) * min(1, pose * 1.8)
                    head.fill(oval(x, 20.7, r, r+0.65), with: .color(.white))
                    head.fill(oval(x+1, 20.7, r*0.69, r*0.83), with: .color(ink))
                    head.fill(oval(x+0.2, 18.8, 1.4, 1.4), with: .color(.white))
                    let y = 12.7 - energy * 1.7 - side
                    head.stroke(curve(.init(x: x-2.4, y: y), .init(x: x, y: y-1.7),
                                      .init(x: x+2.3, y: y+0.2)), with: .color(ink), style: pen)
                }
            }
            if pose > 0.5 {
                head.fill(oval(30, 30, 2.3 + energy, 2.5 + 1.3*energy), with: .color(ink))
            } else {
                head.stroke(curve(.init(x: 28, y: 27.5), .init(x: 32, y: happy ? 34 : 32),
                                  .init(x: 36, y: 27.5)), with: .color(ink), style: pen)
            }
            // A white glove makes the listening gesture visible at menu-bar size.
            ctx.translateBy(x: handX, y: handY)
            ctx.rotate(by: .degrees(55 * (1-lift)))
            ctx.opacity = min(1, pose * 2)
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
    }
}
