import ProcessKit
import SwiftUI

struct FreezerView: View {
    let sessions: [AgentSession]
    let updated: Date

    @Environment(Freezer.self) private var freezer
    @AppStorage("freezerIdleDays") private var days = 7
    @AppStorage("freezerTerminal") private var terminal = TerminalApp.installed[0]
    /// Rows the user switched away from their default.
    @State private var flipped = Set<UUID>()
    @State private var query = ""
    @State private var confirming = false
    @State private var showResumed = false
    @State private var showAll = false
    @FocusState private var searching: Bool

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func matches(_ texts: String...) -> Bool {
        term.isEmpty || texts.contains { $0.localizedCaseInsensitiveContains(term) }
    }

    private func age(_ session: AgentSession) -> TimeInterval {
        session.claude?.since.map { max(0, updated.timeIntervalSince($0)) } ?? 0
    }
    private func picked(_ session: AgentSession) -> Bool {
        // A tmux pane closes with its session, so those start unticked.
        (session.claude?.multiplexed == false) != flipped.contains(session.id.thread ?? UUID())
    }

    var body: some View {
        let claude = sessions.filter { $0.claude != nil && matches($0.title, $0.project, $0.identifier) }
        let able = claude.filter { $0.freezeBlock == nil }
        let ready = able.filter { age($0) >= Double(days) * 86400 }.sorted { age($0) > age($1) }
        let rest = claude.count - ready.count
        let chosen = ready.filter(picked)
        let frozen = freezer.frozen.filter { matches($0.title, $0.directory, $0.note, $0.command) }
        let resumed = freezer.resumed.filter { matches($0.title, $0.directory, $0.note, $0.command) }
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    hero(chosen)
                    if !frozen.isEmpty || ready.isEmpty {
                        section("Frozen", count: frozen.count, bytes: frozen.reduce(0) { $0 + $1.bytes }) {
                            if frozen.isEmpty {
                                empty("Nothing frozen yet", "Freeze an idle session, or right-click a dev server in a project and choose Freeze.")
                            } else {
                                list(frozen) { FrozenRow(item: $0, updated: updated, terminal: terminal) }
                            }
                        }
                    }
                    readySection(ready, rest: rest)
                    if !resumed.isEmpty {
                        DisclosureGroup(isExpanded: $showResumed) {
                            list(resumed) { FrozenRow(item: $0, updated: updated, terminal: terminal) }.padding(.top, 8)
                        } label: {
                            Text("Resumed  \(Text("\(resumed.count)").foregroundStyle(.secondary))").font(.headline)
                        }
                    }
                }.padding(.vertical, 18)
            }
            Divider()
            HStack {
                Label("Freezing ends the process and saves how to start it again", systemImage: "snowflake")
                Spacer()
                Picker("Resume in", selection: $terminal) {
                    ForEach(TerminalApp.installed) { Text($0.rawValue).tag($0) }
                }.fixedSize().controlSize(.small)
            }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 12)
        }
        .padding(.horizontal, 24).padding(.top, 12)
        .background { Button("Find") { searching = true }.keyboardShortcut("f").hidden() }
        .alert("Freeze \(chosen.count) \(chosen.count == 1 ? "session" : "sessions")?", isPresented: $confirming) {
            Button("Freeze") {
                freezer.freeze(chosen)
                flipped.removeAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each session ends and its conversation stays on disk. Text typed but not sent, and any loop or timer in a session, is lost."
                 + (chosen.contains { $0.claude?.multiplexed == true } ? " Sessions in tmux close their pane." : ""))
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Freezer").font(.largeTitle.bold())
                Text("Put work aside, get its memory back, pick it up later").foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("Name, folder or note", text: $query).textFieldStyle(.plain).focused($searching)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear filter")
                }
            }.padding(7).frame(width: 205).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        }.padding(.bottom, 10)
    }

    private func hero(_ chosen: [AgentSession]) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "snowflake").font(.system(size: 26, weight: .medium)).foregroundStyle(.cyan)
                .frame(width: 44, height: 44).background(.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 2) {
                Text(chosen.isEmpty ? "No sessions picked" : "\(memoryLabel(chosen.reduce(0) { $0 + $1.bytes })) in \(chosen.count) idle \(chosen.count == 1 ? "session" : "sessions")")
                    .font(.title3.bold()).monospacedDigit()
                Text("Some of this is compressed or in swap, so less RAM comes back.")
                    .font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1)
            Spacer()
            Picker("Idle for", selection: $days) {
                ForEach([1, 3, 7, 14], id: \.self) { Text($0 == 1 ? "1 day" : "\($0) days").tag($0) }
            }.fixedSize()
            Button("Freeze \(chosen.count)…") { confirming = true }
                .buttonStyle(.borderedProminent).disabled(chosen.isEmpty || freezer.unreadable)
        }.padding(14).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private func readySection(_ ready: [AgentSession], rest: Int) -> some View {
        section("Ready to freeze", count: ready.count, bytes: nil) {
            if ready.isEmpty {
                empty("No session has been idle that long", "Pick a shorter time to see more.")
            } else {
                list(showAll ? ready : Array(ready.prefix(5))) { candidate($0) }
                if ready.count > 5 {
                    Button(showAll ? "Show Fewer" : "Show All \(ready.count)") { showAll.toggle() }.buttonStyle(.link)
                }
            }
            if rest > 0 {
                Text("\(rest) more \(rest == 1 ? "session is" : "sessions are") working, used recently, or cannot be resumed. They stay as they are.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func candidate(_ session: AgentSession) -> some View {
        let id = session.id.thread ?? UUID()
        return Toggle(isOn: Binding(get: { picked(session) }, set: { _ in flipped.formSymmetricDifference([id]) })) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title).fontWeight(.medium)
                    Text(((session.claude?.directory ?? "") as NSString).abbreviatingWithTildeInPath
                         + (session.claude?.multiplexed == true ? " · in tmux, its pane closes" : ""))
                        .font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text("idle " + ageLabel(age(session))).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                Text(memoryLabel(session.bytes)).frame(width: 76, alignment: .trailing)
            }.monospacedDigit().padding(.leading, 6).contentShape(Rectangle())
        }
        .toggleStyle(.checkbox).padding(.horizontal, 12).frame(height: 46).help(session.identifier)
    }

    private func section(_ title: String, count: Int, bytes: UInt64?, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.headline)
                if count > 0 {
                    Text("\(count)").foregroundStyle(.secondary)
                    Spacer()
                    if let bytes { Text("\(memoryLabel(bytes)) when frozen").foregroundStyle(.secondary) }
                }
            }.monospacedDigit()
            content()
        }
    }

    private func list<Item: Identifiable>(_ items: [Item], @ViewBuilder row: @escaping (Item) -> some View) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                row(item)
                if item.id != items.last?.id { Divider().padding(.leading, 12) }
            }
        }.background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
    }

    private func empty(_ title: String, _ text: String) -> some View {
        VStack(spacing: 3) {
            Text(title).fontWeight(.medium)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).padding(.vertical, 18)
            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
    }
}

private func ageLabel(_ seconds: TimeInterval) -> String {
    seconds < 60 ? "just now" : Duration.seconds(seconds).formatted(
        .units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 1))
}

private struct FrozenRow: View {
    let item: Frozen
    let updated: Date
    let terminal: TerminalApp

    @Environment(Freezer.self) private var freezer
    @State private var note = ""
    @State private var removing = false
    @FocusState private var editing: Bool

    private var isLive: Bool { item.thread.map(freezer.live.contains) ?? false }

    private var caption: String {
        let date = item.resumed ?? item.frozen
        let age = ageLabel(max(0, updated.timeIntervalSince(date)))
        return (item.directory as NSString).abbreviatingWithTildeInPath + (item.resumed == nil ? " · frozen " : " · resumed ")
            + (age == "just now" ? age : age + " ago")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.thread == nil ? "terminal" : "bubble.left.and.text.bubble.right")
                .foregroundStyle(item.resumed == nil ? .cyan : .secondary).frame(width: 24)
                .help(item.thread == nil ? "A command. It starts over when resumed." : "A Claude Code conversation")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).fontWeight(.medium)
                Text(caption).font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
                TextField("Add a note", text: $note).textFieldStyle(.plain).font(.caption)
                    .focused($editing).onSubmit { editing = false }
            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if item.thread != nil {
                let safe = freezer.hasCopy(item)
                Image(systemName: safe ? "checkmark.shield" : "exclamationmark.shield")
                    .foregroundStyle(safe ? Color.green : .orange)
                    .help(safe ? "Stasis keeps its own copy of this conversation"
                          : "Stasis has no copy of this conversation. Resuming relies on Claude Code still having it.")
            }
            Text(memoryLabel(item.bytes)).foregroundStyle(.secondary).monospacedDigit()
            if freezer.stopping[item.id] != nil || freezer.opening.contains(item.id) {
                ProgressView().controlSize(.small).frame(width: 74)
            } else if isLive {
                Text("Running").foregroundStyle(.green).frame(width: 74)
            } else {
                Button("Resume") { freezer.resume(item, in: terminal) }.frame(width: 74)
            }
            Menu {
                Button("Copy Command") { freezer.copy(item) }
                Button("Show Folder in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: item.directory)) }
                Divider()
                Button("Remove…", role: .destructive) { removing = true }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24)
                .accessibilityLabel("More for \(item.title)")
        }
        .padding(.horizontal, 12).padding(.vertical, 9).help(item.command)
        .onAppear { note = item.note }
        .onChange(of: item.note) { note = item.note }
        .onChange(of: editing) { if !editing { save() } }
        .onDisappear(perform: save)
        .alert("Remove \(item.title)?", isPresented: $removing) {
            Button("Remove", role: .destructive) { freezer.remove(item) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(item.thread == nil ? "Stasis forgets the command and your note."
                 : "Stasis forgets this entry and your note, and deletes its copy of the conversation. Claude Code deletes its own copy when it has not been used for a while.")
        }
    }

    private func save() { freezer.update(item) { $0.note = note } }
}

/// Confirms freezing a command, which restarts from nothing.
struct FreezeSheet: View {
    @State var draft: Freezer.Draft
    let freezer: Freezer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Freeze \(draft.node.name)", systemImage: "snowflake").font(.title2.bold())
            Text("This ends the process\(draft.node.children.isEmpty ? "" : " and its children"), freeing up to \(memoryLabel(draft.node.bytes)). Resume runs the command again, so anything held only in memory is lost.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Name", text: $draft.title)
                TextField("Command", text: $draft.command, axis: .vertical).fontDesign(.monospaced).lineLimit(1...4)
                TextField("Note", text: $draft.note, prompt: Text("What to remember"))
                LabeledContent("Folder", value: (draft.node.directory as NSString).abbreviatingWithTildeInPath)
            }
            Text("Check the command, because some tools rename themselves while running. It is saved as plain text on this Mac, so take out any secrets. Environment variables are not saved.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Freeze") {
                    freezer.freeze(draft)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(draft.command.trimmingCharacters(in: .whitespaces).isEmpty || freezer.unreadable)
            }
        }.padding(22).frame(width: 520)
    }
}
