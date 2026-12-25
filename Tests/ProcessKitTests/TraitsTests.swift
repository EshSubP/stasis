import Foundation
import Testing
@testable import ProcessKit

/// Readings that cover every kind the traits decide: agents, tools, databases, Chrome, apps and plain processes.
private func mixedReadings(_ count: Int) -> [Int32: Reading] {
    let home = "/Users/example"
    let chrome = "/Applications/Google Chrome.app/Contents"
    let kinds: [(name: String, path: String, directory: String)] = [
        ("Google Chrome", chrome + "/MacOS/Google Chrome", "/"),
        ("Google Chrome Helper (Renderer)", chrome + "/Frameworks/Google Chrome Framework.framework/Versions/143.0/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)", "/"),
        ("Google Chrome Helper", "/private/var/folders/x/Google Chrome.app.bundle/Contents/Frameworks/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper", "/"),
        ("Google Chrome", "/private/var/folders/x/Google Chrome.app.bundle/Contents/MacOS/Google Chrome", "/"),
        ("Slack Helper", "/Applications/Slack.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper", "/"),
        ("Safari", "/Applications/Safari.app/Contents/MacOS/Safari", "/"),
        ("Arc", "/Applications/Arc.app/Contents/MacOS/Arc", "/"),
        ("zsh", "/bin/zsh", home + "/Dev/project"),
        ("node", "/opt/homebrew/bin/node", home + "/Dev/project/deep/folder"),
        ("Node", "/Applications/Thing.app/Contents/Resources/node", "/"),
        ("claude", home + "/.local/share/claude/versions/2.1.0", home + "/Dev/project"),
        ("Claude", "/Applications/Claude.app/Contents/MacOS/Claude", "/"),
        ("Claude Helper", "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper", "/"),
        ("codex", "/Applications/Codex.app/Contents/Resources/codex", home + "/Dev/project"),
        ("codex exec", "/opt/homebrew/bin/codex", home + "/Dev/project"),
        ("Codex Dev", "/Applications/Codex Dev.app/Contents/MacOS/Codex Dev", "/"),
        ("aider", "/opt/homebrew/bin/aider", home + "/Dev/project"),
        ("python3.13", "/opt/homebrew/Cellar/python@3.13/bin/python3.13", home + "/Dev/ml"),
        ("next-server (v15)", "/opt/homebrew/bin/node", home + "/Dev/web"),
        ("postgres", "/opt/homebrew/opt/postgresql@17/bin/postgres", "/"),
        ("Redis-Server", "/opt/homebrew/bin/redis-server", "/"),
        ("mysqld", "/usr/local/mysql/bin/mysqld", "/"),
        ("docker", "/Applications/Docker.app/Contents/Resources/bin/docker", "/"),
        ("rustc", home + "/.cargo/bin/rustc", home + "/Dev/rs"),
        ("mdworker_shared", "/System/Library/Frameworks/CoreServices.framework/Support/mdworker_shared", "/"),
        ("com.apple.WebKit.WebContent", "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent", "/"),
        ("Weird", "/Volumes/X/thing.app.bundle/Contents/MacOS/Weird", "/"),
        ("noapp", "/opt/thing.app", "/"),
        ("PID 77", "", "")
    ]
    var records = [Int32: Reading]()
    for index in 0..<count {
        let pid = Int32(100 + index)
        let kind = kinds[index % kinds.count]
        // Every 7th starts a new tree; the rest hang from a recent process, giving chains a few deep.
        let parent: Int32 = index % 7 == 0 ? 1 : pid - Int32(1 + index % 3)
        var reading = Reading(id: ProcessID(pid, UInt64(index + 1)), parent: parent, name: kind.name, path: kind.path,
                              directory: kind.directory, bytes: UInt64(1_000 + index), cpu: Double(index % 5))
        if index % 11 == 4 { reading.project = .project(home + "/Dev/project\(index % 3)") }
        records[pid] = reading
    }
    return records
}

private func render(_ forest: ProcessForest, owners: ProcessForest.Owners? = nil) -> String {
    let projects = owners.map { forest.projects($0) } ?? forest.projects()
    let breakdown = owners.map { forest.breakdown($0.owners) } ?? forest.breakdown()
    return String(describing: projects) + "\n" + String(describing: breakdown)
}

@Test func cachedTraitsMatchTheChecksTheyReplace() {
    let readings = mixedReadings(29 * 3)
    for reading in readings.values {
        #expect(reading.traits == nil)
        let traits = Traits(reading)
        #expect(traits.agent == reading.computedAgent, "\(reading.name)")
        #expect(traits.database == reading.computedDatabase, "\(reading.name)")
        #expect(traits.tool == reading.computedTool, "\(reading.name)")
        #expect(traits.inApp == reading.path.contains(".app/"), "\(reading.name)")
        #expect(traits.chromeBrowser == reading.path.isChromeBrowser, "\(reading.name)")
        #expect(traits.chromeHelper == reading.chromeHelper, "\(reading.name)")
        #expect(traits.bundle == reading.path.appBundle, "\(reading.name)")
        #expect(traits.role == reading.computedResourceRole, "\(reading.name)")
        let cached = reading.withTraits()
        #expect(cached.isAgent == reading.isAgent && cached.isTool == reading.isTool && cached.isDatabase == reading.isDatabase)
        #expect(cached.chromeHelper == reading.chromeHelper && cached.resourceRole == reading.resourceRole)
    }
    // Spot checks, so a change that broke both sides alike still shows.
    let byName = Dictionary(readings.values.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    #expect(byName["claude"]!.withTraits().isAgent && byName["Claude Helper"]!.withTraits().isAgent)
    #expect(byName["Redis-Server"]!.withTraits().isDatabase && byName["Redis-Server"]!.withTraits().isTool)
    #expect(byName["Google Chrome Helper"]!.withTraits().chromeHelper)
    #expect(byName["Google Chrome"]!.withTraits().resourceRole == .browsers)
    #expect(byName["Slack Helper"]!.withTraits().resourceRole == .applications)
    #expect(byName["mdworker_shared"]!.withTraits().resourceRole == nil)
}

@Test func forestWithTraitsListsTheSameAsWithout() {
    for count in [29, 500, 2_000] {
        let readings = mixedReadings(count)
        let before = render(ProcessForest(uncached: readings))
        let forest = ProcessForest(records: readings)
        #expect(forest.records.values.allSatisfy { $0.traits != nil })
        #expect(render(forest) == before)
        #expect(render(forest, owners: forest.groups()) == before)
        #expect(forest.groups().protected == ProcessForest(uncached: readings).groups().protected)
    }
}

@Test func traitsFollowTheProgramAProcessRuns() {
    let id = ProcessID(42, 7)
    let shell = Reading(id: id, parent: 1, name: "zsh", path: "/bin/zsh")
    let kept = Traits.reuse(nil, for: shell)
    #expect(!kept.tool && !kept.agent)
    #expect(Traits.reuse(kept, for: shell).fits("zsh", "/bin/zsh"))
    // exec keeps the pid and start time but runs another program: the kept traits no longer apply.
    let agent = Reading(id: id, parent: 1, name: "claude", path: "/Users/example/.local/share/claude/versions/2.1.0")
    let fresh = Traits.reuse(kept, for: agent)
    #expect(fresh.agent && fresh.tool && fresh.role == .agents)
    // Same name, new path.
    let moved = Reading(id: id, parent: 1, name: "zsh", path: "/Applications/Claude.app/Contents/Helpers/zsh")
    #expect(Traits.reuse(kept, for: moved).agent)
    // A reading whose path changes drops the traits read from the old one.
    var reading = shell.withTraits()
    #expect(reading.traits != nil && !reading.isAgent)
    reading.path = agent.path
    #expect(reading.traits == nil)
    #expect(reading.isAgent)
}
