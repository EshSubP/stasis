import SwiftUI
import ProcessKit

@MainActor @Observable
final class ScoutLibrary {
    private let store = ScoutStore()
    private(set) var notes = [String: ScoutNote]()
    var unreadable = false
    var editor: ScoutSelection?

    init() {
        do { notes = try store.load() }
        catch { unreadable = true }
    }

    func update(_ id: String, _ note: ScoutNote?) throws {
        guard !unreadable else { throw CocoaError(.fileReadCorruptFile) }
        var next = notes
        next[id] = note
        try store.save(next)
        notes = next
    }
}

struct ScoutSelection: Identifiable {
    let id: String
    let name: String
    let subject: ScoutSubject?
    let note: ScoutNote?

    @MainActor init(_ subject: ScoutSubject, _ library: ScoutLibrary) {
        self.subject = subject
        id = subject.id
        name = subject.name
        note = library.notes[id]
    }

    init(_ note: ScoutNote, live: ScoutSubject?) {
        self.note = note
        subject = live
        id = note.id
        name = note.name
    }
}

struct ScoutView: View {
    let projects: [Project]
    @Environment(ScoutLibrary.self) private var library
    @State private var saved = false
    @State private var query = ""
    @State private var byCPU = false

    var body: some View {
        // Keep the inventory's content height out of the split view's minimum size.
        GeometryReader { bounds in
            dashboard
                .frame(width: bounds.size.width, height: bounds.size.height, alignment: .top)
        }
    }

    private var dashboard: some View {
        let live = ScoutSubject.inventory(projects)
        let notes = library.notes.values.sorted { $0.date > $1.date }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Scout").font(.largeTitle.bold())
                Spacer()
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search software or notes", text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }.padding(7).frame(maxWidth: 240)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            if library.unreadable {
                Label("Couldn’t read the saved notes. Saving is disabled to protect them.", systemImage: "exclamationmark.triangle")
            }
            HStack {
                Picker("Show", selection: $saved) {
                    Text("Running (\(live.count))").tag(false)
                    Text("Saved (\(notes.count))").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 245)
                Spacer()
                if !saved {
                    Picker("Sort by", selection: $byCPU) {
                        Text("Memory").tag(false)
                        Text("CPU").tag(true)
                    }.fixedSize()
                }
            }
            let ordered = byCPU ? live.sorted { ($0.cpu ?? -1) > ($1.cpu ?? -1) } : live
            let rows = saved ? notes.map { note in
                ScoutSelection(note, live: live.first { $0.id == note.id })
            } : ordered.map { ScoutSelection($0, library) }
            let matches = rows.filter { item in
                query.isEmpty || (item.subject?.title ?? item.name).localizedCaseInsensitiveContains(query)
                    || item.subject?.bundle?.localizedCaseInsensitiveContains(query) == true
                    || item.note?.text.localizedCaseInsensitiveContains(query) == true
                    || item.subject?.groups.contains { $0.name.localizedCaseInsensitiveContains(query) } == true
            }
            if matches.isEmpty {
                ContentUnavailableView(saved && notes.isEmpty ? "No saved notes yet" : "No matches",
                                       systemImage: "book.closed", description: Text("Choose a running executable to get started."))
            } else {
                HStack(spacing: 12) {
                    Text(saved ? "Saved notes" : "Software").frame(maxWidth: .infinity, alignment: .leading)
                    Text("CPU").frame(width: 64, alignment: .trailing)
                    Text("Memory").frame(width: 80, alignment: .trailing)
                }.font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.leading, 6).padding(.trailing, 30)
                Divider()
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(matches) { item in
                            ScoutRow(item: item, byCPU: byCPU, peak: ordered.first)
                            Divider()
                        }
                    }
                }
                .frame(minHeight: 0, maxHeight: .infinity)
                .id([saved ? "saved" : byCPU ? "cpu" : "memory", query])
            }
            Label("Select a row to inspect usage. Nothing is sent until you review and send a prompt.", systemImage: "lock")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal, 22).padding(.vertical, 14)
    }
}

func cpuLabel(_ cpu: Double?) -> String {
    cpu.map { String(format: "%.1f%%", $0) } ?? "—"
}

private struct ScoutRow: View {
    let item: ScoutSelection
    let byCPU: Bool
    let peak: ScoutSubject?
    @Environment(ScoutLibrary.self) private var library
    @State private var hovered = false

    private var detail: String {
        if let note = item.note { return note.text }
        guard let subject = item.subject else { return "" }
        let projects = subject.groups.compactMap { $0.path == nil ? nil : $0.name }.sorted()
        let context: String
        if let first = projects.first {
            context = first + (projects.count > 1 ? " +\(projects.count - 1)" : "")
        } else if let bundle = subject.bundle {
            context = String(bundle.dropLast(4))
        } else {
            context = subject.groups.map(\.name).sorted().first ?? ""
        }
        return "\(context)  ·  \(subject.count) \(subject.count == 1 ? "process" : "processes")"
    }

    var body: some View {
        Button { library.editor = item } label: {
            HStack(spacing: 12) {
                let app = item.subject?.bundle != nil
                let tint = item.note != nil ? Color.orange : app ? Color.blue : Color.teal
                Image(systemName: item.note != nil ? "bookmark.fill" : app ? "macwindow" : "terminal")
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(tint)
                    .frame(width: 32, height: 32).background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.subject?.title ?? item.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    Text(detail).foregroundStyle(.secondary).font(.callout).lineLimit(1)
                }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                if let subject = item.subject {
                    metric(cpuLabel(subject.cpu), width: 64, ratio: byCPU ? (subject.cpu ?? 0) / max(0.01, peak?.cpu ?? 0) : nil)
                    metric(memoryLabel(subject.bytes), width: 80, ratio: byCPU ? nil : Double(subject.bytes) / Double(max(1, peak?.bytes ?? 0)))
                } else { Text("Offline").foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).frame(width: 12)
            }.padding(.horizontal, 6).padding(.vertical, 10).contentShape(Rectangle())
                .background(hovered ? Color.accentColor.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).onHover { hovered = $0 }.help(item.subject?.path ?? item.name)
    }

    private func metric(_ text: String, width: CGFloat, ratio: Double?) -> some View {
        Text(text).monospacedDigit().frame(width: width, alignment: .trailing)
            .overlay(alignment: .bottomTrailing) {
                if let ratio {
                    Capsule().fill(Color.accentColor.opacity(0.7))
                        .frame(width: width * min(1, max(0, ratio)), height: 3).offset(y: 7)
                }
            }
    }
}
