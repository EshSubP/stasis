import Foundation
import Testing
import ScoutBridge

private func request(_ method: String, _ params: String = "{}") -> String {
    #"{"jsonrpc":"2.0","id":7,"method":"\#(method)","params":\#(params)}"#
}

@Test func bridgeNegotiatesAndRestrictsTools() async throws {
    let bridge = Bridge()
    #expect(await bridge.reply("bad")?.contains("-32700") == true)
    #expect(await bridge.reply(request("tools/list"))?.contains("Initialize first") == true)
    #expect(await bridge.reply(request("initialize", #"{"protocolVersion":"2025-06-18"}"#))?.contains("2025-06-18") == true)
    #expect(await bridge.reply(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    let tools = try #require(await bridge.reply(request("tools/list")))
    #expect(tools.contains("readOnlyHint"))
    #expect(!tools.contains("scout_notes"))
    #expect(!tools.contains("chrome_tabs"))
    let chrome = Bridge(chromeTabs: true)
    _ = await chrome.reply(request("initialize"))
    let chromeTools = try #require(await chrome.reply(request("tools/list")))
    #expect(chromeTools.contains("chrome_tabs"))
    #expect(!chromeTools.contains("scout_notes"))
    for params in [#"{"name":"chrome_tabs"}"#, #"{"name":"scout_notes"}"#, #"{"name":"write"}"#, #"{"name":"inspect_software"}"#,
                   #"{"name":"system_status","arguments":{"path":"private"}}"#] {
        #expect(await bridge.reply(request("tools/call", params))?.contains("-32602") == true)
    }
    let optedIn = Bridge(notes: true)
    _ = await optedIn.reply(request("initialize"))
    #expect(await optedIn.reply(request("tools/list"))?.contains("scout_notes") == true)
}

@Test func bridgeProvidesBoundedReadings() async throws {
    let bridge = Bridge()
    _ = await bridge.reply(request("initialize"))
    for name in ["system_status", "list_projects", "agent_sessions", "list_software"] {
        let response = try #require(await bridge.reply(request("tools/call", #"{"name":"\#(name)"}"#)))
        #expect(response.contains("content"))
        #expect(!response.contains("isError"))
        #expect(!response.contains("Users/"))
        #expect(!response.contains("directory"))
        #expect(response.utf8.count < 65536)
    }
}
