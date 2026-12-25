import AppKit
import ChromeKit
import ProcessKit
import SwiftUI

/// Ends things so they can be started again, and remembers how. What it keeps is shown as shadows.
@MainActor @Observable
final class Freezer {
    /// What one rest would end, laid out for the user to check before anything stops.
    struct Plan: Identifiable {
        struct Command: Identifiable {
            let node: ProcessNode
            var title: String
            var command: String
            var id: ProcessID { node.id }
        }

        /// An app that would be asked to quit.
        struct App: Identifiable {
            let app: AppGroup
            let title: String
            /// A terminal emulator, which takes what runs in its tabs with it.
            var terminal = false
            var id: String { app.id }
        }

        /// A browser window that would rest where it is.
        struct Window: Identifiable {
            /// The browser's main process, and the bundle that opens it again.
            let browser: ProcessID
            let app: String
            let appName: String
            /// Chrome's own ID for the window.
            let window: Int
            let title: String
            let tabs: Int
            let hosts: [String]
            let bytes: UInt64
            var id: String { "\(browser.pid) \(window)" }
        }

        let id = UUID()
        /// What is resting, in words that finish "Rest …?".
        let name: String
        /// The project folder, when everything listed sits in one.
        let project: String?
        let sessions: [AgentSession]
        var commands: [Command]
        /// The lines that are ticked.
        var sessionPicks: Set<AgentSession.Key>
        var commandPicks: Set<ProcessID>
        var note = ""
        /// The terminal device of each session whose Ghostty tab can close once it has stopped.
        var tabs = [AgentSession.Key: String]()
        /// Whether those tabs close. The session wakes in a new tab either way.
        var closeTabs = true
        var apps = [App]()
        var windows = [Window]()
        /// Whether a browser window closes when it rests, as an app quits. Off, it stays open in the browser, unloaded.
        var closeWindows = true
        var appPicks = Set<String>()
        var windowPicks = Set<String>()
        /// Agent sessions in the same place that cannot rest.
        let held: Int
        /// What else keeps running, in words that follow a list, such as "everything else in Stasis".
        let staying: String

        var chosenSessions: [AgentSession] { sessions.filter { sessionPicks.contains($0.id) } }
        /// How many tabs would close with what is ticked.
        var closing: Int { closeTabs ? chosenSessions.filter { tabs[$0.id] != nil }.count : 0 }
        var chosenCommands: [Command] { commands.filter { commandPicks.contains($0.id) } }
        var chosenApps: [App] { apps.filter { appPicks.contains($0.id) } }
        var chosenWindows: [Window] { windows.filter { windowPicks.contains($0.id) } }
        var count: Int { chosenSessions.count + chosenCommands.count + chosenApps.count + chosenWindows.count }
        var bytes: UInt64 {
            chosenSessions.reduce(0) { $0 + $1.bytes } + chosenCommands.reduce(0) { $0 + $1.node.bytes }
                + chosenApps.reduce(0) { $0 + $1.app.bytes } + chosenWindows.reduce(0) { $0 + $1.bytes }
        }
    }

    /// What the last rest did, shown on Home until it is dismissed.
    struct Outcome: Identifiable {
        let id = UUID()
        let name: String
        var items: [UUID]
        /// Memory in use just before anything stopped.
        let usedBefore: UInt64?
        let at: Date
    }

    private(set) var items = [Frozen]()
    /// Asked to stop, and not gone yet.
    private(set) var stopping = [UUID: Date]()
    /// Conversations that are open somewhere right now.
    private(set) var live = Set<UUID>()
    private(set) var opening = Set<UUID>()
    /// Shadows whose terminal tab closes once they have stopped, with the device of each.
    @ObservationIgnored private var closing = [UUID: String]()
    /// Where each resting browser window was last seen in Chrome: the browser's PID and Chrome's ID for the window.
    @ObservationIgnored private var windows = [UUID: (browser: Int32, window: Int)]()
    /// Browser windows that were asked to close and are not gone yet, with where each was.
    @ObservationIgnored private var leaving = [UUID: (browser: Int32, window: Int)]()
    /// Browser windows being read before they go to sleep.
    private(set) var reading = 0
    /// Asks an app to quit the way Command–Q does. Set by whoever owns the Reclaimer.
    @ObservationIgnored var quit: (([AppGroup]) -> Void)?
    /// Chrome's windows are rested and woken through the Tab Map extension.
    @ObservationIgnored var feed: TabFeed?
    var problem: String?
    var plan: Plan?
    var outcome: Outcome?
    @ObservationIgnored private let store: FreezerStore
    /// An unreadable file is left alone, never replaced.
    private(set) var unreadable = false

    init(store: FreezerStore = FreezerStore()) {
        self.store = store
        do { items = try store.load() } catch {
            unreadable = true
            problem = "The shadows file could not be read, so resting is off. It is unchanged at \(FreezerStore.path)."
        }
    }

    var frozen: [Frozen] { items.filter { $0.resumed == nil }.sorted { $0.frozen > $1.frozen } }
    var resumed: [Frozen] {
        items.filter { $0.resumed != nil }.sorted { ($0.resumed ?? .now) > ($1.resumed ?? .now) }
    }

    /// Opens the receipt. Nothing stops until the user confirms it there.
    /// `picked` are the sessions ticked to begin with: all of them when nil. Commands start unticked unless `pickCommands`,
    /// because Stasis cannot tell whether a server is in the middle of something.
    func propose(_ name: String, project: String? = nil, sessions: [AgentSession], picked: [AgentSession]? = nil,
                 commands: [ProcessNode] = [], pickCommands: Bool = false, held: Int = 0, staying: String) {
        var lines = [Plan.Command]()
        // Stasis and what launched it are never offered.
        for node in commands where !Reclaim.own.contains(where: node.contains(pid:)) {
            guard let command = node.launchCommand else { continue }
            let folder = (node.directory as NSString).lastPathComponent
            lines.append(Plan.Command(node: node, title: "\(folder) · \(node.name)", command: command))
        }
        if sessions.isEmpty && lines.isEmpty {
            problem = commands.count == 1 ? "Stasis could not read how \(commands[0].name) was started, so it cannot rest it."
                : "There is nothing here that Stasis can rest."
            return
        }
        var next = Plan(name: name, project: project, sessions: sessions, commands: lines,
                        sessionPicks: Set((picked ?? sessions).map(\.id)), commandPicks: pickCommands ? Set(lines.map(\.id)) : [],
                        held: held, staying: staying)
        // A tmux pane closes by itself. Other terminals are left as they are for now.
        for session in sessions where session.claude?.multiplexed != true {
            let place = Whereabouts.find(session.id.process.pid)
            if place.tmux == nil, let device = place.terminal,
               place.bundle.flatMap({ Bundle(path: $0)?.bundleIdentifier }) == "com.mitchellh.ghostty" { next.tabs[session.id] = device }
        }
        next.closeTabs = UserDefaults.standard.object(forKey: "restClosesTabs") as? Bool ?? true
        plan = next
    }

    /// Opens the receipt for one app. It is asked to quit, and can ask to save first.
    func propose(app: AppGroup, title: String, terminal: Bool = false) {
        guard !app.roots.contains(where: { node in Reclaim.own.contains(where: node.contains(pid:)) }) else {
            problem = "Stasis runs from \(title), so it stays open."
            return
        }
        plan = Plan(name: title, project: nil, sessions: [], commands: [], sessionPicks: [], commandPicks: [],
                    apps: [Plan.App(app: app, title: title, terminal: terminal)], appPicks: [app.id], held: 0, staying: "everything else on this Mac")
    }

    /// Opens the receipt for browser windows. `picked` are ticked to begin with: all of them when nil.
    func propose(windows: [Plan.Window], picked: [Plan.Window]? = nil, others: Int) {
        guard let first = windows.first else { return }
        let name = windows.count == 1 ? "this \(first.appName) window" : "\(first.appName) windows"
        let rest = others == 0 ? first.appName : "\(first.appName) and its other " + (others == 1 ? "window" : "\(others) windows")
        var next = Plan(name: name, project: nil, sessions: [], commands: [], sessionPicks: [], commandPicks: [],
                        windows: windows, windowPicks: Set((picked ?? windows).map(\.id)), held: 0, staying: rest)
        next.closeWindows = Self.closesWindows
        plan = next
    }

    /// Whether resting a browser window closes it. The choice made on the last receipt is kept.
    static var closesWindows: Bool { UserDefaults.standard.object(forKey: "restClosesWindows") as? Bool ?? true }

    /// The plan that was just proposed, for a caller that shows the receipt in a window of its own.
    func takePlan() -> Plan? {
        defer { plan = nil }
        return plan
    }

    /// Rests one command, such as a dev server.
    func propose(_ node: ProcessNode) {
        let folder = (node.directory as NSString).lastPathComponent
        propose(node.name, sessions: [], commands: [node], pickCommands: true,
                staying: folder.isEmpty ? "everything else" : "everything else in \(folder)")
    }

    /// Ends what is ticked on the plan and keeps a shadow of each. `used` is the memory in use right now.
    func rest(_ plan: Plan, used: UInt64?) {
        let before = Set(items.map(\.id))
        UserDefaults.standard.set(plan.closeTabs, forKey: "restClosesTabs")
        if !plan.chosenWindows.isEmpty { UserDefaults.standard.set(plan.closeWindows, forKey: "restClosesWindows") }
        var problems = freeze(plan.chosenSessions, note: plan.note, tabs: plan.closeTabs ? plan.tabs : [:])
        for command in plan.chosenCommands {
            if let trouble = freeze(command, note: plan.note, project: plan.project) { problems.append(trouble) }
        }
        for app in plan.chosenApps {
            if let trouble = freeze(app, note: plan.note) { problems.append(trouble) }
        }
        let made = items.filter { !before.contains($0.id) }
        let closing = plan.chosenWindows
        if !made.isEmpty || !closing.isEmpty {
            outcome = Outcome(name: plan.name, items: made.map(\.id), usedBefore: used, at: .now)
        }
        if !problems.isEmpty { problem = problems.joined(separator: "\n\n") }
        guard !closing.isEmpty else { return }
        // Chrome is asked what each window holds before it goes to sleep, one window at a time.
        let mark = outcome?.id
        reading += closing.count
        Task {
            var troubles = [String]()
            for window in closing {
                switch await freeze(window, note: plan.note, close: plan.closeWindows) {
                case .success(let id): if outcome?.id == mark { outcome?.items.append(id) }
                case .failure(let trouble): troubles.append(trouble.text)
                }
                reading -= 1
            }
            if !troubles.isEmpty { problem = ([problem].compactMap { $0 } + troubles).joined(separator: "\n\n") }
        }
    }

    private struct Trouble: Error { let text: String }

    /// The app is asked to quit once its shadow is written. It can still ask the user to save.
    private func freeze(_ line: Plan.App, note: String) -> String? {
        guard let quit else { return "\(line.title) could not be asked to quit." }
        guard let main = line.app.main.first ?? line.app.roots.first, Reclaim.identity(of: main.id.pid) == main.id else {
            return "\(line.title) has already closed."
        }
        // One shadow per app. An older one, woken or not, gives way and hands on its note.
        let earlier = items.filter { $0.kind == .app && $0.app == line.app.id }
        let item = Frozen(app: line.app.id, title: line.title, note: note.isEmpty ? earlier.first { !$0.note.isEmpty }?.note ?? "" : note,
                          bytes: line.app.bytes, process: main.id)
        guard replace(earlier, with: item) else { return nil }
        stopping[item.id] = .now
        quit([line.app])
        return nil
    }

    /// Chrome says what the window holds and that is written to disk first, as an app's shadow is before it quits.
    /// Then the window closes, and Wake builds it again from what was written. With `close` off it is put to sleep
    /// where it is instead: unloaded and minimised, with nothing closed, and what was written is the way back if it is lost.
    private func freeze(_ line: Plan.Window, note: String, close: Bool) async -> Result<UUID, Trouble> {
        guard let feed, let found = await feed.describe(window: line.window, browser: line.browser.pid) else {
            return .failure(Trouble(text: "\(line.appName) did not say what is in “\(line.title)”, so the window was left open. "
                + "Check that the Stasis Tab Map extension is on and up to date in that profile."))
        }
        let plain = found.window.tabs.map { Frozen.Page(url: $0.url, title: $0.title, pinned: $0.pinned, group: $0.group) }
        // The site icons are kept too, so the window can be drawn while it rests. They are only in memory otherwise.
        let marks = feed.icons(for: plain, window: line.window, browser: line.browser.pid)
        let pages = zip(plain, marks.keys).map { Frozen.Page(url: $0.url, title: $0.title, pinned: $0.pinned, icon: $1, group: $0.group) }
        let showing = found.window.tabs.firstIndex(where: \.active)
        let front = found.window.tabs[showing ?? 0].title
        // A window closes only if all of it was written down and can be built again. Chrome describes 500 tabs at most.
        if close, pages.count >= 500
            || !TabFeed.Opening(id: "", pages: pages, showing: showing, place: found.window.place, groups: found.window.groups).fits {
            return .failure(Trouble(text: "“\(line.title)” holds more tabs than Stasis can build again, so it was left open. "
                + "It can still rest where it is: rest it again with Keep it open switched on."))
        }
        let item = Frozen(window: front.isEmpty ? line.title : front, app: line.app, pages: pages, showing: showing,
                          profile: found.profile, seat: close ? nil : line.window, icons: marks.pictures.isEmpty ? nil : marks.pictures,
                          place: found.window.place, folder: ChromeProfile.folder(named: found.profile, extension: TabMapSetup.ident),
                          groups: found.window.groups,
                          note: note, bytes: line.bytes, process: line.browser)
        guard replace([], with: item) else { return .failure(Trouble(text: "“\(line.title)” was left open.")) }
        if close {
            guard feed.close(window: line.window, browser: line.browser.pid) else {
                _ = replace([item], with: [])
                return .failure(Trouble(text: "\(line.appName) stopped answering, so “\(line.title)” was left open and no shadow was kept."))
            }
            stopping[item.id] = .now
            leaving[item.id] = (line.browser.pid, line.window)
            return .success(item.id)
        }
        guard feed.sleep(window: line.window, browser: line.browser.pid, id: item.id) else {
            _ = replace([item], with: [])
            return .failure(Trouble(text: "\(line.appName) stopped answering, so “\(line.title)” was left as it was and no shadow was kept."))
        }
        stopping[item.id] = .now
        return .success(item.id)
    }

    /// Returns what went wrong, in sentences. Empty when every session went to rest.
    private func freeze(_ sessions: [AgentSession], note: String, tabs: [AgentSession.Key: String]) -> [String] {
        var skipped = [String]()
        var problems = [String]()
        for session in sessions {
            guard var item = session.freeze() else { skipped.append(session.title); continue }
            let earlier = items.filter { $0.thread == item.thread }
            item.note = note.isEmpty ? earlier.first { !$0.note.isEmpty }?.note ?? "" : note
            do { try store.backUp(item) } catch {
                problems.append("\(item.title) was left running, because its conversation could not be copied. " + error.localizedDescription)
                break
            }
            guard replace(earlier, with: item) else {
                store.deleteCopy(item)
                break
            }
            if Reclaim.end(item.process) {
                stopping[item.id] = .now
                closing[item.id] = tabs[session.id]
                earlier.forEach(store.deleteCopy)
            } else {
                _ = replace([item], with: earlier)
                store.deleteCopy(item)
                skipped.append(item.title)
            }
        }
        if !skipped.isEmpty {
            problems.append("Left running, because it changed since the list was drawn: " + skipped.joined(separator: ", ") + ".")
        }
        return problems
    }

    private func freeze(_ line: Plan.Command, note: String, project: String?) -> String? {
        let node = line.node
        guard Reclaim.identity(of: node.id.pid) == node.id else { return "\(node.name) has already ended." }
        let item = Frozen(title: line.title, directory: node.directory, command: line.command, note: note,
                          bytes: node.bytes, project: project, process: node.id)
        guard replace([], with: item) else { return nil }
        if Reclaim.end(tree: node) > 0 {
            stopping[item.id] = .now
            return nil
        }
        _ = replace([item], with: [])
        return "\(node.name) could not be stopped, so it was left as it was."
    }

    /// The record is written before anything ends. If it cannot be, nothing ends.
    private func replace(_ old: [Frozen], with new: Frozen) -> Bool { replace(old, with: [new]) }

    @discardableResult
    private func replace(_ old: [Frozen], with new: [Frozen]) -> Bool {
        let gone = Set(old.map(\.id))
        return write(items.filter { !gone.contains($0.id) } + new)
    }

    private func write(_ next: [Frozen]) -> Bool {
        guard !unreadable else { return false }
        do {
            try store.save(next)
            items = next
            return true
        } catch {
            problem = "The shadow could not be saved, so nothing was stopped. " + error.localizedDescription
            return false
        }
    }

    func update(_ item: Frozen, _ change: (inout Frozen) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        var next = items
        change(&next[i])
        if next != items { _ = write(next) }
    }

    func remove(_ item: Frozen) {
        if replace([item], with: []) { store.deleteCopy(item) }
    }

    func hasCopy(_ item: Frozen) -> Bool { store.hasCopy(item) }

    /// Puts the conversation back if Claude Code has cleaned it up.
    private func restore(_ item: Frozen) -> Bool {
        do { try store.restore(item) } catch {
            problem = "The conversation for \(item.title) could not be put back. " + error.localizedDescription
            return false
        }
        return true
    }

    /// The command of a session or command, or the addresses of a window, one to a line.
    func copy(_ item: Frozen) {
        guard restore(item) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.pages.map { $0.map(\.url).joined(separator: "\n") } ?? item.line, forType: .string)
    }

    func resume(_ item: Frozen, in terminal: TerminalApp) { resume([item], in: terminal) }

    /// Wakes one at a time, commands first, so a conversation comes back to a server that is already starting.
    /// Stops at the first tab that does not open, because the rest would fail the same way.
    /// Apps and browser windows open by themselves, each in its own time.
    func resume(_ group: [Frozen], in terminal: TerminalApp) {
        let ready = group.filter { !opening.contains($0.id) && stopping[$0.id] == nil }
        opening.formUnion(ready.map(\.id))
        for item in ready where item.kind == .app || item.kind == .window {
            Task {
                if item.kind == .app { await open(app: item) } else { await open(window: item) }
                opening.remove(item.id)
            }
        }
        let lines = ready.filter { $0.kind == .session || $0.kind == .command }
        let order = lines.filter { $0.thread == nil } + lines.filter { $0.thread != nil }
        guard !order.isEmpty else { return }
        Task {
            var failed = false
            for item in order {
                if !failed, restore(item) {
                    if let failure = await terminal.open(item) {
                        failed = true
                        copy(item)
                        problem = "\(terminal.rawValue) did not open a tab. The command for \(item.title) is on your clipboard, so you can paste it into any terminal.\n\n" + failure
                    } else {
                        update(item) { $0.resumed = .now }
                    }
                }
                opening.remove(item.id)
            }
        }
    }

    /// Opens the app again. macOS and the app decide which of its windows come back.
    private func open(app item: Frozen) async {
        guard let path = item.app, FileManager.default.fileExists(atPath: path) else {
            problem = "\(item.title) is no longer where it was, at \(item.app ?? "an unknown place"). Open it yourself, then remove this shadow."
            return
        }
        do {
            _ = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration())
            update(item) { $0.resumed = .now }
        } catch {
            problem = "\(item.title) could not be opened. " + error.localizedDescription
        }
    }

    /// Wakes the window where it rests in Chrome. One that is not resting there, because it closed when it rested
    /// or has gone since, is built again from its addresses, in the profile it came from. Chrome is started first if it is not running.
    private func open(window item: Frozen) async {
        guard let feed, let profile = item.profile, let pages = item.pages, let path = item.app else { return }
        let name = (path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
        if feed.resting(item.id) != nil {
            if await feed.wake(item.id) {
                windows[item.id] = nil
                update(item) { $0.resumed = .now }
                NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == path }?.activate()
            } else {
                problem = "\(name) did not wake “\(item.title)”. It is still resting there, minimised. Open any of its tabs to wake it by hand."
            }
            return
        }
        if !feed.connected(profile: profile) {
            let running = NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.path == path }
            // A profile whose last window closed is no longer open in the browser, and neither is its extension.
            // The browser is told to open a window in that profile, by the folder the profile lives in.
            let folder = item.folder ?? ChromeProfile.folder(named: profile, extension: TabMapSetup.ident)
            let asks = folder.map { ["--profile-directory=\($0)"] } ?? []
            var asked = !running
            if !running {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.arguments = asks
                _ = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: configuration)
            } else if !asks.isEmpty, let binary = Bundle(path: path)?.executableURL {
                // Run again while it is open, the browser hands the request to the copy that is running and leaves.
                let hand = Process()
                hand.executableURL = binary
                hand.arguments = asks
                hand.standardOutput = FileHandle.nullDevice
                hand.standardError = FileHandle.nullDevice
                asked = (try? hand.run()) != nil
            }
            // A profile's extension reports within a few seconds of its first window opening.
            for _ in 0..<(asked ? 40 : 6) where !feed.connected(profile: profile) { try? await Task.sleep(for: .milliseconds(500)) }
            // Chrome may bring the resting window back with the rest of its last session, a moment after it starts.
            if !running { for _ in 0..<6 where feed.resting(item.id) == nil { try? await Task.sleep(for: .milliseconds(500)) } }
            if feed.resting(item.id) != nil { return await open(window: item) }
        }
        guard feed.connected(profile: profile) else {
            problem = "\(name) is open, but not the profile “\(item.title)” rested from, or its Stasis Tab Map extension is off. "
                + "Open a window in that profile and wake it again. To open its tabs in whichever \(name) window is in front, "
                + "right-click the shadow and choose Open in Front Window."
            return
        }
        // It is not resting in Chrome, so it is built. Whether a window like it is open already is not looked into:
        // that was a guess from the pages windows hold, and a wrong guess left a closed window unbuilt and out of
        // sight. A second copy of a window is the smaller mistake.
        let ask = TabFeed.Opening(id: item.id.uuidString, pages: pages, showing: item.showing, place: item.place, groups: item.groups)
        guard let count = await feed.open(ask, profile: profile), count > 0 else {
            problem = "\(name) did not open “\(item.title)”. Its shadow is kept. To get its addresses, right-click the shadow and choose Copy Links."
            return
        }
        update(item) { $0.resumed = .now }
        NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == path }?.activate()
        if count < pages.count {
            let missing = pages.count - count
            problem = "“\(item.title)” is open again, without " + (missing == 1 ? "1 page" : "\(missing) pages")
                + " that \(name) does not let an extension open. Copy Links on the woken shadow lists every address."
        }
    }

    /// Opens a window's pages as tabs in whichever window of the browser is in front, whatever its profile.
    func openInFront(_ item: Frozen) {
        guard let path = item.app, let pages = item.pages else { return }
        let urls = pages.compactMap { URL(string: $0.url) }.filter { ["http", "https", "file"].contains($0.scheme?.lowercased() ?? "") }
        guard !urls.isEmpty else {
            problem = "None of the pages in “\(item.title)” has an address that can be opened from outside the browser."
            return
        }
        NSWorkspace.shared.open(urls, withApplicationAt: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration()) { _, error in
            Task { @MainActor in
                if let error { self.problem = "“\(item.title)” could not be opened. " + error.localizedDescription }
                else { self.update(item) { $0.resumed = .now } }
            }
        }
    }

    func settle(_ sessions: [AgentSession], at now: Date) {
        for (id, since) in stopping {
            // A browser window that was asked to close is at rest once no report lists it. Chrome may be asking
            // whether to leave a page, which takes a person a while, as an app asking to save does. If the profile
            // stops reporting, the window was its last, and it has gone with it.
            if let item = items.first(where: { $0.id == id }), let was = leaving[id] {
                if feed?.has(window: was.window, browser: was.browser, now: now) != true {
                    stopping[id] = nil
                    leaving[id] = nil
                } else if now.timeIntervalSince(since) > 90 {
                    stopping[id] = nil
                    leaving[id] = nil
                    remove(item)
                    problem = "“\(item.title)” is still open in \(item.appName). A page in it may be asking whether to leave. No shadow was kept."
                }
                continue
            }
            // A browser window that rests where it is, is at rest once Chrome lists it as resting. The browser itself keeps running.
            if let item = items.first(where: { $0.id == id }), item.kind == .window {
                if let place = feed?.resting(id, now: now) {
                    stopping[id] = nil
                    windows[id] = place
                } else if now.timeIntervalSince(since) > 15 {
                    stopping[id] = nil
                    remove(item)
                    problem = "\(item.appName) did not put “\(item.title)” to rest, so it was left as it was and no shadow was kept."
                }
                continue
            }
            guard let item = items.first(where: { $0.id == id }),
                  Reclaim.identity(of: item.pid) == item.process else {
                stopping[id] = nil
                // Its tab goes too, unless something else turns out to be running there.
                if let device = closing.removeValue(forKey: id) { Task { _ = await Jump.closeIdleGhosttyTab(on: device) } }
                // Again, now that the session has written its last lines.
                if let item = items.first(where: { $0.id == id }) {
                    do { try store.backUp(item) } catch {
                        problem = "\(item.title) is resting, but its final copy could not be made. The earlier copy is kept. "
                            + error.localizedDescription
                    }
                }
                continue
            }
            // An app can be asking to save, which takes a person longer than a process takes to stop.
            guard now.timeIntervalSince(since) > (item.kind == .app ? 90 : 15) else { continue }
            stopping[id] = nil
            closing[id] = nil
            remove(item)
            problem = item.kind == .app ? "\(item.title) is still open. It may be asking to save. No shadow was kept."
                : "\(item.title) did not stop when asked, so it was left running and no shadow was kept."
        }
        // An app that was opened some other way, such as from the Dock, is no longer resting.
        // The process that rested does not count, in case macOS still lists it for a moment.
        let resting = frozen.filter { $0.kind == .app && stopping[$0.id] == nil && !opening.contains($0.id) }
        if !resting.isEmpty {
            let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
            for item in resting where running.contains(where: { $0.bundleURL?.path == item.app && $0.processIdentifier != item.pid }) {
                update(item) { $0.resumed = now }
            }
        }
        // A window that rested where it was, and that Chrome no longer lists as resting, is awake only when Chrome
        // still lists that very window: one of its tabs was opened there. Anything else leaves its shadow resting,
        // and Wake builds it again from its addresses. Nothing here guesses which window is which from their pages.
        if let feed {
            for item in frozen where item.kind == .window && stopping[item.id] == nil && !opening.contains(item.id) {
                if let place = feed.resting(item.id, now: now) {
                    windows[item.id] = place
                } else if let profile = item.profile, feed.connected(profile: profile, now: now) {
                    let last = windows.removeValue(forKey: item.id) ?? item.seat.map { (browser: item.pid, window: $0) }
                    // A window that closed when it rested has no window to be listed, so it rests until Wake builds it.
                    if last.map({ feed.has(window: $0.window, browser: $0.browser, now: now) }) == true { update(item) { $0.resumed = now } }
                }
            }
            // The mark is what says a window rests. One that Chrome lists under its mark is resting, whatever was written here.
            for item in items where item.kind == .window && item.resumed != nil && stopping[item.id] == nil && !opening.contains(item.id) {
                if let place = feed.resting(item.id, now: now) {
                    windows[item.id] = place
                    update(item) { $0.resumed = nil }
                }
            }
        }
        // The slower background samples carry no sessions.
        guard !sessions.isEmpty else { return }
        live = Set(sessions.compactMap(\.id.thread))
        // Also notices a conversation the user resumed by hand.
        for item in frozen where stopping[item.id] == nil {
            if sessions.contains(where: { $0.id.thread == item.thread && item.thread != nil && $0.id.process != item.process }) {
                update(item) { $0.resumed = now }
            }
        }
    }
}

extension FreezerStore {
    static let path = "~/Library/Application Support/Stasis/freezer.json"
}

/// Where Wake opens a tab. macOS asks once before Stasis may control either app.
enum TerminalApp: String, CaseIterable, Identifiable {
    case ghostty = "Ghostty", terminal = "Terminal"
    var id: Self { self }

    static var installed: [Self] {
        allCases.filter { $0 == .terminal || NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.mitchellh.ghostty") != nil }
    }

    private var script: String {
        switch self {
        case .ghostty: """
            on run argv
                tell application "Ghostty"
                    set setup to new surface configuration
                    set initial working directory of setup to item 1 of argv
                    set initial input of setup to (item 2 of argv) & linefeed
                    if (count of windows) > 0 then
                        new tab in front window with configuration setup
                    else
                        new window with configuration setup
                    end if
                    activate
                end tell
            end run
            """
        case .terminal: """
            on run argv
                tell application "Terminal"
                    do script (item 2 of argv)
                    activate
                end tell
            end run
            """
        }
    }

    func open(_ item: Frozen) async -> String? { await open(directory: item.directory, line: item.line) }

    /// Nil on success. Values travel as arguments, never as script text.
    func open(directory: String, line: String) async -> String? {
        await appleScript(script, [directory, line]).problem
    }
}
