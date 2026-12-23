import Foundation
import Testing
import ProcessKit
@testable import ScoutBridge

@Test func chromeTabsSharesTitlesOnlyWhenAsked() throws {
    let renderers = [
        ProcessNode(id: ProcessID(10, 10), name: "Renderer", bytes: 300, cpu: 2, activity: "", chromeRole: .renderer, chromeClient: 9),
        ProcessNode(id: ProcessID(11, 11), name: "Renderer", bytes: 80, cpu: nil, activity: "", chromeRole: .renderer, chromeClient: 8),
        ProcessNode(id: ProcessID(12, 12), name: "Renderer", bytes: 40, cpu: nil, activity: "", chromeRole: .renderer, chromeClient: 7)
    ]
    let browser = ProcessNode(id: ProcessID(1, 1), name: "Google Chrome",
                              path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                              bytes: 500, cpu: nil, activity: "", children: renderers)
    let snapshot = Snapshot(projects: [Project(.apps, [browser])], pressure: .normal, used: nil, total: 1024)
    let json = #"""
    {"session":"s","tabs":[
     {"id":1,"window":5,"index":0,"title":"Private Report","host":"docs.test","active":true,"pinned":false,"audible":false,
      "discarded":false,"frozen":false,"lastAccessed":0,"procs":[{"id":9,"kind":"main","hosts":[]},{"id":8,"kind":"frame","hosts":["ads.test","bad host\n"]}]},
     {"id":2,"window":5,"index":1,"title":"Other","host":"docs.test","active":false,"pinned":false,"audible":false,
      "discarded":false,"frozen":false,"lastAccessed":0,"procs":[{"id":9,"kind":"main","hosts":[]}]},
     {"id":3,"window":5,"index":2,"title":"Asleep","host":"news.test","active":false,"pinned":false,"audible":false,
      "discarded":true,"frozen":false,"lastAccessed":0,"procs":[]}]}
    """#
    let report = try JSONDecoder().decode(TabReport.self, from: Data(json.utf8))
    #expect(ChromeTabs.payload(snapshot, reports: [:], titles: true)["status"] as? String == ChromeTabs.unavailable)
    #expect(ChromeTabs.payload(snapshot, reports: [2: [report]], titles: true)["renderers"] == nil)

    let plain = ChromeTabs.payload(snapshot, reports: [1: [report]], titles: false)
    let rows = try #require(plain["renderers"] as? [[String: Any]])
    #expect(rows.map { $0["bytes"] as? UInt64 } == [300, 80])
    #expect(rows[0]["shared"] as? Bool == true && rows[0]["pages"] as? Int == 2)
    #expect(rows[0]["hostnames"] as? [String] == ["docs.test"])
    #expect(rows[1]["hostnames"] as? [String] == ["docs.test", "ads.test"])
    #expect(rows[1]["pages"] as? Int == 0)
    #expect(plain["tabs"] as? Int == 3 && plain["unloadedTabs"] as? Int == 1)
    #expect(plain["unnamedRendererBytes"] as? UInt64 == 40 && plain["browserSupportBytes"] as? UInt64 == 80)
    let text = String(decoding: try JSONSerialization.data(withJSONObject: plain), as: UTF8.self)
    #expect(!text.contains("Private Report") && !text.contains("bad host") && !text.contains("\"10\""))

    let titled = ChromeTabs.payload(snapshot, reports: [1: [report]], titles: true)
    let tabs = try #require((titled["renderers"] as? [[String: Any]])?.first?["tabs"] as? [[String: Any]])
    #expect(tabs.map { $0["title"] as? String } == ["Private Report", "Other"])
    #expect(tabs[0]["window"] as? Int == 1 && tabs[0]["role"] as? String == "main")
}
