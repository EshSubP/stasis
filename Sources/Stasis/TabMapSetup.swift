import Foundation

/// Places the Tab Map helper and extension in the user's Library and registers
/// the helper with Chrome for that extension only. Loading the extension in
/// Chrome stays a manual step.
enum TabMapSetup {
    static let host = "local.stasis.tabmap"
    static let origin = "chrome-extension://foefnhcfdhfkbgkdnocnealokcakajmp/"
    /// The extension's ID, as Chrome's own files name it.
    static let ident = "foefnhcfdhfkbgkdnocnealokcakajmp"

    private static let root = URL.applicationSupportDirectory.appending(path: "Stasis/TabMap")
    private static let helper = root.appending(path: "StasisTabMap")
    private static let registration = URL.applicationSupportDirectory
        .appending(path: "Google/Chrome/NativeMessagingHosts/\(host).json")
    static let folder = root.appending(path: "Extension")

    enum Failure: LocalizedError {
        case unbundled
        var errorDescription: String? { "Build Stasis with ./scripts/build-app.sh to include the Tab Map extension." }
    }

    static var installed: Bool {
        let files = FileManager.default
        return files.isExecutableFile(atPath: helper.path) && files.fileExists(atPath: registration.path)
            && files.fileExists(atPath: folder.appending(path: "manifest.json").path)
    }

    private static var bundled: (helper: URL, source: URL)? {
        guard let built = Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "StasisTabMap"),
              FileManager.default.isExecutableFile(atPath: built.path),
              let source = Bundle.main.url(forResource: "TabMap", withExtension: nil) else { return nil }
        return (built, source)
    }

    /// The version of the extension in the folder Chrome loads it from.
    static var build: String? {
        guard let data = try? Data(contentsOf: folder.appending(path: "manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return manifest["version"] as? String
    }

    /// After Set Up, keeps the Library copies in step with this build. Chrome picks up a
    /// new helper on its next connection, and each profile's extension is told the folder's build,
    /// so it loads itself again when that changed.
    static func refresh() {
        let files = FileManager.default
        guard installed, let bundled, let names = try? files.contentsOfDirectory(atPath: bundled.source.path) else { return }
        // Compare file by file, so anything Finder leaves in the folder does not count as a change.
        let same = files.contentsEqual(atPath: bundled.helper.path, andPath: helper.path) && names.allSatisfy {
            files.contentsEqual(atPath: bundled.source.appending(path: $0).path, andPath: folder.appending(path: $0).path)
        }
        if !same { try? install() }
    }

    static func install() throws {
        let files = FileManager.default
        guard let (built, source) = bundled else { throw Failure.unbundled }
        let owner: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: owner)
        try files.createDirectory(at: registration.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Replace only the two items this module owns.
        for (from, to) in [(built, helper), (source, folder)] {
            if files.fileExists(atPath: to.path) { try files.removeItem(at: to) }
            try files.copyItem(at: from, to: to)
        }
        let manifest: [String: Any] = ["name": host, "description": "Stasis Tab Map", "type": "stdio",
                                       "path": helper.path, "allowed_origins": [origin]]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: registration, options: .atomic)
    }
}
