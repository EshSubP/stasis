import SwiftUI
import ProcessKit
import ImageIO

@MainActor func resourceIcon(_ name: String, size: CGFloat) -> some View {
    Image(nsImage: ResourceImages.image(name)).resizable().scaledToFit().frame(width: size, height: size)
}

/// Pictures from the app's resources, read once and kept small.
/// A new NSImage on every pass made Core Animation decode the PNG again each sample: 4 MB and 7 ms for the 1024 px Stasis.png.
@MainActor enum ResourceImages {
    /// Enough for the largest use, 30 pt, on a 3x screen. Pictures already smaller stay as they are.
    static let pixels = 128
    private static var cache = [String: NSImage]()

    static func image(_ name: String) -> NSImage {
        if let found = cache[name] { return found }
        let url = Bundle.main.url(forResource: name, withExtension: "png")
            ?? Bundle.module.url(forResource: name, withExtension: "png")
        let image = url.flatMap(small) ?? NSImage()
        cache[name] = image
        return image
    }

    private static func small(_ url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: pixels,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return NSImage(contentsOf: url) }
        // Sized in points at 2x, so it reads as a sharp picture wherever its natural size is used.
        return NSImage(cgImage: picture, size: NSSize(width: CGFloat(picture.width) / 2, height: CGFloat(picture.height) / 2))
    }
}

struct ProcessRow: View {
    let node: ProcessNode
    let depth: Int
    let query: String
    @Binding var expanded: Set<ProcessID>

    @Environment(ScoutLibrary.self) private var library
    /// Nil where a row is drawn outside the main window, which leaves Ask Scout out of its menu.
    @Environment(MonitorModel.self) private var model: MonitorModel?
    @Environment(Reclaimer.self) private var reclaimer
    @Environment(Freezer.self) private var freezer
    @State private var expandedRoles: Set<ChromeRole> = []
    private var browserMatch: Bool {
        node.isChrome && (node.name.localizedCaseInsensitiveContains(query) || String(node.id.pid) == query)
    }
    private var children: [ProcessNode] { node.children.filter { browserMatch || $0.matches(query) } }
    private var open: Bool { !query.isEmpty || expanded.contains(node.id) }
    private var icon: String? {
        switch node.name {
        case "Node.js": "Node"
        case "Next.js": "Next"
        case "PostgreSQL": "Postgres"
        case "Redis", "TypeScript", "Codex", "Stasis": node.name
        default: nil
        }
    }

    private var details: String {
        var lines = ["\(node.name) · PID \(node.id.pid)", node.path, node.directory]
        if let origin = node.origin { lines.append(node.name + " " + origin.sentence() + ".") }
        if let compressed = node.compressed, node.bytes > 0 {
            lines.append("\(memoryLabel(node.bytes)): \(memoryLabel(node.bytes - min(node.bytes, compressed))) in memory, \(memoryLabel(min(node.bytes, compressed))) compressed by macOS")
        }
        if !node.ports.isEmpty {
            lines.append("TCP listeners in tree: " + node.ports.map(String.init).joined(separator: ", "))
        }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                if !children.isEmpty {
                    Button {
                        if open { expanded.remove(node.id) } else { expanded.insert(node.id) }
                    } label: {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.caption.bold()).frame(width: 16, height: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!query.isEmpty)
                        .accessibilityLabel(open ? "Collapse \(node.name)" : "Expand \(node.name)")
                } else {
                    Color.clear.frame(width: 16)
                }
                if let icon {
                    resourceIcon(icon, size: 22)
                } else {
                    Image(systemName: node.isChrome ? "globe" : (node.path.contains(".app/") ? "macwindow" : "terminal"))
                        .foregroundStyle(.secondary).frame(width: 22)
                }
                if !library.notes.isEmpty, let note = library.notes[ScoutSubject.key(node.path)] {
                    Button {
                        library.editor = ScoutSelection(note, live: ScoutSubject(node))
                    } label: { Image(systemName: "book.closed.fill").foregroundStyle(Color.accentColor) }
                        .buttonStyle(.plain).help(note.text).accessibilityLabel("Read Scout note")
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.name).fontWeight(depth == 0 ? .semibold : .regular)
                        .lineLimit(1).truncationMode(.middle)
                    // What it hangs from, so a leftover or an app's service can be told at a glance.
                    if depth == 0, let origin = node.originLabel() {
                        Text(origin).font(.caption).foregroundStyle(node.origin?.isLeft == true ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                            .lineLimit(1).truncationMode(.tail)
                    }
                }
            }
            .padding(.leading, CGFloat(min(depth, 4)) * 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(reclaimer.clearing[node.id] != nil ? "Clearing…" : node.isChrome ? "PID \(node.id.pid)" : node.activity)
                .foregroundStyle(.secondary).lineLimit(1)
                .frame(width: 132, alignment: .leading)
            Text(node.cpu.map { String(format: "%.1f%%", $0) } ?? "—")
                .frame(width: 68, alignment: .trailing)
            Text(memoryLabel(node.bytes)).frame(width: 86, alignment: .trailing)
        }
        .monospacedDigit().frame(height: depth == 0 ? 44 : 34)
        .contentShape(Rectangle()).help(details)
        .accessibilityHint(details)
        .contextMenu {
            if let model { Button("Ask Scout About \(node.name)…") { model.ask(.process(node)) } }
            if let subject = ScoutSubject(node) {
                Button("Snapshot and Note…") { library.editor = ScoutSelection(subject, library) }
            }
            // Stasis and what launched it stay out of reach.
            if !Reclaim.own.contains(where: node.contains(pid:)) {
                Divider()
                if node.freezable {
                    Button("Rest…") { freezer.propose(node) }
                }
                Button(node.children.isEmpty ? "Clear Process…" : "Clear Process Tree…") {
                    reclaimer.request = .clear(node, force: false)
                }
                Button(node.children.isEmpty ? "Force Clear…" : "Force Clear Tree…") {
                    reclaimer.request = .clear(node, force: true)
                }
            }
        }
        if open {
            if node.isChrome {
                ForEach(node.chromeSections) { section in
                    let filtering = !query.isEmpty && !browserMatch
                    let visible = section.members.filter { !filtering || $0.matches(query) }
                    if !visible.isEmpty {
                        let showing = filtering || expandedRoles.contains(section.id)
                        Button {
                            if showing { expandedRoles.remove(section.id) }
                            else { expandedRoles.insert(section.id) }
                        } label: {
                            HStack(spacing: 12) {
                                HStack(spacing: 8) {
                                    Image(systemName: showing ? "chevron.down" : "chevron.right")
                                        .font(.caption.bold()).frame(width: 16)
                                    Text(section.id.rawValue).lineLimit(1)
                                    Text("\(section.members.count)").foregroundStyle(.secondary)
                                }
                                .padding(.leading, CGFloat(depth + 1) * 14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Text(filtering ? "\(visible.count) matching" : "")
                                    .foregroundStyle(.secondary).frame(width: 132, alignment: .leading)
                                Text(section.cpu.map { String(format: "%.1f%%", $0) } ?? "—")
                                    .frame(width: 68, alignment: .trailing)
                                Text(memoryLabel(section.bytes)).frame(width: 86, alignment: .trailing)
                            }
                            .monospacedDigit().frame(height: 34).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(filtering)
                        .help("Totals include all helpers in this group. Open Chrome Tabs to see which tabs they serve.")
                        if showing {
                            ForEach(visible) { child in
                                ProcessRow(node: child, depth: depth + 2, query: filtering ? query : "", expanded: $expanded)
                            }
                        }
                    }
                }
            } else {
                ForEach(children) { child in
                    ProcessRow(node: child, depth: depth + 1, query: query, expanded: $expanded)
                }
            }
        }
    }
}
