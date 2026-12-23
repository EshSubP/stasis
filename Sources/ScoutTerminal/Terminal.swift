import SwiftUI
import ProcessKit
@preconcurrency import SwiftTerm

// Terminal escape sequences cannot access the pasteboard or open URLs.
// Ordinary keyboard copy/paste still goes through the AppKit responder chain.
private final class TerminalIO: NSObject, @preconcurrency TerminalViewDelegate {
    @MainActor func send(source: TerminalView, data: ArraySlice<UInt8>) {
        (source as? LocalProcessTerminalView)?.send(source: source, data: data)
    }
    @MainActor func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        (source as? LocalProcessTerminalView)?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func clipboardCopy(source: TerminalView, content: Data) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
}

final class Console: LocalProcessTerminalView {
    fileprivate let io = TerminalIO()
    private var appliedTheme: ScoutTheme?
    func style(_ theme: ScoutTheme) {
        guard appliedTheme != theme else { return }
        appliedTheme = theme
        nativeBackgroundColor = NSColor(scout: theme.background)
        nativeForegroundColor = NSColor(scout: theme.foreground)
        caretColor = NSColor(scout: theme.mint)
        installColors(theme.ansi.map {
            SwiftTerm.Color(red8: UInt16($0 >> 16), green8: UInt16(($0 >> 8) & 255), blue8: UInt16($0 & 255))
        })
        needsDisplay = true
    }
    var ended: (() -> Void)?
    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        Task { @MainActor [weak self] in self?.ended?() }
    }
}

private struct TerminalSurface: NSViewRepresentable {
    let console: Console
    let theme: ScoutTheme
    func makeNSView(context: Context) -> Console {
        console.style(theme)
        DispatchQueue.main.async { [weak console] in
            if let console { console.window?.makeFirstResponder(console) }
        }
        return console
    }
    func updateNSView(_ nsView: Console, context: Context) { nsView.style(theme) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Console, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

@MainActor @Observable
package final class TerminalSession {
    var console: Console?
    fileprivate var agent = ScoutAgent.codex
    fileprivate let bridge: URL?
    fileprivate var connect: Bool
    fileprivate var notes = false
    fileprivate var titles = false
    fileprivate var activeTitles = false
    fileprivate var tabs = false
    fileprivate var activeTabs = false
    fileprivate var draft = ""
    fileprivate var checkOnly = false
    fileprivate var message: String?
    package private(set) var running = false

    package convenience init() { self.init(bridge: Launch.bridge) }

    init(bridge: URL?) {
        self.bridge = bridge
        connect = bridge != nil
        if agent.executable == nil && ScoutAgent.claude.executable != nil { agent = .claude }
    }

    fileprivate func start(check: Bool) {
        guard console == nil else { return }
        message = nil
        do {
            let bridge = connect ? self.bridge : nil
            let launch = try Launch(agent: agent, bridge: bridge, notes: notes, tabs: tabs, titles: titles, check: check)
            checkOnly = check
            activeTabs = !check && bridge != nil && tabs
            activeTitles = activeTabs && titles
            if !check {
                titles = false
                tabs = false
            }
            let view = Console(frame: NSRect(x: 0, y: 0, width: 720, height: 390))
            view.terminalDelegate = view.io
            view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            view.ended = { [weak self, weak view] in
                guard let self, self.console === view else { return }
                self.running = false
            }
            console = view
            running = true
            view.startProcess(executable: launch.executable.path, args: launch.arguments,
                              environment: launch.environment, currentDirectory: launch.directory.path)
            if !view.process.running { running = false; message = "Couldn’t start the terminal." }
        } catch {
            message = "Couldn’t launch \(agent.rawValue). Check the CLI installation and Stasis folder permissions."
        }
    }

    fileprivate func insertDraft() {
        guard running, !checkOnly, let console, console.process.running else { return }
        let line = Investigation.draft(draft)
        guard !line.isEmpty else { return }
        console.send(txt: line)
        draft = ""
        console.window?.makeFirstResponder(console)
    }

    package func stop() {
        console?.ended = nil
        if let console, console.process.running { console.terminate() }
        console = nil
        running = false
    }
}

package struct AgentTerminal: View {
    @Bindable private var session: TerminalSession
    private let snapshot: Snapshot?
    @State private var confirmStop = false
    @State private var settings = false
    @AppStorage("ScoutTerminalTheme") private var preference = ScoutTheme.system
    @Environment(\.colorScheme) private var scheme
    @FocusState private var composing: Bool
    private var theme: ScoutTheme { preference.resolved(scheme) }
    private var tools: Bool { session.connect && session.bridge != nil }
    private var titles: Bool { tabs && (session.console == nil ? session.titles : session.activeTitles) }
    private var tabs: Bool { tools && (session.console == nil ? session.tabs : session.activeTabs) }
    private var toolCount: Int { tools ? 6 + (tabs ? 1 : 0) + (session.notes ? 1 : 0) : 0 }
    private var accent: SwiftUI.Color { .init(scout: theme.accent) }

    package init(session: TerminalSession, snapshot: Snapshot?) {
        self.session = session
        self.snapshot = snapshot
    }

    package var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let console = session.console {
                terminal(console)
            } else {
                GeometryReader { space in
                    ScrollView {
                        welcome(compact: space.size.height < 350)
                            .frame(maxWidth: 535).padding(.horizontal, 16).padding(.vertical, 12)
                            .frame(maxWidth: .infinity, minHeight: space.size.height)
                    }
                }
                if tools {
                    Text("Tool results may reach the provider without a separate preview.")
                        .font(.caption).multilineTextAlignment(.center)
                        .foregroundStyle(SwiftUI.Color(scout: theme.foreground).opacity(0.78))
                        .padding(.horizontal, 12).padding(.bottom, 9)
                }
            }
            if let message = session.message {
                Text(message).foregroundStyle(.red).padding(6)
            }
            Divider()
            footer
        }
        .foregroundStyle(SwiftUI.Color(scout: theme.foreground))
        .background(SwiftUI.Color(scout: theme.background))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.1)))
        .environment(\.colorScheme, theme.scheme)
        .padding(.horizontal, 16).padding(.bottom, 14)
    }

    private var header: some View {
        HStack(spacing: 12) {
            if session.console != nil {
                ScoutGhost(mood: session.running ? .curious : .finished, size: 36)
                Text(session.agent.rawValue).font(.headline).lineLimit(1)
            } else {
                Text("Scout").font(.headline)
            }
            Spacer(minLength: 0)
            if let snapshot {
                ResourceStrip(snapshot: snapshot, theme: theme)
            }
            Button { settings = true } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 15)).frame(width: 26, height: 26)
            }.buttonStyle(.plain).accessibilityLabel("Scout settings").help("Appearance and sharing")
                .popover(isPresented: $settings, arrowEdge: .bottom) { preferences }
        }.padding(.horizontal, 16).frame(height: 48)
    }

    private func welcome(compact: Bool) -> some View {
        let choices = Investigation.suggestions(snapshot: snapshot, tools: tools, tabs: tabs, titles: titles)
        let concerned = snapshot?.pressure == .critical || snapshot?.pressure == .elevated
        let layout = compact ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 15))
        return VStack(spacing: compact ? 9 : 16) {
            layout {
                ScoutGhost(mood: composing ? .curious : concerned ? .concerned : .idle, size: compact ? 48 : 84)
                    .background(Circle().fill(accent.opacity(0.10)).frame(width: compact ? 48 : 92))
                Text("What should we investigate?").font(.system(size: compact ? 18 : 23, weight: .semibold, design: .rounded))
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 10) {
                TextField("Draft a question for \(session.agent.rawValue)…", text: $session.draft, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.plain).focused($composing)
                    .onChange(of: session.draft) { if session.draft.count > 800 { session.draft = String(session.draft.prefix(800)) } }
                if !session.draft.isEmpty {
                    Button { session.draft = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear draft")
                }
                Button { session.start(check: false) } label: {
                    Label("Start", systemImage: "arrow.right").fontWeight(.semibold)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(accent, in: RoundedRectangle(cornerRadius: 9))
                        .foregroundStyle(SwiftUI.Color(scout: theme.background))
                }.buttonStyle(.plain).disabled(session.agent.executable == nil)
                    .help("Open the terminal without sending a question")
            }.padding(9).padding(.leading, 5)
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(accent.opacity(composing ? 1 : 0.45)))
            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 9) {
                ForEach(choices) { choice in
                    SuggestionButton(choice: choice, theme: theme) {
                        session.draft = choice.question
                        composing = true
                    }
                }
            }
            if session.agent.executable == nil {
                Text("Install \(session.agent.rawValue) in Homebrew, /usr/local/bin or ~/.local/bin to start.")
            } else if !session.draft.isEmpty {
                Text("Start the session, then insert your draft when the agent is ready.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func terminal(_ console: Console) -> some View {
        VStack(spacing: 8) {
            GeometryReader { bounds in
                TerminalSurface(console: console, theme: theme)
                    .frame(width: bounds.size.width, height: bounds.size.height)
            }.clipped()
            if session.running && !session.checkOnly && !Investigation.draft(session.draft).isEmpty {
                HStack {
                    Text(session.draft).font(.callout).lineLimit(2).help(session.draft)
                    Spacer()
                    Button("Insert draft") { session.insertDraft() }
                        .help("Insert only at the agent’s prompt. Press Return in the terminal to send.")
                }.padding(10).background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
            }
        }.padding(12)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if session.console == nil {
                Picker("Agent", selection: $session.agent) {
                    ForEach(ScoutAgent.allCases, id: \.self) { Text($0.rawValue) }
                }.labelsHidden().frame(width: 126)
            } else {
                Circle().fill(session.running ? SwiftUI.Color(scout: theme.mint) : .secondary).frame(width: 7, height: 7)
                Text(session.running ? "Running" : "Session ended").font(.callout)
            }
            Spacer(minLength: 2)
            if !session.checkOnly || session.console == nil {
                Button { settings = true } label: {
                    Label(toolCount == 0 ? "Tools off" : "\(toolCount) read-only tools", systemImage: "lock")
                }.buttonStyle(.plain).font(.callout).foregroundStyle(accent)
                if tabs { Image(systemName: "globe").help(titles ? "Chrome tab titles and hostnames enabled" : "Chrome tab hostnames enabled") }
                if tools && session.notes { Image(systemName: "book.closed").help("Scout notes enabled") }
            }
            if session.console != nil {
                Button(session.running ? "End session" : "Done") {
                    if session.running { confirmStop = true } else { session.stop() }
                }.confirmationDialog("End this agent session?", isPresented: $confirmStop) {
                    Button("End session", role: .destructive) { session.stop() }
                }
            }
        }.padding(.horizontal, 16).frame(height: 46)
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Scout settings").font(.headline)
                Picker("Appearance", selection: $preference) {
                    ForEach(ScoutTheme.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented).labelsHidden()
            }.padding(16)
            Divider()
            ScrollView {
                sharingAndAgentSettings
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicatorsFlash(onAppear: true)
            .scrollIndicatorsFlash(trigger: session.tabs)
            .frame(idealHeight: 300, maxHeight: 300)
        }.frame(width: 380)
    }

    private var sharingAndAgentSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            if session.bridge != nil {
                if session.console == nil {
                    Toggle("Connect Stasis read-only tools", isOn: $session.connect)
                    if tools {
                        Toggle("Share Chrome tabs this session", isOn: $session.tabs)
                            .onChange(of: session.tabs) { if !session.tabs { session.titles = false } }
                        if session.tabs {
                            Toggle("Include tab titles", isOn: $session.titles)
                                .padding(.leading, 18)
                            Text("Hostnames, and titles if included, can reach your provider. Needs Chrome Tabs set up in Stasis.")
                                .font(.caption)
                        }
                        Toggle("Also share saved Scout notes", isOn: $session.notes)
                    }
                } else {
                    Text("Sharing is fixed until the session ends.")
                }
                if tools {
                    Text("Usage, history, software names, browser roles and anonymous project and session IDs may reach the provider.").font(.callout)
                }
            } else {
                Text("Install a build with MCP to connect Stasis tools.")
            }
            Divider()
            Text(session.agent == .codex ? "Scout uses a separate Codex profile. You may need to sign in once." :
                    "Claude Code starts in restricted mode with built-in tools disabled.")
            Text("The CLI manages history, permissions and billing. Closing the window ends the session.").font(.callout)
            if let binary = session.agent.executable {
                Text(binary.path).font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
                if session.console == nil {
                    Button("Check version") { settings = false; session.start(check: true) }
                }
            }
        }
    }
}
