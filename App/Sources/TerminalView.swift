import SwiftUI
import XphoneCore

@MainActor
final class TerminalModel: ObservableObject {
    struct Line: Identifiable { let id: Int, text: String, isCommand: Bool }

    @Published private(set) var lines: [Line] = []
    @Published private(set) var prompt = "/"
    @Published private(set) var isRunning = false
    private let terminal: Terminal
    private var counter = 0, history: [String] = [], place = 0, task: Task<Void, Never>?

    init(host: AppModel) {
        terminal = Terminal(root: AppModel.projectsFolder, host: host)
        add("Type help for the commands.")
    }

    func enter(_ folder: URL) async {
        guard !isRunning else { return }
        await terminal.enter(folder)
        prompt = await terminal.prompt
    }

    private func add(_ text: String, isCommand: Bool = false) {
        if text == "\u{c}" { lines = []; return }
        for part in text.components(separatedBy: "\n") {
            counter += 1
            lines.append(Line(id: counter, text: part, isCommand: isCommand))
        }
        if lines.count > 5000 { lines.removeFirst(lines.count - 5000) }
    }

    func run(_ command: String) {
        guard !isRunning else { return }
        add(prompt + " $ " + command, isCommand: true)
        if !command.isEmpty, history.last != command { history.append(command) }
        place = history.count
        isRunning = true
        NotificationCenter.default.post(name: EditorDocument.saveAll, object: nil)
        task = Task {
            // Output keeps its order by going through one stream.
            let (stream, output) = AsyncStream.makeStream(of: String.self)
            let work = Task { await terminal.run(command) { output.yield($0) }; output.finish() }
            await withTaskCancellationHandler {
                for await text in stream { add(text) }
            } onCancel: { work.cancel() }
            await work.value
            prompt = await terminal.prompt
            isRunning = false
            NotificationCenter.default.post(name: EditorDocument.reloadAll, object: nil)
        }
    }

    func stop() { task?.cancel() }

    func previous() -> String? {
        guard place > 0 else { return nil }
        place -= 1
        return history[place]
    }
    func next() -> String {
        place = min(place + 1, history.count)
        return place < history.count ? history[place] : ""
    }
}

struct TerminalView: View {
    @ObservedObject var model: TerminalModel
    let folder: URL?
    @State private var command = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(model.lines) { line in
                        Text(line.text.isEmpty ? " " : line.text).foregroundColor(line.isCommand ? .accentColor : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading).id(line.id)
                    }
                }
                .font(.system(size: 12, design: .monospaced)).textSelection(.enabled).padding(8)
            }
            .onChange(of: model.lines.last?.id) { id in if let id { reader.scrollTo(id, anchor: .bottom) } }
        }
        .onTapGesture { isTyping = true }
        .bottomBar {
            GlassGroup {
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Text((model.prompt as NSString).lastPathComponent + " $").foregroundStyle(.secondary).lineLimit(1)
                        TextField("command", text: $command).focused($isTyping).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(.asciiCapable).submitLabel(.go).onSubmit(run)
                        Button { if let old = model.previous() { command = old } } label: { Image(systemName: "chevron.up") }.accessibilityLabel("Earlier command")
                        Button { command = model.next() } label: { Image(systemName: "chevron.down") }.accessibilityLabel("Later command")
                    }
                    .padding(.horizontal, 14).frame(height: 44).floating(in: Capsule(), isInteractive: true)
                    if model.isRunning {
                        Button(role: .destructive, action: model.stop) { Image(systemName: "stop.fill").frame(width: 44, height: 44) }
                            .floating(in: Circle(), isInteractive: true).accessibilityLabel("Stop")
                    }
                }
            }
            .font(.system(size: 13, design: .monospaced)).padding(.horizontal).padding(.vertical, 8)
        }
        .navigationTitle("Terminal")
        .task { if let folder { await model.enter(folder) } }
    }

    private func run() {
        // iOS turns typed quotes into curly ones on some keyboards.
        let clean = command.replacingOccurrences(of: "[\u{201C}\u{201D}]", with: "\"", options: .regularExpression)
            .replacingOccurrences(of: "[\u{2018}\u{2019}]", with: "'", options: .regularExpression)
        model.run(clean)
        command = ""
        isTyping = true
    }
}
