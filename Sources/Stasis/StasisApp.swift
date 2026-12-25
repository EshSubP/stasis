import SwiftUI
import ProcessKit

@main
struct StasisApp: App {
    @NSApplicationDelegateAdaptor(CompanionController.self) private var companion
    @AppStorage("appearance") private var appearance = Appearance.system
    @AppStorage("scoutColour") private var scoutColour = ScoutColour.blue
    var body: some Scene {
        Window("Stasis", id: "monitor") {
            MonitorWindow(controller: companion, model: companion.model)
                .frame(minWidth: 720, minHeight: 500)
        }
        .defaultSize(width: 960, height: 680)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .windowArrangement) {
                Button("Ask Scout") { companion.model.ask() }.keyboardShortcut("k")
                Button("Show Menu Bar Companion") { companion.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Button("Show or Hide Shelf") { companion.toggleShelf() }
                    .keyboardShortcut("s", modifiers: [.command, .option])
                Button("Search Stasis…") { companion.surfaces.showLauncher() }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Where Stasis Shows Up…") { companion.surfaces.showSettings() }.keyboardShortcut(",")
            }
            CommandGroup(before: .sidebar) {
                Picker("Appearance", selection: Binding(get: { appearance }, set: { appearance = $0; $0.apply() })) {
                    ForEach(Appearance.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Scout Colour", selection: $scoutColour) {
                    ForEach(ScoutColour.allCases) { Text($0.rawValue).tag($0) }
                }
                Divider()
            }
        }
    }
}

private struct MonitorWindow: View {
    let controller: CompanionController
    @Bindable var model: MonitorModel
    @Environment(\.openWindow) private var openWindow
    private var snapshot: Snapshot? { model.snapshot }
    private var updated: Date { model.updated }
    private var selection: ProcessKit.Group? {
        get { model.selection }
        nonmutating set { model.selection = newValue }
    }
    private var panel: Panel { model.panel }
    @FocusState private var searching: Bool

    private var projects: [Project] { snapshot?.projects ?? [] }
    private var selected: Project? { projects.first { $0.id == selection } }
    private var filter: String { model.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        @Bindable var library = model.scout
        @Bindable var freezer = model.freezer
        GeometryReader { window in
            // The title bar is hidden. Its strip holds the window buttons above the rail, and Back above the screen.
            let top = window.safeAreaInsets.top
            HStack(spacing: 0) {
                rail.padding(.top, top + 6)
                    .background(Color.primary.opacity(0.035))
                    .overlay(alignment: .trailing) { Color.primary.opacity(0.09).frame(width: 1) }
                VStack(spacing: 0) {
                    strip.frame(height: max(top, 28))
                    screen.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .ignoresSafeArea(edges: .top)
        }
        .background(Glass().ignoresSafeArea())
        .alert("Shadows", isPresented: Binding(get: { freezer.problem != nil }, set: { if !$0 { freezer.problem = nil } })) {
            Button("OK") {}
        } message: { Text(freezer.problem ?? "") }
        .sheet(item: $library.editor) { ScoutEditor(item: $0, model: model) }
        .sheet(item: $freezer.plan) { RestReceipt(plan: $0, freezer: freezer, used: snapshot?.used, updated: updated) }
        .alert(model.reclaimer.request?.title ?? "", isPresented: Binding(
            get: { model.reclaimer.request != nil }, set: { if !$0 { model.reclaimer.request = nil } }
        ), presenting: model.reclaimer.request) { request in
            Button(request.action, role: .destructive) { model.reclaimer.perform(request) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(request.message)
        }
        .environment(model.scout)
        .environment(model.reclaimer)
        .environment(model.freezer)
        .environment(model)
        .onAppear {
            let action = openWindow
            controller.showMonitor = { action(id: "monitor") }
            Appearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "")?.apply()
            model.setMainVisible(true)
            controller.surfaces.mainWindowChanged()
        }
        .onDisappear {
            model.setMainVisible(false)
            controller.surfaces.mainWindowChanged()
        }
    }

    /// The few places to start from, as icons down the window's leading edge.
    private var rail: some View {
        // A screen reached from another keeps its starting place lit.
        let root = model.trail.first?.panel ?? panel
        return VStack(spacing: 5) {
            resourceIcon("Stasis", size: 30).padding(.bottom, 9).accessibilityHidden(true)
            ForEach(Panel.rail, id: \.self) { place in
                RailButton(title: place.title, icon: place.icon, chosen: root == place) { model.show(place) }
            }
            Spacer(minLength: 8)
            Button { model.ask() } label: { ScoutFigure(size: 32, lively: false).frame(width: 40, height: 36) }
                .buttonStyle(ScoutPress()).accessibilityLabel("Ask Scout").help("Ask Scout anything about this Mac (⌘K)")
            if let snapshot {
                Button { model.show(.overview) } label: { MemoryRing(snapshot: snapshot) }
                    .buttonStyle(.plain).padding(.top, 4)
            }
        }
        // Wide enough to hold the window's three buttons.
        .padding(.bottom, 14).frame(width: 72)
    }

    /// Back, in the hidden title bar's strip. The process list also names its project there, to change it.
    private var strip: some View {
        HStack(spacing: 6) {
            if let stop = model.behind {
                let name = stop.panel == .processes ? stop.project?.name ?? stop.panel.title : stop.panel.title
                StripButton(help: "Back to \(name)") { model.back() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    Text(name).lineLimit(1)
                }
                .keyboardShortcut("[")
            }
            if panel == .processes, projects.count > 1, let selected {
                Text("/").foregroundStyle(.quaternary)
                Menu {
                    ForEach([true, false], id: \.self) { isProject in
                        let groups = projects.filter { ($0.id.path != nil) == isProject }
                        if !groups.isEmpty {
                            Section(isProject ? "Projects" : "On this Mac") {
                                ForEach(groups) { project in
                                    Toggle(isOn: Binding(get: { project.id == selected.id }, set: { _ in selection = project.id })) {
                                        Label(project.id.name, systemImage: symbol(project.id))
                                        Text(memoryLabel(project.bytes))
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Text(selected.id.name).lineLimit(1)
                }
                .menuStyle(.borderlessButton).fixedSize()
                .help("Shows the processes of another project")
                .accessibilityLabel("Project")
            }
            Spacer(minLength: 0)
        }
        // Back's arrow lines up with the titles below it.
        .font(.callout).padding(.leading, 17).padding(.trailing, 16)
    }

    /// The screen in view.
    @ViewBuilder private var screen: some View {
        if panel == .home {
            if let snapshot {
                HomeView(snapshot: snapshot, updated: updated, open: { model.open($0) }, openProject: { model.open(.processes, project: $0) },
                     ask: { model.ask($0) }, expanded: $model.homeExpanded, unfolded: $model.homeUnfolded, openApps: $model.homeApps,
                         openShadows: $model.homeShadows)
            } else {
                ProgressView("Reading system usage…")
            }
        } else if panel == .overview {
            if let snapshot {
                OverviewView(snapshot: snapshot, updated: updated, memory: model.history, cpu: model.cpuHistory,
                             swap: model.swapHistory, open: { model.open($0) }) { model.open(.processes, project: $0) }
            } else {
                ProgressView("Reading system usage…")
            }
        } else if panel == .timeline, let snapshot {
            HistoryView(monitor: model.monitor, snapshot: snapshot)
        } else if panel == .agents {
            AgentView(sessions: snapshot?.sessions ?? [], updated: updated)
        } else if panel == .freezer {
            FreezerView(sessions: snapshot?.sessions ?? [], updated: updated)
        } else if panel == .chrome {
            TabMemoryView(browsers: projects.flatMap(\.processes).filter(\.isChrome),
                          feed: model.tabFeed, updated: updated)
        } else if let selected, selected.id == .apps {
            ApplicationsView(roots: selected.processes, updated: updated, expanded: $model.expanded)
        } else {
            processDetail
        }
    }

    private var processDetail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(selected?.id.name ?? "Processes").font(.largeTitle.bold()).lineLimit(1)
                    Text(selected?.id.subtitle ?? "Current user").foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField("Filter processes", text: $model.query).textFieldStyle(.plain)
                        .focused($searching)
                    if !model.query.isEmpty {
                        Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear filter")
                    }
                }
                .padding(7).frame(width: 205)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }.padding(.bottom, 22)
            HStack(spacing: 12) {
                Text("Process").frame(maxWidth: .infinity, alignment: .leading)
                Text("Activity").frame(width: 132, alignment: .leading)
                Text("CPU").frame(width: 68, alignment: .trailing)
                Text("Memory").frame(width: 86, alignment: .trailing)
            }.font(.subheadline).foregroundStyle(.secondary).padding(.bottom, 9)
            Divider()
            if let selected {
                let rows = selected.processes.filter { $0.matches(filter) }
                if rows.isEmpty {
                    ContentUnavailableView.search(text: filter)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { node in
                                ProcessRow(node: node, depth: 0, query: filter, expanded: $model.expanded)
                                Divider()
                            }
                        }.remembersScroll()
                    }.id(selected.id)
                }
            } else if snapshot == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("No processes visible", systemImage: "cpu",
                                       description: Text("Checking again every two seconds."))
            }
            Divider()
            HStack {
                Label("Right-click a process to clear it", systemImage: "xmark.circle")
                Spacer()
                Text("Totals include children")
                Spacer()
                if snapshot != nil {
                    Text("Updated \(updated, format: .dateTime.hour().minute().second())")
                        .monospacedDigit()
                }
            }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 15)
        }.padding(.horizontal, 24).padding(.top, 12)
        .background {
            Button("Find") { searching = true }.keyboardShortcut("f").hidden()
        }
    }

    private func symbol(_ group: ProcessKit.Group) -> String {
        switch group {
        case .project: "folder.fill"
        case .tools: "terminal"
        case .apps: "square.grid.2x2"
        case .other: "gearshape"
        }
    }
}

/// One place on the rail.
private struct RailButton: View {
    let title: String
    let icon: String
    let chosen: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).symbolVariant(chosen ? .fill : .none)
                .font(.system(size: 16, weight: chosen ? .semibold : .regular))
                .foregroundStyle(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 40, height: 34)
                .background(chosen ? Color.accentColor.opacity(0.16) : Color.primary.opacity(hovered ? 0.07 : 0),
                            in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .help(title).accessibilityLabel(title).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// A quiet text button for the strip above a screen.
private struct StripButton<Content: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder let label: Content
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) { label }
                .foregroundStyle(hovered ? .primary : .secondary)
                .padding(.horizontal, 7).frame(height: 22)
                .background(Color.primary.opacity(hovered ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }.help(help)
    }
}

/// How much memory is in use, in the colour of the pressure macOS reports.
private struct MemoryRing: View {
    let snapshot: Snapshot

    var body: some View {
        let part = snapshot.used.map { min(1, Double($0) / Double(max(snapshot.total, 1))) } ?? 0
        let used = snapshot.used.map { "\(memoryLabel($0)) of \(memoryLabel(snapshot.total)) used" } ?? "Memory use is unknown"
        ZStack {
            Circle().stroke(Color.primary.opacity(0.1), lineWidth: 3)
            Circle().trim(from: 0, to: part).stroke(snapshot.pressure.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(snapshot.usedPercent.map(String.init) ?? "–").font(.system(size: 10, weight: .semibold)).monospacedDigit()
        }
        .frame(width: 30, height: 30).padding(5).contentShape(Rectangle())
        .help("Memory pressure \(snapshot.pressure.title.lowercased()), \(used). Opens System Overview.")
        .accessibilityElement().accessibilityLabel("Memory pressure \(snapshot.pressure.title), \(used)")
        .accessibilityHint("Opens System Overview")
    }
}

extension Panel {
    /// The places the rail lists, in order.
    static let rail: [Panel] = [.home, .overview, .timeline, .agents, .freezer]

    var title: String {
        switch self {
        case .home: "Home"
        case .overview: "System Overview"
        case .timeline: "Resource History"
        case .processes: "Processes"
        case .chrome: "Chrome Tabs"
        case .agents: "Agent Sessions"
        case .freezer: "Shadows"
        }
    }

    var icon: String {
        switch self {
        case .home: "house"
        case .overview: "chart.bar.xaxis"
        case .timeline: "clock.arrow.circlepath"
        case .processes: "cpu"
        case .chrome: "globe"
        case .agents: "terminal"
        case .freezer: "moon.zzz"
        }
    }
}

extension Pressure {
    var tint: Color {
        switch self {
        case .normal: .green
        case .elevated: .orange
        case .critical: .red
        case .unknown: .secondary
        }
    }
}
