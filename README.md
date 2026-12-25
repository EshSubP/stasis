# Stasis

Stasis is a process monitor for macOS 14 or later that can also give memory back. It quits the apps you pick, ends the processes you pick, and asks Chrome to show a tab or to unload it, which keeps the tab and frees its memory. Nothing is ended or changed without a click from you, and Stasis never pauses a process. It uses SwiftUI and native macOS process APIs. With Xcode and Swift 6 installed, run the following from this directory.

```sh
swift test
./scripts/build-app.sh
open build/Stasis.app
```

The default build is ad hoc signed. For a stable local signing identity across rebuilds, if you have one Apple Development identity, run `mkdir -p build && touch build/.use-apple-development` before building. The build script then uses that identity for the app and bundled MCP helper. Delete the marker to return to ad hoc signing. Package archives remain ad hoc signed. You can move the app to Applications. It needs no privileged helper and asks for no Automation or Accessibility permission.

## Optional modules

Choose one app build. Both share the same local history and Scout notes. Nothing is downloaded to build either.

| Build command | Archive | Includes |
| --- | --- | --- |
| `./scripts/build-app.sh` | Stasis.zip | Monitor and Ask Scout |
| `./scripts/build-app.sh --mcp` | Stasis-MCP.zip | The same, plus a stdio helper for external clients |

Each command produces `build/Stasis.app`. To create both archives and StasisMCP-standalone.zip, run `./scripts/package-modules.sh`. Extract your chosen archive from `build/packages` and move Stasis.app to Applications. Quit an existing copy before replacing it. Builds are ad hoc signed for the build machine architecture and have no Developer ID notarization. Public distribution needs signing and notarization.

Earlier builds could include an agent terminal inside Stasis. Ask Scout replaced it, and Continue in Ghostty or Terminal there carries a conversation on as an ordinary session. The folder it used, `~/Library/Application Support/Stasis/Terminal`, holds its Codex login and workspace and can be deleted.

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

The server reads JSON-RPC over stdin and exits at EOF. It opens no listening port. Its six tools are `system_status`, `system_history`, `list_software`, `inspect_software`, `list_projects` and `agent_sessions`. Add `--notes` only to allow `scout_notes`, which returns up to 25 saved notes of at most 1,000 characters each, and `--chrome-tabs` only to allow `chrome_tabs`. Unlike Ask Scout, which sends one fixed set of readings with a question, a client of this server can ask for tool results throughout a session and send them to its provider. Software names can be sensitive. Project and session keys are abbreviated hashes, which can be correlated across calls. The standard tools omit full paths, command lines, tab data, notes and conversation contents. The helper takes live readings on demand, reuses a snapshot for two seconds and opens the existing history database read-only. History requires prior monitoring. Run `python3 scripts/check-mcp.py` after packaging an MCP build for a local smoke test.

## Menu bar companion

The menu bar shows estimated RAM usage as a percentage. The icon indicates macOS memory pressure, with a memory chip for normal, a triangle for elevated, an octagon for critical and a question mark when unavailable. Hover for the text description. Click the item or press Option–Command–I while Stasis is active to see RAM, pressure, CPU, swap, what is resting, each with Wake, and the three largest detected projects. Click a project to inspect it, or choose Open Stasis, Ask Scout or History.

Closing the monitor window leaves the menu bar item running. One sampler serves both views. It refreshes about every two seconds while either view is open and slows to about every 15 seconds with both closed. History continues locally. Quit in the companion or Command–Q in Stasis stops monitoring. No login item, background helper or additional permissions are required.

## Scout

Scout lives in one place, the Ask Scout window. It uses the installed Codex or Claude Code CLI on demand. It searches Homebrew, /usr/local/bin, ~/.local/bin and system bin directories. Use a recent CLI signed in with its usual local account. Requests may use your plan and transmit data to the provider. With your question Stasis supplies sanitized executable and app names, instance counts, current CPU and memory measurements, group totals, known browser roles, selected history samples for the largest instance and system context (RAM, pressure, CPU and swap), and also the executable's path and the names of the projects it runs in. PIDs, notes, command lines and tab data are left out. What Is Sent shows the exact text. Names can still be private. The CLI supplies its own context and follows its own provider and managed policies. Scout runs each request in its own folder with restricted tool settings and a 90-second timeout. It never runs the response as a command.

Ask Scout is a small floating window for your own questions. Click Scout in the Home header, click Scout at the bottom of the rail, press Command-K, or choose Ask Scout in the menu bar companion, to ask anything about the whole Mac. Open it from the speech-bubble button on a project row on Home to ask about everything in that project. Right-click a line inside a project, or a row in a process list, to ask about that one process. Type a question or choose a starter, then ask follow-ups. A project conversation starts with the project name and folder, its software with process counts and footprints, its eight largest processes with PIDs, its listening ports, and each agent session by title with its state, idle time, footprint and PID. It also lists the twelve largest rows, each with its PID, process count, footprint, age, working folder when that is not the project's, ports, and what it hangs from: the agent session it runs in, the app, terminal or tmux above it, its launchd job, the app macOS runs it for when it is a service such as a web page process, or nothing when whatever started it has exited. When a Claude Code session started something that was then left on its own, the row names that session, its folder, and whether it still runs. Stasis reads the session's ID from the process's environment, and the folder and title from the first and last lines of the saved conversation, not what was said in it. Dev tools and the other groups send the same. Command lines are left out. The whole Mac sends the system readings, the eight largest executables, the ten largest projects and groups by name, and for up to ten project folders how many agent sessions they hold, how many are working, and how much Stasis could rest. One process sends the readings listed above for that software, including its path and the projects it runs in, and the same line for each process tree running that executable, with its working folder and group, so one copy can be told from another. The process you clicked is marked. What Is Sent shows the exact text, and with Codex or Claude Code all of it goes to that provider. Save to Note adds an answer under the existing note.

The menu at the top picks what answers and with which model. Codex and Claude Code offer their own default, and Claude Code also offers Haiku, Sonnet and Opus by alias. Other Model takes a name you type; neither CLI lists the models an account can use, so a name the account cannot use comes back as that tool's own error. Ollama lists the models it has installed and answers on this Mac, so nothing is sent anywhere, but a local model can take several GB while it answers.

With Codex and Claude Code the conversation is a real session of that tool, saved by the tool and run from `~/Library/Application Support/Stasis/Scout` with the limits above: no tools, a read-only sandbox for Codex, and 90 seconds per answer. Follow-ups continue that session, so only the question is sent. Changing the tool or model, cancelling, or a failed answer starts a new session that carries the last four answered turns. Continue in Ghostty or Terminal opens the saved session in a terminal tab as an ordinary session of that tool, with its usual tools and permissions. Ollama keeps no session, so each question carries the earlier turns.

Claude Code is started with your user name, which its keychain login needs, and with the data folder that most of your running Claude Code sessions use. Stasis remembers that folder for when none is running.

Right-click a row in a process list and choose Snapshot and Note for a local look at that executable, with nothing sent anywhere. The snapshot covers every instance of the executable. Its chart tracks only the largest instance at capture time, matched by PID and start time, and reuses up to 15 minutes of in-memory readings collected while Stasis runs. Reopen to refresh. CPU uses one core as 100% and is unavailable when any instance lacks a reading. A shared runtime such as Node can serve several projects, and a path match does not verify a binary’s identity. Choose Note to write locally, or Ask Scout to ask about that software. The sheet stays open behind the window, and an answer saved to the note there appears under Note.

Saved notes appear beside matching processes with a book icon, which opens the note. A note about software that is not running stays in the file and shows again when it runs. Forget removes an entry. Stasis stores notes in `~/Library/Application Support/Stasis/scout.json` as plain text with the executable name, a hash of its path, source and date. No automatic agent calls or background indexing run. Moving an executable changes its lookup key.

## Home

The landing screen lists every detected project and every open app in one list, largest first. A project is Quiet when it has agent sessions and all of them have been idle longer than the time picked under Quiet after. Other projects and the apps you have open are In use. An app row opens to show its processes. Its Clear asks the app to close as Command–Q does, so it can ask you to save, and its Rest does the same and keeps a shadow that opens the app again. Chrome's row counts its windows and tabs, and opens to list each window by the page showing in it, with its tabs, sites and memory. Click a window to go to it, or use **Rest…** on its line to rest that one. Rest on Chrome's own row opens one receipt with every window listed and the ones not looked at for a while ticked. Chrome Tabs is linked inside the row. Helpers, menu bar apps, macOS and tools with no project sit under Everything else.

There are two ways to free what something holds. Rest keeps a shadow: the session ends, the app quits or the browser window closes, and it waits on the shelf and under Shadows until you wake it. Clear keeps nothing: the processes are asked to stop and cannot be woken.

Every rest opens the same receipt first, and nothing stops until you confirm it there. It lists each thing that would end, with a tick box when there is more than one. Below that it says what is kept, what is lost, and what keeps running, and all three follow what is ticked. The figure at the top is the combined footprint of the ticked lines. You can leave one line for when you come back, which is saved as the note on each shadow it makes.

A session that runs in a Ghostty tab outside tmux can take its tab with it. The receipt has a tick box for that, on unless you turn it off, and lists the tab and its scrollback under Lost. The tab closes only after the session has stopped, and only when nothing but its shell is left there. Wake opens a new tab. Tabs in Terminal and other terminals are left open.

Rest on a project opens the receipt with every Claude Code session there that can be woken later. The ones idle past the time under Quiet after are ticked, and the button shows their combined footprint. The project's commands, such as dev servers, are listed too and start unticked, because Stasis cannot tell whether one is in the middle of something. Tick one to check its name and command before it stops. Open a row to rest one session or one command. Make Room opens the receipt with every quiet session on the Mac.

Clear on a project stops everything running in it, working agent sessions and dev servers included. Stasis and whatever launched it are left alone. Open a row to clear one session or command, and right-click a line for Force Clear. Each of these asks first.

After a rest, a line under the header says what rested and what its footprint was. Once it has stopped, the line also shows memory in use before and now, so you see what came back rather than an estimate. Wake Again there is the way back if you change your mind. It goes away after three minutes or when you dismiss it.

Shadows are grouped by project, the most recently rested first, each as a dashed card in the project's colour. An app that rested is a card of its own, and so is each browser window. Wake opens a session or command in a terminal tab, opens an app again, and brings a browser window back as it was. Wake All on a project wakes them one at a time, commands first, so a conversation comes back to a server that is already starting. A project that is still running also lists its shadows inside its own row, and shows how many are resting. The header links to the section whenever anything is resting. Right-click a shadow to copy its command, show its folder or remove it. These are the same records the Shadows panel shows. Footprints can include compressed or swapped memory, so the headline is an upper estimate of what comes back.

The window draws on the blurred desktop and follows the system's light or dark setting. View > Appearance overrides it.

Click a line inside a project to go to it. Stasis walks up from the process to what hosts it and brings that to the front. This is best effort: it shows the exact place where it can tell, and otherwise the nearest thing.

- **Ghostty:** the exact tab or split. A Claude Code tab is found by its conversation title. Otherwise Ghostty does not say which terminal device a tab holds, so Stasis writes a one-off title to the process's own terminal device, finds the tab by it, and writes the old title back. The first use asks for permission to control Ghostty. Without it, Ghostty just comes forward.
- **Terminal:** the exact tab, by its terminal device.
- **tmux:** if a terminal is showing the process's tmux session, its pane is selected and that tab comes forward. If a terminal is showing another session of the same tmux server, that tab comes forward as it is. If nothing is showing that tmux, a new tab attaches to the session.
- **Anything else,** such as an editor's built-in terminal: the app comes forward, without picking a window.

Scout is drawn from the poses on its character sheet and moves a little. On Home it smiles, glances around and hops now and then while there is something to rest, sleeps when there is nothing to do, runs while something is being stopped, sparkles for a few seconds after a rest, and looks up wide-eyed when memory pressure is critical. In Ask Scout it runs while an answer is on its way. It hops under the pointer and squashes when pressed. It holds still when Reduce Motion is on and while Stasis is in the background. View > Scout Colour picks one of the six colours on the sheet.

## System Overview

The overview shows macOS memory pressure, estimated physical memory in use, system-wide CPU utilization across all cores, and swap space in use. CPU needs two samples. A dash indicates that a measurement is unavailable. Under memory, CPU and swap a line traces the last 60 samples, about two minutes while the window is open. The lines are kept in memory only and start again when Stasis does. Swap is drawn against its own peak.

Where memory goes divides the memory in use into three parts that add up to it: what your processes keep in memory as it is, the RAM taken by compressed memory, and macOS with other accounts. What is left of the installed memory is shown as available. macOS compresses memory that is not in use and moves the oldest of it to swap, so the memory your processes hold in all can be more than the Mac has. The card states that total and how much of it is compressed.

Switch the resource breakdown between Memory and CPU. One bar is divided by category, and each segment is that category’s share of the readable processes in your account. The rows below list every category’s share and CPU, and its memory as In memory, Compressed and Total, with a last row that sums the columns. In the bar, the compressed part of each segment is faded. Hover a process row anywhere to see the same split for it. Stasis reads the compressed part from the kernel’s own accounts for each process; if a version of macOS does not offer them, the card is hidden and one Memory column is shown. Browsers sits under Applications, whose figures include it, because a browser is an app and the Applications list holds it. Click a row to see what it holds: Browsers opens Chrome Tabs when Chrome is running and Applications otherwise, AI agents opens Agent Sessions, Development opens Home, and Applications and Other open their process lists. Stasis assigns each PID once, using its executable, tool type, project directory and parent chain. Categories are estimates. Each one counts what its list shows: Applications with Browsers is the Applications group, Other is Other processes, and AI agents and Development divide the projects and Dev tools by executable identity, so AI agents can differ from the process trees in Agent Sessions. An app’s own helpers count with the app, even when they are named like an agent. The CPU breakdown uses one logical core as 100%. Process memory figures elsewhere in Stasis are the Total: they include the compressed part and shared resources, and can exceed installed RAM.

The three largest detected projects are ranked by memory. Click a project to inspect its process tree. Projects are another grouping of the same processes, so their figures should not be added to the category totals.

## Resource History

Stasis records a sample about every 15 seconds while Stasis is running. Choose System, Projects or Agents, then pick a metric and look back 15 minutes, one hour, six hours, one day or seven days. The chart fits the available readings in that range. Drag to inspect a recorded value. Previous activity cannot be reconstructed. No background helper runs after you quit.

- System readings include RAM, system CPU, memory pressure, swap used and swap I/O. Swap I/O is the change in the combined swap-in and swap-out page counters per second. It estimates page traffic, not physical disk throughput. Missing counters and the first rate reading appear as a dash.
- Project and agent readings include CPU and memory footprints. As in Agent Sessions, shared server costs are excluded. A Codex thread without an attributable worker has no separate measurement. The selector also includes earlier sessions in the selected range.
- Growing processes shows up to five live processes that grew by at least 16 MiB across at least one minute with three or more increases. It compares individual footprints over the last 15 minutes, independently of the chart range. This in-memory indicator resets on exit, PID reuse or a sampling gap over 45 seconds. Growth alone does not establish a leak.
- The local database is `~/Library/Application Support/Stasis/history.sqlite`. It stores timestamps, metrics, project folder names, short agent labels and hashed identifiers. It excludes full paths, command lines, browser data and transcripts. There is no upload. Recording history never changes a monitored process.
- At startup and roughly hourly, Stasis keeps the last reading per minute past one hour and per five minutes past one day. Readings older than seven days are removed at maintenance. SQLite reuses freed space. Chart peaks refer to retained samples, so short spikes may be missed.

## Process details

Open a project from Home or System Overview and use the chevrons to inspect child processes. The strip above the list has Back, and names the project: click the name to change to another one. Back returns to the screen you came from at the place you had scrolled to. Choosing a screen from the rail starts at its top. Filter the current group by name, PID, activity or detected TCP port. Matching branches expand automatically. Hover over a row for paths and PID.

- Samples refresh about every two seconds. CPU appears after two readings. One fully used logical core is 100%.
- Rows include descendants in the same group. Adding expanded rows to their parent double-counts them.
- Under its name, the top of each row says what it hangs from: the app macOS runs a service for, such as a web page process, its launchd job, the terminal or app it was started from, or No parent when whatever started it has exited. A row with no parent also shows how long it has run, whether its folder is a temporary one, and the app or agent session it came from. That is the same evidence Ask Scout is sent, so a leftover can be told without asking. Parts of macOS are marked macOS.
- Only readable processes belonging to your account appear. Project assignments are estimates based on working directories and ancestry. An agent session started in a folder that is not a project, such as one holding several projects, makes that folder its place. Something an agent session started and left running on its own, in a folder that names no project, is filed with the project that session ran in. Other groups include development tools, apps and remaining processes. An app's helpers, and the tools it starts itself, are filed with the app whatever they are named.
- The ring at the bottom of the rail shows how much memory is in use, in the colour of system-wide memory pressure. Click it for System Overview and a short history. Process footprints need not sum to system usage.
- Listener detection is best effort for project processes and recognized tools. Stasis inspects up to 1,024 descriptors and 16 TCP listeners per process. Detection never connects to them.
- Right-click a row and choose **Clear Process** to send it and its children a stop signal, or **Force Clear** to end them at once. Both ask first. Stasis signals a process only while its PID and start time still match the row, only for your own account, and never itself or what launched it. Anything unsaved in an ended process is lost.

## Applications

Choose **All Applications** inside an app on Home, or **Background apps** under Everything else, for one row per app. Helpers that macOS starts separately are counted with their app, and so is the signed copy that Chrome runs from. Open lists apps with a Dock icon, In the background lists menu bar apps, agents and updaters, and macOS lists system parts, which are shown for reference and cannot be quit from here. Expand a row for its process trees.

- **Quit** asks the app to close as Command–Q does, so it can ask you to save. A row that is still open after eight seconds offers **Force Quit**, which asks first and loses unsaved changes. A helper with no app of its own gets a stop signal, and macOS may start it again.
- Tick several rows and choose **Quit Selected** to free them together. The total is the sum of their footprints. Footprints count compressed memory, so somewhat less RAM comes back.
- A row shows In front, Hidden, or how long ago the app was last in front. Stasis learns the last from app switches while it runs, so it is blank for apps not used since Stasis started.
- Rows hold their order while the pointer is over the list, so a row cannot move under a click.
- Apps that Stasis files under Dev tools, such as the Codex and Claude desktop apps, are listed there and not here. The ChatGPT app is listed here with its Codex helpers. Safari's page processes run outside its bundle and appear under Other processes.
- Agents using the MCP tools cannot quit or end anything.

## Where Stasis shows up

What is resting has to be easy to get back, and people keep their screens differently, so the places Stasis shows up outside its window are a choice. Stasis > Where Stasis Shows Up…, or Command-comma, lists them with a switch each. The grid button in the menu bar companion opens the same window. Every one of them lists what is resting with a way to wake it, and each takes its list from the same place as the shelf, so they agree.

- **Menu bar.** Always on. The companion lists up to five things that are resting, each with **Wake**, and says how many things have gone quiet.
- **Launcher.** On to begin with. Option-Space in any app opens a search field over whatever is in front. With nothing typed it lists what is resting and what is quiet. Typing a name also finds open projects, apps and Chrome windows. Return wakes what rests, opens the receipt for what is quiet, and goes to what is open. Command-Return does the other thing: go to something quiet, rest something open, show a shadow in Stasis. Anything typed can also be sent to Ask Scout. Escape, or a click elsewhere, puts it away. The shortcut can be changed to Control-Option-Space or Shift-Option-Space, and the row says so when macOS would not give Stasis the one picked. It is held through Carbon's hot keys, which need no permission.
- **Notch island.** Off to begin with, and only on a Mac whose screen has a notch. A piece of black sits on the notch, where it cannot be seen. Pointing at the notch for a moment grows it into a list of what is resting, each with **Wake**, and what is quiet, each with **Rest…**. When memory pressure is elevated or critical and something could rest, it widens by itself to say how much, and waits to be pointed at. It is not shown over an app that has taken the whole screen.
- **Floating shelf.** On to begin with. The strip described below.
- **Stasis in the Dock.** On to begin with. A right-click on the Dock icon lists what is resting, to wake, and what is quiet, to rest. Turned off, Stasis leaves the Dock and the app switcher, and its icon is there only while the main window is open, so its menus can still be reached.
- **Dock stack.** Off to begin with, because it changes what a click on the Dock icon does, and it needs Stasis in the Dock. A click on the Dock icon fans what is resting out above it, the way the Downloads stack does, the most recently rested nearest the Dock. Each is an icon with its name and nothing more, since the stack is for switching and Stasis has the sizes and the times, and a click wakes it. A browser is one row: its resting windows open sideways from it, each drawn as a small window with its tabs along the top, each with its site's icon, the page that was in front, and its name beneath. They are drawn from the addresses, titles and site icons the window rested with, and nothing is captured from the screen. A tab whose icon Chrome did not have shows its site's first letter. A click on one wakes that window alone. The top of the fan opens Stasis. A click anywhere else, Escape, or a second click on the icon folds it. With nothing resting, the click opens Stasis as it always did. Windows that do not fit beside the icon, and rows that do not fit above it, are counted and found in Stasis. With the Dock on the left or right the fan still rises, beside the Dock.

Rest from any of these opens the same receipt as the shelf, in a small window of its own, and nothing stops until it is confirmed there. With the shelf hidden and the main window closed, a wake or a rest that goes wrong is reported in a small window as well. While the shelf or the notch island is on, Stasis reads agent sessions about every 15 seconds even when its window is closed, and about every two seconds while the launcher or the companion is open.

## Shelf

The shelf is a small strip that floats over every window and desktop, just above the Dock. It is where rested work lives, so it stays in sight without opening Stasis, and each tile on it opens what is inside. Drag it anywhere and it stays there. Window > Show or Hide Shelf, or Option-Command-S, turns it off and on, and so do a right-click on it and its switch under Where Stasis Shows Up. It stays out of the way of an app that has taken the whole screen.

- **Open** has a tile for Chrome, a tile for each of its windows, and a tile for each project with an agent session that is not quiet yet. A green dot means an agent is working there. Click a project to list its sessions and commands, and click one of those to go to the terminal tab it runs in.
- **Browser windows** each have a tile of their own beside Chrome's, in the order they were opened, so a window keeps its place. A tile shows the icon and title of the page showing in the window, and how many tabs it holds. Click it to bring that window forward as it is, as a click in the Dock would. Right-click it for **Rest This Window…** and for its tabs, each of which goes to that tab. Chrome's own tile lists every window with its sites and memory. A window whose profile runs an older Stasis Tab Map can still be brought forward, and choosing to rest it says how to update the extension there. Windows that are resting are shown under Resting only.
- **Quiet** has a tile, marked with a moon, for each project whose agent sessions have all been idle past the time picked under Quiet after on Home, for each browser window that has not been looked at for as long and is not playing audio, and for each app of 150 MB or more that has not been in front for as long. A click on a quiet window or app offers to go to it or rest it. Stasis only knows when an app was last used since it started, so an app counts from then. A terminal is never offered here, because everything in its tabs would end with it.
- **Resting** has a dashed tile for everything with a shadow: a project in its colour with a count, an app by its icon, and each browser window by its browser's icon with its tab count. A window is named by the note you left for it, or else by the tab that was showing. A tile grows and glows for a few seconds when something has just come to rest. Click one to see what waits, and Wake.
- **Rest** in any of these opens the receipt in a small window above the shelf, so resting from here never brings up the main window. Nothing stops until you confirm it there. Chrome's list also has **Rest Quiet Windows…**, which opens the receipt with every window listed and the ones not looked at for a while ticked.
- If something goes wrong, such as a window that Chrome would not put to rest, the shelf says so in a line above itself.
- The arrow at its right end folds the shelf down to Scout and two counts, and the same arrow unfolds it. Scout opens Stasis, and runs while something is on its way to rest or back.

When there are more tiles than fit the narrowest screen, the fullest zone shows a **+N more** tile that opens Stasis. While the shelf is up, Stasis reads agent sessions about every 15 seconds even when its window is closed.

## Shadows

Open **Shadows** to see everything that is resting, rest sessions by how long they have been idle, and edit notes. macOS has no public way to save a running process to disk, and pausing one keeps its memory. Rest ends the process and keeps a shadow: how to start it again.

- **Claude Code sessions.** Ready to rest lists sessions idle for at least the time you pick, using the status Claude Code records. Sessions that are working, have no saved conversation, or launched Stasis are never offered. Rest opens the receipt described under Home, and each session is checked again just before it is asked to stop. Wake reopens the same conversation. Text typed but not sent, and loops or timers inside a session, are lost.
- **Conversations are copied.** Claude Code cleans up conversations that have not been used for a while. Stasis copies each one to `~/Library/Application Support/Stasis/Frozen` before ending the session, and puts it back on wake if the original has gone. It never overwrites an original. Remove deletes the copy.
- **Commands.** Right-click a dev server or other command and choose **Rest…**, or use Rest on its line on Home. The receipt lets you edit its name and command. Wake runs it again in the same folder, so anything held only in memory is lost. Environment variables are not saved.
- **Apps.** Rest on an app's row on Home, or on its tile on the shelf, asks it to quit as Command–Q does once its shadow is written, so it can still ask you to save. If it is still open after a minute and a half, Stasis takes that as a no and keeps no shadow. Wake opens the app again. Its windows come back only if the app restores them itself, or if you have turned off "Close windows when quitting an application" in System Settings, and the receipt says which applies. Opening the app any other way, such as from the Dock, also ends its rest.
- **Browser windows.** Rest on a Chrome window, from Chrome's tile on the shelf, closes the window, the way Rest on an app quits it. Stasis first asks Chrome what the window holds and writes that to the shadows file: the address and title of each tab in order, which ones were pinned, its tab groups with their names, colours and whether each was folded, which tab was showing, the site icons, where the window sat on screen and which profile it was in. Only then is Chrome asked to close it, and Chrome closes only a window it has just described. If the record cannot be written, the window stays open. It works through the Stasis Tab Map extension, so it needs Chrome Tabs set up in that window's profile.
  - **Wake** builds the window again in the same profile, in the same place on screen. The tab that was showing loads, and each other web page waits unloaded, marked with a moon, until you open its tab, so hundreds of tabs do not load at once. Pinned tabs come back pinned and tab groups come back as they were. Chrome is started first if it is not running, and when the profile has no window left, because the one that rested was its last, Chrome is asked to open that profile and the window is built in it. A large window takes a little while to build, and the shadow shows that it is waking until Chrome says it is done.
  - What a closed window loses is each tab's back and forward history, along with text typed into a page and not sent and whatever a page was doing, such as a call or an upload. The receipt lists these before anything closes. If a page asks whether to leave it, the window stays open until you answer, and after a minute and a half Stasis takes that as a no and keeps no shadow.
  - **Keep it open, unloaded.** The receipt has a switch for the other way to rest a window, and remembers the choice. On, nothing is closed: every tab in the window is unloaded, which ends its processes, and the window is minimised. Each tab keeps its place, its history, its pin and its group, just as a tab that Chrome unloads does. A small tab that says the window is resting sits in front while it rests, because Chrome will not unload the tab that is showing. Wake brings that same window back with the tab that was showing in front, and opening any of its tabs in Chrome wakes it as well. It frees a little less than closing, since Chrome still holds a record of every tab. Such a window is a minimised window, so it shows in the Dock unless "Minimize windows into application icon" is on in System Settings. If Chrome does not put the window to rest within 15 seconds, no shadow is kept.
  - The record is the way back in both cases, so it is kept like the rest of what Stasis stores: in `~/Library/Application Support/Stasis/freezer.json`, replaced in one step so a crash cannot leave half a file, and readable only by you. It outlasts quitting Stasis, quitting Chrome and a restart of the Mac. A shadow of a closed window leaves Resting only when you wake it, and Wake always builds the window. Stasis does not try to work out whether a window like it is already open, because a wrong guess would leave a closed window unbuilt. So if you opened the same window again yourself, from Chrome's history say, Wake gives you a second copy. The same holds for a window that rested in place and lost its mark, which Chrome can drop when it restarts: its shadow stays resting, and Wake builds a copy beside it.
  - Private windows are never listed or rested. If that profile cannot be opened, right-click the shadow for **Open in Front Window**, which opens its tabs in whichever Chrome window is in front, or **Copy Links**.
- **Wake** opens a session or command in a tab in Ghostty or Terminal. macOS asks once whether Stasis may control that app. If the tab cannot open, the command is copied to the clipboard. The shadow stays under Woken until you remove it.
- A session running directly in a tmux pane closes that pane when it ends. In this panel those start unticked. On Home they are ticked like the rest, and the receipt lists the pane under Lost.
- Shadows live in `~/Library/Application Support/Stasis/freezer.json` as plain text, readable only by your account: name, folder, project folder, command, note, dates, footprint, session ID and process ID, and for an app or a browser window its app, and for a window the address and title of each tab, a name for its profile and Chrome's number for the window. Take secrets out of a command before resting it.
- Codex sessions cannot rest yet. Agents using the MCP tools cannot rest or wake anything.

## Agent Sessions

Open **Agent Sessions** to sample local Claude Code and Codex sessions every two seconds. The screen is laid out as Home is: one card for each project, with a line inside it for each session under the name Home shows, the agent, and whether a Claude Code session is working or how long it has been idle. Filter by agent, name, project, PID or session ID. Click the arrow beside a session’s name to bring the terminal tab or app it runs in to the front, as a line on Home does. Open a line to copy the session’s full ID, see its host or launch time, and inspect individual process footprints. Project totals include only visible attributed rows. This view is a separate breakdown of processes already in the monitor.

- Claude Code and standalone Codex CLI rows include the launcher and its observed descendants, stopping at another session boundary. PID plus start time distinguishes live processes when a session UUID is unavailable. Session IDs come from launcher flags, matching Claude PID metadata or Codex thread locks. A process can resume different conversations, so a launcher ID is a hint when newer metadata is unavailable.
- Codex app servers can host many conversations in one process. Stasis identifies locally open threads by their writer locks. It queries only the matching working directory in the local Codex state database using SQLite in read-only mode. An open thread need not be generating a response.
- **Workers only** counts tagged worker branches linked to one open thread through CODEX_THREAD_ID. **Shared** means thread memory cannot be isolated from the server and no dedicated worker was observed. Shared infrastructure is listed separately. Short-lived workers can disappear between samples. A running local process is required. Cloud memory and closed conversations are outside this view.
- The agent probe runs on each live panel refresh and at the slower history interval otherwise. It inspects local launch metadata, Claude session registration files and Codex open lock paths. macOS supplies arguments and environment in one buffer. The worker lookup extracts only the thread tag, and Stasis does not persist the buffer or open transcripts. Unsupported launchers, custom data locations and changing metadata formats can limit attribution.

## Google Chrome

Choose Applications and filter for Google Chrome. Each browser PID has its own expandable groups, ordered by role. Expand a group to see helpers by memory footprint. Counts and totals cover the full group even while filtering. The browser total also includes the browser process itself.

Stasis checks Chrome helper launch arguments locally for role flags and caches only the classification for the lifetime of that PID and start time. If flags are unavailable, it uses the executable name or falls back to Other helpers. Detached processes stay separate when no parent can be verified.

### Chrome Tabs

**Chrome Tabs** ranks Chrome's renderer processes by memory and names each one by the tabs it serves. It needs no Automation, Accessibility or remote debugging permission and is part of every build.

1. On Home, choose **Tabs** on Chrome's row, or **Browser Tabs** at the bottom, then choose **Set Up**. Stasis copies a helper and the Stasis Tab Map extension to `~/Library/Application Support/Stasis/TabMap` and registers the helper for that extension only.
2. In `chrome://extensions`, enable Developer mode, click **Load unpacked** and choose the `Extension` folder that Finder reveals.
3. Chrome keeps extensions apart for each profile, and lets nothing but the person at the keyboard add one, so each profile adds it once. Stasis reads Chrome's list of profiles and which of them have the extension. Chrome's tile on the shelf names any profile used in the last month whose windows are not listed, with **Add…** beside it. That opens a short guide which opens a window in that profile, puts `chrome://extensions` on the clipboard, and holds out the folder to drag onto the page. The guide says when the profile has connected.

Names appear within 30 seconds, or at once when you click the extension's icon. The extension reports each frame's renderer ID from `chrome.webNavigation.getAllFrames`. Stasis matches it to the `--renderer-client-id` argument of the renderer processes it already samples. Reports carry only tab titles, hostnames, tab state and site icons. They stay in memory, and nothing is written to history. A tab's full address leaves Chrome in one case only: when you rest a window, for the tabs of that window, so it can be built again if it is ever closed. Those addresses go to the shadows file and nowhere else, and never to an agent. The site icons of that window's tabs are kept there with them, so the window can be drawn while it rests. Each profile also gives itself a random name, kept in the extension's own storage, so a window wakes in the profile it rested from. Icons come from Chrome's own icon store through the extension's `favicon` permission, so neither Chrome nor Stasis fetches anything for them.

- Every figure is one process's footprint, shown once. A renderer shared by several tabs is a single row that expands to list them. The process ends when the last of those tabs is unloaded or closed.
- **By Window** lists one row per window, numbered in the order the windows were opened. Open a row to see its loaded tabs in tab strip order. A window's own **Unload** frees every background tab in it and leaves the tab that is showing, and its arrow brings the window forward. A process whose tabs sit in more than one window is kept under **In several windows**. Typing a filter returns to the plain list.
- **Unload** asks Chrome to discard the tab. The tab stays in its window, its renderer ends, and the page loads again when you open it. Text typed into the page is lost. Chrome keeps the tab showing in each window, so the button is off for those, and a row says so when Chrome keeps a tab loaded. On a shared row, Unload covers every background tab on that process. Stasis sends only tab and window IDs you chose, to the profile that reported them. Bringing a window forward from the shelf sends its window ID and changes no tab. Stasis also sends the version number of the extension in its folder, and nothing else. Agents using `chrome_tabs` cannot unload, show, rest or wake anything.
- The arrow button shows that tab in Chrome: it becomes the active tab and its window comes forward. Showing an unloaded tab loads its page again.
- A renderer that only serves frames or a preloaded page of one tab is listed under that tab. The tab's row then shows the total, and expanding it shows the page and each frame process with its own figure. **Embedded frames** rows are what remains: frame renderers shared by several tabs. **Not in a named tab** covers workers, preloaded pages, private windows and profiles without the extension. Unloaded tabs hold no process.
- **Browser, GPU and network** expands into the browser's own share and each helper process, named after the service it runs, such as GPU, Network service or Tracing service. Unloading tabs does not shrink these. The relay for each profile appears there as `StasisTabMap`.
- The helper runs only while Stasis is running. Reports arrive about every two seconds while Chrome Tabs is open and every 15 seconds otherwise, so a new window can take that long to appear on the shelf, and a click on Show or Unload wakes the helper at once.
- After Set Up, each launch of a newer Stasis build updates the helper and the `Extension` folder. From version 0.7.0 the extension then updates itself: Stasis tells each profile which build is in the folder, and a profile running another one loads itself again from the folder, once, within about 15 seconds. An extension older than 0.7.0 needs one last reload by hand: quit and reopen Chrome, which loads it in every profile at once, or click its reload arrow in `chrome://extensions` in each profile. Until then such a profile's windows can still be brought forward from the shelf, but not rested.
- Without the extension the same list shows unnamed renderers by memory.

Run `node scripts/check-tab-map.mjs` for the extension's privacy, unload, show, rest and wake filters, and add `--live` to test the whole path against a disposable headless Chrome: an unload, a show, a site icon, a window that rests where it is and wakes with one tab loaded, and a window built again from its addresses. To uninstall, remove the extension in Chrome, then delete `~/Library/Application Support/Stasis/TabMap` and `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/local.stasis.tabmap.json`.

### Chrome tabs for MCP clients

Pass `--chrome-tabs` to StasisMCP to add the `chrome_tabs` tool. It returns up to 30 renderers by footprint with the hostnames of the tabs they serve, shared flags, and totals for extensions, unnamed renderers and browser overhead. `--chrome-titles` also sends up to ten titles per renderer with window numbers and active status.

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
