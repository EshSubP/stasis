import AppKit
import ProcessKit
import SwiftUI

/// A short conversation with Scout about one piece of software, or about the whole Mac.
@MainActor @Observable
final class ScoutChat {
    struct Turn: Identifiable {
        let id = UUID()
        let question: String
        /// The tool and model that were asked, such as "Claude Code · haiku".
        let source: String
        let asked = Date.now
        var answer: String?
        var problem: String?
        var seconds = 0
    }

    /// What a conversation is about: one executable, a project, or the whole Mac.
    struct Topic {
        let id: String
        let title: String
        let detail: String
        let starters: [String]
        /// The executable whose note Save to Note adds to. Nil for a project or the Mac.
        var subject: ScoutSubject?
    }

    private(set) var topic: Topic?
    var subject: ScoutSubject? { topic?.subject }
    /// The readings every question travels with.
    private(set) var facts = [String]()
    private(set) var turns = [Turn]()
    var draft = ""
    private(set) var brain: ScoutBrain
    /// The model picked for each tool. Empty means the tool's own default.
    private(set) var models = [ScoutBrain: String]()
    /// What Ollama has installed, read when the window opens.
    private(set) var ollama = [String]()
    /// The conversation the tool keeps on disk, while the tool, model and subject stay the same.
    private(set) var session: ScoutSession?
    /// Where Claude Code keeps the login to use. Nil is ~/.claude.
    var claudeFolder: String? {
        didSet { UserDefaults.standard.set(claudeFolder ?? "", forKey: "scoutClaudeFolder") }
    }
    var busy: Bool { work != nil }
    var title: String { topic?.title ?? "Scout" }
    /// About nothing in particular: the whole Mac.
    var general: Bool { topic?.subject == nil && (topic?.id ?? "mac") == "mac" }
    var model: String { models[brain] ?? "" }
    var source: String { model.isEmpty ? brain.rawValue : "\(brain.rawValue) · \(model)" }
    private var work: Task<Void, Never>?
    @ObservationIgnored private var panel: NSPanel?

    init() {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: "scoutBrain").flatMap(ScoutBrain.init)
        brain = saved ?? (ScoutBrain.codex.installed ? .codex : .claude)
        for brain in ScoutBrain.allCases { models[brain] = defaults.string(forKey: "scoutModel." + brain.rawValue) ?? "" }
        claudeFolder = defaults.string(forKey: "scoutClaudeFolder").flatMap { $0.isEmpty ? nil : $0 }
    }

    func pick(_ brain: ScoutBrain, model: String) {
        self.brain = brain
        models[brain] = model
        UserDefaults.standard.set(brain.rawValue, forKey: "scoutBrain")
        UserDefaults.standard.set(model, forKey: "scoutModel." + brain.rawValue)
    }

    /// A different topic starts a new conversation. The same one keeps what was said, with fresh readings.
    func open(_ topic: Topic, facts: [String], library: ScoutLibrary) {
        if topic.id != self.topic?.id {
            cancel()
            turns = []
            draft = ""
            session = nil
        }
        self.topic = topic
        self.facts = facts
        show(library)
        Task {
            ollama = await ScoutOllama.models()
            // Ollama has no default model, so the smallest installed one stands in.
            if models[.ollama, default: ""].isEmpty || !ollama.contains(models[.ollama] ?? ""), let first = ollama.first {
                models[.ollama] = first
            }
        }
    }

    func send(_ text: String? = nil) {
        let question = (text ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !busy else { return }
        if text == nil { draft = "" }
        let earlier = turns.compactMap { turn in turn.answer.map { (question: turn.question, answer: $0) } }
        let turn = Turn(question: question, source: source)
        turns.append(turn)
        work = Task { [brain, model, session, facts, claudeFolder] in
            var reply: ScoutReply?
            var problem: String?
            do {
                reply = try await brain.ask(facts: facts, question: question, earlier: earlier, model: model,
                                            session: session, claudeFolder: claudeFolder)
            } catch is CancellationError { problem = "Cancelled." }
            catch { problem = error.localizedDescription }
            // The conversation may have been replaced while this was out.
            if let i = turns.firstIndex(where: { $0.id == turn.id }) {
                turns[i].answer = reply?.text
                turns[i].problem = problem
                turns[i].seconds = Int(Date.now.timeIntervalSince(turn.asked))
                // A failed turn can leave the saved conversation unusable, so the next one starts afresh.
                self.session = reply?.session
                work = nil
            }
        }
    }

    func cancel() {
        work?.cancel()
        work = nil
        session = nil
        if let i = turns.indices.last, turns[i].answer == nil, turns[i].problem == nil { turns[i].problem = "Cancelled." }
    }

    /// Opens the saved conversation in a terminal tab, where it carries on as an ordinary session.
    func continueInTerminal(_ terminal: TerminalApp) {
        guard let command = session?.command, let folder = try? ScoutSession.workspace() else { return }
        Task {
            if let failure = await terminal.open(directory: folder.path, line: "cd \(Shell.quote(folder.path)) && \(command)") {
                if let i = turns.indices.last { turns[i].problem = "\(terminal.rawValue) did not open a tab. " + failure }
            }
        }
    }

    private func show(_ library: ScoutLibrary) {
        if panel == nil {
            let made = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 540),
                               styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                               backing: .buffered, defer: false)
            made.title = "Ask Scout"
            made.titleVisibility = .hidden
            made.titlebarAppearsTransparent = true
            made.isMovableByWindowBackground = true
            made.isFloatingPanel = true
            made.level = .floating
            made.hidesOnDeactivate = false
            made.isReleasedWhenClosed = false
            made.minSize = NSSize(width: 340, height: 380)
            made.standardWindowButton(.miniaturizeButton)?.isHidden = true
            made.standardWindowButton(.zoomButton)?.isHidden = true
            made.contentView = NSHostingView(rootView: AskView(chat: self).environment(library))
            made.center()
            made.setFrameAutosaveName("ScoutAsk")
            panel = made
        }
        panel?.makeKeyAndOrderFront(nil)
        panel?.orderFrontRegardless()
    }
}

struct AskView: View {
    @Bindable var chat: ScoutChat
    @Environment(ScoutLibrary.self) private var library
    @FocusState private var typing: Bool
    @AppStorage("freezerTerminal") private var terminal = TerminalApp.installed[0]
    @State private var showingSent = false
    @State private var noted = Set<UUID>()
    @State private var naming: ScoutBrain?
    /// Scout is pleased for a few seconds after an answer arrives.
    @State private var cheering = false
    @State private var typed = ""

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.6)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if chat.turns.isEmpty { opening }
                        ForEach(chat.turns) { turn in exchange(turn).id(turn.id) }
                    }
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: chat.turns.last?.answer) {
                    if let last = chat.turns.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
                .onChange(of: chat.turns.count) {
                    if let last = chat.turns.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            composer
        }
        .frame(minWidth: 340, minHeight: 380)
        .background(Glass(material: .popover).ignoresSafeArea())
        .onAppear { typing = true }
        .alert("Model for \(naming?.rawValue ?? "")", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Model name", text: $typed)
            Button("Use") {
                let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                if let naming, !name.isEmpty { chat.pick(naming, model: name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Type the name exactly as the tool expects it. If your account cannot use it, the answer says so.")
        }
    }

    /// One line of the model menu, ticked when it is the current choice.
    private func choice(_ brain: ScoutBrain, _ model: String, _ label: String) -> some View {
        Button { chat.pick(brain, model: model) } label: {
            if chat.brain == brain && chat.model == model { Label(label, systemImage: "checkmark") } else { Text(label) }
        }
    }

    private var picker: some View {
        Menu {
            ForEach(ScoutBrain.allCases, id: \.self) { brain in
                Section(brain.installed ? brain.rawValue : brain.rawValue + " (not installed)") {
                    if brain == .ollama {
                        ForEach(chat.ollama, id: \.self) { choice(brain, $0, $0) }
                        if chat.ollama.isEmpty { Text(brain.installed ? "Ollama is not running" : "Not installed") }
                    } else {
                        choice(brain, "", "Default")
                        ForEach(brain.models, id: \.self) { choice(brain, $0, $0.capitalized) }
                        let custom = chat.models[brain] ?? ""
                        if !custom.isEmpty && !brain.models.contains(custom) { choice(brain, custom, custom) }
                        Button("Other Model…") { typed = ""; naming = brain }
                    }
                }.disabled(!brain.installed)
            }
        } label: {
            Text(chat.source).lineLimit(1)
        }
        .menuStyle(.button).fixedSize().disabled(chat.busy)
        .accessibilityLabel("Answered by \(chat.source)")
    }

    private var header: some View {
        HStack(spacing: 10) {
            ScoutFigure(mood: chat.busy ? .busy : cheering ? .pleased : chat.turns.last?.problem != nil ? .alert : .calm, size: 44)
                .accessibilityHidden(true)
                .onChange(of: chat.busy) { _, busy in
                    guard !busy, chat.turns.last?.answer != nil else { return }
                    cheering = true
                    Task { try? await Task.sleep(for: .seconds(3)); cheering = false }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(chat.title).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
            Spacer(minLength: 8)
            picker
        }.padding(.horizontal, 16).padding(.bottom, 12)
    }

    private var subtitle: String { chat.topic?.detail ?? "" }

    private var opening: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(chat.general ? "Hi, I'm Scout. Ask me anything about this Mac."
                 : "Ask Scout about \(chat.title)").font(.title3.weight(.semibold))
            ForEach(chat.topic?.starters ?? [], id: \.self) { text in
                Button(text) { chat.send(text) }.buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
    }

    private func exchange(_ turn: ScoutChat.Turn) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(turn.question).textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: .infinity, alignment: .trailing)
            HStack(alignment: .top, spacing: 10) {
                ScoutFigure(mood: turn.answer == nil && turn.problem == nil ? .busy : turn.problem != nil ? .alert : .calm,
                            size: 28, lively: turn.answer == nil && turn.problem == nil).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    if let answer = turn.answer {
                        Text("\(turn.source) · \(turn.seconds)s").font(.callout).foregroundStyle(.secondary)
                        Text(answer).lineSpacing(3).textSelection(.enabled)
                        HStack(spacing: 12) {
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(answer, forType: .string)
                            }
                            if chat.subject != nil {
                                Button(noted.contains(turn.id) ? "Saved to Note" : "Save to Note") { note(turn, answer) }
                                    .disabled(noted.contains(turn.id) || library.unreadable)
                            }
                        }.buttonStyle(.link).font(.callout)
                    } else if let problem = turn.problem {
                        Text(turn.source).font(.callout).foregroundStyle(.secondary)
                        Label(problem, systemImage: "exclamationmark.triangle")
                    } else {
                        TimelineView(.periodic(from: turn.asked, by: 1)) { context in
                            Text("\(turn.source) · \(max(0, Int(context.date.timeIntervalSince(turn.asked))))s")
                                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        }
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Thinking…").foregroundStyle(.secondary)
                            Button("Cancel") { chat.cancel() }.buttonStyle(.link)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// Adds the answer under whatever the note already says.
    private func note(_ turn: ScoutChat.Turn, _ answer: String) {
        guard let subject = chat.subject else { return }
        let text = [library.notes[subject.id]?.text, answer].compactMap { $0 }.joined(separator: "\n\n")
        do {
            try library.update(subject.id, ScoutNote(id: subject.id, name: subject.name, text: text, source: turn.source))
            noted.insert(turn.id)
        } catch {}
    }

    private var composer: some View {
        let empty = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(chat.turns.isEmpty ? (chat.general ? "Ask Scout anything…" : "Ask about \(chat.title)…") : "Ask a follow-up…", text: $chat.draft, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.plain).focused($typing)
                    .onSubmit { chat.send() }.padding(.vertical, 5)
                Button { chat.send() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        .frame(width: 28, height: 28).background(Color.primary, in: Circle())
                }
                .buttonStyle(.plain).disabled(empty || chat.busy).opacity(empty || chat.busy ? 0.35 : 1)
                .accessibilityLabel("Send").help("Send")
            }
            .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 5)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.primary.opacity(0.1)))
            HStack(spacing: 4) {
                Text(chat.brain.local ? "Answered on this Mac by \(chat.model). Nothing is sent anywhere."
                     : "Goes to \(chat.brain.rawValue) with the names and readings shown under What Is Sent.")
                    .lineLimit(2)
                Spacer(minLength: 4)
                if chat.session?.command != nil, !chat.busy {
                    Button("Continue in \(terminal.rawValue)") { chat.continueInTerminal(terminal) }.buttonStyle(.link)
                        .help("Opens this conversation as an ordinary \(chat.session?.brain.rawValue ?? "") session, with its usual tools")
                }
                Button("What Is Sent") { showingSent = true }.buttonStyle(.link)
                    .popover(isPresented: $showingSent, arrowEdge: .top) {
                        ScrollView {
                            Text(ScoutQuestion.prompt(facts: chat.facts, question: "(your question)"))
                                .font(.callout.monospaced()).textSelection(.enabled).padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(width: 460, height: 300)
                    }
            }.font(.caption).foregroundStyle(.secondary)
        }.padding(12)
    }
}
