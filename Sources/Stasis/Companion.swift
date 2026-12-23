import AppKit
import SwiftUI
import ProcessKit

@MainActor
final class CompanionController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let model = MonitorModel()
    var showMonitor: (() -> Void)?
    private var item: NSStatusItem?
    private let popover = NSPopover()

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
    }

    #if STASIS_TERMINAL
    func applicationWillTerminate(_ notification: Notification) {
        model.terminal.stop()
    }
    #endif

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
        let view = CompanionView(model: model) { [weak self] destination, project in
            guard let self else { return }
            popover.performClose(nil)
            if let project { model.selection = project }
            model.panel = destination
            showMonitor?()
            NSApp.activate()
        }
        popover.contentViewController = NSHostingController(rootView: view)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        model.setCompanionVisible(popover.isShown)
    }

    func popoverDidClose(_ notification: Notification) {
        model.setCompanionVisible(false)
        popover.contentViewController = nil
    }
}

private struct CompanionView: View {
    let model: MonitorModel
    let open: (Panel, ProcessKit.Group?) -> Void

    var body: some View {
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
                Button("Scout") { open(.scout, nil) }
                Button("History") { open(.timeline, nil) }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.help("Quit Stasis and stop monitoring")
            }
        }
        .padding(16).frame(width: 356).fixedSize(horizontal: false, vertical: true)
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
