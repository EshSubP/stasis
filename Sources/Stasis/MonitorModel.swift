import SwiftUI
import ProcessKit
import ChromeKit
#if STASIS_TERMINAL
import ScoutTerminal
#endif

enum Panel { case home, overview, timeline, processes, chrome, agents, scout, freezer }

/// What Ask Scout can be opened about.
enum ScoutTarget {
    case mac, project(Project), process(ProcessNode)
}

/// The panels that list agent sessions, which cost more to read.
private let sessionPanels: [Panel] = [.home, .agents, .freezer]

/// One owner for live sampling and history, independent of either window.
@MainActor @Observable
final class MonitorModel {
    #if STASIS_TERMINAL
    let terminal = TerminalSession()
    var showingTerminal = false
    #endif
    let scout = ScoutLibrary()
    let chat = ScoutChat()
    let reclaimer = Reclaimer()
    let freezer = Freezer()
    let monitor = Monitor()
    let tabFeed = TabFeed()
    private(set) var snapshot: Snapshot?
    private(set) var updated = Date.now
    private(set) var history = [Double]()
    var query = ""
    var expanded = Set<ProcessID>()
    /// Projects opened on the home screen. Kept while other panels are shown.
    var homeExpanded = Set<ProcessKit.Group>()
    var selection: ProcessKit.Group? {
        didSet {
            query = ""
            expanded.removeAll()
        }
    }
    var panel = Panel.home {
        didSet {
            if sessionPanels.contains(panel) && oldValue != panel { refresh() }
        }
    }

    @ObservationIgnored private var mainVisible = false
    @ObservationIgnored private var companionVisible = false
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var sampling = false
    @ObservationIgnored var onSample: ((Snapshot) -> Void)?

    /// Opens the Ask Scout window about the Mac, a project and everything in it, or one process.
    func ask(_ target: ScoutTarget = .mac) {
        guard let snapshot else { return }
        func processes(_ count: Int) -> String { count == 1 ? "1 process" : "\(count) processes" }
        // Claude Code is asked through the login most of the running sessions use.
        let folders = snapshot.sessions.compactMap(\.claude).map { $0.folder ?? "" }
        if let common = Dictionary(grouping: folders, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key {
            chat.claudeFolder = common.isEmpty ? nil : common
        }
        let mac = ScoutChat.Topic(id: "mac", title: "This Mac", detail: "Memory and the largest software",
                                  starters: ["What is using the most memory?", "Why is memory tight?"])
        switch target {
        case .mac:
            chat.open(mac, facts: snapshot.scoutFacts, library: scout)
        case .project(let project):
            let detail = memoryLabel(project.bytes) + " · " + processes(project.processes.reduce(0) { $0 + $1.size })
            let topic = ScoutChat.Topic(id: "project " + (project.id.path ?? project.id.name), title: project.id.name, detail: detail,
                                        starters: ["What is running here?", "What can I rest or end?", "Why is this using so much memory?"])
            chat.open(topic, facts: project.scoutFacts(sessions: snapshot.sessions, snapshot: snapshot, now: updated), library: scout)
        case .process(let node):
            guard let subject = ScoutSubject.inventory(snapshot.projects).first(where: { $0.path == node.path }) else {
                return chat.open(mac, facts: snapshot.scoutFacts, library: scout)
            }
            Task {
                let points = await monitor.scoutHistory(for: subject.largest.id)
                let topic = ScoutChat.Topic(id: subject.id, title: subject.title,
                                            detail: memoryLabel(subject.bytes) + " · " + processes(subject.count),
                                            starters: ["What is this?", "Is it safe to end?", "Why is it using this much memory?"],
                                            subject: subject)
                let places = subject.groups.map(\.name).sorted().joined(separator: ", ")
                let facts = ScoutReport(subject: subject, snapshot: snapshot, points: points).facts()
                    + ["Executable path: " + (subject.path as NSString).abbreviatingWithTildeInPath, "Runs in: " + places]
                chat.open(topic, facts: facts, library: scout)
            }
        }
    }

    func setMainVisible(_ visible: Bool) {
        guard mainVisible != visible else { return }
        mainVisible = visible
        if visible { refresh() }
    }

    func setCompanionVisible(_ visible: Bool) {
        guard companionVisible != visible else { return }
        companionVisible = visible
        if visible && !mainVisible { refresh() }
    }

    func start() {
        TabMapSetup.refresh()
        tabFeed.start()
        if pending == nil { schedule(after: 0) }
    }

    private func refresh() {
        guard !sampling, pending != nil else { return }
        schedule(after: 0)
    }

    private func schedule(after delay: Int) {
        pending?.cancel()
        pending = Task { [weak self] in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            sampling = true
            let next = await monitor.sample(includeAgents: mainVisible && sessionPanels.contains(panel), recordHistory: true)
            sampling = false
            snapshot = next
            updated = .now
            reclaimer.settle(next, at: updated)
            freezer.settle(next.sessions, at: updated)
            if !next.projects.contains(where: { $0.id == selection }) {
                selection = next.projects.first?.id
            }
            if let used = next.used {
                history = Array(history.suffix(59)) + [Double(used)]
            }
            onSample?(next)
            pending = nil
            schedule(after: mainVisible || companionVisible ? 2 : 15)
        }
    }
}
