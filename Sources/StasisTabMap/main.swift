import Foundation
import Darwin
import notify

// Native messaging relay for the Stasis Tab Map extension. Chrome starts it.
// It leaves immediately unless Stasis is listening, then forwards one tab
// report per sweep. Each reply from Stasis starts with the delay before the
// next one. A second line, if any, is sent to the extension at once in place of
// the next plain request. The extension accepts only tabs to unload or show,
// and a window to describe, close or open again.
// Stasis posts a wake notification when it has such a request, so a click
// there does not wait for the next sweep.
guard CommandLine.arguments.dropFirst().first == "chrome-extension://foefnhcfdhfkbgkdnocnealokcakajmp/" else { exit(1) }
let name = ProcessInfo.processInfo.environment["STASIS_TABMAP_PORT"] ?? "local.stasis.tabmap.\(getuid())"
guard let port = CFMessagePortCreateRemote(nil, name as CFString) else { exit(0) }

func readExactly(_ length: Int) -> Data? {
    var result = Data()
    while result.count < length {
        var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        guard poll(&input, 1, 5000) == 1,
              let data = try? FileHandle.standardInput.read(upToCount: length - result.count),
              !data.isEmpty else { return nil }
        result.append(data)
    }
    return result
}

var wake: Int32 = -1
var token: Int32 = 0
if notify_register_file_descriptor(name + ".wake", &wake, 0, &token) != NOTIFY_STATUS_OK { wake = -1 }

let query = Data("\"tabs\"".utf8)
var request = query
// Chrome's browser process is the parent. Its renderer IDs are only unique within it.
let browser = getppid()
/// One sweep: ask the extension, forward its report, note what Stasis wants next.
/// Returns the delay before the next sweep, or nil to go again at once.
@MainActor func sweep() -> Int32? {
    let framed = withUnsafeBytes(of: UInt32(request.count)) { Data($0) } + request
    request = query
    do { try FileHandle.standardOutput.write(contentsOf: framed) } catch { exit(0) }
    guard let header = readExactly(4) else { exit(0) }
    let length = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    guard (2...8_000_000).contains(length), let body = readExactly(Int(length)) else { exit(1) }
    var response: Unmanaged<CFData>?
    guard CFMessagePortSendRequest(port, browser, body as CFData, 5, 5, CFRunLoopMode.defaultMode.rawValue, &response) == kCFMessagePortSuccess,
          let reply = response?.takeRetainedValue() as Data? else { exit(0) }
    let lines = reply.split(separator: UInt8(ascii: "\n"), maxSplits: 1)
    guard let first = lines.first, let wait = Int32(String(decoding: first, as: UTF8.self)),
          (250...60_000).contains(wait) else { exit(0) }
    // Chrome takes up to 1 MB from a helper. A window to open again can name hundreds of addresses.
    if lines.count == 2, (2...900_000).contains(lines[1].count) {
        request = Data(lines[1])
        return nil
    }
    return wait
}

while true {
    // Foundation returns autoreleased buffers. Top-level code has no pool of its own,
    // so without one per sweep every report would stay in memory for good.
    guard let wait = autoreleasepool(invoking: { sweep() }) else { continue }
    // Nothing should arrive between sweeps. Input or a closed pipe ends the link.
    // A wake ends the wait early, but never sooner than a quarter second.
    var waits = [pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0),
                 pollfd(fd: wake, events: Int16(POLLIN), revents: 0)]
    let started = DispatchTime.now().uptimeNanoseconds
    guard poll(&waits, 2, wait) >= 0, waits[0].revents == 0 else { exit(0) }
    if waits[1].revents != 0 {
        var seen = [UInt8](repeating: 0, count: 64)
        _ = read(wake, &seen, seen.count)
        let elapsed = (DispatchTime.now().uptimeNanoseconds - started) / 1_000
        if elapsed < 250_000 { usleep(useconds_t(250_000 - elapsed)) }
    }
}
