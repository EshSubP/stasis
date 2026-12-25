import AppKit
import ProcessKit
import SwiftUI

/// The receipt for a rest: what ends, what is kept, what is lost and what keeps running. Nothing stops until it is confirmed.
struct RestReceipt: View {
    @State var plan: Freezer.Plan
    let freezer: Freezer
    /// Memory in use right now, kept for the comparison Home shows afterwards.
    let used: UInt64?
    let updated: Date
    /// Closes the receipt when it is shown in a window of its own, not as a sheet.
    var close: (() -> Void)?

    @AppStorage("freezerTerminal") private var terminal = TerminalApp.installed[0]
    @Environment(\.dismiss) private var dismiss

    private var lineCount: Int { plan.sessions.count + plan.commands.count + plan.apps.count + plan.windows.count }
    private func finish() { if let close { close() } else { dismiss() } }

    /// Whether macOS opens an app's windows again with it. Off unless the user changed it in System Settings.
    private static var keepsWindows: Bool {
        CFPreferencesCopyValue("NSQuitAlwaysKeepsWindows" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser,
                               kCFPreferencesAnyHost) as? Bool ?? false
    }
    private var incomplete: Bool {
        plan.chosenCommands.contains { $0.command.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 16)
            Divider()
            if lineCount > 4 {
                ScrollView { lines }.frame(height: 244)
            } else {
                lines
            }
            Divider()
            ledger.padding(.horizontal, 22).padding(.vertical, 16)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Label(stayingLine, systemImage: "play.circle").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if plan.chosenSessions.contains(where: { plan.tabs[$0.id] != nil }) {
                    Toggle(plan.chosenSessions.filter { plan.tabs[$0.id] != nil }.count == 1 ? "Close its Ghostty tab once it has stopped"
                           : "Close their Ghostty tabs once they have stopped", isOn: $plan.closeTabs)
                        .help("A tab closes only when nothing but its shell is left in it. Wake opens a new tab.")
                }
                if let window = plan.chosenWindows.first {
                    Toggle(plan.chosenWindows.count == 1 ? "Keep it open in \(window.appName), unloaded and minimised"
                           : "Keep them open in \(window.appName), unloaded and minimised",
                           isOn: Binding(get: { !plan.closeWindows }, set: { plan.closeWindows = !$0 }))
                        .help("The window stays in \(window.appName) with a tab that says it is resting, and each tab keeps its history and group. "
                              + "Off, the window closes and frees a little more, and Wake builds it again from what was written down.")
                }
                HStack(spacing: 8) {
                    Image(systemName: "pencil.line").foregroundStyle(.secondary)
                    TextField("Note", text: $plan.note, prompt: Text("A line for when you come back. Optional."))
                        .textFieldStyle(.plain).onSubmit(confirm)
                }
                .padding(.horizontal, 10).frame(height: 32)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { finish() }.keyboardShortcut(.cancelAction)
                    Button(plan.count > 1 ? "Rest \(plan.count)" : "Rest", action: confirm)
                        .keyboardShortcut(.defaultAction)
                        .disabled(plan.count == 0 || incomplete || freezer.unreadable)
                }
            }.padding(.horizontal, 22).padding(.vertical, 16)
        }
        .frame(width: 580)
    }

    private func confirm() {
        guard plan.count > 0, !incomplete, !freezer.unreadable else { return }
        freezer.rest(plan, used: used)
        finish()
    }

    /// What happens now and how it comes back, for what is listed.
    private var promise: String {
        let lines = plan.sessions.count + plan.commands.count
        if lines == 0, plan.windows.isEmpty, let app = plan.apps.first {
            return "\(app.title) is asked to quit now, as with Command–Q, and can ask you to save first. It waits as a shadow, and Wake opens it again."
        }
        if lines == 0, plan.apps.isEmpty, let window = plan.windows.first, plan.closeWindows {
            return plan.count == 1 ? "Its tabs are written down, then the window closes in \(window.appName). It waits as a shadow, and Wake builds it again where it was."
                : "Their tabs are written down, then the windows close in \(window.appName). They wait as shadows, and Wake builds each one again where it was."
        }
        if lines == 0, plan.apps.isEmpty, let window = plan.windows.first {
            return plan.count == 1 ? "Its tabs are unloaded and the window is tucked away in \(window.appName), minimised. Nothing is closed. Wake brings it back as it was."
                : "Their tabs are unloaded and the windows are tucked away in \(window.appName), minimised. Nothing is closed. Wake brings each one back as it was."
        }
        return plan.count == 1 ? "It ends now and waits as a shadow. Wake opens it in a new \(terminal.rawValue) tab."
            : "They end now and wait as shadows. Wake opens each one in a new \(terminal.rawValue) tab."
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            ScoutFigure(mood: .calm, size: 54, lively: false).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Rest \(plan.name)?").font(.title2.bold()).lineLimit(2)
                Text(promise)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 0) {
                Text(memoryLabel(plan.bytes)).font(.system(size: 26, weight: .bold)).monospacedDigit()
                    .contentTransition(.numericText())
                Text("of room, at most").font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize()
            .help("The footprints of what is ticked. Some of that is compressed or in swap, so less RAM can come back.")
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: What ends

    private var lines: some View {
        VStack(spacing: 0) {
            ForEach(plan.sessions) { session in
                if session.id != plan.sessions.first?.id { Divider().padding(.leading, 22) }
                line(icon: "bubble.left.and.text.bubble.right", title: session.title, detail: detail(session), bytes: session.bytes,
                     picked: Binding(get: { plan.sessionPicks.contains(session.id) },
                                     set: { _ in plan.sessionPicks.formSymmetricDifference([session.id]) }))
                    .help(session.identifier)
            }
            ForEach(plan.apps) { app in
                if app.id != plan.apps.first?.id || !plan.sessions.isEmpty { Divider().padding(.leading, 22) }
                line(icon: "app", image: AppIcons.icon(app.id), title: app.title,
                     detail: (app.app.count == 1 ? "1 process" : "\(app.app.count) processes") + " · asked to quit, so it can save first",
                     bytes: app.app.bytes,
                     picked: Binding(get: { plan.appPicks.contains(app.id) }, set: { _ in plan.appPicks.formSymmetricDifference([app.id]) }))
                    .help(app.id)
            }
            ForEach(plan.windows) { window in
                if window.id != plan.windows.first?.id || !plan.sessions.isEmpty || !plan.apps.isEmpty { Divider().padding(.leading, 22) }
                line(icon: "macwindow", image: AppIcons.icon(window.app), title: window.title, detail: detail(window), bytes: window.bytes,
                     picked: Binding(get: { plan.windowPicks.contains(window.id) },
                                     set: { _ in plan.windowPicks.formSymmetricDifference([window.id]) }))
            }
            ForEach($plan.commands) { $command in
                let picked = plan.commandPicks.contains(command.id)
                if command.id != plan.commands.first?.id || lineCount > plan.commands.count { Divider().padding(.leading, 22) }
                VStack(spacing: 0) {
                    line(icon: command.node.ports.isEmpty ? "terminal" : "server.rack", title: command.title,
                         detail: detail(command.node), bytes: command.node.bytes,
                         picked: Binding(get: { picked }, set: { _ in plan.commandPicks.formSymmetricDifference([command.id]) }))
                    if picked {
                        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                            GridRow {
                                Text("Name").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                                TextField("Name", text: $command.title).labelsHidden()
                            }
                            GridRow {
                                Text("Runs").foregroundStyle(.secondary)
                                TextField("Command", text: $command.command, axis: .vertical).labelsHidden()
                                    .fontDesign(.monospaced).lineLimit(1...3)
                            }
                        }
                        .font(.callout).textFieldStyle(.roundedBorder)
                        .padding(.leading, lineCount > 1 ? 80 : 56).padding(.trailing, 22).padding(.bottom, 10)
                    }
                }
            }
        }
    }

    /// With one line there is nothing to choose between, so it has no tick box.
    private func line(icon: String, image: NSImage? = nil, title: String, detail: String, bytes: UInt64,
                      picked: Binding<Bool>) -> some View {
        let content = HStack(spacing: 10) {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).frame(width: 24, height: 24).accessibilityHidden(true)
            } else {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 24)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary).truncationMode(.middle)
            }.lineLimit(1)
            Spacer(minLength: 8)
            Text(bytes > 0 ? memoryLabel(bytes) : "—").monospacedDigit().foregroundStyle(picked.wrappedValue ? .primary : .secondary)
        }
        return HStack(spacing: 10) {
            if lineCount > 1 {
                Toggle(title, isOn: picked).toggleStyle(.checkbox).labelsHidden()
                // The whole line ticks it, as a checkbox label would.
                content.contentShape(Rectangle()).onTapGesture { picked.wrappedValue.toggle() }.opacity(picked.wrappedValue ? 1 : 0.6)
            } else {
                content
            }
        }
        .padding(.horizontal, 22).frame(minHeight: 48)
    }

    private func detail(_ session: AgentSession) -> String {
        var parts = [session.agent]
        // Make Room spans projects, so each line says where it is.
        if plan.project == nil, plan.sessions.count > 1, !session.project.isEmpty {
            parts.append(ProcessKit.Group.project(session.project).name)
        }
        if let since = session.claude?.since {
            let seconds = max(60, updated.timeIntervalSince(since))
            parts.append("idle " + Duration.seconds(seconds).formatted(
                .units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 1)))
        }
        if session.claude?.multiplexed == true { parts.append("in tmux") }
        return parts.joined(separator: " · ")
    }

    private func detail(_ window: Freezer.Plan.Window) -> String {
        var parts = [window.tabs == 1 ? "1 tab" : "\(window.tabs) tabs"]
        if !window.hosts.isEmpty {
            parts.append(window.hosts.prefix(3).joined(separator: ", ") + (window.hosts.count > 3 ? " +\(window.hosts.count - 3)" : ""))
        }
        return parts.joined(separator: " · ")
    }

    private func detail(_ node: ProcessNode) -> String {
        var parts = [String]()
        if let port = node.ports.first { parts.append("Port \(port)") }
        parts.append("starts over when woken")
        parts.append((node.directory as NSString).abbreviatingWithTildeInPath)
        return parts.joined(separator: " · ")
    }

    // MARK: Kept and lost

    private var kept: [String] {
        let sessions = plan.chosenSessions.count, commands = plan.chosenCommands
        var result = [String]()
        if sessions == 1 {
            result.append("The conversation, which continues where it stopped")
            result.append("A copy of it held by Stasis, in case Claude Code cleans up its own")
        } else if sessions > 1 {
            result.append("All \(sessions) conversations, which continue where they stopped")
            result.append("A copy of each held by Stasis, in case Claude Code cleans up its own")
        }
        if commands.count == 1 {
            result.append("How to start \(commands[0].node.name) again: its command and folder")
        } else if commands.count > 1 {
            result.append("How to start each of the \(commands.count) commands again: its command and folder")
        }
        let apps = plan.chosenApps, windows = plan.chosenWindows
        if apps.count == 1 {
            result.append("A place on the shelf that opens \(apps[0].title) again")
            result.append("Everything it has saved")
            if Self.keepsWindows { result.append("Its windows, which macOS opens again with it") }
        } else if apps.count > 1 {
            result.append("A place on the shelf that opens each of the \(apps.count) apps again")
            result.append("Everything they have saved")
        }
        let tabs = windows.reduce(0) { $0 + $1.tabs }
        if !windows.isEmpty, plan.closeWindows {
            result.append(tabs == 1 ? "The address and title of its tab" : windows.count == 1
                          ? "The address and title of each of its \(tabs) tabs, in order, with its pin and tab group"
                          : "The address and title of all \(tabs) tabs, in order, with their pins and tab groups")
            result.append(windows.count == 1 ? "Which tab was showing, and where the window sat on screen"
                          : "Which tab was showing in each, and where each window sat on screen")
            result.append("A place on the shelf that builds " + (windows.count == 1 ? "it" : "each one") + " again")
        } else if !windows.isEmpty {
            result.append(tabs == 1 ? "Its tab where it is, with its history" : windows.count == 1
                          ? "Each of its \(tabs) tabs where it is, with its history, pin and group"
                          : "All \(tabs) tabs where they are, with their history, pins and groups")
            result.append("Where each page was, as far as Chrome brings an unloaded tab back")
            result.append(tabs == 1 ? "Its address, in case the window is closed before it wakes"
                          : "The address of each tab, in case the window is closed before it wakes")
        }
        if plan.count > 0, apps.count + windows.count < plan.count { result.append("Every file on disk. No folder is touched.") }
        return result
    }

    private var lost: [String] {
        let sessions = plan.chosenSessions, commands = plan.chosenCommands
        var result = [String]()
        if sessions.count == 1 {
            result.append("Text typed into it but not sent")
            result.append("Any loop or timer still running inside it")
        } else if sessions.count > 1 {
            result.append("Text typed into a session but not sent")
            result.append("Any loop or timer still running inside a session")
        }
        if plan.closing == 1 { result.append("1 Ghostty tab and its scrollback, which closes") }
        if plan.closing > 1 { result.append("\(plan.closing) Ghostty tabs and their scrollback, which close") }
        if !sessions.isEmpty {
            let panes = sessions.filter { $0.claude?.multiplexed == true }.count
            if panes == 1 { result.append("1 tmux pane, which closes with its session") }
            if panes > 1 { result.append("\(panes) tmux panes, which close with their sessions") }
        }
        if commands.count == 1 {
            result.append("Whatever \(commands[0].node.name) holds only in memory")
        } else if commands.count > 1 {
            result.append("Whatever the \(commands.count) commands hold only in memory")
        }
        if !commands.isEmpty { result.append("Environment variables set by hand in the terminal") }
        let apps = plan.chosenApps
        if !apps.isEmpty {
            if let terminal = apps.first(where: \.terminal) {
                result.append("Every session and command running in \(terminal.title)'s tabs, which end with it")
            }
            result.append("Changes you choose not to save when " + (apps.count == 1 ? "it asks" : "one asks"))
            if !Self.keepsWindows {
                result.append(apps.count == 1 ? "Its open windows, unless \(apps[0].title) brings them back itself"
                              : "Their open windows, unless an app brings its own back")
            }
        }
        if !plan.chosenWindows.isEmpty {
            if plan.closeWindows { result.append("Each tab's back and forward history") }
            result.append("Anything typed into a page and not sent")
            result.append("Whatever a page was doing, such as a call, playing audio or an upload")
        }
        return result
    }

    private var ledger: some View {
        VStack(alignment: .leading, spacing: 12) {
            if plan.count == 0 {
                Text("Tick what should rest to see what is kept and what is lost.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .top, spacing: 20) {
                    column("Kept", "checkmark.circle.fill", .green, kept)
                    column("Lost", "exclamationmark.circle.fill", .orange, lost)
                }
                if !plan.chosenWindows.isEmpty {
                    Text("Wake loads only the tab that was showing. The others load when you open them. The addresses are kept as plain text on this Mac, in a file only you can read."
                         + (plan.closeWindows ? " They are written before the window closes, and it stays open if they cannot be." : ""))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !plan.chosenCommands.isEmpty {
                    Text("Check each command, because some tools rename themselves while running. It is saved as plain text on this Mac, so take out any secrets.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func column(_ title: String, _ symbol: String, _ color: Color, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            ForEach(items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: symbol).foregroundStyle(color).font(.callout).accessibilityHidden(true)
                    Text(item).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: What keeps running

    private var stayingLine: String {
        var parts = [String]()
        let others = plan.held + plan.sessions.count - plan.chosenSessions.count
        if others == 1 { parts.append("1 other agent session") }
        if others > 1 { parts.append("\(others) other agent sessions") }
        let commands = plan.commands.filter { !plan.commandPicks.contains($0.id) }.map(\.node.name)
        if commands.count <= 2 { parts += commands } else { parts.append("\(commands.count) commands") }
        let unticked = plan.windows.count - plan.chosenWindows.count
        if unticked == 1 { parts.append("1 window that is not ticked") }
        if unticked > 1 { parts.append("\(unticked) windows that are not ticked") }
        parts.append(plan.staying)
        return "Keeps running: " + ListFormatter.localizedString(byJoining: parts) + "."
    }
}
