import Testing
import Foundation
@testable import ProcessKit

private let a = Group.project("/Users/example/Dev/a")
private let b = Group.project("/Users/example/Dev/b")

@Test func projectsAndAncestry() {
    let forest = ProcessForest(records: [
        1: Reading(id: .init(1, 10), parent: 0, name: "zsh", bytes: 20, cpu: 4, project: a),
        2: Reading(id: .init(2, 20), parent: 1, name: "node", bytes: 40, cpu: 5, ports: [3000, 3000]),
        3: Reading(id: .init(3, 30), parent: 1, name: "postgres", bytes: 30, cpu: 1, project: b),
        4: Reading(id: .init(4, 40), parent: 2, name: "worker", bytes: 10, cpu: 2)
    ])
    let groups = forest.projects()
    #expect(groups.map(\.id) == [a, b])
    #expect(groups.map(\.bytes) == [70, 30])
    #expect(groups[0].processes[0].cpu == 11)
    #expect(groups[0].processes[0].activity == "Port 3000")
    #expect(groups[0].processes[0].matches("Worker"))
    #expect(groups[1].processes[0].protection == nil)
}

@Test func noIdleInferenceOrUnsafeSelection() {
    let forest = ProcessForest(records: [
        1: Reading(id: .init(1, 1), parent: 0, name: "zsh", project: a),
        2: Reading(id: .init(2, 2), parent: 1, name: "codex", cpu: 0),
        3: Reading(id: .init(3, 3), parent: 2, name: "node", cpu: 0, project: b),
        4: Reading(id: .init(4, 4), parent: 0, name: "postgres")
    ])
    let groups = forest.projects()
    for project in groups {
        #expect(project.processes.first?.protection == (project.id == .tools ? .uncertain : .agent))
        #expect(project.availableSelection(Set(project.processes.map(\.id))).isEmpty)
    }
}

@Test func reusedPid() {
    let forest = ProcessForest(records: [
        1: Reading(id: .init(1, 100), parent: 0, name: "codex", project: a),
        2: Reading(id: .init(2, 50), parent: 1, name: "node", project: a)
    ])
    let project = forest.projects()[0]
    #expect(project.processes.count == 2)
    #expect(project.availableSelection([.init(2, 5)]).isEmpty)
    #expect(project.availableSelection([.init(2, 50)]).count == 1)
}

@Test func countersAndFolders() {
    let now = Counter(time: 100, cpu: 170)
    #expect(now.percent(since: nil) == nil)
    #expect(now.percent(since: Counter(time: 50, cpu: 95)) == 150)
    #expect(now.percent(since: Counter(time: 50, cpu: 200)) == nil)
    var locator = ProjectLocator(home: "/Users/example")
    #expect(locator.project(at: "/Users/example/Dev/a/web") == a)
    #expect(locator.project(at: "/Users/example/Dev") == nil)
    #expect(locator.project(at: "/Users/example/Downloads/test") == nil)
    #expect(locator.project(at: "/Users/other/Dev/b") == nil)
}

@Test func ownProcessIsObservable() async throws {
    let monitor = Monitor()
    let first = await monitor.sample()
    let second = await monitor.sample()
    func findSelf(_ nodes: [ProcessNode]) -> ProcessNode? {
        for node in nodes {
            if node.id.pid == getpid() { return node }
            if let found = findSelf(node.children) { return found }
        }
        return nil
    }
    let observed = try #require(findSelf(second.projects.flatMap(\.processes)))
    #expect(observed.bytes > 0)
    #expect(observed.cpu != nil)
    #expect(first.total > 0)
    #expect(second.used != nil)
}

@Test func chromeSwitchesAreBounded() {
    func role(_ args: [String]) -> ChromeRole {
        let data = withUnsafeBytes(of: Int32(args.count + 1)) { Array($0) }
            + Array((["helper", "", "helper"] + args + ["--extension-process", ""]).joined(separator: "\0").utf8)
        return data.withUnsafeBytes { ChromeRole.parse($0, fallback: .other) }
    }
    #expect(role(["--type=renderer"]) == .renderer)
    #expect(role(["--type=renderer", "--extension-process"]) == .extensions)
    #expect(role(["--type=gpu-process"]) == .gpu)
    #expect(role(["--type=utility"]) == .utility)
    #expect(role(["--type=utility", "--utility-sub-type=network.mojom.NetworkService"]) == .network)
    #expect(role([]) == .other)
}

@Test func separateChromeInstances() {
    let path = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    let forest = ProcessForest(records: [
        1: Reading(id: .init(1, 1), parent: 0, name: "Google Chrome", path: path.replacingOccurrences(of: ".app/", with: ".app.bundle/"), bytes: 10, cpu: 1),
        2: Reading(id: .init(2, 2), parent: 1, name: "helper", bytes: 20, cpu: 2, chromeRole: .renderer),
        3: Reading(id: .init(3, 3), parent: 1, name: "helper", bytes: 30, cpu: 3, chromeRole: .renderer),
        4: Reading(id: .init(4, 4), parent: 1, name: "helper", bytes: 5, cpu: 1, chromeRole: .gpu),
        5: Reading(id: .init(5, 5), parent: 0, name: "Google Chrome", path: path, bytes: 3),
        6: Reading(id: .init(6, 6), parent: 5, name: "helper", bytes: 2, chromeRole: .utility)
    ])
    #expect(forest.projects().map(\.id) == [.apps])
    let roots = forest.projects()[0].processes
    #expect(roots.map(\.bytes) == [65, 5])
    #expect(roots[0].cpu == 7)
    let sections = roots[0].chromeSections
    #expect(sections.map(\.id) == [.renderer, .gpu])
    #expect(sections[0].members.map(\.id.pid) == [3, 2])
    #expect(sections[0].bytes == 50)
    #expect(sections[0].cpu == 5)
    #expect(roots[1].chromeSections.first?.cpu == nil)
    #expect(roots[0].matches("renderers"))
}

@Test func liveChromeAccounting() async {
    let snapshot = await Monitor().sample()
    for browser in snapshot.projects.flatMap(\.processes).filter(\.isChrome) {
        let sections = browser.chromeSections
        #expect(sections.flatMap(\.members).count == browser.children.count)
        #expect(sections.reduce(UInt64(0)) { $0 + $1.bytes } <= browser.bytes)
        for section in sections {
            print(section.id.rawValue, section.members.count)
        }
    }
}
