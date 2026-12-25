import SwiftUI
import ProcessKit
import ChromeKit

enum Panel { case home, overview, timeline, processes, chrome, agents, freezer }

/// What Ask Scout can be opened about.
enum ScoutTarget {
    /// `subject` is every instance of one executable, as its snapshot and note sheet shows it.
    case mac, project(Project), process(ProcessNode), subject(ScoutSubject)
}

/// The panels that list agent sessions, which cost more to read.
private let sessionPanels: [Panel] = [.home, .agents, .freezer]

/// One owner for live sampling and history, independent of either window.
@MainActor @Observable
final class MonitorModel {
    let scout = ScoutLibrary()
    let chat = ScoutChat()
    let reclaimer = Reclaimer()
    let freezer: Freezer
    let monitor = Monitor()
    let tabFeed = TabFeed()
    private(set) var snapshot: Snapshot?
    private(set) var updated = Date.now
    private(set) var history = [Double]()
    /// The last 60 samples of whole-Mac CPU and swap, for the overview's trend lines.
    private(set) var cpuHistory = [Double]()
    private(set) var swapHistory = [Double]()
    var query = ""
    var expanded = Set<ProcessID>()
    /// Projects opened on the home screen. Kept while other panels are shown.
    var homeExpanded = Set<ProcessKit.Group>()
    /// Projects on the home screen that list every agent session.
    var homeUnfolded = Set<ProcessKit.Group>()
    /// Apps opened on the home screen, by bundle path.
    var homeApps = Set<String>()
    /// Projects whose shadows are listed on the home screen, by folder.
    var homeShadows = Set<String>()
    var selection: ProcessKit.Group? {
        didSet {
            query = ""
            expanded.removeAll()
        }
    }
    private(set) var panel = Panel.home {
        didSet {
            if sessionPanels.contains(panel) && oldValue != panel { refresh() }
        }
    }
    /// The screens passed through to reach this one, oldest first. Back returns to the last.
    private(set) var trail = [Stop]()

    /// One screen: a panel, and the project it lists when it is the process list.
    struct Stop: Hashable {
        let panel: Panel
        var project: ProcessKit.Group?
    }

    var here: Stop { Stop(panel: panel, project: panel == .processes ? selection : nil) }

    /// How far each screen was scrolled when it was last in view, so Back returns to the same place.
    @ObservationIgnored var scrolls = [Stop: CGFloat]()

    /// Where Back goes. Nil on Home with nothing behind it.
    var behind: Stop? { trail.last ?? (panel == .home ? nil : Stop(panel: .home)) }

    /// Starts over at a screen, as the rail, the shelf and the menu bar do.
    func show(_ destination: Panel, project: ProcessKit.Group? = nil) {
        trail = []
        if let project { selection = project }
        panel = destination
        // Starting over at a screen starts at its top. What Back leads to keeps its place.
        scrolls[here] = nil
    }

    /// Goes on from the screen in view, so Back returns to it.
    func open(_ destination: Panel, project: ProcessKit.Group? = nil) {
        // Home is where every trail starts, so it never has a Back of its own.
        if destination == .home { return show(.home) }
        let from = here
        let next = Stop(panel: destination, project: destination == .processes ? project ?? selection : nil)
        guard next != from else { return }
        // Going on to a screen already passed through returns to it.
        if let seen = trail.firstIndex(of: next) { trail.removeSubrange(seen...) } else { trail.append(from); scrolls[next] = nil }
        if let project { selection = project }
        panel = destination
    }

    func back() {
        guard let stop = behind else { return }
        trail = Array(trail.dropLast())
        if let project = stop.project { selection = project }
        panel = stop.panel
    }

    /// `snapshot` stands in for a first sample, for views drawn before sampling starts.
    init(freezer: Freezer = Freezer(), snapshot: Snapshot? = nil) {
        self.freezer = freezer
        self.snapshot = snapshot
        freezer.quit = { [reclaimer] in reclaimer.quit($0) }
        freezer.feed = tabFeed
    }

    @ObservationIgnored private(set) var mainVisible = false
    /// What is open for a moment and read closely while it is: the menu bar popover and the launcher.
    @ObservationIgnored private var glancing = Set<String>()
    /// The surfaces that list quiet projects, so agent sessions are read while any of them is up, at the slow pace.
    @ObservationIgnored private var watching = Set<String>()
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
        let mac = ScoutChat.Topic(id: "mac", title: "Scout", detail: "Everything on this Mac",
                                  starters: ["What should I rest first?", "What is using the most memory?", "Why is memory tight?"])
        switch target {
        case .mac:
            chat.open(mac, facts: snapshot.scoutFacts, library: scout)
        case .project(let project):
            let detail = memoryLabel(project.bytes) + " · " + processes(project.processes.reduce(0) { $0 + $1.size })
            let topic = ScoutChat.Topic(id: "project " + (project.id.path ?? project.id.name), title: project.id.name, detail: detail,
                                        starters: ["What is running here?", "What can I rest or clear?", "Why is this using so much memory?"])
            chat.open(topic, facts: project.scoutFacts(sessions: snapshot.sessions, snapshot: snapshot, now: updated), library: scout)
        case .process(let node):
            guard let subject = ScoutSubject.inventory(snapshot.projects).first(where: { $0.path == node.path }) else {
                return chat.open(mac, facts: snapshot.scoutFacts, library: scout)
            }
            ask(about: subject, in: snapshot, from: node.id.pid)
        case .subject(let seen):
            // The readings are taken again, so a question asked later is not about an old snapshot.
            ask(about: ScoutSubject.inventory(snapshot.projects).first { $0.id == seen.id } ?? seen, in: snapshot)
        }
    }

    /// `pid` is the process the question started from, when it started from one.
    private func ask(about subject: ScoutSubject, in snapshot: Snapshot, from pid: Int32? = nil) {
        func processes(_ count: Int) -> String { count == 1 ? "1 process" : "\(count) processes" }
        Task {
            let points = await monitor.scoutHistory(for: subject.largest.id)
            let topic = ScoutChat.Topic(id: subject.id, title: subject.title,
                                        detail: memoryLabel(subject.bytes) + " · " + processes(subject.count),
                                        starters: ["What is this?", "Is it safe to clear?", "Why is it using this much memory?"],
                                        subject: subject)
            let places = subject.groups.map(\.name).sorted().joined(separator: ", ")
            let facts = ScoutReport(subject: subject, snapshot: snapshot, points: points).facts()
                + ["Executable path: " + (subject.path as NSString).abbreviatingWithTildeInPath, "Runs in: " + places]
                + subject.treeFacts(snapshot: snapshot, now: updated, asked: pid)
            chat.open(topic, facts: facts, library: scout)
        }
    }

    func setMainVisible(_ visible: Bool) {
        guard mainVisible != visible else { return }
        mainVisible = visible
        if visible { refresh() }
    }

    func setCompanionVisible(_ visible: Bool, as surface: String = "popover") {
        guard glancing.contains(surface) != visible else { return }
        if visible { glancing.insert(surface) } else { glancing.remove(surface) }
        if visible && !mainVisible { refresh() }
    }

    func setShelfVisible(_ visible: Bool) { setWatching("shelf", visible) }

    /// A surface that lists quiet projects says when it is up.
    func setWatching(_ surface: String, _ on: Bool) {
        guard watching.contains(surface) != on else { return }
        if on { watching.insert(surface) } else { watching.remove(surface) }
        if on { refresh() }
    }

    func start() {
        TabMapSetup.refresh()
        tabFeed.build = TabMapSetup.build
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
            let next = await monitor.sample(includeAgents: !watching.isEmpty || mainVisible && sessionPanels.contains(panel),
                                            recordHistory: true, origins: mainVisible)
            sampling = false
            apply(next)
            onSample?(next)
            pending = nil
            // Something on its way to rest or back is followed closely, so the shelf shows it land.
            let moving = !freezer.stopping.isEmpty || !freezer.opening.isEmpty || freezer.reading > 0
            schedule(after: mainVisible || !glancing.isEmpty || moving ? 2 : 15)
        }
    }

    /// What one sample does to the model. Separate so a test can feed it snapshots without sampling.
    func apply(_ next: Snapshot) {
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
        if let cpu = next.systemCPU { cpuHistory = Array(cpuHistory.suffix(59)) + [cpu] }
        if let swap = next.swapUsed { swapHistory = Array(swapHistory.suffix(59)) + [Double(swap)] }
    }
}
