import AppKit
import ChromeKit
import ProcessKit
import SwiftUI

/// What every surface outside the main window can reach: what is resting, what has gone quiet, and what is open.
/// The launcher, the notch, the menu bar and the Dock menu all list from here, so they agree with the shelf.
@MainActor struct Reach {
    struct Item: Identifiable {
        enum What { case resting(ShadowGroup), place(Place), app(AppEntry), window(Spot) }

        let what: What
        let id: String
        let name: String
        let detail: String
        /// What resting it would free, what it holds now, or what it keeps free while it rests.
        let bytes: UInt64
    }

    let resting: [Item]
    /// Running and past the quiet time, so resting it is suggested. The largest first.
    let quiet: [Item]
    /// Everything else that is open: projects, apps and browser windows.
    let open: [Item]

    var restingBytes: UInt64 { resting.reduce(0) { $0 + $1.bytes } }
    var quietBytes: UInt64 { quiet.reduce(0) { $0 + $1.bytes } }

    init(_ model: MonitorModel, quietMinutes: Int) {
        let now = model.updated, limit = Double(quietMinutes) * 60
        resting = model.restingGroups.map { group in
            Item(what: .resting(group), id: "resting " + group.id, name: group.name,
                 detail: group.brief + " · resting " + ago(now.timeIntervalSince(group.latest)), bytes: group.bytes)
        }
        var quiet = [Item](), open = [Item]()
        let places = model.snapshot.map { Place.all(in: $0, at: now, quietMinutes: quietMinutes) } ?? []
        for place in places {
            let id = "project " + (place.id.path ?? place.id.name)
            if place.isQuiet(after: quietMinutes) {
                quiet.append(Item(what: .place(place), id: id, name: place.id.name,
                                  detail: "quiet for " + ago(place.quiet ?? 0) + " · " + place.summary,
                                  bytes: place.due.reduce(0) { $0 + $1.bytes }))
            } else {
                open.append(Item(what: .place(place), id: id, name: place.id.name,
                                 detail: place.summary + (place.working ? " · an agent is working" : ""), bytes: place.project.bytes))
            }
        }
        for entry in model.openApps {
            if let node = entry.app.roots.first(where: \.isChrome) {
                let browser = entry.title.replacingOccurrences(of: "Google ", with: "")
                for spot in Spot.all(entry, node, feed: model.tabFeed, at: now, quietAfter: limit) {
                    let detail = "\(browser) window · \(spot.summary)"
                    if let idle = spot.quiet {
                        quiet.append(Item(what: .window(spot), id: spot.id, name: spot.title,
                                          detail: detail + " · not looked at for " + ago(idle), bytes: spot.bytes))
                    } else {
                        open.append(Item(what: .window(spot), id: spot.id, name: spot.title, detail: detail, bytes: spot.bytes))
                    }
                }
            }
            if model.idle(entry, after: limit) {
                let unused = model.reclaimer.unused(entry.running?.processIdentifier, at: now)
                quiet.append(Item(what: .app(entry), id: "app " + entry.id, name: entry.title,
                                  detail: "App · not used for " + ago(unused), bytes: entry.app.bytes))
            } else {
                open.append(Item(what: .app(entry), id: "app " + entry.id, name: entry.title,
                                 detail: entry.front ? "App · in front" : "App · open", bytes: entry.app.bytes))
            }
        }
        self.quiet = quiet.sorted { $0.bytes > $1.bytes }
        self.open = open.sorted { $0.bytes > $1.bytes }
    }
}

extension MonitorModel {
    /// The apps that are open, without Stasis and what launched it.
    var openApps: [AppEntry] {
        AppEntry.all(snapshot?.projects.first { $0.id == .apps }?.processes ?? []).filter { $0.kind == .open && !$0.own }
    }

    /// Whether an app is offered for rest: large, behind the others, and unused for that long.
    /// A browser is offered window by window. A terminal never is, because everything running in its tabs would end with it.
    func idle(_ entry: AppEntry, after limit: TimeInterval) -> Bool {
        !entry.front && !entry.app.roots.contains(where: \.isChrome) && entry.app.bytes >= 150 << 20 && !entry.isTerminal
            && reclaimer.unused(entry.running?.processIdentifier, at: updated) >= limit
    }

    /// What is resting, a group for each project folder, app or browser window. The most recently rested first.
    var restingGroups: [ShadowGroup] {
        ShadowGroup.all(freezer.frozen, projects: snapshot?.projects.compactMap(\.id.path) ?? [])
    }
}

extension ShadowGroup {
    /// What is resting here, in a few words: "2 conversations", "14 tabs · github.com", "App".
    var brief: String {
        switch kind {
        case .app: return "App"
        case .window: return items[0].appName + " window" + (items[0].summary.map { " · " + $0 } ?? "")
        case .session, .command:
            if items.count == 1 { return items[0].title }
            let chats = items.filter { $0.thread != nil }.count, commands = items.count - chats
            var parts = [String]()
            if chats > 0 { parts.append(chats == 1 ? "1 conversation" : "\(chats) conversations") }
            if commands > 0 { parts.append(commands == 1 ? "1 command" : "\(commands) commands") }
            return parts.joined(separator: ", ")
        }
    }
}

extension TerminalApp {
    /// The terminal picked for Wake, for callers that are not views.
    static var chosen: TerminalApp {
        UserDefaults.standard.string(forKey: "freezerTerminal").flatMap(TerminalApp.init) ?? installed[0]
    }
}

/// The picture beside something that can be reached: a shadow's outline, a project's letter, an app, or a browser window.
struct ReachIcon: View {
    let item: Reach.Item
    let feed: TabFeed
    var size: CGFloat = 28

    var body: some View {
        switch item.what {
        case .resting(let group):
            ShadowIcon(group: group, size: size)
        case .place(let place):
            Text(place.id.name.prefix(1).uppercased()).font(.system(size: size * 0.44, weight: .bold)).foregroundStyle(.white)
                .frame(width: size, height: size).background(placeColor(place.id).gradient, in: RoundedRectangle(cornerRadius: size * 0.27))
        case .app(let entry):
            Image(nsImage: entry.running?.icon ?? AppIcons.icon(entry.id)).resizable().interpolation(.high).frame(width: size, height: size)
        case .window(let spot):
            WindowIcon(page: feed.icon(spot.window.front?.icon), app: spot.entry.running?.icon ?? AppIcons.icon(spot.entry.id), size: size * 0.86)
                .frame(width: size, height: size)
        }
    }
}

/// A menu item that runs a closure, for the Dock menu.
final class ActionItem: NSMenuItem {
    private var run: (() -> Void)?

    convenience init(_ title: String, run: @escaping () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.run = run
        target = self
    }

    @objc private func fire() { run?() }
}
