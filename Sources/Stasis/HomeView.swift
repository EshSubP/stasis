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
struct Place: Identifiable {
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

    /// What Clear on the project stops: everything except trees that hold Stasis or what launched it.
    var clearable: [ProcessNode] {
        project.processes.filter { node in !Reclaim.own.contains(where: node.contains(pid:)) }
    }

    /// The process tree rooted at this process, as the project lists it.
    func node(_ id: ProcessID) -> ProcessNode? {
        project.processes.lazy.flatMap(\.flattened).first { $0.id == id }
    }

    /// Every project folder in the snapshot. A session is due once it has been idle for `quietMinutes` and can be woken later.
    static func all(in snapshot: Snapshot, at now: Date, quietMinutes: Int) -> [Place] {
        let sessions = snapshot.sessions.filter { !$0.shared && !$0.workerOnly }
        let limit = Double(quietMinutes) * 60
        func age(_ session: AgentSession) -> TimeInterval? {
            guard let claude = session.claude, claude.idle, let since = claude.since else { return nil }
            return max(0, now.timeIntervalSince(since))
        }
        return snapshot.projects.filter { $0.id.path != nil }.map { project in
            let mine = sessions.filter { $0.project == project.id.path }
            let ages = mine.map(age)
            let quiet = ages.isEmpty || ages.contains(nil) ? nil : ages.compactMap { $0 }.min()
            return Place(project: project, sessions: mine, quiet: quiet,
                         due: mine.filter { (age($0) ?? 0) >= limit && $0.freezeBlock == nil })
        }
    }

    /// Every session here has been idle that long, and at least one of them can rest.
    func isQuiet(after quietMinutes: Int) -> Bool {
        guard let quiet else { return false }
        return quiet >= Double(quietMinutes) * 60 && !due.isEmpty
    }

    /// Opens the receipt for this project: every session that could rest, with the quiet ones ticked,
    /// and its commands unticked.
    @MainActor func propose(to freezer: Freezer) {
        let quiet = Set(due.map(\.id))
        let able = sessions.filter { $0.freezeBlock == nil }
            .sorted { quiet.contains($0.id) != quiet.contains($1.id) ? quiet.contains($0.id) : $0.bytes > $1.bytes }
        freezer.propose(id.name, project: id.path, sessions: able, picked: due, commands: Array(commands.prefix(8)),
                        held: sessions.count - able.count, staying: "everything else in \(id.name)")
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

/// One row in the main list: a project folder or an open app.
private enum Running: Identifiable {
    case place(Place), app(AppEntry)

    var id: String {
        switch self {
        case .place(let place): "project " + (place.id.path ?? place.id.name)
        case .app(let entry): "app " + entry.id
        }
    }

    var bytes: UInt64 {
        switch self {
        case .place(let place): place.project.bytes
        case .app(let entry): entry.app.bytes
        }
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
    /// For the browser's windows, which its extension reports.
    @Environment(MonitorModel.self) private var model
    @AppStorage("homeQuietMinutes") private var quietMinutes = 60
    @AppStorage("freezerTerminal") private var terminal = TerminalApp.installed[0]
    @Binding var expanded: Set<ProcessKit.Group>
    /// Projects that list every agent session, not only the largest few.
    @Binding var unfolded: Set<ProcessKit.Group>
    /// Apps whose processes are listed, by bundle path.
    @Binding var openApps: Set<String>
    /// Projects whose shadows are listed, by folder.
    @Binding var openShadows: Set<String>
    /// Scout is pleased for a few seconds after something is put to rest.
    @State private var cheering = false
    /// Why a line could not be brought to the front.
    @State private var lost: String?

    private var places: [Place] { Place.all(in: snapshot, at: updated, quietMinutes: quietMinutes) }

    private func isQuiet(_ place: Place) -> Bool { place.isQuiet(after: quietMinutes) }

    /// Projects and apps in one list, largest first.
    private func running(_ places: [Place], _ apps: [AppEntry]) -> [Running] {
        let rows: [Running] = places.map { .place($0) } + apps.map { .app($0) }
        return rows.sorted { a, b in a.bytes == b.bytes ? a.id < b.id : a.bytes > b.bytes }
    }

    var body: some View {
        let places = places
        let quiet = places.filter(isQuiet).sorted { $0.project.bytes > $1.project.bytes }
        // Apps someone opened sit in the same list as projects. Helpers and macOS stay in one row below.
        let apps = AppEntry.all(snapshot.projects.first { $0.id == .apps }?.processes ?? []).filter { $0.kind == .open }
        let busy = running(places.filter { !isQuiet($0) }, apps)
        let shownApps = apps.reduce(UInt64(0)) { $0 + $1.app.bytes }
        let loose = snapshot.projects.filter { $0.id.path == nil && ($0.id != .apps || $0.bytes > shownApps) }
        let ready = places.flatMap(\.due)
        let shadows = freezer.frozen
        let groups = ShadowGroup.all(shadows, projects: places.compactMap(\.id.path))
        ScrollViewReader { scroll in
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                let showShadows = { withAnimation { scroll.scrollTo("shadows", anchor: .top) } }
                VStack(alignment: .leading, spacing: 14) {
                    header(ready, shadows: shadows, show: showShadows)
                    if let outcome = freezer.outcome, updated.timeIntervalSince(outcome.at) < 180 {
                        let made = shadows.filter { outcome.items.contains($0.id) }
                        if !made.isEmpty { RestOutcome(outcome: outcome, made: made, used: snapshot.used, show: showShadows) }
                    }
                }
                if !quiet.isEmpty { section("Quiet") { ForEach(quiet) { row($0, quiet: true, shadows: groups) } } }
                if !busy.isEmpty {
                    section("In use") {
                        ForEach(busy) { running in
                            switch running {
                            case .place(let place): row(place, quiet: false, shadows: groups)
                            case .app(let entry): appRow(entry)
                            }
                        }
                    }
                }
                if !groups.isEmpty {
                    section("Shadows", trailing: memoryLabel(shadows.reduce(0) { $0 + $1.bytes }) + " kept free") {
                        ForEach(groups) { ShadowCard(group: $0, updated: updated, open: $openShadows) { open(.freezer) } }
                    }.id("shadows")
                }
                if !loose.isEmpty {
                    section("Everything else") {
                        ForEach(loose) { project in
                            if project.id == .apps, !apps.isEmpty {
                                looseRow(project, name: "Background apps", subtitle: "Helpers, menu bar apps and macOS",
                                         bytes: project.bytes - shownApps)
                            } else {
                                looseRow(project, name: project.id.name, subtitle: project.id.subtitle, bytes: project.bytes)
                            }
                        }
                    }
                }
                footer
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 24)
            .frame(maxWidth: .infinity)
            .remembersScroll()
        }
        }
        .alert("Could Not Go There", isPresented: Binding(get: { lost != nil }, set: { if !$0 { lost = nil } })) {
            Button("OK") {}
        } message: { Text(lost ?? "") }
    }

    /// Busy while something is being stopped, pleased just after, wide-eyed when memory is critical, and asleep when there is nothing to do.
    private func mood(resting: Bool) -> ScoutMood {
        if !freezer.stopping.isEmpty || !reclaimer.clearing.isEmpty { return .busy }
        if cheering { return .pleased }
        if snapshot.pressure == .critical { return .alert }
        return resting ? .calm : .asleep
    }

    private func header(_ ready: [AgentSession], shadows: [Frozen], show: @escaping () -> Void) -> some View {
        let bytes = ready.reduce(UInt64(0)) { $0 + $1.bytes }
        return HStack(alignment: .center, spacing: 16) {
            Button { ask(.mac) } label: { ScoutFigure(mood: mood(resting: !ready.isEmpty), size: 78) }
                .buttonStyle(ScoutPress()).accessibilityLabel("Ask Scout").help("Ask Scout anything about this Mac")
                .onChange(of: freezer.frozen.count) { old, new in
                    guard new > old else { return }
                    cheering = true
                    Task { try? await Task.sleep(for: .seconds(4)); cheering = false }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(ready.isEmpty ? "Nothing quiet to rest" : "About \(memoryLabel(bytes)) can rest")
                    .font(.system(size: 28, weight: .bold)).monospacedDigit()
                Text(pressureLine + " Nothing is touched until you choose it.")
                    .foregroundStyle(.secondary)
                if !shadows.isEmpty {
                    Button(action: show) {
                        Label((shadows.count == 1 ? "1 shadow resting" : "\(shadows.count) shadows resting")
                              + ", \(memoryLabel(shadows.reduce(0) { $0 + $1.bytes })) kept free", systemImage: "moon.zzz")
                    }
                    .buttonStyle(.link).padding(.top, 2).help("Scrolls to Shadows, where each one can wake")
                }
            }
            Spacer(minLength: 12)
            Picker("Quiet after", selection: $quietMinutes) {
                Text("15 min").tag(15)
                Text("1 hour").tag(60)
                Text("4 hours").tag(240)
                Text("1 day").tag(1440)
            }.fixedSize()
            Button("Make Room…") {
                freezer.propose("everything quiet", sessions: ready,
                                staying: "every working session, dev server and other process")
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(ready.isEmpty || freezer.unreadable)
            .help("Lists every agent session that has been idle this long, to rest the ones you tick")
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
            // Lazy, so a sample builds and lays out only the rows in view, not every project on a big account.
            LazyVStack(alignment: .leading, spacing: 8) { content() }
        }
    }

    private func tile(_ name: String, _ color: Color) -> some View { placeTile(name, color) }

    private func row(_ place: Place, quiet: Bool, shadows: [ShadowGroup]) -> some View {
        let isOpen = expanded.contains(place.id)
        let resting = shadows.first { $0.home == place.id.path }?.items ?? []
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { expanded.formSymmetricDifference([place.id]) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 12)
                        tile(place.id.name, placeColor(place.id))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(place.id.name).font(.system(size: 15, weight: .semibold))
                            Text(place.summary + (resting.isEmpty ? "" : " · \(resting.count) resting"))
                                .font(.callout).foregroundStyle(.secondary)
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
                HStack(spacing: 8) {
                    clearButton(place)
                    restButton(place, prominent: quiet)
                }.frame(width: 176, alignment: .trailing)
            }.padding(.horizontal, 12).frame(minHeight: 60)
            if isOpen { inside(place, resting: resting) }
        }
        .card()
        .help(place.id.subtitle)
    }

    /// Rest keeps a shadow to wake later. The receipt lists every session here that could rest, with the quiet ones ticked,
    /// and the project's commands unticked.
    @ViewBuilder private func restButton(_ place: Place, prominent: Bool) -> some View {
        let due = place.due
        if !due.isEmpty {
            let label = "Rest " + memoryLabel(due.reduce(0) { $0 + $1.bytes }) + "…"
            let help = (due.count == 1 ? "Rests 1 idle agent session. It ends and waits"
                        : "Rests \(due.count) idle agent sessions. They end and wait") + " under Shadows to wake later. You see what is kept and lost first."
            let action = { place.propose(to: freezer) }
            if prominent {
                Button(label, action: action).buttonStyle(.borderedProminent).disabled(freezer.unreadable).help(help)
            } else {
                Button(label, action: action).buttonStyle(.bordered).disabled(freezer.unreadable).help(help)
            }
        }
    }

    /// Clear stops everything in the project and keeps nothing.
    @ViewBuilder private func clearButton(_ place: Place) -> some View {
        let nodes = place.clearable
        if !nodes.isEmpty {
            Button("Clear…") {
                let sessions = place.sessions.filter { session in nodes.contains { $0.contains(pid: session.id.process.pid) } }
                reclaimer.request = .clearProject(name: place.id.name, nodes: nodes, sessions: sessions,
                                                  spared: nodes.count < place.project.processes.count)
            }
            .help("Stops everything running in \(place.id.name). Nothing is kept as a shadow.")
        }
    }

    private func stateLabel(_ place: Place) -> String {
        if place.working { return place.due.isEmpty ? "Agent working" : "Agent working, \(place.due.count) idle" }
        if let quiet = place.quiet { return "Quiet for " + span(quiet) }
        if place.sessions.isEmpty { return "No agent session" }
        return "Open"
    }

    private func inside(_ place: Place, resting: [Frozen]) -> some View {
        let commands = place.commands
        // Working sessions first, then the largest.
        let sessions = place.sessions.sorted {
            ($0.claude?.idle == false) != ($1.claude?.idle == false) ? $0.claude?.idle == false : $0.bytes > $1.bytes
        }
        let all = unfolded.contains(place.id)
        let shown = all ? sessions : Array(sessions.prefix(8))
        let hidden = sessions.count - shown.count + max(0, commands.count - 6)
        return VStack(spacing: 0) {
            ForEach(shown) { session in
                Divider().padding(.leading, 36)
                item(icon: "bubble.left.and.text.bubble.right", name: session.title, note: sessionNote(session),
                     bytes: session.bytes, pid: session.id.process.pid, node: place.node(session.id.process)) {
                    if session.freezeBlock == nil {
                        Button("Rest…") {
                            freezer.propose(session.title, project: place.id.path, sessions: [session],
                                            staying: "everything else in \(place.id.name)")
                        }
                        .controlSize(.small).disabled(freezer.unreadable)
                        .help("Ends this session. It waits under Shadows to wake later.")
                    }
                }
            }
            ForEach(commands.prefix(6)) { node in
                Divider().padding(.leading, 36)
                item(icon: node.ports.isEmpty ? "terminal" : "server.rack", name: node.name,
                     note: node.ports.first.map { "Port \($0)" } ?? node.activity, bytes: node.bytes, pid: node.id.pid, node: node) {
                    Button("Rest…") {
                        freezer.propose(node.name, project: place.id.path, sessions: [], commands: [node], pickCommands: true,
                                        staying: "everything else in \(place.id.name)")
                    }
                    .controlSize(.small).disabled(freezer.unreadable)
                    .help("Stops this command and keeps how to start it again under Shadows.")
                }
            }
            // What has already gone to rest from this project wakes from here too.
            ForEach(resting) { shadow in
                Divider().padding(.leading, 36)
                ShadowLine(item: shadow, updated: updated) { open(.freezer) }
            }
            Divider().padding(.leading, 36)
            HStack {
                Text(hidden > 0 ? "\(hidden) more not shown." : "")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if sessions.count > 8 {
                    Button(all ? "Fewer Agent Sessions" : "All \(sessions.count) Agent Sessions") {
                        unfolded.formSymmetricDifference([place.id])
                    }.buttonStyle(.link)
                }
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

    /// `pid` is what clicking the line goes to. `node` is what Clear would stop. Stasis and what launched it get no Clear.
    private func item(icon: String, name: String, note: String, bytes: UInt64, pid: Int32, node: ProcessNode?,
                      @ViewBuilder action: () -> some View) -> some View {
        let endable = node.map { node in !Reclaim.own.contains(where: node.contains(pid:)) } ?? false
        let clearing = node.map { reclaimer.clearing[$0.id] != nil } ?? false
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
                if clearing {
                    Text("Clearing…").font(.callout).foregroundStyle(.secondary)
                } else {
                    if let node, endable {
                        Button("Clear…") { reclaimer.request = .clear(node, force: false) }
                            .controlSize(.small)
                            .help(node.children.isEmpty ? "Stops this process. Nothing is kept as a shadow."
                                  : "Stops this process and its children. Nothing is kept as a shadow.")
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
                Button(node.children.isEmpty ? "Clear Process…" : "Clear Process Tree…") { reclaimer.request = .clear(node, force: false) }
                Button(node.children.isEmpty ? "Force Clear…" : "Force Clear Tree…") { reclaimer.request = .clear(node, force: true) }
            }
        }
    }

    /// Scout sees everything in the project at once, so the question does not have to name a process.
    private func scoutButton(_ project: Project) -> some View { scoutButton(project.id.name, .project(project)) }

    private func scoutButton(_ name: String, _ target: ScoutTarget) -> some View {
        Button { ask(target) } label: {
            Image(systemName: "questionmark.bubble").font(.system(size: 15)).foregroundStyle(.secondary)
                .frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Ask Scout about \(name)")
        .accessibilityLabel("Ask Scout about \(name)")
    }

    /// An open app, laid out like a project: open it for its processes, or clear it.
    private func appRow(_ entry: AppEntry) -> some View {
        let app = entry.app
        let isOpen = openApps.contains(app.id)
        let progress = reclaimer.progress(of: app, at: updated)
        let state = appState(entry, progress)
        let chrome = app.roots.contains(where: \.isChrome)
        // A browser is made of windows, and those are what rests. Each has a line inside, and Rest lists them all.
        let spots = chrome ? windows(entry) : []
        let tabs = spots.reduce(0) { $0 + $1.window.tabs.count }
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { openApps.formSymmetricDifference([app.id]) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 12)
                        Image(nsImage: AppIcons.icon(of: entry)).resizable().interpolation(.high)
                            .frame(width: 36, height: 36).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title).font(.system(size: 15, weight: .semibold))
                            Text(spots.isEmpty ? (app.count == 1 ? "1 process" : "\(app.count) processes")
                                 : (spots.count == 1 ? "1 window" : "\(spots.count) windows") + " · " + (tabs == 1 ? "1 tab" : "\(tabs) tabs"))
                                .font(.callout).foregroundStyle(.secondary)
                        }.lineLimit(1)
                        Spacer(minLength: 8)
                        Text(state).font(.callout).foregroundStyle(progress == .stuck ? Color.orange : Color.secondary).lineLimit(1)
                        Text(memoryLabel(app.bytes)).fontWeight(.semibold).monospacedDigit()
                            .frame(width: 74, alignment: .trailing)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(entry.title), \(state), \(memoryLabel(app.bytes))")
                .accessibilityHint(isOpen ? "Hides what is inside" : "Shows what is inside")
                if let node = app.main.first ?? app.roots.first { scoutButton(entry.title, .process(node)) }
                HStack(spacing: 8) {
                    // With no window to rest, as when its extension is not set up, the way to its tabs stays here.
                    if chrome, spots.isEmpty {
                        Button("Tabs") { open(.chrome) }
                            .help("Lists Chrome's tabs and windows by memory, where you can unload the ones you pick")
                    }
                    if entry.own {
                        EmptyView()
                    } else if progress == .quitting {
                        Text("Clearing…").font(.callout).foregroundStyle(.secondary)
                    } else if progress == .stuck {
                        Button("Force Clear…") { reclaimer.request = .force(app, title: entry.title) }
                            .help("Ends \(entry.title) at once. Unsaved changes are lost.")
                    } else {
                        Button("Clear…") { reclaimer.request = .clearApp(app, title: entry.title) }
                            .help("Asks \(entry.title) to close, so it can save first. Nothing is kept as a shadow.")
                        if chrome {
                            if !spots.isEmpty {
                                Button("Rest…") { rest(spots) }.disabled(freezer.unreadable)
                                    .help("Lists \(entry.title)'s windows to rest, with the ones not looked at for a while ticked. Nothing stops until you confirm.")
                            }
                        } else {
                            Button("Rest…") { freezer.propose(app: app, title: entry.title, terminal: entry.isTerminal) }
                                .disabled(freezer.unreadable)
                                .help("Asks \(entry.title) to close, so it can save first, and keeps a place on the shelf that opens it again.")
                        }
                    }
                }.frame(width: 176, alignment: .trailing)
            }.padding(.horizontal, 12).frame(minHeight: 60)
            if isOpen { inside(entry) }
        }
        .card()
        .help(entry.own ? app.id + "\nStasis runs from here, so it stays open." : app.id)
        .contextMenu {
            if chrome { Button("Chrome Tabs") { open(.chrome) } }
            if !entry.own, progress == nil {
                if !chrome {
                    Button("Rest \(entry.title)…") { freezer.propose(app: app, title: entry.title, terminal: entry.isTerminal) }.disabled(freezer.unreadable)
                } else if !spots.isEmpty {
                    Button("Rest Windows…") { rest(spots) }.disabled(freezer.unreadable)
                }
                Button("Clear \(entry.title)…") { reclaimer.request = .clearApp(app, title: entry.title) }
            }
        }
    }

    /// The open windows of a browser, as its extension reports them, the largest first. Empty for any other app,
    /// and for a browser whose extension is not set up.
    private func windows(_ entry: AppEntry) -> [Spot] {
        guard let node = entry.app.roots.first(where: \.isChrome) else { return [] }
        return Spot.all(entry, node, feed: model.tabFeed, at: updated, quietAfter: Double(quietMinutes) * 60)
            .sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    }

    /// Opens the receipt for a browser's windows. One window is the only line. Several are all listed, with the
    /// quiet ones ticked, so nothing rests that was not looked at and chosen.
    private func rest(_ spots: [Spot]) {
        let able = spots.filter(\.able)
        guard let first = able.first else {
            let name = spots.first?.entry.title ?? "The browser"
            freezer.problem = "\(name)'s windows are in profiles that run an older Stasis Tab Map, which can go to a window but not rest one. "
                + "Quit and reopen \(name) once, or reload the extension at chrome://extensions in each profile."
            return
        }
        if spots.count == 1 {
            freezer.propose(windows: [first.line], others: first.others)
        } else {
            freezer.propose(windows: able.map(\.line), picked: able.filter { $0.quiet != nil }.map(\.line), others: spots.count - able.count)
        }
    }

    /// Brings a browser window forward as it is, as a click on it in the Dock would.
    private func go(_ spot: Spot) {
        let pid = spot.browser.id.pid
        guard model.tabFeed.front(window: spot.window.chromeID, browser: pid) else {
            lost = "“\(spot.title)” is no longer listed by \(spot.entry.title). It may have closed."
            return
        }
        // The browser comes to the front once the window is the one it will show.
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            NSRunningApplication(processIdentifier: pid)?.activate()
        }
    }

    /// One window of a browser, by the page showing in it: click to go to it, or rest it from here.
    private func windowLine(_ spot: Spot) -> some View {
        // How long it has gone unlooked at comes before its sites, which are what gets cut short on a narrow line.
        let hosts = spot.window.hosts, count = spot.window.tabs.count
        let note = ([count == 1 ? "1 tab" : "\(count) tabs"] + (spot.quiet.map { ["quiet for " + span($0)] } ?? [])
            + (hosts.isEmpty ? [] : [hosts.prefix(2).joined(separator: ", ") + (hosts.count > 2 ? " +\(hosts.count - 2)" : "")])).joined(separator: " · ")
        return HStack(spacing: 10) {
            Button { go(spot) } label: {
                HStack(spacing: 10) {
                    WindowIcon(page: model.tabFeed.icon(spot.window.front?.icon), app: spot.entry.running?.icon ?? AppIcons.icon(spot.entry.id), size: 22)
                        .frame(width: 22).accessibilityHidden(true)
                    Text(spot.title).fontWeight(.medium).lineLimit(1)
                    Text(note).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName: "arrow.up.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    Spacer(minLength: 8)
                }.frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Go to this window in \(spot.entry.title)")
            .accessibilityLabel("\(spot.title), \(note)").accessibilityHint("Brings the window to the front")
            Text(memoryLabel(spot.bytes)).foregroundStyle(.secondary).monospacedDigit().frame(width: 70, alignment: .trailing)
            Button("Rest…") { rest([spot]) }
                .controlSize(.small).disabled(freezer.unreadable)
                .help(Freezer.closesWindows ? "Writes down this window's tabs and closes it. It waits under Shadows, and Wake builds it again. You see what is kept and lost first."
                      : "Unloads every tab in this window and tucks it away, minimised. You see what is kept and lost first.")
                .frame(width: 156, alignment: .trailing)
        }
        .padding(.leading, 36).padding(.trailing, 12).frame(minHeight: 40)
        .contextMenu {
            Button("Go to This Window") { go(spot) }
            Button("Rest This Window…") { rest([spot]) }.disabled(freezer.unreadable)
        }
    }

    private func appState(_ entry: AppEntry, _ progress: Reclaimer.Progress?) -> String {
        if progress == .stuck { return "Still open, may be asking to save" }
        if progress == .quitting { return "Closing" }
        if entry.front { return "In front" }
        if let pid = entry.running?.processIdentifier, let used = reclaimer.lastUsed[pid], updated.timeIntervalSince(used) >= 60 {
            return "Used " + span(updated.timeIntervalSince(used)) + " ago"
        }
        return entry.running?.isHidden == true ? "Hidden" : "Open"
    }

    /// The app's process trees, largest first. An app that is one tree lists what that tree holds.
    private func inside(_ entry: AppEntry) -> some View {
        let roots = entry.app.roots
        let nodes = roots.count == 1 && !roots[0].children.isEmpty
            ? roots[0].children.sorted { $0.bytes == $1.bytes ? $0.id.pid < $1.id.pid : $0.bytes > $1.bytes } : roots
        // A browser lists its windows, which are what a person knows it by. Its processes are under All Applications.
        let spots = windows(entry)
        return VStack(spacing: 0) {
            ForEach(spots.prefix(12), id: \.id) { spot in
                Divider().padding(.leading, 36)
                windowLine(spot)
            }
            ForEach(spots.isEmpty ? Array(nodes.prefix(8)) : []) { node in
                Divider().padding(.leading, 36)
                item(icon: node.ports.isEmpty ? "gearshape" : "server.rack", name: node.name, note: node.activity,
                     bytes: node.bytes, pid: node.id.pid, node: node) { EmptyView() }
            }
            Divider().padding(.leading, 36)
            HStack {
                Text(!spots.isEmpty ? (spots.count > 12 ? "\(spots.count - 12) more windows not shown." : "")
                     : nodes.count > 8 ? "\(nodes.count - 8) more not shown." : "").font(.callout).foregroundStyle(.secondary)
                Spacer()
                if entry.app.roots.contains(where: \.isChrome) { Button("Chrome Tabs") { open(.chrome) }.buttonStyle(.link) }
                Button("All Applications") { openProject(.apps) }.buttonStyle(.link)
            }.padding(.leading, 36).padding(.trailing, 12).frame(height: 38)
        }
    }

    private func looseRow(_ project: Project, name: String, subtitle: String, bytes: UInt64) -> some View {
        HStack(spacing: 12) {
            Button { openProject(project.id) } label: {
                HStack(spacing: 12) {
                    Color.clear.frame(width: 12)
                    tile(name, .gray)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.system(size: 15, weight: .semibold))
                        Text(subtitle).font(.callout).foregroundStyle(.secondary)
                    }.lineLimit(1)
                    Spacer(minLength: 8)
                    Text(memoryLabel(bytes)).fontWeight(.semibold).monospacedDigit()
                        .frame(width: 74, alignment: .trailing)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint("Opens its processes")
            scoutButton(project)
            Button { openProject(project.id) } label: {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 176, height: 30, alignment: .trailing).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHidden(true)
        }
        .padding(.horizontal, 12).frame(minHeight: 60).card()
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

/// The square with a project's first letter, as Home and Agent Sessions show it.
func placeTile(_ name: String, _ color: Color) -> some View {
    Text(name.prefix(1).uppercased()).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
        .frame(width: 36, height: 36).background(color.gradient, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
}

func placeColor(_ group: ProcessKit.Group) -> Color {
    guard let path = group.path else { return .secondary }
    let palette: [Color] = [.purple, .teal, .orange, .blue, .pink]
    return palette[path.utf8.reduce(0) { $0 + Int($1) } % palette.count]
}
