import SwiftUI
import ProcessKit

struct AgentView: View {
    let sessions: [AgentSession]
    let updated: Date
    @FocusState private var searching: Bool
    @State private var filter = "All"
    @State private var query = ""
    @State private var expanded = Set<AgentSession.Key>()
    @State private var collapsed = Set<String>()
    /// Why a session's tab or app could not be shown.
    @State private var lost: String?
    @AppStorage("freezerTerminal") private var terminal = TerminalApp.installed[0]

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var visible: [AgentSession] {
        return sessions.filter { row in
            (filter == "All" || row.agent.hasPrefix(filter)) &&
            (term.isEmpty || row.agent.localizedCaseInsensitiveContains(term)
                || row.title.localizedCaseInsensitiveContains(term)
                || row.project.localizedCaseInsensitiveContains(term)
                || row.identifier.localizedCaseInsensitiveContains(term)
                || String(row.id.process.pid).contains(term)
                || row.members.contains { String($0.id.pid).contains(term) })
        }
    }

    var body: some View {
        // Keep the split view's minimum height independent of the session list.
        GeometryReader { bounds in
            dashboard
                .frame(width: bounds.size.width, height: bounds.size.height, alignment: .top)
        }
    }

    /// Laid out as Home is: one card for each project, and a line inside it for each session.
    private var dashboard: some View {
        let rows = visible
        let dedicated = rows.filter { !$0.shared }
        let groups = Dictionary(grouping: dedicated, by: \.project)
        let shared = rows.filter(\.shared)
        // By name, so a card does not move as its memory changes. Sessions with no project come last.
        let paths = groups.keys.sorted { a, b in
            a.isEmpty != b.isEmpty ? b.isEmpty : name(a).localizedCaseInsensitiveCompare(name(b)) == .orderedAscending
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header(dedicated)
                if sessions.isEmpty {
                    ContentUnavailableView("No agent sessions running", systemImage: "terminal",
                        description: Text("Running Claude Code processes and locally observable Codex sessions appear here."))
                        .frame(maxWidth: .infinity).padding(.top, 60)
                } else if rows.isEmpty {
                    ContentUnavailableView.search(text: term).frame(maxWidth: .infinity).padding(.top, 60)
                } else {
                    if !paths.isEmpty {
                        section("Projects", trailing: memoryLabel(dedicated.reduce(0) { $0 + $1.bytes })) {
                            ForEach(paths, id: \.self) { path in
                                card(path, title: name(path), detail: path.isEmpty ? nil : (path as NSString).abbreviatingWithTildeInPath,
                                     color: path.isEmpty ? .gray : placeColor(.project(path)), rows: groups[path] ?? [])
                            }
                        }
                    }
                    if !shared.isEmpty {
                        section("Shared") {
                            card("Shared infrastructure", title: "Shared infrastructure", detail: "Servers that several sessions use",
                                 color: .gray, rows: shared)
                        }
                    }
                }
                HStack(spacing: 14) {
                    Label("Read only", systemImage: "eye")
                    Text("Codex totals leave out shared servers")
                        .help("Shared means no separate worker was identified for the session.")
                    Spacer()
                    Text("Updated \(updated, format: .dateTime.hour().minute().second())").monospacedDigit()
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 24)
            .frame(maxWidth: .infinity)
            .remembersScroll()
        }
        .background {
            Button("Find") { searching = true }.keyboardShortcut("f").hidden()
        }
        .onChange(of: term) { collapsed.removeAll() }
        .onChange(of: filter) { collapsed.removeAll() }
        .alert("Could Not Go There", isPresented: Binding(get: { lost != nil }, set: { if !$0 { lost = nil } })) {
            Button("OK") {}
        } message: { Text(lost ?? "") }
    }

    private func name(_ path: String) -> String {
        path.isEmpty ? "Unknown project" : ProcessKit.Group.project(path).name
    }

    private func header(_ rows: [AgentSession]) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Agent Sessions").font(.system(size: 28, weight: .bold)).lineLimit(1)
                Text(subtitle(rows)).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
            Spacer(minLength: 12)
            Picker("Agent", selection: $filter) {
                ForEach(["All", "Codex", "Claude Code"], id: \.self) { Text($0) }
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("Name, project or PID", text: $query).textFieldStyle(.plain).focused($searching)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear filter")
                }
            }
            .padding(7).frame(width: 205)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        }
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

    /// Brings the terminal tab or app a session runs in to the front, as a line on Home does.
    private func go(_ row: AgentSession) {
        let name = row.title, pid = row.id.process.pid, terminal = terminal
        Task {
            if let problem = await Jump.go(to: pid, titles: [name], terminal: terminal) { lost = "\(name): \(problem)" }
        }
    }

    private func subtitle(_ rows: [AgentSession]) -> String {
        guard !rows.isEmpty else { return "Claude Code and Codex sessions running now" }
        var parts = ["\(rows.count) \(rows.count == 1 ? "session" : "sessions")"]
        let working = rows.filter { $0.claude?.idle == false }.count
        if working > 0 { parts.append("\(working) working") }
        parts.append(rows.allSatisfy { $0.members.isEmpty } ? "Shared memory" : memoryLabel(rows.reduce(0) { $0 + $1.bytes }))
        return parts.joined(separator: " · ")
    }

    /// Working, or how long every session here has been idle. Empty when the agents do not say.
    private func state(of rows: [AgentSession]) -> (text: String, quiet: Bool) {
        let working = rows.filter { $0.claude?.idle == false }.count
        if working > 0 { return (working == rows.count || rows.count == 1 ? "Agent working" : "\(working) of \(rows.count) working", false) }
        // A session that does not say whether it works, such as Codex, is left out of this.
        let ages = rows.compactMap(\.claude).map { $0.since.map { max(0, updated.timeIntervalSince($0)) } }
        guard !ages.isEmpty, !ages.contains(nil), let least = ages.compactMap({ $0 }).min() else { return ("", false) }
        return ("Quiet for " + ageLabel(max(60, least)), true)
    }

    /// A project and its sessions, as a card on Home.
    private func card(_ key: String, title: String, detail: String?, color: Color, rows: [AgentSession]) -> some View {
        let open = !collapsed.contains(key)
        let total = rows.reduce(UInt64(0)) { $0 + $1.bytes }
        let state = state(of: rows)
        let count = rows.count == 1 ? "1 agent session" : "\(rows.count) agent sessions"
        return VStack(spacing: 0) {
            Button {
                if open { collapsed.insert(key) } else { collapsed.remove(key) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 12)
                    placeTile(title, color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 15, weight: .semibold))
                        Text(([count] + (detail.map { [$0] } ?? [])).joined(separator: " · "))
                            .font(.callout).foregroundStyle(.secondary).truncationMode(.middle)
                    }.lineLimit(1)
                    Spacer(minLength: 8)
                    Text(state.text).font(.callout)
                        .foregroundStyle(state.quiet ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)).lineLimit(1)
                    Text(total == 0 && rows.allSatisfy(\.workerOnly) ? "Shared" : memoryLabel(total))
                        .fontWeight(.semibold).monospacedDigit().frame(width: 74, alignment: .trailing)
                }.padding(.horizontal, 12).frame(minHeight: 60).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(count)").accessibilityHint(open ? "Hides its sessions" : "Shows its sessions")
            if open {
                // A worker starting or stopping should not move a line under the pointer.
                ForEach(rows.sorted(by: AgentSession.displayOrder)) { line($0) }
            }
        }
        .card()
    }

    /// The agent, and whether the session works or how long it has been idle.
    private func note(_ row: AgentSession) -> String {
        if row.shared { return row.agent + " · shared" }
        if row.workerOnly { return row.agent + " · workers only" }
        guard let claude = row.claude else { return row.agent }
        if !claude.idle { return row.agent + " · working" }
        return row.agent + (claude.since.map { " · idle " + ageLabel(max(60, updated.timeIntervalSince($0))) } ?? " · idle")
    }

    /// One session, as a line inside a card on Home. Its own chevron shows the processes counted for it.
    private func line(_ row: AgentSession) -> some View {
        let open = expanded.contains(row.id)
        let toggle = { if open { expanded.remove(row.id) } else { expanded.insert(row.id) } }
        return VStack(alignment: .leading, spacing: 0) {
            Divider().padding(.leading, 36)
            HStack(spacing: 10) {
                Button(action: toggle) {
                    HStack(spacing: 10) {
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 14)
                        if row.agent.hasPrefix("Codex") {
                            resourceIcon("Codex", size: 20).frame(width: 22)
                        } else {
                            Image(systemName: "asterisk").foregroundStyle(.orange).frame(width: 22)
                        }
                        Text(row.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text(note(row)).font(.callout).lineLimit(1)
                            .foregroundStyle(row.claude?.idle == false ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    }.frame(maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(row.identifier)
                .accessibilityLabel(row.title).accessibilityHint(open ? "Hides its processes" : "Shows its processes")
                // The same arrow as a line on Home: where the session runs.
                Button { go(row) } label: {
                    Image(systemName: "arrow.up.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        .frame(width: 22, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Go to the tab or app \(row.title) runs in")
                .accessibilityLabel("Go to \(row.title)").accessibilityHint("Brings its terminal tab or app to the front")
                Spacer(minLength: 8)
                Text(row.cpu.map { String(format: "%.1f%%", $0) } ?? "").font(.callout).foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing).help("CPU")
                Text(row.members.isEmpty ? "Shared" : memoryLabel(row.bytes)).foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .trailing)
            }
            .monospacedDigit().padding(.horizontal, 12).frame(minHeight: 40).contentShape(Rectangle())
            // The rest of the line opens it too.
            .onTapGesture(perform: toggle)
            .contextMenu {
                Button("Go to Its Tab or App") { go(row) }
                Button(open ? "Hide Its Processes" : "Show Its Processes", action: toggle)
            }
            if open {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 3) {
                        if row.id.thread != nil { Text(row.identifier).textSelection(.enabled).fontDesign(.monospaced) }
                        if row.workerOnly { Text("Hosted by Codex server PID \(row.id.process.pid)") }
                        else if let date = row.launched { Text("PID \(row.id.process.pid) · Started \(date.formatted())") }
                    }.font(.caption).foregroundStyle(.secondary).padding(.bottom, 4)
                    // The processes counted for this session, under the figures of the line above.
                    ForEach(row.members.sorted { $0.id.pid < $1.id.pid }) { member in
                        HStack(spacing: 10) {
                            Text(member.name).lineLimit(1).truncationMode(.middle)
                            Text("PID \(member.id.pid)").font(.caption).foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Text(member.cpu.map { String(format: "%.1f%%", $0) } ?? "").foregroundStyle(.secondary)
                                .frame(width: 56, alignment: .trailing)
                            Text(memoryLabel(member.bytes)).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
                        }.font(.callout).monospacedDigit().frame(height: 26).help(member.path)
                    }
                }.padding(.leading, 68).padding(.trailing, 12).padding(.bottom, 10)
            }
        }
    }
}
