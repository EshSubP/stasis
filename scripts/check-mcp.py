"""Exercise the packaged stdio server locally without sending data to a model."""
import json
import subprocess
import sys

binary = sys.argv[1] if len(sys.argv) > 1 else "build/Stasis.app/Contents/MacOS/StasisMCP"
with subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as server:
    def request(method, params=None, notify=False):
        message = dict(jsonrpc="2.0", method=method, params=params or {})
        if not notify:
            message["id"] = 1
        print(json.dumps(message), file=server.stdin, flush=True)
        if not notify:
            response = json.loads(server.stdout.readline())
            assert response["id"] == 1
            return response["result"]

    def call(name, **arguments):
        result = request("tools/call", dict(name=name, arguments=arguments))
        assert not result.get("isError"), name
        return json.loads(result["content"][0]["text"])

    request("initialize", {"protocolVersion": "2025-06-18"})
    request("notifications/initialized", notify=True)
    tools = request("tools/list")["tools"]
    assert len(tools) == 6 and all(t["annotations"]["readOnlyHint"] for t in tools)
    assert call("system_status")["physicalBytes"] > 0
    rows = call("list_software")["software"]
    assert call("inspect_software", id=rows[0]["id"])["instances"]
    assert "sessions" in call("agent_sessions")
    assert "projects" in call("list_projects")
    from pathlib import Path
    if (Path.home() / "Library/Application Support/Stasis/history.sqlite").exists():
        assert "samples" in call("system_history")
    server.stdin.close()
    assert server.wait(timeout=5) == 0
    print("Local MCP checks passed")

# Confirm the opt-in launches expose only the selected tools. Do not access browser data.
for flags in (["--chrome-titles"], ["--chrome-tabs", "--chrome-titles"], ["--chrome-tabs"], ["--chrome-tabs", "--notes"], ["--notes"]):
    with subprocess.Popen([binary, *flags], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as server:
        request("initialize", {"protocolVersion": "2025-06-18"})
        request("notifications/initialized", notify=True)
        names = {tool["name"]: tool["description"] for tool in request("tools/list")["tools"]}
        assert ("tab titles" in names.get("chrome_tabs", "")) == ({"--chrome-tabs", "--chrome-titles"} <= set(flags))
        assert ("chrome_tabs" in names) == ("--chrome-tabs" in flags)
        assert ("scout_notes" in names) == ("--notes" in flags)
        server.stdin.close()
        assert server.wait(timeout=5) == 0
print("MCP sharing choices verified")
