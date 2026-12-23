import Testing
import SwiftUI
import ProcessKit
@testable import ScoutTerminal

@Test func suggestionsRespectSharingAndAvailability() {
    let browser = ProcessNode(id: ProcessID(4, 1), name: "Chrome",
                              path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                              bytes: 123, cpu: nil, activity: "")
    let sample = Snapshot(projects: [Project(.apps, [browser])], pressure: .critical, used: nil, total: 1024)
    let basic = Investigation.suggestions(snapshot: sample, tools: false, tabs: true)
    #expect(!basic.contains { $0.question.contains("chrome_tabs") })
    let tools = Investigation.suggestions(snapshot: sample, tools: true, tabs: false)
    #expect(tools.contains { $0.title.contains("pressure") })
    #expect(tools.contains { $0.title == "Inspect Chrome helpers" })
    #expect(!tools.contains { $0.question.contains("chrome_tabs") })
    let sharing = Investigation.suggestions(snapshot: sample, tools: true, tabs: true)
    let titles = Investigation.suggestions(snapshot: sample, tools: true, tabs: true, titles: true)
    #expect(sharing.contains { $0.title == "Find heavy Chrome tabs" && !$0.question.contains("titles") })
    #expect(titles.contains { $0.title == "Find heavy Chrome tabs" && $0.question.contains("tab titles") })
    #expect(!Investigation.suggestions(snapshot: nil, tools: true, tabs: false).contains { $0.icon == "globe" })
}

@Test func insertionIsOneEditableLine() {
    let draft = Investigation.draft("  Why?\r\nMore\u{1b}\u{03}\u{7f} 🌿\u{2028} ")
    #expect(draft.hasSuffix("🌿"))
    #expect(draft.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil)
    #expect(Investigation.draft("\n\t").isEmpty)
}

@Test func palettesFollowTheSystem() {
    #expect(ScoutTheme.system.resolved(.dark) == .dusk)
    #expect(ScoutTheme.system.resolved(.light) == .cloud)
    for theme in ScoutTheme.allCases {
        #expect(theme.ansi.count == 16)
        #expect(theme.foreground != theme.background)
    }
}

// Optional local visual regression captures, with synthetic readings and no CLI startup.
@Test @MainActor func renderScoutLauncher() throws {
    guard let directory = ProcessInfo.processInfo.environment["SCOUT_PREVIEWS"] else { return }
    _ = NSApplication.shared
    let sample = Snapshot(projects: [], pressure: .normal, used: 15, total: 24,
                          systemCPU: 12, swapUsed: 2_147_483_648)
    for (name, width, height, scheme) in [("dusk", 760, 570, ColorScheme.dark), ("cloud", 464, 395, .light), ("terminal", 735, 430, .dark)] {
        let session = TerminalSession(bridge: URL(filePath: "/example/StasisMCP"))
        if name == "terminal" {
            let console = Console(frame: NSRect(x: 0, y: 0, width: 670, height: 270))
            console.style(.cloud)
            console.style(.dusk)
            console.feed(text: "\u{1B}[35mScout\u{1B}[0m  ·  Palette check\r\n\r\n\u{1B}[32mMemory\u{1B}[0m  63%   \u{1B}[36mCPU\u{1B}[0m  12%   \u{1B}[33mSwap\u{1B}[0m  2 GB\r\n")
            session.console = console
        }
        let content = AgentTerminal(session: session, snapshot: sample)
            .frame(width: CGFloat(width), height: CGFloat(height))
            .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: content)
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let console = session.console {
            let layer = try #require(console.layer)
            let background = try #require(layer.backgroundColor)
            #expect(background == NSColor(scout: ScoutTheme.dusk.background).cgColor)
            // SwiftTerm clears the backing store behind glyphs and composites its
            // default background at the layer level, outside cacheDisplay.
            let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
            let ctx = graphics.cgContext
            let box = host.convert(console.bounds, from: console)
            ctx.setBlendMode(.destinationOver)
            ctx.setFillColor(background)
            ctx.fill(CGRect(x: box.minX, y: host.isFlipped ? frame.height - box.maxY : box.minY,
                            width: box.width, height: box.height))
        }
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(filePath: directory).appending(path: name + ".png"))
    }
}
