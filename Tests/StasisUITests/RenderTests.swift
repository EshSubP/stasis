import AppKit
import SwiftUI
import Testing
@testable import Stasis
@testable import ProcessKit

@MainActor struct RenderTests {
    @Test func resourcePicturesAreReadOnceAndKeptSmall() throws {
        let icon = ResourceImages.image("Stasis")
        #expect(ResourceImages.image("Stasis") === icon)
        let picture = try #require(icon.cgImage(forProposedRect: nil, context: nil, hints: nil))
        // Stasis.png is 1024 px. 128 is still sharp at the 30 pt it is shown at.
        #expect(picture.width == ResourceImages.pixels && picture.height == ResourceImages.pixels)
        // A picture already small is not blown up.
        let codex = try #require(ResourceImages.image("Codex").cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(codex.width == 96)
        #expect(ResourceImages.image("no such picture").size == .zero)
    }

    @Test func openAppIconIsTheAppsOwnAndReadOnce() throws {
        let finder = try #require(NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" })
        let entry = AppEntry(app: AppGroup(id: finder.bundleURL!.path, roots: []), kind: .open, title: "Finder",
                             running: finder, front: false, own: false)
        let icon = AppIcons.icon(of: entry)
        #expect(AppIcons.icon(of: entry) === icon)
        #expect(icon.tiffRepresentation == finder.icon?.tiffRepresentation)
        let closed = AppEntry(app: AppGroup(id: "/System/Applications/Calculator.app", roots: []), kind: .background,
                              title: "Calculator", running: nil, front: false, own: false)
        #expect(AppIcons.icon(of: closed) === AppIcons.icon("/System/Applications/Calculator.app"))
    }

    /// Home's sections are lazy, so rows below the window are not laid out. Back must still return to a place far down.
    @Test func homeReturnsToWhereItWasLeftOnABigAccount() async throws {
        _ = NSApplication.shared
        var projects = [Project]()
        for i in 0..<300 {
            let folder = "/Users/test/Dev/project\(i)"
            let node = ProcessNode(id: ProcessID(Int32(90_000 + i), UInt64(i)), name: "node", path: "/usr/local/bin/node",
                                   directory: folder, bytes: UInt64(300 - i) * 10_000_000, cpu: 0, activity: "")
            projects.append(Project(.project(folder), [node]))
        }
        let snapshot = Snapshot(projects: projects, pressure: .normal, used: 20_000_000_000, total: 48_000_000_000)
        let folder = FileManager.default.temporaryDirectory.appending(path: "render-tests-\(UUID().uuidString)")
        let model = MonitorModel(freezer: Freezer(store: FreezerStore(url: folder.appending(path: "freezer.json"))), snapshot: snapshot)
        let controller = CompanionController(model: model)
        model.scrolls[model.here] = 9_000

        let window = NSWindow(contentRect: CGRect(x: -6000, y: -6000, width: 960, height: 680),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let box = NSView(frame: CGRect(x: 0, y: 0, width: 960, height: 680))
        window.contentView = box
        let hosting = NSHostingView(rootView: MonitorWindow(controller: controller, model: model).frame(width: 960, height: 680))
        hosting.frame = box.bounds
        box.addSubview(hosting)
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .seconds(2))

        let scroll = try #require(scrollViews(in: hosting).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        let document = try #require(scroll.documentView)
        // 300 rows of about 60 pt: the lazy stack still gives the whole list its height.
        #expect(document.frame.height > 300 * 50)
        let offset = document.isFlipped ? scroll.contentView.bounds.minY
            : document.frame.height - scroll.contentView.bounds.height - scroll.contentView.bounds.minY
        #expect(abs(offset - 9_000) < 1)
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        var found = [NSScrollView]()
        for sub in view.subviews {
            if let scroll = sub as? NSScrollView { found.append(scroll) }
            found += scrollViews(in: sub)
        }
        return found
    }
}
