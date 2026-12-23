import SwiftUI
import ProcessKit

enum ScoutTheme: String, CaseIterable {
    case system = "System", cloud = "Cloud", dusk = "Dusk", midnight = "Midnight"

    func resolved(_ scheme: ColorScheme) -> Self {
        self == .system ? (scheme == .dark ? .dusk : .cloud) : self
    }

    var background: Int { self == .cloud ? 0xFBF9F5 : self == .midnight ? 0x0C111B : 0x252432 }
    var foreground: Int { self == .cloud ? 0x302C42 : 0xF3F0FB }
    var accent: Int { self == .cloud ? 0x6742C0 : self == .midnight ? 0x87CBFF : 0xC5AEFF }
    var mint: Int { self == .cloud ? 0x0E745F : 0x80E0C1 }
    var scheme: ColorScheme { self == .cloud ? .light : .dark }

    var ansi: [Int] {
        if self == .cloud {
            return [0x292539, 0xB53450, 0x14745A, 0x895411, 0x2956B4, 0x8745A6, 0x006F84, 0x675F74,
                    0x71697A, 0xAA244D, 0x166E48, 0x985918, 0x3E4DBC, 0x7339AF, 0x036B81, 0xFBF9F5]
        }
        return [0x242231, 0xFF93A5, mint, 0xFFCE82, 0x95BFFF, accent, 0x7BDAEF, 0xDED9ED,
                0xA09AB2, 0xFFABAD, 0x9AF2CB, 0xFFE0A3, 0xB5CEFF, 0xEDBCFF, 0xA7F1FA, 0xFFFFFF]
    }
}

extension NSColor {
    convenience init(scout code: Int) {
        self.init(srgbRed: CGFloat(code >> 16) / 255, green: CGFloat((code >> 8) & 255) / 255,
                  blue: CGFloat(code & 255) / 255, alpha: 1)
    }
}

extension Color {
    init(scout code: Int) { self.init(nsColor: NSColor(scout: code)) }
}

struct ScoutGhost: View {
    enum Mood { case idle, curious, concerned, finished }
    let mood: Mood
    var size: CGFloat = 72
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var blinking = false

    private static let sprite = [
        "     ######     ",
        "   ##wwwwww##   ",
        "  #wwwwwwwwwv#  ",
        " #wwwwwwwwwwvv# ",
        " #wwwwwwwwwwvv# ",
        "#wwwwwwwwwwwwvv#",
        "#wwwwwwwwwwwwvv#",
        "#wwwwwwwwwwwwvv#",
        "#wppwwwwwwwwppv#",
        "#wwwwwwwwwwwwvv#",
        "#wwwwwwwwwwwwvv#",
        "#wwwwwvvwwwwwvv#",
        "#wwvv#vv#wwvv#v#",
        "#vv## ## #vv# ##",
        " ##       ##    "
    ]

    var body: some View {
        Canvas { context, bounds in
            let pixel = bounds.width / 24
            let ink = Color(scout: 0x50416F)
            let colors: [Character: Color] = ["#": ink, "w": Color(scout: 0xF6EEFF),
                                              "v": Color(scout: 0xCEB9FF), "p": Color(scout: 0xFF9DBC)]
            func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: Color) {
                let box = CGRect(x: CGFloat(x)*pixel, y: CGFloat(y)*pixel, width: CGFloat(w)*pixel, height: CGFloat(h)*pixel)
                context.fill(Path(box), with: .color(color), style: FillStyle(antialiased: false))
            }
            for (y, line) in Self.sprite.enumerated() {
                for (x, char) in line.enumerated() {
                    if let color = colors[char] { rect(x+4, y+2, 1, 1, color) }
                }
            }
            for x in [8, 14] {
                rect(x, 9, 2, 1, ink)
                if !blinking && mood != .finished { rect(x, 7, 2, 2, ink) }
                if mood == .finished { rect(x, 8, 1, 1, ink) }
            }
            let sad = mood == .concerned
            rect(11, sad ? 10 : 11, 2, 1, ink)
            for x in [10, 13] { rect(x, sad ? 11 : 10, 1, 1, ink) }
            for (x, y, color) in [(2, 5, 0x9D80EE), (21, 2, 0xF8B951), (22, 12, 0x54C8AD)] {
                rect(x, y-1, 1, 3, Color(scout: color))
                rect(x-1, y, 3, 1, Color(scout: color))
            }
            rect(7, 18, 10, 1, Color(scout: 0xA28ADB).opacity(0.34))
        }
        .frame(width: size, height: size * 20/24)
        .overlay(alignment: .bottomTrailing) {
            if mood == .curious {
                Image(systemName: "magnifyingglass.circle.fill").font(.system(size: size * 0.39))
                    .symbolRenderingMode(.palette).foregroundStyle(.white, Color(scout: 0x5578CB))
            }
        }
        .accessibilityHidden(true)
        .task(id: !reduceMotion && phase == .active && mood != .finished) {
            blinking = false
            guard !reduceMotion, phase == .active, mood != .finished else { return }
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(5))
                    blinking = true
                    try await Task.sleep(for: .milliseconds(145))
                    blinking = false
                }
            } catch { blinking = false }
        }
    }
}

struct SuggestionButton: View {
    let choice: Investigation
    let theme: ScoutTheme
    let action: () -> Void
    @State private var hovered = false

    private var tint: Color {
        switch choice.icon {
        case "memorychip": Color(scout: theme.mint)
        case "clock.arrow.circlepath": Color(scout: theme.accent)
        case "terminal": Color(scout: theme == .cloud ? 0xA24830 : 0xFFBA96)
        default: Color(scout: theme == .cloud ? 0x366BB0 : 0x96C9FF)
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: choice.icon).foregroundStyle(tint).font(.system(size: 15))
                    .frame(width: 30, height: 30).background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
                Text(choice.title).font(.callout.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }.padding(9).frame(minHeight: 54)
                .background(.primary.opacity(hovered ? 0.095 : 0.045), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(hovered ? 0.6 : 0.12)))
        }.buttonStyle(.plain).onHover { hovered = $0 }.help(choice.question)
    }
}

struct ResourceStrip: View {
    let snapshot: Snapshot
    let theme: ScoutTheme
    private var pressure: (String, Color) {
        switch snapshot.pressure {
        case .normal: ("Normal", Color(scout: theme.mint))
        case .elevated: ("Elevated", .orange)
        case .critical: ("Critical", .red)
        case .unknown: ("Unknown", .secondary)
        }
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            readings(full: true).fixedSize()
            readings(full: false).fixedSize()
            indicator
        }.font(.caption.weight(.medium)).monospacedDigit().lineLimit(1)
    }

    private var indicator: some View {
        HStack(spacing: 5) {
            Circle().fill(pressure.1).frame(width: 7, height: 7)
            Text(pressure.0)
        }.help("Memory pressure")
    }

    private func readings(full: Bool) -> some View {
        HStack(spacing: 14) {
            if full {
                Text("CPU " + (snapshot.systemCPU.map { String(format: "%.0f%%", $0) } ?? "—"))
            }
            Text("RAM " + (snapshot.usedPercent.map { "\($0)%" } ?? "—"))
            if full {
                Text("Swap " + (snapshot.swapUsed.map { String(format: "%.1f GB", Double($0)/1073741824) } ?? "—"))
            }
            indicator
        }
    }
}
