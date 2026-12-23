import AppKit
import ProcessKit
import SwiftUI

/// A short conversation with Scout about one piece of software, or about the whole Mac.
@MainActor @Observable
final class ScoutChat {
    struct Turn: Identifiable {
        let id = UUID()
        let question: String
        let agent: ScoutAgent
        let asked = Date.now
        var answer: String?
        var problem: String?
        var seconds = 0
    }

    private(set) var subject: ScoutSubject?
    /// The readings every question travels with.
    private(set) var facts = [String]()
    private(set) var turns = [Turn]()
    var draft = ""
    var agent: ScoutAgent {
        didSet { UserDefaults.standard.set(agent.rawValue, forKey: "scoutAgent") }
    }
    var busy: Bool { work != nil }
    var title: String { subject?.title ?? "This Mac" }
    private var work: Task<Void, Never>?
    @ObservationIgnored private var panel: NSPanel?

    init() {
        let saved = UserDefaults.standard.string(forKey: "scoutAgent").flatMap(ScoutAgent.init)
        agent = saved ?? (ScoutAgent.codex.executable == nil ? .claude : .codex)
    }

    /// A different subject starts a new conversation. The same one keeps what was said, with fresh readings.
    func open(_ subject: ScoutSubject?, facts: [String], library: ScoutLibrary) {
        if subject?.id != self.subject?.id {
            cancel()
            turns = []
            draft = ""
        }
        self.subject = subject
        self.facts = facts
        show(library)
    }

    func send(_ text: String? = nil) {
        let question = (text ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !busy else { return }
        if text == nil { draft = "" }
        let earlier = turns.compactMap { turn in turn.answer.map { (question: turn.question, answer: $0) } }
        let prompt = ScoutQuestion.prompt(facts: facts, question: question, earlier: earlier)
        let turn = Turn(question: question, agent: agent)
        turns.append(turn)
        work = Task { [agent] in
            var answer: String?
            var problem: String?
            do { answer = try await agent.ask(prompt) }
            catch is CancellationError { problem = "Cancelled." }
            catch { problem = error.localizedDescription }
            // The conversation may have been replaced while this was out.
            if let i = turns.firstIndex(where: { $0.id == turn.id }) {
                turns[i].answer = answer
                turns[i].problem = problem
                turns[i].seconds = Int(Date.now.timeIntervalSince(turn.asked))
                work = nil
            }
        }
    }

    func cancel() {
        work?.cancel()
        work = nil
        if let i = turns.indices.last, turns[i].answer == nil, turns[i].problem == nil { turns[i].problem = "Cancelled." }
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
    }
}

struct AskView: View {
    @Bindable var chat: ScoutChat
    @Environment(ScoutLibrary.self) private var library
    @FocusState private var typing: Bool
    @State private var showingSent = false
    @State private var noted = Set<UUID>()

    private var starters: [String] {
        chat.subject == nil ? ["What is using the most memory?", "Why is memory tight?"]
            : ["What is this?", "Is it safe to end?", "Why is it using this much memory?"]
    }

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
    }

    private var header: some View {
        HStack(spacing: 10) {
            resourceIcon("Scout", size: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(chat.title).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
            Spacer(minLength: 8)
            Picker("Answered by", selection: $chat.agent) {
                ForEach(ScoutAgent.allCases, id: \.self) { agent in
                    Text(agent.executable == nil ? agent.rawValue + " (not installed)" : agent.rawValue).tag(agent)
                }
            }.labelsHidden().fixedSize().disabled(chat.busy)
        }.padding(.horizontal, 16).padding(.bottom, 12)
    }

    private var subtitle: String {
        guard let subject = chat.subject else { return "Memory and the largest software" }
        return memoryLabel(subject.bytes) + " · " + (subject.count == 1 ? "1 process" : "\(subject.count) processes")
    }

    private var opening: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ask Scout about \(chat.title)").font(.title3.weight(.semibold))
            ForEach(starters, id: \.self) { text in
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
                resourceIcon("Scout", size: 22).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    if let answer = turn.answer {
                        Text("\(turn.agent.rawValue) · \(turn.seconds)s").font(.callout).foregroundStyle(.secondary)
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
                        Text(turn.agent.rawValue).font(.callout).foregroundStyle(.secondary)
                        Label(problem, systemImage: "exclamationmark.triangle")
                    } else {
                        TimelineView(.periodic(from: turn.asked, by: 1)) { context in
                            Text("\(turn.agent.rawValue) · \(max(0, Int(context.date.timeIntervalSince(turn.asked))))s")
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
            try library.update(subject.id, ScoutNote(id: subject.id, name: subject.name, text: text, source: turn.agent.rawValue))
            noted.insert(turn.id)
        } catch {}
    }

    private var composer: some View {
        let empty = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(chat.turns.isEmpty ? "Ask about \(chat.title)…" : "Ask a follow-up…", text: $chat.draft, axis: .vertical)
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
                Text("Goes to \(chat.agent.rawValue) with software names and readings. No paths or project names.")
                    .lineLimit(2)
                Spacer(minLength: 4)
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
