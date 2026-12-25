import SwiftUI

/// How Scout feels, which picks the pose and the way it moves.
enum ScoutMood {
    case calm, alert, asleep, busy, pleased
}

/// The colours on Scout's character sheet.
enum ScoutColour: String, CaseIterable, Identifiable {
    case blue = "Blue", violet = "Violet", pink = "Pink", orange = "Orange", lime = "Lime", mint = "Mint"
    var id: Self { self }

    /// Red, green and blue in sRGB, as sampled from the sheet.
    var parts: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .blue: (83, 190, 253)
        case .violet: (167, 146, 250)
        case .pink: (253, 118, 149)
        case .orange: (254, 175, 58)
        case .lime: (195, 232, 84)
        case .mint: (35, 223, 174)
        }
    }
}

/// Scout, drawn from the poses on its character sheet and moved a little so it feels alive.
/// It holds still when Reduce Motion is on and while Stasis is in the background.
struct ScoutFigure: View {
    var mood = ScoutMood.calm
    let size: CGFloat
    /// Small copies stay still until the pointer is on them.
    var lively = true
    @AppStorage("scoutColour") private var colour = ScoutColour.blue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activity
    @State private var hovering = false

    /// One moment of Scout: the pose, and how far it is moved, stretched and tilted. Offsets are parts of its size.
    private struct Frame {
        var pose: String
        var x = 0.0, y = 0.0, wide = 1.0, tall = 1.0, tilt = 0.0
    }

    @MainActor private static var tinted = [String: NSImage]()

    /// The files hold a white body with dark eyes. Multiplying by a colour tints the body and leaves the eyes dark.
    @MainActor private static func image(_ pose: String, _ colour: ScoutColour) -> NSImage {
        if let made = tinted[pose + colour.rawValue] { return made }
        let url = Bundle.main.url(forResource: "Scout" + pose, withExtension: "png")
            ?? Bundle.module.url(forResource: "Scout" + pose, withExtension: "png")
        guard let source = url.flatMap({ NSImage(contentsOf: $0) })?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: source.width, height: source.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return NSImage() }
        let area = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        let (red, green, blue) = colour.parts
        context.draw(source, in: area)
        context.setBlendMode(.multiply)
        context.setFillColor(CGColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: 1))
        context.fill(area)
        // Filling covered the empty parts too, so the drawing's own outline is cut back out.
        context.setBlendMode(.destinationIn)
        context.draw(source, in: area)
        let made = context.makeImage().map { NSImage(cgImage: $0, size: area.size) } ?? NSImage()
        tinted[pose + colour.rawValue] = made
        return made
    }

    var body: some View {
        SwiftUI.Group {
            if reduceMotion || activity == .inactive || !(lively || hovering) {
                drawn(still)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { drawn(frame($0.date.timeIntervalSinceReferenceDate)) }
            }
        }
        .frame(width: size, height: size)
        .onHover { hovering = $0 }
    }

    private func drawn(_ frame: Frame) -> some View {
        Image(nsImage: Self.image(frame.pose, colour)).resizable().interpolation(.high).scaledToFit()
            .scaleEffect(x: frame.wide, y: frame.tall, anchor: .bottom)
            .rotationEffect(.degrees(frame.tilt), anchor: .bottom)
            .offset(x: frame.x * size, y: frame.y * size)
    }

    private var still: Frame {
        switch mood {
        case .calm: Frame(pose: "Smile")
        case .alert: Frame(pose: "Look")
        case .asleep: Frame(pose: "Asleep")
        case .busy: Frame(pose: "Run")
        case .pleased: Frame(pose: "Sparkle")
        }
    }

    private func frame(_ t: Double) -> Frame {
        if hovering && mood != .busy {
            // A sleeping Scout wakes and looks up. Otherwise it hops.
            if mood == .asleep { return Frame(pose: "Look", tall: 1 + 0.02 * sin(t * 3)) }
            return Frame(pose: "Happy", y: -abs(sin(t * 5.5)) * 0.07, tilt: sin(t * 5.5) * 3)
        }
        switch mood {
        case .calm:
            // Breathes, glances around now and then, and gives a small hop every other round.
            let round = t.truncatingRemainder(dividingBy: 9)
            if (5.0..<5.8).contains(round) { return Frame(pose: "Look", tall: 1 + 0.02 * sin(t * 1.9)) }
            if Int(t / 9) % 2 == 1, (1.5..<2.2).contains(round) {
                return Frame(pose: "Happy", y: -sin(.pi * (round - 1.5) / 0.7) * 0.09)
            }
            return Frame(pose: "Smile", tall: 1 + 0.02 * sin(t * 1.9))
        case .alert:
            let round = t.truncatingRemainder(dividingBy: 4)
            return Frame(pose: "Look", x: round < 0.45 ? sin(round * 42) * 0.018 : 0, tall: 1 + 0.025 * sin(t * 3.2))
        case .asleep:
            return Frame(pose: "Asleep", wide: 1 - 0.015 * sin(t * 1.3), tall: 1 + 0.04 * sin(t * 1.3))
        case .busy:
            return Frame(pose: "Run", x: sin(t * 4) * 0.02, y: -abs(sin(t * 8)) * 0.045, tilt: sin(t * 8) * 2)
        case .pleased:
            let pulse = 1 + 0.04 * sin(t * 6)
            return Frame(pose: "Sparkle", wide: pulse, tall: pulse, tilt: sin(t * 3) * 4)
        }
    }
}

/// Scout squashes a little when pressed.
struct ScoutPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(x: configuration.isPressed ? 1.08 : 1, y: configuration.isPressed ? 0.88 : 1, anchor: .bottom)
            .animation(.spring(duration: 0.25, bounce: 0.5), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}
