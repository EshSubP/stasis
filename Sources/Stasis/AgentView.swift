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

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var visible: [AgentSession] {
        return sessions.filter { row in
            (filter == "All" || row.agent.hasPrefix(filter)) &&
            (term.isEmpty || row.agent.localizedCaseInsensitiveContains(term)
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

    private var dashboard: some View {
        let rows = visible
        let dedicated = rows.filter { !$0.shared }
        let attributed = dedicated.allSatisfy { $0.members.isEmpty } && !dedicated.isEmpty
            ? "Shared memory" : memoryLabel(dedicated.reduce(0) { $0 + $1.bytes }) + " attributed"
        let groups = Dictionary(grouping: dedicated, by: \.project)
        let shared = rows.filter(\.shared)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Agent Sessions").font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.75)
                Spacer()
                TextField("Project, session ID or PID", text: $query)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 205).focused($searching)
                        .overlay(alignment: .trailing) {
                            if !query.isEmpty {
                                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).padding(.trailing, 6).accessibilityLabel("Clear search")
                            }
                        }
            }
            HStack {
                Picker("Agent", selection: $filter) {
                    ForEach(["All", "Codex", "Claude Code"], id: \.self) { Text($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 245)
                Spacer()
                Text("\(dedicated.count) \(dedicated.count == 1 ? "session" : "sessions") · \(attributed)")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            HStack {
                Text("Session").frame(maxWidth: .infinity, alignment: .leading)
                Text("Scope").frame(width: 110, alignment: .leading)
                Text("CPU").frame(width: 65, alignment: .trailing)
                Text("Memory").frame(width: 86, alignment: .trailing)
            }.font(.caption).foregroundStyle(.secondary)
            Divider()
            if rows.isEmpty {
                ContentUnavailableView("No matching sessions", systemImage: "terminal",
                    description: Text("Only running Claude Code processes and locally observable Codex sessions appear here."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(groups.keys.sorted(), id: \.self) { path in
                            section(path, rows: groups[path] ?? [], shared: false)
                        }
                        if !shared.isEmpty {
                            section("Shared infrastructure", rows: shared, shared: true)
                        }
                    }
                }
                .frame(minHeight: 0, maxHeight: .infinity)
                .id([filter, term])
            }
            Divider()
            Text("Codex worker totals exclude shared servers. Shared means no separate worker was identified.")
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            HStack {
                Label("Read only", systemImage: "eye")
                Spacer()
                Text("Updated \(updated, format: .dateTime.hour().minute().second())")
            }.font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal, 22).padding(.vertical, 14)
        .background {
            Button("Find") { searching = true }.keyboardShortcut("f").hidden()
        }
        .onChange(of: term) { collapsed.removeAll() }
        .onChange(of: filter) { collapsed.removeAll() }
    }

    private func section(_ path: String, rows: [AgentSession], shared: Bool) -> some View {
        let open = !collapsed.contains(path)
        let total = rows.reduce(UInt64(0)) { $0 + $1.bytes }
        let title = shared ? path : (path.isEmpty ? "Unknown project" : (path as NSString).abbreviatingWithTildeInPath)
        return VStack(spacing: 0) {
            Button {
                if open { collapsed.insert(path) } else { collapsed.remove(path) }
            } label: {
                HStack {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption)
                    Image(systemName: shared ? "square.stack.3d.up" : "folder.fill").foregroundStyle(Color.accentColor)
                    Text(title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    Text("· \(rows.count)").foregroundStyle(.secondary)
                    Spacer()
                    Text(total == 0 && rows.allSatisfy(\.workerOnly) ? "Shared" : memoryLabel(total))
                        .monospacedDigit()
                }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain).help(title)
            if open {
                // A worker starting or stopping should not move a row under the pointer.
                ForEach(rows.sorted(by: AgentSession.displayOrder)) { row in
                    sessionRow(row)
                    Divider()
                }
            }
        }
    }

    private func sessionRow(_ row: AgentSession) -> some View {
        let open = expanded.contains(row.id)
        let label = row.id.thread == nil ? row.identifier : String(row.identifier.suffix(10))
        return VStack(alignment: .leading, spacing: 5) {
            Button {
                if open { expanded.remove(row.id) } else { expanded.insert(row.id) }
            } label: {
                HStack {
                    HStack(spacing: 7) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption)
                        if row.agent.hasPrefix("Codex") {
                            resourceIcon("Codex", size: 19)
                        } else {
                            Image(systemName: "asterisk").foregroundStyle(.orange).frame(width: 19)
                        }
                        Text(row.agent).fontWeight(.medium)
                        Text(label).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(row.shared ? "Shared" : row.workerOnly ? "Workers only" : "Process tree")
                        .foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                    Text(row.cpu.map { String(format: "%.1f%%", $0) } ?? "—").frame(width: 65, alignment: .trailing)
                    Text(row.members.isEmpty ? "Shared" : memoryLabel(row.bytes)).frame(width: 86, alignment: .trailing)
                }.monospacedDigit().frame(height: 38).contentShape(Rectangle())
            }.buttonStyle(.plain).help(row.identifier)
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    if row.id.thread != nil { Text(row.identifier).textSelection(.enabled).fontDesign(.monospaced) }
                    if row.workerOnly { Text("Hosted by Codex server PID \(row.id.process.pid)") }
                    else if let date = row.launched { Text("PID \(row.id.process.pid) · Started \(date.formatted())") }
                    ForEach(row.members.sorted { $0.id.pid < $1.id.pid }) { member in
                        HStack {
                            Text(member.name).lineLimit(1)
                            Text("PID \(member.id.pid)")
                            Spacer()
                            Text(memoryLabel(member.bytes))
                        }.help(member.path)
                    }
                }.font(.caption).foregroundStyle(.secondary).padding(.leading, 22).padding(.bottom, 10)
            }
        }
    }
}
