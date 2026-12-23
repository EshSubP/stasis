import AppKit
import ProcessKit
import SwiftUI

/// The desktop blurred behind the window, in light or dark to match the system.
struct Glass: NSViewRepresentable {
    var material = NSVisualEffectView.Material.underWindowBackground

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = material
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) { view.material = material }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system = "System", light = "Light", dark = "Dark"
    var id: Self { self }

    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

extension View {
    /// A translucent panel that reads the same on light and dark glass.
    func card(_ radius: CGFloat = 14) -> some View {
        background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.primary.opacity(0.09)))
    }
}

/// One project folder and the agent sessions running in it.
private struct Place: Identifiable {
    let project: Project
    let sessions: [AgentSession]
    /// How long every session here has been idle. Nil when one is working, or there are none.
    let quiet: TimeInterval?

    /// Sessions that can be rested and have been idle past the chosen time.
    let due: [AgentSession]

    var id: ProcessKit.Group { project.id }
    var working: Bool { sessions.contains { $0.claude?.idle == false } }
    var ports: [UInt16] { Set(project.processes.flatMap(\.ports)).sorted() }

    /// Commands that could be put aside one at a time, largest first. Session processes are left out.
    var commands: [ProcessNode] {
        let owned = Set(sessions.flatMap { $0.members.map(\.id) })
        func find(_ node: ProcessNode) -> [ProcessNode] {
            if owned.contains(node.id) { return [] }
            return node.freezable ? [node] : node.children.flatMap(find)
        }
        return project.processes.flatMap(find).sorted { $0.bytes > $1.bytes }
    }

    /// The process tree rooted at this process, as the project lists it.
    func node(_ id: ProcessID) -> ProcessNode? {
        project.processes.lazy.flatMap(\.flattened).first { $0.id == id }
    }

    var summary: String {
        var parts = [String]()
        if !sessions.isEmpty { parts.append(sessions.count == 1 ? "1 agent session" : "\(sessions.count) agent sessions") }
        let count = project.processes.reduce(0) { $0 + $1.size }
        parts.append(count == 1 ? "1 process" : "\(count) processes")
        if let first = ports.first { parts.append("port \(first)" + (ports.count > 1 ? " +\(ports.count - 1)" : "")) }
        return parts.joined(separator: ", ")
    }
}

private func span(_ seconds: TimeInterval) -> String {
    Duration.seconds(max(60, seconds)).formatted(.units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 1))
}

/// What can rest, what is in use, and what is already resting.
struct HomeView: View {
    let snapshot: Snapshot
    let updated: Date
    let open: (Panel) -> Void
    let openProject: (ProcessKit.Group) -> Void
    /// Opens Ask Scout about the Mac, a project or one process.
    let ask: (ScoutTarget) -> Void

    @Environment(Freezer.self) private var freezer
    @Environment(Reclaimer.self) private var reclaimer
    @AppStorage("homeQuietMinutes") private var quietMinutes = 60
    @AppStorage("freezerTerminal") private var terminal = TerminalApp.installed[0]
    @Binding var expanded: Set<ProcessKit.Group>
    @State private var asking: Ask?
    /// Why a line could not be brought to the front.
    @State private var lost: String?

    /// Sessions waiting for the user to confirm that they may end.
    private struct Ask: Identifiable {
        let id = UUID()
        let name: String
        let sessions: [AgentSession]
    }

    private var places: [Place] {
        let sessions = snapshot.sessions.filter { !$0.shared && !$0.workerOnly }
        let limit = Double(quietMinutes) * 60
        func age(_ session: AgentSession) -> TimeInterval? {
            guard let claude = session.claude, claude.idle, let since = claude.since else { return nil }
            return max(0, updated.timeIntervalSince(since))
        }
        return snapshot.projects.filter { $0.id.path != nil }.map { project in
            let mine = sessions.filter { $0.project == project.id.path }
            let ages = mine.map(age)
            let quiet = ages.isEmpty || ages.contains(nil) ? nil : ages.compactMap { $0 }.min()
            return Place(project: project, sessions: mine, quiet: quiet,
                         due: mine.filter { (age($0) ?? 0) >= limit && $0.freezeBlock == nil })
        }
    }

    private func isQuiet(_ place: Place) -> Bool {
        guard let quiet = place.quiet else { return false }
        return quiet >= Double(quietMinutes) * 60 && !place.due.isEmpty
    }

    var body: some View {
        let places = places
        let quiet = places.filter(isQuiet).sorted { $0.project.bytes > $1.project.bytes }
        let busy = places.filter { !isQuiet($0) }
        let loose = snapshot.projects.filter { $0.id.path == nil }
        let ready = places.flatMap(\.due)
        let shadows = freezer.frozen
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header(ready)
                if !quiet.isEmpty { section("Quiet") { ForEach(quiet) { row($0, quiet: true) } } }
                if !busy.isEmpty { section("In use") { ForEach(busy) { row($0, quiet: false) } } }
                if !loose.isEmpty {
                    section("Not in a project") { ForEach(loose) { looseRow($0) } }
                }
                if !shadows.isEmpty {
                    section("Shadows", trailing: memoryLabel(shadows.reduce(0) { $0 + $1.bytes }) + " kept free") {
                        ForEach(shadows) { shadowRow($0) }
                    }
                }
                footer
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .alert("Could Not Go There", isPresented: Binding(get: { lost != nil }, set: { if !$0 { lost = nil } })) {
            Button("OK") {}
        } message: { Text(lost ?? "") }
        .alert(asking.map { "Rest \($0.name)?" } ?? "", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
               presenting: asking) { ask in
            Button(ask.sessions.count == 1 ? "Rest" : "Rest \(ask.sessions.count)") { freezer.freeze(ask.sessions) }
            Button("Cancel", role: .cancel) {}
        } message: { ask in
            Text((ask.sessions.count == 1 ? "The agent session ends and its conversation stays on disk, so it can be woken later. "
                    : "\(ask.sessions.count) agent sessions end and their conversations stay on disk, so they can be woken later. ")
                 + "Text typed but not sent, and any loop or timer in a session, is lost. Dev servers and other processes keep running."
                 + (ask.sessions.contains { $0.claude?.multiplexed == true } ? " Sessions in tmux close their pane." : ""))
        }
    }

    private func header(_ ready: [AgentSession]) -> some View {
        let bytes = ready.reduce(UInt64(0)) { $0 + $1.bytes }
        return HStack(alignment: .center, spacing: 16) {
            Button { ask(.mac) } label: { resourceIcon("Scout", size: 58) }
                .buttonStyle(.plain).accessibilityLabel("Ask Scout").help("Ask Scout about this Mac")
            VStack(alignment: .leading, spacing: 4) {
                Text(ready.isEmpty ? "Nothing quiet to rest" : "About \(memoryLabel(bytes)) can rest")
                    .font(.system(size: 28, weight: .bold)).monospacedDigit()
                Text(pressureLine + " Nothing is touched until you choose it.")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Picker("Quiet after", selection: $quietMinutes) {
                Text("15 min").tag(15)
                Text("1 hour").tag(60)
                Text("4 hours").tag(240)
                Text("1 day").tag(1440)
            }.fixedSize()
            Button("Make Room") { asking = Ask(name: "everything quiet", sessions: ready) }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(ready.isEmpty || freezer.unreadable)
        }
    }

    private var pressureLine: String {
        let state: String
        switch snapshot.pressure {
        case .critical: state = "Memory is very tight"
        case .elevated: state = "Memory is tight"
        case .normal: state = "Memory is fine"
        case .unknown: state = "Memory pressure is unknown"
        }
        guard let used = snapshot.used else { return state + "." }
        return state + ", with \(memoryLabel(used)) of \(memoryLabel(snapshot.total)) in use."
    }

    private func section(_ title: String, trailing: String? = nil, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline).foregroundStyle(.secondary)
                Spacer()
                if let trailing { Text(trailing).foregroundStyle(.secondary).monospacedDigit() }
            }.padding(.horizontal, 4)
            content()
        }
    }

    private func tile(_ name: String, _ color: Color) -> some View {
        Text(name.prefix(1).uppercased()).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
            .frame(width: 36, height: 36).background(color.gradient, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }

    private func row(_ place: Place, quiet: Bool) -> some View {
        let isOpen = expanded.contains(place.id)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { expanded.formSymmetricDifference([place.id]) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 12)
                        tile(place.id.name, placeColor(place.id))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(place.id.name).font(.system(size: 15, weight: .semibold))
                            Text(place.summary).font(.callout).foregroundStyle(.secondary)
                        }.lineLimit(1)
                        Spacer(minLength: 8)
                        Text(stateLabel(place)).font(.callout)
                            .foregroundStyle(quiet ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)).lineLimit(1)
                        Text(memoryLabel(place.project.bytes)).fontWeight(.semibold).monospacedDigit()
                            .frame(width: 74, alignment: .trailing)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(place.id.name), \(stateLabel(place)), \(memoryLabel(place.project.bytes))")
                .accessibilityHint(isOpen ? "Hides what is inside" : "Shows what is inside")
                scoutButton(place.project)
                restButton(place.due, name: place.id.name, prominent: quiet).frame(width: 112, alignment: .trailing)
            }.padding(.horizontal, 12).frame(minHeight: 60)
            if isOpen { inside(place) }
        }
        .card()
        .help(place.id.subtitle)
    }

    @ViewBuilder private func restButton(_ sessions: [AgentSession], name: String, prominent: Bool) -> some View {
        if sessions.isEmpty {
            Color.clear.frame(height: 1)
        } else {
            let label = "Rest " + memoryLabel(sessions.reduce(0) { $0 + $1.bytes })
            let count = sessions.count == 1 ? "1 idle agent session" : "\(sessions.count) idle agent sessions"
            if prominent {
                Button(label) { asking = Ask(name: name, sessions: sessions) }
                    .buttonStyle(.borderedProminent).disabled(freezer.unreadable).help("Rests \(count)")
            } else {
                Button(label) { asking = Ask(name: name, sessions: sessions) }
                    .buttonStyle(.bordered).disabled(freezer.unreadable).help("Rests \(count)")
            }
        }
    }

    private func stateLabel(_ place: Place) -> String {
        if place.working { return place.due.isEmpty ? "Agent working" : "Agent working, \(place.due.count) idle" }
        if let quiet = place.quiet { return "Quiet for " + span(quiet) }
        if place.sessions.isEmpty { return "No agent session" }
        return "Open"
    }

    private func inside(_ place: Place) -> some View {
        let commands = place.commands
        // Working sessions first, then the largest.
        let sessions = place.sessions.sorted {
            ($0.claude?.idle == false) != ($1.claude?.idle == false) ? $0.claude?.idle == false : $0.bytes > $1.bytes
        }
        let hidden = max(0, sessions.count - 8) + max(0, commands.count - 6)
        return VStack(spacing: 0) {
            ForEach(sessions.prefix(8)) { session in
                Divider().padding(.leading, 36)
                item(icon: "bubble.left.and.text.bubble.right", name: session.title, note: sessionNote(session),
                     bytes: session.bytes, pid: session.id.process.pid, node: place.node(session.id.process)) {
                    if session.freezeBlock == nil {
                        Button("Rest") { asking = Ask(name: session.title, sessions: [session]) }
                            .controlSize(.small).disabled(freezer.unreadable)
                    }
                }
            }
            ForEach(commands.prefix(6)) { node in
                Divider().padding(.leading, 36)
                item(icon: node.ports.isEmpty ? "terminal" : "server.rack", name: node.name,
                     note: node.ports.first.map { "Port \($0)" } ?? node.activity, bytes: node.bytes, pid: node.id.pid, node: node) {
                    Button("Put Aside…") { freezer.prepare(node) }.controlSize(.small).disabled(freezer.unreadable)
                }
            }
            Divider().padding(.leading, 36)
            HStack {
                Text(hidden > 0 ? "\(hidden) more not shown." : "")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if sessions.count > 8 { Button("All Agent Sessions") { open(.agents) }.buttonStyle(.link) }
                Button("All Processes in \(place.id.name)") { openProject(place.id) }.buttonStyle(.link)
            }.padding(.leading, 36).padding(.trailing, 12).frame(height: 38)
        }
    }

    private func sessionNote(_ session: AgentSession) -> String {
        if let block = session.freezeBlock { return "\(session.agent) · \(block)" }
        let age = session.claude?.since.map { max(0, updated.timeIntervalSince($0)) } ?? 0
        return "\(session.agent) · idle \(span(age))"
    }

    /// Brings the terminal tab or app that `pid` runs in to the front.
    private func go(_ pid: Int32, _ name: String) {
        Task {
            if let problem = await Jump.go(to: pid, titles: [name], terminal: terminal) { lost = "\(name): \(problem)" }
        }
    }

    /// `pid` is what clicking the line goes to. `node` is what End would stop. Stasis and what launched it get no End.
    private func item(icon: String, name: String, note: String, bytes: UInt64, pid: Int32, node: ProcessNode?,
                      @ViewBuilder action: () -> some View) -> some View {
        let endable = node.map { node in !Reclaim.own.contains(where: node.contains(pid:)) } ?? false
        let ending = node.map { reclaimer.ending[$0.id] != nil } ?? false
        return HStack(spacing: 10) {
            Button { go(pid, name) } label: {
                HStack(spacing: 10) {
                    Image(systemName: icon).foregroundStyle(.secondary).frame(width: 22)
                    Text(name).fontWeight(.medium).lineLimit(1)
                    Text(note).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName: "arrow.up.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    Spacer(minLength: 8)
                }.frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Go to the tab or app \(name) runs in")
            .accessibilityHint("Brings its terminal tab or app to the front")
            Text(memoryLabel(bytes)).foregroundStyle(.secondary).monospacedDigit().frame(width: 70, alignment: .trailing)
            HStack(spacing: 8) {
                if ending {
                    Text("Ending…").font(.callout).foregroundStyle(.secondary)
                } else {
                    if let node, endable {
                        Button("End…") { reclaimer.request = .end(node, force: false) }
                            .controlSize(.small)
                            .help(node.children.isEmpty ? "Ends this process. Nothing is saved for later."
                                  : "Ends this process and its children. Nothing is saved for later.")
                    }
                    action()
                }
            }.frame(width: 156, alignment: .trailing)
        }
        .padding(.leading, 36).padding(.trailing, 12).frame(minHeight: 40)
        .contextMenu {
            Button("Go to Its Tab or App") { go(pid, name) }
            if let node { Button("Ask Scout About \(name)…") { ask(.process(node)) } }
            if let node, endable {
                Divider()
                Button(node.children.isEmpty ? "End Process…" : "End Process Tree…") { reclaimer.request = .end(node, force: false) }
                Button(node.children.isEmpty ? "Force End…" : "Force End Tree…") { reclaimer.request = .end(node, force: true) }
            }
        }
    }

    /// Scout sees everything in the project at once, so the question does not have to name a process.
    private func scoutButton(_ project: Project) -> some View {
        Button { ask(.project(project)) } label: {
            Image(systemName: "questionmark.bubble").font(.system(size: 15)).foregroundStyle(.secondary)
                .frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Ask Scout about \(project.id.name)")
        .accessibilityLabel("Ask Scout about \(project.id.name)")
    }

    private func looseRow(_ project: Project) -> some View {
        HStack(spacing: 12) {
            Button { openProject(project.id) } label: {
                HStack(spacing: 12) {
                    Color.clear.frame(width: 12)
                    tile(project.id.name, .gray)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(project.id.name).font(.system(size: 15, weight: .semibold))
                        Text(project.id.subtitle).font(.callout).foregroundStyle(.secondary)
                    }.lineLimit(1)
                    Spacer(minLength: 8)
                    Text(memoryLabel(project.bytes)).fontWeight(.semibold).monospacedDigit()
                        .frame(width: 74, alignment: .trailing)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint("Opens its processes")
            scoutButton(project)
            Button { openProject(project.id) } label: {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 112, height: 30, alignment: .trailing).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHidden(true)
        }
        .padding(.horizontal, 12).frame(minHeight: 60).card()
    }

    private func shadowRow(_ item: Frozen) -> some View {
        let stopping = freezer.stopping[item.id] != nil
        return HStack(spacing: 12) {
            Color.clear.frame(width: 12)
            Text(item.title.prefix(1).uppercased()).font(.system(size: 16, weight: .bold)).foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.system(size: 15, weight: .semibold))
                Text((item.directory as NSString).abbreviatingWithTildeInPath + " · resting for " + span(updated.timeIntervalSince(item.frozen)))
                    .font(.callout).truncationMode(.middle)
            }.lineLimit(1).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(memoryLabel(item.bytes)).foregroundStyle(.secondary).monospacedDigit()
            SwiftUI.Group {
                if stopping {
                    Text("Stopping…").font(.callout).foregroundStyle(.secondary)
                } else if freezer.opening.contains(item.id) {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Wake") { freezer.resume(item, in: terminal) }
                        .help("Opens a \(terminal.rawValue) tab and continues where it stopped")
                }
            }.frame(width: 112, alignment: .trailing)
        }
        .padding(.horizontal, 12).frame(minHeight: 60)
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.16), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Text("Look closer").foregroundStyle(.secondary)
            Button("Agent Sessions") { open(.agents) }
            Button("Browser Tabs") { open(.chrome) }
            Button("History") { open(.timeline) }
            Button("Shadows in Detail") { open(.freezer) }
            Spacer()
            Text("Updated \(updated, format: .dateTime.hour().minute().second())")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }.buttonStyle(.link).padding(.horizontal, 4)
    }
}

func placeColor(_ group: ProcessKit.Group) -> Color {
    guard let path = group.path else { return .secondary }
    let palette: [Color] = [.purple, .teal, .orange, .blue, .pink]
    return palette[path.utf8.reduce(0) { $0 + Int($1) } % palette.count]
}
