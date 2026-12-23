# Stasis

Stasis is a process monitor for macOS 14 or later that can also give memory back. It quits the apps you pick, ends the processes you pick, and asks Chrome to show a tab or to unload it, which keeps the tab and frees its memory. Nothing is ended or changed without a click from you, and Stasis never pauses a process. It uses SwiftUI and native macOS process APIs. With Xcode and Swift 6 installed, run the following from this directory.

```sh
swift test
./scripts/build-app.sh
open build/Stasis.app
```

The default build is ad hoc signed. For a stable local signing identity across rebuilds, if you have one Apple Development identity, run `mkdir -p build && touch build/.use-apple-development` before building. The build script then uses that identity for the app and bundled MCP helper. Delete the marker to return to ad hoc signing. Package archives remain ad hoc signed. You can move the app to Applications. It needs no privileged helper and asks for no Automation or Accessibility permission.

## Optional modules

Choose one app build. All variants share the same local history and Scout library. The CLI applications are separate installs and either one can be used alone. The plain monitor has no SwiftTerm dependency.

| Build command | Archive | Includes |
| --- | --- | --- |
| `./scripts/build-app.sh` | Stasis.zip | Monitor, Scout software view and notes |
| `./scripts/build-app.sh --mcp` | Stasis-MCP.zip | Monitor plus a stdio helper for external clients |
| `./scripts/build-app.sh --terminal` | Stasis-Terminal.zip | Monitor plus an embedded agent terminal |
| `./scripts/build-app.sh --terminal --mcp` | Stasis-Terminal-MCP.zip | Monitor, interactive terminal and read-only tools |

Each command produces `build/Stasis.app`. To create all four archives and StasisMCP-standalone.zip, run `./scripts/package-modules.sh`. Extract your chosen archive from `build/packages` and move Stasis.app to Applications. Quit an existing copy before replacing it. Builds are ad hoc signed for the build machine architecture and have no Developer ID notarization. Public distribution needs signing and notarization. The optional terminal uses SwiftTerm, pinned in Package.swift. SwiftPM downloads its dependencies only for terminal builds.

### Using the terminal

Open Scout → Terminal and choose an installed CLI in the footer. Select a suggestion to edit a question, or start with a blank terminal. Start launches the CLI. After signing in and reaching its prompt, choose Insert draft and press Return in the terminal to submit. The draft stays in memory until inserted, cleared or Stasis quits. Scout adapts its suggestions to memory pressure, Chrome availability and enabled tools.

The sliders button opens sharing controls, Check version and appearance settings. System follows macOS with Cloud in light mode and Dusk in dark mode. Choose Cloud, Dusk or Midnight to override it, including during a session. The ghost reacts to pressure and session state and respects Reduce Motion. The resource strip shows live Mac readings independently of agent access. Switch back to Software to inspect local readings while the session continues. End session closes only the launched CLI. Closing the main window also ends the terminal session. The CLI manages authentication, storage and billing. Codex uses its own profile at `~/Library/Application Support/Stasis/Terminal/Codex` and may ask for a separate login. It starts with a read-only sandbox, shell tools disabled and approvals set to never. Claude Code starts in restricted mode with built-in tools disabled and strict MCP configuration. Both start in a dedicated workspace. The agent itself remains separate software with its own policies, configuration and network access.

With the MCP module included, Connect Stasis read-only tools starts enabled. Turn it off before launch to use only the CLI. Unlike the Software view's one-shot prompt preview, an interactive agent can request tool results throughout a session and send them to its provider. The optional notes switch exposes up to 25 saved notes, limited to 1,000 characters each. Leave it off for private notes. Try asking “Use the Stasis tools to compare current pressure with the last 15 minutes. Which software has the largest footprints?”

### Standalone MCP server

Build just the server with `swift build -c release --product StasisMCP`. Configure an external stdio client with the absolute path to `.build/release/StasisMCP`, the extracted standalone executable, or `/Applications/Stasis.app/Contents/MacOS/StasisMCP` from an MCP build. No global client configuration is changed. An example client entry follows.

```json
{
  "mcpServers": {
    "stasis": {
      "command": "/Applications/Stasis.app/Contents/MacOS/StasisMCP",
      "args": []
    }
  }
}
```

The server reads JSON-RPC over stdin and exits at EOF. It opens no listening port. Its six tools are `system_status`, `system_history`, `list_software`, `inspect_software`, `list_projects` and `agent_sessions`. Add `--notes` only to allow `scout_notes`, and `--chrome-tabs` only to allow `chrome_tabs`. Software names can be sensitive. Project and session keys are abbreviated hashes, which can be correlated across calls. The standard tools omit full paths, command lines, tab data, notes and conversation contents. The helper takes live readings on demand, reuses a snapshot for two seconds and opens the existing history database read-only. History requires prior monitoring. Run `python3 scripts/check-mcp.py` after packaging an MCP build for a local smoke test.

## Menu bar companion

The menu bar shows estimated RAM usage as a percentage. The icon indicates macOS memory pressure, with a memory chip for normal, a triangle for elevated, an octagon for critical and a question mark when unavailable. Hover for the text description. Click the item or press Option–Command–I while Stasis is active to see RAM, pressure, CPU, swap and the three largest detected projects. Click a project to inspect it, or choose Open Stasis or History.

Closing the monitor window leaves the menu bar item running. One sampler serves both views. It refreshes about every two seconds while either view is open and slows to about every 15 seconds with both closed. History continues locally. Quit in the companion or Command–Q in Stasis stops monitoring. No login item, background helper or additional permissions are required.

## Scout

Open Scout from the sidebar or menu bar, or right-click a process and choose Open in Scout. Running groups instances by executable path, sums individual footprints without counting children twice, and shows the associated groups when you open an entry. Search by executable, project or note. A shared runtime such as Node can serve several projects. A path match does not verify a binary’s identity.

Sort running software by CPU or memory. Bars are relative to the highest reading for that metric. Open a row for a snapshot across all instances of that executable, including when opening from a process tree. The chart tracks only the largest instance at capture time, matched by PID and start time. It reuses up to 15 minutes of in-memory readings collected while Stasis runs. Reopen to refresh. CPU uses one core as 100% and is unavailable when any instance lacks a reading.

Choose Note to write locally, or select Memory, CPU or Role and choose Preview question. Inspect the prompt before choosing Send. Scout uses the installed Codex or Claude Code CLI on demand. It searches Homebrew, /usr/local/bin, ~/.local/bin and system bin directories. Use a recent CLI signed in with its usual local account. Requests may use your plan and transmit data to the provider. Stasis supplies a focused question, sanitized executable and app names, instance counts, current CPU and memory measurements, anonymous group totals, known browser roles, selected history samples for the largest instance and system context (RAM, pressure, CPU and swap). The prompt omits PIDs, paths, project names, notes, command lines and tab data. Names can still be private. The CLI supplies its own context and follows its own provider and managed policies. Scout runs each request in a temporary folder with restricted tool settings and a 60-second timeout. It never runs the response as a command.

Ask Scout is a small floating window for your own questions. Open it from the speech-bubble button on a project row on Home to ask about everything in that project, or click Scout in the Home header to ask about the whole Mac. Right-click a line inside a project to ask about that one process. Type a question or choose a starter, then ask follow-ups. A project conversation starts with the project name and folder, its software with process counts and footprints, its eight largest processes with PIDs, its listening ports, and each agent session by title with its state, idle time, footprint and PID. Command lines are left out. The whole Mac sends the system readings, the eight largest executables and the ten largest projects and groups by name. One process sends the same readings as Preview question, plus its path and the projects it runs in. What Is Sent shows the exact text, and with Codex or Claude Code all of it goes to that provider. Save to Note adds an answer under the existing note.

The menu at the top picks what answers and with which model. Codex and Claude Code offer their own default, and Claude Code also offers Haiku, Sonnet and Opus by alias. Other Model takes a name you type; neither CLI lists the models an account can use, so a name the account cannot use comes back as that tool's own error. Ollama lists the models it has installed and answers on this Mac, so nothing is sent anywhere, but a local model can take several GB while it answers.

With Codex and Claude Code the conversation is a real session of that tool, saved by the tool and run from `~/Library/Application Support/Stasis/Scout` with the limits above: no tools, a read-only sandbox for Codex, and 90 seconds per answer. Follow-ups continue that session, so only the question is sent. Changing the tool or model, cancelling, or a failed answer starts a new session that carries the last four answered turns. Continue in Ghostty or Terminal opens the saved session in a terminal tab as an ordinary session of that tool, with its usual tools and permissions. Ollama keeps no session, so each question carries the earlier turns.

Claude Code is started with your user name, which its keychain login needs, and with the data folder that most of your running Claude Code sessions use. Stasis remembers that folder for when none is running.

Review suggestions, choose Add to note, edit and save. Saved notes appear beside matching processes with a book icon. Find them under Saved even when the process exits. Forget removes an entry. Stasis stores notes in `~/Library/Application Support/Stasis/scout.json` as plain text with the executable name, a hash of its path, source and date. No automatic agent calls or background indexing run. Moving an executable changes its lookup key.

## Home

The landing screen lists every detected project and what could rest in it. A project is Quiet when it has agent sessions and all of them have been idle longer than the time picked under Quiet after. Everything else with a folder is In use, and the remaining groups sit under Not in a project.

Rest on a project ends its Claude Code sessions that are idle past that time and can be resumed. The button shows their combined footprint, which is less than the project's total because dev servers and other processes keep running. Open a row to rest one session, or to put a single command aside through the Freezer sheet. End stops a session or command without saving anything for later, after the same confirmation the process table uses. Right-click a line for Force End. Make Room rests every such session at once. Each of these asks first.

Rested sessions appear under Shadows, and Wake resumes one in a terminal tab. These are the same records the Freezer shows. Footprints can include compressed or swapped memory, so the headline is an upper estimate of what comes back.

The window draws on the blurred desktop and follows the system's light or dark setting. View > Appearance overrides it.

Click a line inside a project to go to it. Stasis walks up from the process to what hosts it and brings that to the front. This is best effort: it shows the exact place where it can tell, and otherwise the nearest thing.

- **Ghostty:** the exact tab or split. A Claude Code tab is found by its conversation title. Otherwise Ghostty does not say which terminal device a tab holds, so Stasis writes a one-off title to the process's own terminal device, finds the tab by it, and writes the old title back. The first use asks for permission to control Ghostty. Without it, Ghostty just comes forward.
- **Terminal:** the exact tab, by its terminal device.
- **tmux:** if a terminal is showing the process's tmux session, its pane is selected and that tab comes forward. If a terminal is showing another session of the same tmux server, that tab comes forward as it is. If nothing is showing that tmux, a new tab attaches to the session.
- **Anything else,** such as an editor's built-in terminal: the app comes forward, without picking a window.

## System Overview

The overview shows macOS memory pressure, estimated physical memory in use, system-wide CPU utilization across all cores, and swap space in use. CPU needs two samples. A dash indicates that a measurement is unavailable.

Switch the resource breakdown between Memory and CPU. Each bar represents a share of the readable processes in your account. Stasis assigns each PID once, using its executable, tool type, project directory and parent chain. Categories are estimates. The AI agents category is based on executable identity and can differ from the process trees in Agent Sessions. The CPU breakdown uses one logical core as 100%. Process memory footprints can include compressed or shared resources and can exceed installed RAM.

The three largest detected projects are ranked by memory. Click a project to inspect its process tree. Projects are another grouping of the same processes, so their figures should not be added to the category totals.

## Resource History

Stasis records a sample about every 15 seconds while Stasis is running. Choose System, Projects or Agents, then pick a metric and look back 15 minutes, one hour, six hours, one day or seven days. The chart fits the available readings in that range. Drag to inspect a recorded value. Previous activity cannot be reconstructed. No background helper runs after you quit.

- System readings include RAM, system CPU, memory pressure, swap used and swap I/O. Swap I/O is the change in the combined swap-in and swap-out page counters per second. It estimates page traffic, not physical disk throughput. Missing counters and the first rate reading appear as a dash.
- Project and agent readings include CPU and memory footprints. As in Agent Sessions, shared server costs are excluded. A Codex thread without an attributable worker has no separate measurement. The selector also includes earlier sessions in the selected range.
- Growing processes shows up to five live processes that grew by at least 16 MiB across at least one minute with three or more increases. It compares individual footprints over the last 15 minutes, independently of the chart range. This in-memory indicator resets on exit, PID reuse or a sampling gap over 45 seconds. Growth alone does not establish a leak.
- The local database is `~/Library/Application Support/Stasis/history.sqlite`. It stores timestamps, metrics, project folder names, short agent labels and hashed identifiers. It excludes full paths, command lines, browser data and transcripts. There is no upload. Recording history never changes a monitored process.
- At startup and roughly hourly, Stasis keeps the last reading per minute past one hour and per five minutes past one day. Readings older than seven days are removed at maintenance. SQLite reuses freed space. Chart peaks refer to retained samples, so short spikes may be missed.

## Process details

Select a group in the sidebar and use the chevrons to inspect child processes. Filter the current group by name, PID, activity or detected TCP port. Matching branches expand automatically. Hover over a row for paths and PID.

- Samples refresh about every two seconds. CPU appears after two readings. One fully used logical core is 100%.
- Rows include descendants in the same group. Adding expanded rows to their parent double-counts them.
- Only readable processes belonging to your account appear. Project assignments are estimates based on working directories and ancestry. Other groups include development tools, apps and remaining processes.
- The sidebar shows system-wide memory pressure and a short history of estimated memory use. Process footprints need not sum to system usage.
- Listener detection is best effort for project processes and recognized tools. Stasis inspects up to 1,024 descriptors and 16 TCP listeners per process. Detection never connects to them.
- Right-click a row and choose **End Process** to send it and its children a stop signal, or **Force End** to end them at once. Both ask first. Stasis signals a process only while its PID and start time still match the row, only for your own account, and never itself or what launched it. Anything unsaved in an ended process is lost.

## Applications

Choose **Applications** in the sidebar for one row per app. Helpers that macOS starts separately are counted with their app, and so is the signed copy that Chrome runs from. Open lists apps with a Dock icon, In the background lists menu bar apps, agents and updaters, and macOS lists system parts, which are shown for reference and cannot be quit from here. Expand a row for its process trees.

- **Quit** asks the app to close as Command–Q does, so it can ask you to save. A row that is still open after eight seconds offers **Force Quit**, which asks first and loses unsaved changes. A helper with no app of its own gets a stop signal, and macOS may start it again.
- Tick several rows and choose **Quit Selected** to free them together. The total is the sum of their footprints. Footprints count compressed memory, so somewhat less RAM comes back.
- A row shows In front, Hidden, or how long ago the app was last in front. Stasis learns the last from app switches while it runs, so it is blank for apps not used since Stasis started.
- Rows hold their order while the pointer is over the list, so a row cannot move under a click.
- Apps that Stasis files under Dev tools, such as the Codex and Claude desktop apps, are listed there and not here. Safari's page processes run outside its bundle and appear under Other processes.
- Agents using the MCP tools cannot quit or end anything.

## Freezer

Open **Freezer** to put work aside, get its memory back and pick it up later. macOS has no public way to save a running process to disk, and pausing one keeps its memory. Freezing here ends the process and saves how to start it again.

- **Claude Code sessions.** Ready to freeze lists sessions idle for at least the time you pick, using the status Claude Code records. Sessions that are working, have no saved conversation, or launched Stasis are never offered. Each is checked again just before it is asked to stop. Resume reopens the same conversation. Text typed but not sent, and loops or timers inside a session, are lost.
- **Conversations are copied.** Claude Code cleans up conversations that have not been used for a while. Stasis copies each one to `~/Library/Application Support/Stasis/Frozen` before ending the session, and puts it back on resume if the original has gone. It never overwrites an original. Remove deletes the copy.
- **Commands.** Right-click a dev server or other command and choose **Freeze…**. You can edit the command, name it and add a note. Resume runs it again in the same folder, so anything held only in memory is lost. Environment variables are not saved.
- **Resume** opens a tab in Ghostty or Terminal. macOS asks once whether Stasis may control that app. If the tab cannot open, the command is copied to the clipboard. The command stays under Resumed until you remove it.
- A session running directly in a tmux pane closes that pane when it ends, so those start unticked.
- Entries live in `~/Library/Application Support/Stasis/freezer.json` as plain text, readable only by your account: name, folder, command, note, dates, footprint, session ID and process ID. Take secrets out of a command before freezing it.
- Codex sessions and apps cannot be frozen yet. Agents using the MCP tools cannot freeze or resume anything.

## Agent Sessions

Open **Agent Sessions** to sample local Claude Code and Codex sessions every two seconds. Filter by agent, project, PID or session ID. Expand a row to copy its full ID, see its host or launch time, and inspect individual process footprints. Project totals include only visible attributed rows. This view is a separate breakdown of processes already in the monitor.

- Claude Code and standalone Codex CLI rows include the launcher and its observed descendants, stopping at another session boundary. PID plus start time distinguishes live processes when a session UUID is unavailable. Session IDs come from launcher flags, matching Claude PID metadata or Codex thread locks. A process can resume different conversations, so a launcher ID is a hint when newer metadata is unavailable.
- Codex app servers can host many conversations in one process. Stasis identifies locally open threads by their writer locks. It queries only the matching working directory in the local Codex state database using SQLite in read-only mode. An open thread need not be generating a response.
- **Workers only** counts tagged worker branches linked to one open thread through CODEX_THREAD_ID. **Shared** means thread memory cannot be isolated from the server and no dedicated worker was observed. Shared infrastructure is listed separately. Short-lived workers can disappear between samples. A running local process is required. Cloud memory and closed conversations are outside this view.
- The agent probe runs on each live panel refresh and at the slower history interval otherwise. It inspects local launch metadata, Claude session registration files and Codex open lock paths. macOS supplies arguments and environment in one buffer. The worker lookup extracts only the thread tag, and Stasis does not persist the buffer or open transcripts. Unsupported launchers, custom data locations and changing metadata formats can limit attribution.

## Google Chrome

Choose Applications and filter for Google Chrome. Each browser PID has its own expandable groups, ordered by role. Expand a group to see helpers by memory footprint. Counts and totals cover the full group even while filtering. The browser total also includes the browser process itself.

Stasis checks Chrome helper launch arguments locally for role flags and caches only the classification for the lifetime of that PID and start time. If flags are unavailable, it uses the executable name or falls back to Other helpers. Detached processes stay separate when no parent can be verified.

### Chrome Tabs

**Chrome Tabs** ranks Chrome's renderer processes by memory and names each one by the tabs it serves. It needs no Automation, Accessibility or remote debugging permission and is part of every build.

1. Open **Chrome Tabs** and choose **Set Up**. Stasis copies a helper and the Stasis Tab Map extension to `~/Library/Application Support/Stasis/TabMap` and registers the helper for that extension only.
2. In `chrome://extensions`, enable Developer mode, click **Load unpacked** and choose the `Extension` folder that Finder reveals. Repeat in each profile you want named.

Names appear within 30 seconds, or at once when you click the extension's icon. The extension reports each frame's renderer ID from `chrome.webNavigation.getAllFrames`. Stasis matches it to the `--renderer-client-id` argument of the renderer processes it already samples. Only tab titles, hostnames, tab state and site icons reach Stasis. They stay in memory, and nothing is written to history. Icons come from Chrome's own icon store through the extension's `favicon` permission, so neither Chrome nor Stasis fetches anything for them.

- Every figure is one process's footprint, shown once. A renderer shared by several tabs is a single row that expands to list them. The process ends when the last of those tabs is unloaded or closed.
- **Unload** asks Chrome to discard the tab. The tab stays in its window, its renderer ends, and the page loads again when you open it. Text typed into the page is lost. Chrome keeps the tab showing in each window, so the button is off for those, and a row says so when Chrome keeps a tab loaded. On a shared row, Unload covers every background tab on that process. Stasis sends only tab IDs you chose, to the profile that reported them. Agents using `chrome_tabs` cannot unload or show anything.
- The arrow button shows that tab in Chrome: it becomes the active tab and its window comes forward. Showing an unloaded tab loads its page again.
- A renderer that only serves frames or a preloaded page of one tab is listed under that tab. The tab's row then shows the total, and expanding it shows the page and each frame process with its own figure. **Embedded frames** rows are what remains: frame renderers shared by several tabs. **Not in a named tab** covers workers, preloaded pages, private windows and profiles without the extension. Unloaded tabs hold no process.
- **Browser, GPU and network** expands into the browser's own share and each helper process, named after the service it runs, such as GPU, Network service or Tracing service. Unloading tabs does not shrink these. The relay for each profile appears there as `StasisTabMap`.
- The helper runs only while Stasis is running. Reports arrive about every two seconds while Chrome Tabs is open and every 15 seconds otherwise, and a click on Show or Unload wakes the helper at once.
- After Set Up, each launch of a newer Stasis build updates the helper and the `Extension` folder. When the extension itself changed, Chrome Tabs asks you to click its reload arrow in `chrome://extensions` in each profile.
- Without the extension the same list shows unnamed renderers by memory.

Run `node scripts/check-tab-map.mjs` for the extension's privacy, unload and show filters, and add `--live` to test the whole path, including an unload, a show and a site icon, against a disposable headless Chrome. To uninstall, remove the extension in Chrome, then delete `~/Library/Application Support/Stasis/TabMap` and `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/local.stasis.tabmap.json`.

### Chrome tabs in Scout

With the terminal and MCP build, open Scout → Terminal → sliders and enable **Share Chrome tabs this session** before starting an agent. This adds the `chrome_tabs` tool. It returns up to 30 renderers by footprint with the hostnames of the tabs they serve, shared flags, and totals for extensions, unnamed renderers and browser overhead. **Include tab titles** also sends up to ten titles per renderer with window numbers and active status. For an external MCP client, pass `--chrome-tabs` and optionally `--chrome-titles` to StasisMCP.

The tool reads the reports held by the running Stasis app, so Stasis must be open with Chrome Tabs set up. It uses the same opaque IDs as inspect_software and omits URLs and OS PIDs. Hostnames and titles can reveal browsing activity and may be sent to the agent provider. A renderer can serve several tabs, so its memory is never an exact per-tab cost.

## Original discovery notes

The following scenarios are historical design ideas. Process controls are outside the scope of this build.

## Where the idea came from

While preparing a Blender dataset for Ventos, the Mac had plenty of idle CPU time but reported elevated memory pressure. Starting a heavy job could interfere with active work. Ventos stays in its own project. Stasis should be useful for any similar workload.

The question worth answering is **what can I put aside to make room for this job, and how will I get it back?**

## A scenario for comparing tools

Imagine an active Codex conversation, a second project with an idle development server, an agent waiting for input, a shared database and a browser with tabs for both projects. The user wants to run a render without losing their place.

1. Show which resources belong to each project, which are shared and which have uncertain ownership.
2. Preview which actions would wait, pause, unload or restart work. Identify any state that cannot be restored.
3. Protect active sessions and shared services. Ask before interrupting anything.
4. After an approved change, measure memory pressure and swap activity. A pause can stop CPU work while leaving RAM allocated.
5. Restore only what this operation changed. Check the service, port and session before reporting success.

These are proposals to test. No process controls, automatic policies, implementation stack or upstream dependency have been selected.

## Next discussion

Read [the competitor review](COMPETITORS.md) first. Decide which problem matters most on a busy Mac. Is it preventing a new heavy job from starting at the wrong time, containing one runaway agent, or putting an entire project aside and bringing it back?

The first two already have credible tools. For the third, compare the workflow against a combination of Rambar, Goblin and Spaceload. The most important failure case is a quiet agent waiting on a long network call that looks idle.
