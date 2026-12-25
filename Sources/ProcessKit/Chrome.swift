import Darwin
import Foundation

package enum ChromeRole: String, CaseIterable, Sendable {
    case renderer = "Renderers"
    case extensions = "Extensions"
    case gpu = "GPU"
    case network = "Network services"
    case utility = "Utilities"
    case other = "Other helpers"

    var label: String {
        switch self {
        case .renderer: "Renderer"
        case .extensions: "Extension renderer"
        case .gpu: "GPU"
        case .network: "Network service"
        case .utility: "Utility"
        case .other: "Helper"
        }
    }

    // KERN_PROCARGS2 returns argc, the executable, padding, argv, then environment.
    // Only compare role switches, the renderer ID and the utility's service name in argv.
    // Never retain other argument strings.
    static func read(_ pid: pid_t, fallback: ChromeRole) -> ChromeIdentity {
        let unknown = ChromeIdentity(role: fallback, client: nil)
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0, size <= 1_048_576 else { return unknown }
        var bytes = [UInt8](repeating: 0, count: size)
        return bytes.withUnsafeMutableBytes { buffer in
            guard sysctl(&mib, 3, buffer.baseAddress, &size, nil, 0) == 0 else { return unknown }
            return identify(UnsafeRawBufferPointer(rebasing: buffer.prefix(size)), fallback: fallback)
        }
    }

    static func parse(_ data: UnsafeRawBufferPointer, fallback: ChromeRole) -> ChromeRole {
        identify(data, fallback: fallback).role
    }

    static func identify(_ data: UnsafeRawBufferPointer, fallback: ChromeRole) -> ChromeIdentity {
        var role = fallback
        var special: ChromeRole?
        var client: Int32?
        var service: String?
        let kind = "--utility-sub-type=".utf8
        guard data.count > 4 else { return ChromeIdentity(role: role, client: nil) }
        let argc = data.loadUnaligned(as: Int32.self)
        guard argc > 0, let end = data.dropFirst(4).firstIndex(of: 0) else { return ChromeIdentity(role: role, client: nil) }
        var args = data[end...].drop(while: { $0 == 0 })
        let prefix = "--renderer-client-id=".utf8
        for _ in 0..<argc {
            guard let stop = args.firstIndex(of: 0) else { break }
            let arg = args[..<stop]
            if arg.elementsEqual("--extension-process".utf8) { special = .extensions }
            if arg.elementsEqual("--utility-sub-type=network.mojom.NetworkService".utf8), special == nil { special = .network }
            if arg.elementsEqual("--type=gpu-process".utf8) { role = .gpu }
            if arg.elementsEqual("--type=renderer".utf8) { role = .renderer }
            if arg.elementsEqual("--type=utility".utf8) { role = .utility }
            // The ID the browser gave this renderer. Extensions see the same number as a frame's processId.
            if arg.starts(with: prefix), arg.count <= prefix.count + 10 {
                client = Int32(String(decoding: arg.dropFirst(prefix.count), as: UTF8.self))
            }
            if arg.starts(with: kind) { service = serviceLabel(arg.dropFirst(kind.count)) }
            args = args[(stop + 1)...]
        }
        let found = special ?? role
        return ChromeIdentity(role: found, client: client, service: found == .utility || found == .network ? service : nil)
    }

    /// "tracing.mojom.TracingService" becomes "Tracing service". Chrome names each utility
    /// process after the one service it runs. Anything but a short plain name is ignored.
    static func serviceLabel(_ type: some Collection<UInt8>) -> String? {
        let name = String(decoding: type, as: UTF8.self).split(separator: ".").last.map(String.init) ?? ""
        guard (1...48).contains(name.count), name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        var words = [String]()
        let letters = Array(name)
        for (index, letter) in letters.enumerated() {
            let starts = index == 0 || (letter.isUppercase && (letters[index - 1].isLowercase
                || (index + 1 < letters.count && letters[index + 1].isLowercase)))
            if starts { words.append(String(letter)) } else { words[words.count - 1].append(letter) }
        }
        return words.enumerated().map { index, word in
            index == 0 || word.allSatisfy(\.isUppercase) ? word : word.lowercased()
        }.joined(separator: " ")
    }
}

struct ChromeIdentity: Equatable {
    let role: ChromeRole
    let client: Int32?
    /// What a utility process runs, such as "Audio service".
    var service: String?
}

extension Reading {
    var chromeHelper: Bool {
        if let traits { return traits.chromeHelper }
        return (path.contains("/Google Chrome.app/Contents/") || path.contains("/Google Chrome.app.bundle/Contents/")) &&
            (path as NSString).lastPathComponent.hasPrefix("Google Chrome Helper")
    }
}

package struct ChromeSection: Identifiable {
    package let id: ChromeRole
    package let members: [ProcessNode]
    package var bytes: UInt64 { members.reduce(0) { $0 + $1.bytes } }
    package var cpu: Double? {
        let values = members.compactMap(\.cpu)
        return values.isEmpty ? nil : values.reduce(0, +)
    }
}

extension ProcessNode {
    package var isChrome: Bool { path.isChromeBrowser }

    // Presentation only. The underlying process tree still counts every PID once.
    package var chromeSections: [ChromeSection] {
        guard isChrome else { return [] }
        let groups = Dictionary(grouping: children) { $0.chromeRole ?? .other }
        return ChromeRole.allCases.compactMap { role in
            guard let members = groups[role] else { return nil }
            return ChromeSection(id: role, members: members.sorted {
                $0.bytes == $1.bytes ? $0.id.pid < $1.id.pid : $0.bytes > $1.bytes
            })
        }
    }
}

extension String {
    // macOS can run Chrome from a code-signing clone ending in .app.bundle.
    var isChromeBrowser: Bool {
        hasSuffix("/Google Chrome.app/Contents/MacOS/Google Chrome")
            || hasSuffix("/Google Chrome.app.bundle/Contents/MacOS/Google Chrome")
    }
}
