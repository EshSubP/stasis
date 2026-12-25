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
                    hero(chosen, of: ready)
                    if !frozen.isEmpty || ready.isEmpty {
                        section("Resting", count: frozen.count, bytes: frozen.reduce(0) { $0 + $1.bytes }) {
                            if frozen.isEmpty {
                                empty("No shadows yet", "Rest an idle session, an app or a Chrome window, or right-click a dev server in a project and choose Rest.")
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
                            Text("Woken  \(Text("\(resumed.count)").foregroundStyle(.secondary))").font(.headline)
                        }
                    }
                }.padding(.vertical, 18).remembersScroll()
            }
            Divider()
            HStack {
                Label("Rest ends, quits or unloads something and keeps a shadow: how to bring it back", systemImage: "moon.zzz")
                Spacer()
                Picker("Wake in", selection: $terminal) {
                    ForEach(TerminalApp.installed) { Text($0.rawValue).tag($0) }
                }.fixedSize().controlSize(.small)
            }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 12)
        }
        .padding(.horizontal, 24).padding(.top, 12)
        .background { Button("Find") { searching = true }.keyboardShortcut("f").hidden() }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Shadows").font(.largeTitle.bold())
                Text("Rest work to get its memory back, and wake it later").foregroundStyle(.secondary).lineLimit(1)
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

    private func hero(_ chosen: [AgentSession], of ready: [AgentSession]) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "moon.zzz.fill").font(.system(size: 22, weight: .medium)).foregroundStyle(.tint)
                .frame(width: 44, height: 44).background(.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 11))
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
            Button("Rest \(chosen.count)…") {
                freezer.propose(chosen.count == 1 ? chosen[0].title : "\(chosen.count) idle sessions", sessions: ready, picked: chosen,
                                staying: "every working session, dev server and other process")
            }
            .buttonStyle(.borderedProminent).disabled(chosen.isEmpty || freezer.unreadable)
            .help("Shows what is kept and what is lost before anything stops")
        }.padding(14).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private func readySection(_ ready: [AgentSession], rest: Int) -> some View {
        section("Ready to rest", count: ready.count, bytes: nil) {
            if ready.isEmpty {
                empty("No session has been idle that long", "Pick a shorter time to see more.")
            } else {
                list(showAll ? ready : Array(ready.prefix(5))) { candidate($0) }
                if ready.count > 5 {
                    Button(showAll ? "Show Fewer" : "Show All \(ready.count)") { showAll.toggle() }.buttonStyle(.link)
                }
            }
            if rest > 0 {
                Text("\(rest) more \(rest == 1 ? "session is" : "sessions are") working, used recently, or cannot be woken later. They stay as they are.")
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
                    if let bytes { Text("\(memoryLabel(bytes)) kept free").foregroundStyle(.secondary) }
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

func ageLabel(_ seconds: TimeInterval) -> String {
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
        return item.origin + (item.resumed == nil ? " · rested " : " · woken ")
            + (age == "just now" ? age : age + " ago")
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let app = item.app {
                    Image(nsImage: AppIcons.icon(app)).resizable().interpolation(.high).frame(width: 22, height: 22)
                        .saturation(item.resumed == nil ? 1 : 0.2)
                } else {
                    Image(systemName: item.symbol)
                        .foregroundStyle(item.resumed == nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                }
            }
            .frame(width: 24)
            .help(kindHelp)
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
                          : "Stasis has no copy of this conversation. Waking it relies on Claude Code still having it.")
            }
            Text(memoryLabel(item.bytes)).foregroundStyle(.secondary).monospacedDigit()
            if freezer.stopping[item.id] != nil || freezer.opening.contains(item.id) {
                ProgressView().controlSize(.small).frame(width: 92)
            } else if isLive {
                Text("Running").foregroundStyle(.green).frame(width: 92)
            } else {
                Button(item.resumed == nil ? "Wake" : "Wake Again") { freezer.resume(item, in: terminal) }.frame(width: 92)
            }
            Menu {
                switch item.kind {
                case .session, .command:
                    Button("Copy Command") { freezer.copy(item) }
                    Button("Show Folder in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: item.directory)) }
                case .app:
                    Button("Show App in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.app ?? "")]) }
                case .window:
                    Button("Open in Front Window") { freezer.openInFront(item) }
                    Button("Copy Links") { freezer.copy(item) }
                }
                Divider()
                Button("Remove…", role: .destructive) { removing = true }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24)
                .accessibilityLabel("More for \(item.title)")
        }
        .padding(.horizontal, 12).padding(.vertical, 9).help(item.hint)
        .onAppear { note = item.note }
        .onChange(of: item.note) { note = item.note }
        .onChange(of: editing) { if !editing { save() } }
        .onDisappear(perform: save)
        .alert("Remove \(item.title)?", isPresented: $removing) {
            Button("Remove", role: .destructive) { freezer.remove(item) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(item.removal) }
    }

    private var kindHelp: String {
        switch item.kind {
        case .session: "A Claude Code conversation"
        case .command: "A command. It starts over when woken."
        case .app: "An app. It opens again when woken."
        case .window where item.seat == nil: "A \(item.appName) window that closed when it rested. Wake builds it again where it was."
        case .window: "A \(item.appName) window, unloaded and minimised. Wake brings it back as it was."
        }
    }

    private func save() { freezer.update(item) { $0.note = note } }
}
