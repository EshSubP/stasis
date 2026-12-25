import Foundation

/// One of Chrome's profiles, as Chrome's own files on this Mac describe it. Chrome keeps extensions apart
/// for each profile, so Stasis reads which profiles have its extension, to say which windows it cannot list.
/// Nothing is written, and only the profile's name, when it was last used and that one extension's entry are read.
package struct ChromeProfile: Identifiable, Sendable, Equatable {
    package enum TabMap: Sendable, Equatable {
        /// Never added to this profile.
        case missing
        /// Added, and turned off there.
        case off
        case on
    }

    /// The profile's folder, which is also what Chrome is told to open it: "Default" or "Profile 3".
    package let id: String
    /// The name the profile has in Chrome's own menu.
    package let name: String
    package let used: Date?
    package let tabMap: TabMap

    package static let root = URL.applicationSupportDirectory.appending(path: "Google/Chrome")

    /// Every profile Chrome lists, the most recently used first. Empty when Chrome has never run.
    package static func all(in root: URL = root, extension ident: String) -> [ChromeProfile] {
        guard let state = object(root.appending(path: "Local State")),
              let cache = (state["profile"] as? [String: Any])?["info_cache"] as? [String: Any] else { return [] }
        return cache.compactMap { folder, value -> ChromeProfile? in
            guard let info = value as? [String: Any], folder == "Default" || folder.hasPrefix("Profile "),
                  !folder.contains("/"), !folder.contains(".."), info["is_ephemeral"] as? Bool != true else { return nil }
            let name = (info["name"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(60)) } ?? folder
            let used = (info["active_time"] as? Double).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
            return ChromeProfile(id: folder, name: name, used: used, tabMap: tabMap(root.appending(path: folder), ident))
        }.sorted { ($0.used ?? .distantPast, $1.id) > ($1.used ?? .distantPast, $0.id) }
    }

    /// The folder of the profile whose Stasis extension gave itself this name, such as "Profile 3". The extension
    /// keeps the name in its own storage, which Chrome holds in that profile's folder, so the folder whose copy
    /// names it is the one. Only that small store is read, for those 36 characters. Nil when no profile has it.
    package static func folder(named name: String, in root: URL = root, extension ident: String) -> String? {
        guard name.count == 36, let wanted = name.data(using: .utf8),
              let folders = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return nil }
        for folder in folders.sorted() where folder == "Default" || folder.hasPrefix("Profile ") {
            let store = root.appending(path: folder).appending(path: "Local Extension Settings").appending(path: ident)
            for file in (try? FileManager.default.contentsOfDirectory(atPath: store.path)) ?? []
            where file.hasSuffix(".ldb") || file.hasSuffix(".log") {
                let url = store.appending(path: file)
                guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 4 << 20,
                      let data = try? Data(contentsOf: url) else { continue }
                if data.range(of: wanted) != nil { return folder }
            }
        }
        return nil
    }

    /// Chrome records an unpacked extension in the profile's protected preferences, and older ones in the plain file.
    private static func tabMap(_ folder: URL, _ ident: String) -> TabMap {
        for name in ["Secure Preferences", "Preferences"] {
            guard let prefs = object(folder.appending(path: name)),
                  let settings = (prefs["extensions"] as? [String: Any])?["settings"] as? [String: Any],
                  let entry = settings[ident] as? [String: Any] else { continue }
            if let reasons = entry["disable_reasons"] as? [Any], !reasons.isEmpty { return .off }
            if let reasons = entry["disable_reasons"] as? Int, reasons != 0 { return .off }
            if entry["state"] as? Int == 0 { return .off }
            return .on
        }
        return .missing
    }

    private static func object(_ url: URL) -> [String: Any]? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 40 << 20,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
