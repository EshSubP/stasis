import SwiftUI
import ProcessKit

/// The notes saved about software, by executable.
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

/// What the snapshot and note sheet is opened about.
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

func cpuLabel(_ cpu: Double?) -> String {
    cpu.map { String(format: "%.1f%%", $0) } ?? "—"
}
