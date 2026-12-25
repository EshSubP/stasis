import SwiftUI
import Charts
import ProcessKit

struct ScoutEditor: View {
    let item: ScoutSelection
    let model: MonitorModel
    @Environment(ScoutLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    /// The note as the library last had it, to tell typing here from an answer saved in Ask Scout.
    @State private var kept = ""
    @State private var report: ScoutReport?
    @State private var captured = Date.now
    @State private var error: String?
    @State private var forgetting = false
    private enum Page { case overview, notes }
    @State private var page = Page.overview

    /// The saved note as it is now. Ask Scout can add to it while this is open.
    private var note: ScoutNote? { library.notes[item.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(item.subject?.title ?? item.name).font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                Spacer()
                if report != nil {
                    Picker("View", selection: $page) {
                        Text("Overview").tag(Page.overview)
                        Text("Note").tag(Page.notes)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
            }
            if let path = item.subject?.path {
                Text(path).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle).textSelection(.enabled).help(path)
            }
            Divider()
            if page == .notes {
                if let note {
                    Text("Saved \(note.date.formatted()) · \(note.source)").foregroundStyle(.secondary)
                }
                Text("Local note").font(.headline)
                TextEditor(text: $text).padding(8).scrollContentBackground(.hidden)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            } else if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { ScoutEvidence(report: report, captured: captured) }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 2)
                }.frame(minHeight: 0, maxHeight: .infinity)
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            if let error { Text(error).foregroundStyle(.red) }
            Divider()
            actions
        }.padding(20).frame(width: 590, height: 475)
            .task {
                text = note?.text ?? ""
                kept = text
                guard let snapshot = model.snapshot,
                      let subject = ScoutSubject.inventory(snapshot.projects).first(where: { $0.id == item.id })
                else { page = .notes; return }
                captured = model.updated
                let points = await model.monitor.scoutHistory(for: subject.largest.id)
                report = ScoutReport(subject: subject, snapshot: snapshot, points: points)
            }
            .onChange(of: note?.text) { _, saved in
                // An answer saved from Ask Scout shows here, unless that would drop something typed and not yet saved.
                if text == kept { text = saved ?? "" }
                kept = saved ?? ""
            }
    }

    private var actions: some View {
        HStack {
            if page == .notes, note != nil {
                Button("Forget", role: .destructive) { forgetting = true }
                    .confirmationDialog("Forget this note?", isPresented: $forgetting) {
                        Button("Forget note", role: .destructive) { save(nil) }
                    }
            }
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            Spacer()
            if page == .notes {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                Button("Save note") {
                    save(ScoutNote(id: item.id, name: item.name, text: trimmed, source: "Manual"))
                }.disabled(trimmed.isEmpty || library.unreadable || trimmed == note?.text)
                    .buttonStyle(.borderedProminent)
            } else if let report {
                Text("Local snapshot").font(.caption).foregroundStyle(.secondary)
                Button { model.ask(.subject(report.subject)) } label: {
                    HStack(spacing: 6) {
                        ScoutFigure(size: 18, lively: false)
                        Text("Ask Scout")
                    }
                }
                .help("Opens Ask Scout about \(report.subject.title). What Is Sent there shows what goes with a question.")
            }
        }
    }

    private func save(_ note: ScoutNote?) {
        do {
            try library.update(item.id, note)
            dismiss()
        } catch { self.error = "Couldn’t update your notes. Check the Stasis Application Support folder." }
    }
}

private struct ScoutEvidence: View {
    let report: ScoutReport
    let captured: Date

    var body: some View {
        let subject = report.subject
        HStack(spacing: 18) {
            reading("Memory", memoryLabel(subject.bytes))
            reading("CPU", cpuLabel(subject.cpu))
            reading("Processes", String(subject.count))
            reading("Mac pressure", report.pressure.title)
        }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        HStack {
            Text("Largest instance").font(.headline)
            Text("PID \(String(report.largest.id.pid))").foregroundStyle(.secondary)
            Spacer()
            if subject.bytes > 0, subject.count > 1 {
                Text(String(format: "%.0f%% of total", 100 * Double(report.largest.bytes) / Double(subject.bytes)))
                    .foregroundStyle(.secondary)
            }
            Text(memoryLabel(report.largest.bytes)).fontWeight(.medium)
        }
        if let first = report.points.first, let last = report.points.last, last.time > first.time {
            let delta = Int64(last.bytes) - Int64(first.bytes)
            let duration = last.time - first.time
            Chart(report.points, id: \.time) { point in
                LineMark(x: .value("Time", Date(timeIntervalSince1970: Double(point.time))),
                         y: .value("MiB", Double(point.bytes) / 1048576))
            }.chartYScale(domain: .automatic(includesZero: false))
                .chartYAxis(.hidden).chartXAxis(.hidden).frame(height: 48).padding(.vertical, 3)
            Text("\(memoryLabel(first.bytes)) → \(memoryLabel(last.bytes))   ·   \(delta < 0 ? "−" : "+")\(memoryLabel(delta.magnitude)) over \(duration / 60)m \(duration % 60)s")
                .font(.callout).monospacedDigit()
        } else {
            Text("Waiting for two history samples of this instance. Reopen the snapshot in about 30 seconds.")
                .foregroundStyle(.secondary)
        }
        Divider()
        let roles = subject.roles
        if !roles.isEmpty {
            Text("Memory by role").font(.headline)
            ForEach(roles, id: \.name) { role in
                breakdown(role.name, symbol: "square.stack", count: role.count, bytes: role.bytes)
            }
        }
        if roles.isEmpty || subject.groups.count > 1 {
            Text("Where it’s running").font(.headline)
            let groups = Dictionary(grouping: subject.instances, by: \.group)
            ForEach(groups.keys.sorted { $0.subtitle < $1.subtitle }, id: \.self) { group in
                let instances = groups[group] ?? []
                breakdown(group.name, symbol: group.path == nil ? "square.grid.2x2" : "folder",
                          count: instances.count, bytes: instances.reduce(0) { $0 + $1.bytes })
                    .help(group.subtitle)
            }
        }
        Text("Snapshot at \(captured.formatted(date: .omitted, time: .standard)) · CPU uses 100% per core. Footprints can include shared or compressed memory.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func breakdown(_ name: String, symbol: String, count: Int, bytes: UInt64) -> some View {
        HStack {
            Label(name, systemImage: symbol).lineLimit(1)
            Spacer()
            Text("\(count) \(count == 1 ? "process" : "processes")").foregroundStyle(.secondary)
            Text(memoryLabel(bytes)).monospacedDigit().frame(width: 86, alignment: .trailing)
        }
    }

    private func reading(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
