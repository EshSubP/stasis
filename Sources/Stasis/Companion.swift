import AppKit
import SwiftUI
import ProcessKit

@MainActor
final class CompanionController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let model: MonitorModel
    /// The launcher, the notch, the shelf and the Dock: the places besides the menu bar where Stasis shows up.
    let surfaces: Surfaces
    var showMonitor: (() -> Void)? {
        get { surfaces.showMonitor }
        set { surfaces.showMonitor = newValue }
    }
    private var item: NSStatusItem?
    private let popover = NSPopover()

    override convenience init() { self.init(model: MonitorModel()) }

    init(model: MonitorModel) {
        self.model = model
        surfaces = Surfaces(model: model)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = status
        if let button = status.button {
            button.target = self
            button.action = #selector(toggle)
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.image = NSImage(systemSymbolName: "memorychip", accessibilityDescription: "Stasis")
            button.setAccessibilityLabel("Stasis")
        }
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = false
        model.onSample = { [weak self] snapshot in self?.updateItem(snapshot) }
        model.start()
        surfaces.start()
    }

    /// Shows or hides the strip that holds what is resting.
    func toggleShelf() { surfaces.toggleShelf() }

    /// A right-click on the Dock icon reaches what is resting without opening the window.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { surfaces.dockMenu() }

    /// A click on the Dock icon fans out what is resting, when the Dock stack is switched on. Then the click
    /// does not open the window as well. Open Stasis is the top of the fan.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        !surfaces.dockClicked()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func updateItem(_ snapshot: Snapshot) {
        guard let button = item?.button else { return }
        let icon: String
        switch snapshot.pressure {
        case .normal: icon = "memorychip"
        case .elevated: icon = "exclamationmark.triangle"
        case .critical: icon = "exclamationmark.octagon.fill"
        case .unknown: icon = "questionmark.circle"
        }
        let percent = snapshot.usedPercent.map { "\($0)%" } ?? "—"
        let label = "Stasis · RAM \(percent) · Memory pressure \(snapshot.pressure.title)"
        guard button.toolTip != label else { return }
        button.image = NSImage(systemSymbolName: icon, accessibilityDescription: snapshot.pressure.title)
        button.title = " " + percent
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }

    @objc func toggle() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item?.button else { return }
        let view = CompanionView(model: model, surfaces: surfaces) { [weak self] in
            self?.popover.performClose(nil)
        } open: { [weak self] destination, project in
            guard let self else { return }
            popover.performClose(nil)
            surfaces.openStasis(destination, project: project)
        }
        popover.contentViewController = NSHostingController(rootView: view)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        model.setCompanionVisible(popover.isShown)
        // What is quiet is listed here too, which needs the agent sessions read.
        model.setWatching("popover", popover.isShown)
    }

    func popoverDidClose(_ notification: Notification) {
        model.setCompanionVisible(false)
        model.setWatching("popover", false)
        popover.contentViewController = nil
    }
}

struct CompanionView: View {
    let model: MonitorModel
    let surfaces: Surfaces
    let close: () -> Void
    let open: (Panel, ProcessKit.Group?) -> Void

    @AppStorage("homeQuietMinutes") private var quietMinutes = 60

    var body: some View {
        let reach = Reach(model, quietMinutes: quietMinutes)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                resourceIcon("Stasis", size: 25)
                Text("Stasis").font(.headline)
                Spacer()
                if model.snapshot != nil {
                    Text(model.updated, format: .dateTime.hour().minute().second())
                        .monospacedDigit().foregroundStyle(.secondary).font(.caption)
                }
            }
            if let snapshot = model.snapshot {
                readings(snapshot)
                resting(reach)
                if !snapshot.topProjects.isEmpty {
                    Divider()
                    Text("Top projects by memory").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    ForEach(snapshot.topProjects) { project in
                        Button { open(.processes, project.id) } label: {
                            HStack {
                                Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                                Text(project.id.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(memoryLabel(project.bytes)).monospacedDigit()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).help(project.id.subtitle)
                    }
                }
                if snapshot.historyFailed {
                    Label("History unavailable", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            } else {
                ProgressView("Reading system usage…").controlSize(.small)
            }
            Divider()
            HStack {
                Button("Open Stasis") { open(.overview, nil) }.buttonStyle(.borderedProminent)
                Button("Ask Scout") {
                    close()
                    surfaces.ask(nil)
                }.help("Ask Scout anything about this Mac")
                Button("History") { open(.timeline, nil) }
                Spacer()
                Button {
                    close()
                    surfaces.showSettings()
                } label: { Image(systemName: "square.grid.2x2") }
                    .help("Where Stasis shows up: launcher, notch, shelf and Dock").accessibilityLabel("Where Stasis Shows Up")
                Button("Quit") { NSApp.terminate(nil) }.help("Quit Stasis and stop monitoring")
            }
        }
        // Wide enough for the five buttons along the bottom.
        .padding(16).frame(width: 404).fixedSize(horizontal: false, vertical: true)
        .environment(model.freezer)
    }

    /// What is resting, each one click from waking, and a line for what has gone quiet.
    @ViewBuilder private func resting(_ reach: Reach) -> some View {
        let freezer = model.freezer
        if !reach.resting.isEmpty {
            Divider()
            HStack {
                Text("Resting").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Text("\(memoryLabel(reach.restingBytes)) kept free").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            ForEach(reach.resting.prefix(5)) { item in
                HStack(spacing: 8) {
                    ReachIcon(item: item, feed: model.tabFeed, size: 22)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if case .resting(let group) = item.what {
                        if group.items.contains(where: { freezer.stopping[$0.id] != nil }) {
                            Text("Settling…").font(.caption).foregroundStyle(.secondary)
                        } else if group.items.contains(where: { freezer.opening.contains($0.id) }) {
                            ProgressView().controlSize(.small)
                        } else {
                            Button(group.items.count > 1 ? "Wake All" : "Wake") { surfaces.wake(item) }.controlSize(.small)
                                .help(group.items.count > 1 ? "Wakes the \(group.items.count) things resting here" : group.items[0].wakeHelp(.chosen))
                        }
                    }
                }.help(item.name + ": " + item.detail)
            }
            if reach.resting.count > 5 {
                Button("\(reach.resting.count - 5) More in Shadows") { open(.freezer, nil) }.buttonStyle(.link).font(.callout)
            }
        }
        if !reach.quiet.isEmpty {
            Divider()
            HStack {
                Image(systemName: "moon.fill").foregroundStyle(.indigo)
                Text(reach.quiet.count == 1 ? "1 thing has gone quiet" : "\(reach.quiet.count) things have gone quiet")
                Spacer()
                Button("Rest \(memoryLabel(reach.quietBytes))…") { open(.home, nil) }.controlSize(.small)
                    .help("Opens Home, where each one is listed with what resting it keeps and loses")
            }
        }
    }

    private func readings(_ snapshot: Snapshot) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text("Memory pressure")
                Spacer()
                Circle().fill(snapshot.pressure.tint).frame(width: 8, height: 8)
                Text(snapshot.pressure.title).fontWeight(.medium)
            }
            if let used = snapshot.used, snapshot.total > 0 {
                ProgressView(value: min(Double(used) / Double(snapshot.total), 1))
                    .tint(snapshot.pressure.tint).accessibilityLabel("Memory used")
                HStack {
                    Text("\(memoryLabel(used)) of \(memoryLabel(snapshot.total)) used")
                    Spacer()
                    Text("\(memoryLabel(snapshot.total - min(used, snapshot.total))) remaining")
                }.font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
            }
            HStack {
                Label(snapshot.systemCPU.map { String(format: "CPU %.1f%%", $0) } ?? "CPU —",
                      systemImage: "cpu")
                Spacer()
                Label("Swap " + (snapshot.swapUsed.map(memoryLabel) ?? "—"), systemImage: "internaldrive")
            }.monospacedDigit().padding(.top, 3)
        }
    }
}
