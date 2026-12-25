import Foundation

extension String {
    /// The outermost app bundle holding this executable, so a helper resolves to its app.
    package var appBundle: String? {
        let ends = [".app/", ".app.bundle/"].compactMap { range(of: $0) }
        guard let first = ends.min(by: { $0.lowerBound < $1.lowerBound }) else { return nil }
        return String(self[..<index(before: first.upperBound)])
    }
}

extension String {
    /// Part of macOS rather than something the user installed. /System/Applications holds Notes, Mail and the rest of what people open themselves.
    package var isSystemPart: Bool {
        ["/System/", "/usr/", "/Library/Apple/", "/bin/", "/sbin/"].contains(where: hasPrefix) && !contains("/Applications/")
    }
}

extension ProcessNode {
    /// What groups this process tree with the others of its app.
    package var appKey: String { path.appBundle ?? (path.isEmpty ? name : path) }
    package var size: Int { children.reduce(1) { $0 + $1.size } }
    package var flattened: [ProcessNode] { [self] + children.flatMap(\.flattened) }

    package func contains(pid: Int32) -> Bool {
        id.pid == pid || children.contains { $0.contains(pid: pid) }
    }
}

/// Every process tree of one app: the app itself and the helpers launchd started for it.
package struct AppGroup: Identifiable, Sendable {
    package let id: String
    package let name: String
    /// Part of macOS rather than something the user opened.
    package let system: Bool
    package let roots: [ProcessNode]
    /// The trees whose root is the app's own executable, not a helper.
    package let main: [ProcessNode]
    package let bytes: UInt64
    package let cpu: Double?
    package let count: Int

    init(id: String, roots: [ProcessNode]) {
        self.id = id
        self.roots = roots.sorted { $0.bytes == $1.bytes ? $0.id.pid < $1.id.pid : $0.bytes > $1.bytes }
        let folder = (id as NSString).lastPathComponent
        let suffix = folder.range(of: ".app", options: .backwards)
        let bundled = id.hasSuffix(".app") || id.hasSuffix(".app.bundle")
        if bundled, let suffix { name = String(folder[..<suffix.lowerBound]) } else { name = roots.first?.name ?? folder }
        system = id.isSystemPart
        main = self.roots.filter { node in
            guard let bundle = node.path.appBundle else { return false }
            let inner = node.path.dropFirst(bundle.count)
            return ![".app/", ".xpc/", ".appex/"].contains(where: inner.contains)
        }
        bytes = roots.reduce(0) { $0 + $1.bytes }
        let load = roots.compactMap(\.cpu)
        cpu = load.isEmpty ? nil : load.reduce(0, +)
        count = roots.reduce(0) { $0 + $1.size }
    }
}

package enum AppCatalog {
    /// One entry per app, largest first. Every process tree lands in exactly one entry.
    package static func groups(_ roots: [ProcessNode]) -> [AppGroup] {
        var trees = Dictionary(grouping: roots, by: \.appKey)
        // Chromium browsers run from a signed copy named after the app. Count it with the app it copies.
        for copy in Array(trees.keys) where copy.hasSuffix(".app.bundle") {
            let name = "/" + (copy as NSString).lastPathComponent.dropLast(".bundle".count)
            let originals = trees.keys.filter { $0.hasSuffix(name) }
            if originals.count == 1, let moved = trees.removeValue(forKey: copy) { trees[originals[0], default: []] += moved }
        }
        return trees.map { AppGroup(id: $0.key, roots: $0.value) }
            .sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    }
}
