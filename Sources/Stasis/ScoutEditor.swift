import SwiftUI
import Charts
import ProcessKit

struct ScoutEditor: View {
    let item: ScoutSelection
    let model: MonitorModel
    @Environment(ScoutLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var agent = ScoutAgent.codex
    @State private var focus = ScoutFocus.memory
    @State private var report: ScoutReport?
    @State private var captured = Date.now
    @State private var suggestion = ""
    @State private var credit: String?
    @State private var work: Task<Void, Never>?
    @State private var error: String?
    @State private var forgetting = false
    private enum Page { case overview, preview, answer, notes }
    @State private var page = Page.overview

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(item.subject?.title ?? item.name).font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                Spacer()
                if report != nil {
                    Picker("View", selection: $page) {
                        Text("Overview").tag(Page.overview)
                        if page == .preview { Text("Preview").tag(Page.preview) }
                        if !suggestion.isEmpty { Text("Analysis").tag(Page.answer) }
                        Text("Note").tag(Page.notes)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(work != nil)
                }
            }
            if let path = item.subject?.path {
                Text(path).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle).textSelection(.enabled).help(path)
            }
            Divider()
            if page == .notes {
                if let note = item.note {
                    Text("Saved \(note.date.formatted()) · \(note.source)").foregroundStyle(.secondary)
                }
                Text("Local note").font(.headline)
                TextEditor(text: $text).padding(8).scrollContentBackground(.hidden)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            } else if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch page {
                        case .overview: ScoutEvidence(report: report, captured: captured)
                        case .preview:
                            Text("Prompt for \(agent.rawValue)").font(.headline)
                            Text("Your CLI may send these names and readings to its provider and use your plan. Paths, project names and notes are excluded.")
                                .foregroundStyle(.secondary)
                            Text(report.prompt(focus)).font(.callout.monospaced()).textSelection(.enabled)
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        case .answer:
                            Text("\(answerSource) · \(answerFocus.rawValue) · \(captured.formatted(date: .omitted, time: .standard))")
                                .font(.headline)
                            Text(suggestion).lineSpacing(4).textSelection(.enabled)
                            Text("Check this interpretation against the readings before saving.").foregroundStyle(.secondary)
                        case .notes: EmptyView()
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 2)
                }.id(page).frame(minHeight: 0, maxHeight: .infinity)
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            if let error { Text(error).foregroundStyle(.red) }
            Divider()
            if page == .overview, report != nil {
                HStack {
                    Picker("Investigate", selection: $focus) {
                        ForEach(ScoutFocus.allCases, id: \.self) { Text($0.rawValue) }
                    }.pickerStyle(.segmented)
                    Picker("Agent", selection: $agent) {
                        ForEach(ScoutAgent.allCases, id: \.self) { Text($0.rawValue) }
                    }.labelsHidden().frame(width: 135)
                }
            }
            actions
        }.padding(20).frame(width: 590, height: 475)
            .task {
                text = item.note?.text ?? ""
                if ScoutAgent.codex.executable == nil { agent = .claude }
                guard let snapshot = model.snapshot,
                      let subject = ScoutSubject.inventory(snapshot.projects).first(where: { $0.id == item.id })
                else { page = .notes; return }
                captured = model.updated
                let points = await model.monitor.scoutHistory(for: subject.largest.id)
                report = ScoutReport(subject: subject, snapshot: snapshot, points: points)
            }
            .onDisappear { work?.cancel() }
    }

    private var actions: some View {
        HStack {
            if page == .notes, item.note != nil {
                Button("Forget", role: .destructive) { forgetting = true }
                    .confirmationDialog("Forget this note?", isPresented: $forgetting) {
                        Button("Forget note", role: .destructive) { save(nil) }
                    }
            }
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            Spacer()
            if let work {
                ProgressView().controlSize(.small)
                Button("Cancel request") { work.cancel() }
            } else if page == .notes {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                Button("Save note") {
                    save(ScoutNote(id: item.id, name: item.name, text: trimmed, source: credit ?? "Manual"))
                }.disabled(trimmed.isEmpty || library.unreadable || trimmed == item.note?.text)
                    .buttonStyle(.borderedProminent)
            } else if let report {
                switch page {
                case .overview:
                    Text("Local snapshot").font(.caption).foregroundStyle(.secondary)
                    Button("Preview question") { page = .preview }.buttonStyle(.borderedProminent)
                case .preview:
                    Button("Back") { page = .overview }
                    Button("Send to \(agent.rawValue)") { ask(report) }.buttonStyle(.borderedProminent)
                case .answer:
                    Button("Add to note") {
                        text = [text, suggestion].filter { !$0.isEmpty }.joined(separator: "\n")
                        credit = answerSource
                        page = .notes
                        suggestion = ""
                    }.buttonStyle(.borderedProminent)
                case .notes: EmptyView()
                }
            }
        }
    }

    @State private var answerSource = ""
    @State private var answerFocus = ScoutFocus.memory

    private func ask(_ report: ScoutReport) {
        error = nil
        work = Task {
            defer { work = nil }
            do {
                let result = try await agent.explain(report, focus: focus, claudeFolder: model.chat.claudeFolder)
                try Task.checkCancellation()
                suggestion = result
                answerSource = agent.rawValue
                answerFocus = focus
                page = .answer
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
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
