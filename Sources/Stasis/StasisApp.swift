import SwiftUI
import ProcessKit
import Charts
#if STASIS_TERMINAL
import ScoutTerminal
#endif

@main
struct StasisApp: App {
    @NSApplicationDelegateAdaptor(CompanionController.self) private var companion
    @AppStorage("appearance") private var appearance = Appearance.system
    var body: some Scene {
        Window("Stasis", id: "monitor") {
            MonitorWindow(controller: companion, model: companion.model)
                .frame(minWidth: 830, minHeight: 500)
        }
        .defaultSize(width: 1030, height: 680)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .windowArrangement) {
                Button("Show Menu Bar Companion") { companion.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
            CommandGroup(before: .sidebar) {
                Picker("Appearance", selection: Binding(get: { appearance }, set: { appearance = $0; $0.apply() })) {
                    ForEach(Appearance.allCases) { Text($0.rawValue).tag($0) }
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
    private var panel: Panel {
        get { model.panel }
        nonmutating set { model.panel = newValue }
    }
    @FocusState private var searching: Bool

    private var projects: [Project] { snapshot?.projects ?? [] }
    private var selected: Project? { projects.first { $0.id == selection } }
    private var filter: String { model.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        @Bindable var library = model.scout
        @Bindable var freezer = model.freezer
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    resourceIcon("Stasis", size: 40)
                    Text("Stasis").font(.title2.bold())
                }.padding()
                panelButton(.home, "Home", "house")
                panelButton(.overview, "System Overview", "chart.bar.xaxis")
                panelButton(.timeline, "Resource History", "clock.arrow.circlepath")
                panelButton(.scout, "Scout", "book.closed")
                panelButton(.agents, "Agent Sessions", "terminal")
                panelButton(.freezer, "Freezer", "snowflake")
                panelButton(.chrome, "Chrome Tabs", "globe")
                List(selection: Binding(get: { panel == .processes ? selection : nil }, set: { value in
                    if let value { selection = value; panel = .processes }
                })) {
                    ForEach([true, false], id: \.self) { isProject in
                        let groups = projects.filter { ($0.id.path != nil) == isProject }
                        if !groups.isEmpty {
                            Section(isProject ? "Projects" : "On this Mac") {
                                ForEach(groups) { project in
                                    HStack {
                                        Image(systemName: symbol(project.id))
                                            .foregroundStyle(color(project.id))
                                        Text(project.id.name).lineLimit(1)
                                        Spacer()
                                        Text(memoryLabel(project.bytes))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 4)
                                    .tag(project.id)
                                    .help(project.id.subtitle)
                                }
                            }
                        }
                    }
                }.listStyle(.sidebar)
                Divider()
                if let snapshot {
                    MemoryPanel(snapshot: snapshot, history: model.history).padding()
                }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 245, max: 360)
            .alert("Freezer", isPresented: Binding(get: { freezer.problem != nil }, set: { if !$0 { freezer.problem = nil } })) {
                Button("OK") {}
            } message: { Text(freezer.problem ?? "") }
        } detail: {
            SwiftUI.Group {
            if panel == .home {
                if let snapshot {
                    HomeView(snapshot: snapshot, updated: updated, open: { panel = $0 }, openProject: { project in
                        selection = project
                        panel = .processes
                    }, ask: { model.ask(about: $0) }, expanded: $model.homeExpanded)
                } else {
                    ProgressView("Reading system usage…")
                }
            } else if panel == .overview {
                if let snapshot {
                    OverviewView(snapshot: snapshot, updated: updated) { project in
                        selection = project
                        panel = .processes
                    }
                } else {
                    ProgressView("Reading system usage…")
                }
            } else if panel == .timeline, let snapshot {
                HistoryView(monitor: model.monitor, snapshot: snapshot)
            } else if panel == .scout {
                #if STASIS_TERMINAL
                GeometryReader { bounds in
                    VStack(spacing: 8) {
                        Picker("Scout", selection: $model.showingTerminal) {
                            Text("Software").tag(false)
                            Text(model.terminal.running ? "Terminal •" : "Terminal").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 225).padding(.top, 8)
                        if model.showingTerminal {
                            AgentTerminal(session: model.terminal, snapshot: snapshot)
                        } else {
                            ScoutView(projects: projects)
                        }
                    }.frame(width: bounds.size.width, height: bounds.size.height, alignment: .top)
                }
                #else
                ScoutView(projects: projects)
                #endif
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Glass().ignoresSafeArea())
        }
        .sheet(item: $library.editor) { ScoutEditor(item: $0, model: model) }
        .sheet(item: $freezer.draft) { FreezeSheet(draft: $0, freezer: freezer) }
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
        .onAppear {
            let action = openWindow
            controller.showMonitor = { action(id: "monitor") }
            Appearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "")?.apply()
            model.setMainVisible(true)
        }
        .onDisappear {
            model.setMainVisible(false)
            #if STASIS_TERMINAL
            model.terminal.stop()
            #endif
        }
    }

    private func panelButton(_ destination: Panel, _ title: String, _ icon: String) -> some View {
        Button { panel = destination } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                if panel == destination { Image(systemName: "checkmark") }
            }.padding(8).contentShape(Rectangle())
                .background(panel == destination ? Color.accentColor.opacity(0.18) : .clear,
                            in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).padding(.horizontal, 10).padding(.bottom, 6)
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
                        }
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
                Label("Right-click a process to end it", systemImage: "xmark.circle")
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

    private func color(_ group: ProcessKit.Group) -> Color {
        guard let path = group.path else { return .secondary }
        let palette: [Color] = [.purple, .teal, .orange, .blue, .pink]
        return palette[path.utf8.reduce(0) { $0 + Int($1) } % palette.count]
    }
}

private struct MemoryPanel: View {
    let snapshot: Snapshot
    let history: [Double]

    private var tint: Color { snapshot.pressure.tint }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Memory pressure").foregroundStyle(.secondary)
            HStack {
                Circle().fill(tint).frame(width: 9, height: 9)
                Text(snapshot.pressure.title)
            }
            if let used = snapshot.used {
                Chart(history.indices, id: \.self) { i in
                    AreaMark(x: .value("Sample", i), y: .value("Used", history[i]))
                        .foregroundStyle(LinearGradient(colors: [tint.opacity(0.35), .clear],
                                                        startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Sample", i), y: .value("Used", history[i]))
                        .foregroundStyle(tint).lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                .chartYScale(domain: 0...Double(snapshot.total))
                .chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 45)
                .help("Estimated system memory used over the last 60 samples")
                Text("\(memoryLabel(used)) of \(memoryLabel(snapshot.total)) used")
                    .foregroundStyle(.secondary)
            }
        }.font(.callout)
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
