import SwiftUI
import UIKit
import XphoneCore

/// One open text file. Saves itself a moment after each change.
@MainActor
final class EditorDocument: ObservableObject {
    static let saveAll = Notification.Name("XphoneSaveAll"), reloadAll = Notification.Name("XphoneReloadAll")
    /// One editor saved, and another one may show the same file.
    private static let didSave = Notification.Name("XphoneDidSave")

    let url: URL
    @Published private(set) var problem: String?
    /// The file changed elsewhere while there was unsaved text here. The person chooses which one stays.
    @Published private(set) var hasConflict = false
    /// Goes up when the text changed outside the editor, so the view must take it over.
    @Published private(set) var version = 0
    var text: String { content.text }
    /// Gets the text before and after each change.
    var onEdit: (String, String) -> Void = { _, _ in }
    private var content = OpenText()
    private let scope: FileScope
    private var saving: Task<Void, Never>?, observers: [NSObjectProtocol] = []

    init(_ url: URL, in project: URL) {
        (self.url, scope) = (url, FileScope(project))
        load()
        let work: [(Notification.Name, @MainActor (EditorDocument) -> Void)] = [
            (Self.saveAll, { $0.save() }), (Self.reloadAll, { $0.load() }), (Self.didSave, { $0.load() }),
            (UIApplication.willResignActiveNotification, { $0.save() }), (UIApplication.didBecomeActiveNotification, { $0.load() }),
        ]
        for (name, work) in work {
            // Sent and received on the main thread, so a save is finished before a build starts.
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self { work(self) } }
            })
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// Does something with the text, and tells who shows it.
    private func update(showing: Bool = true, _ work: (inout OpenText) throws -> Void) rethrows {
        let before = content.text
        defer {
            if hasConflict != (content.other != nil) { hasConflict = content.other != nil }
            if content.text != before {
                if showing { version += 1 }
                onEdit(before, content.text)
            }
        }
        try work(&content)
    }

    /// Takes over changes made elsewhere, for example by a pull, unless there is unsaved text here.
    func load() {
        do {
            let file = try scope.text(of: url)
            update { _ = $0.found(file) }
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    /// Takes a text made by a command, such as tidying up, and shows it.
    func replace(with new: String) {
        guard new != text else { return }
        update { $0.text = new }
        save()
    }

    func change(to new: String) {
        update(showing: false) { $0.text = new }
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            if !Task.isCancelled { self?.save() }
        }
    }

    func save() {
        saving?.cancel()
        guard content.text != content.saved else { return }
        do {
            // A file that was deleted or moved meanwhile must not come back, and one that was changed must not be replaced.
            let file = try scope.text(of: url)
            var mustWrite = false
            update { mustWrite = $0.shouldWrite(over: file) }
            guard mustWrite else { return }
            try scope.write(text, to: url)
            update { $0.didWrite() }
            problem = nil
            NotificationCenter.default.post(name: Self.didSave, object: nil)
        } catch { problem = error.localizedDescription }
    }

    func keepMine() { update { $0.keepMine() }; save() }
    func takeFile() { update { $0.takeFile() } }
}

struct EditorView: View {
    @StateObject private var document: EditorDocument
    @ObservedObject var workspace: Workspace
    @AppStorage("fontSize") private var fontSize = 13.0
    @State private var jump: Jump?
    @State private var asked: Asked?
    @State private var newName = ""
    @State private var uses = CodeTools.Uses()
    @State private var isRenaming = false
    @State private var isDiscarding = false
    /// The last renaming, for as long as it can be taken back.
    @State private var renaming: CodeTools.Renaming?
    @State private var note: String?
    private let url: URL, isPane: Bool

    struct Jump: Equatable { let line: Int, id: UUID }
    /// A name whose definitions are being shown.
    private struct Asked: Identifiable { let name: String, places: [FileScope.Match]; var id: String { name } }

    /// `isPane` is for an editor beside others, which has its buttons in a bar of its own.
    init(_ url: URL, workspace: Workspace, line: Int? = nil, isPane: Bool = false) {
        self.url = url
        self.workspace = workspace
        self.isPane = isPane
        _document = StateObject(wrappedValue: EditorDocument(url, in: workspace.folder))
        _jump = State(initialValue: line.map { Jump(line: $0, id: UUID()) })
    }

    private var issues: [Int: Diagnostic] {
        let path = url.resolvingSymlinksInPath().path
        let mine = workspace.issues.filter { $0.severity != .note && URL(fileURLWithPath: $0.file).resolvingSymlinksInPath().path == path }
        return Dictionary(mine.map { ($0.line, $0) }) { first, second in first.severity == .error ? first : second }
    }

    var body: some View {
        VStack(spacing: 0) {
            if isPane {
                HStack(spacing: 16) { Text(url.lastPathComponent).font(.footnote).lineLimit(1); Spacer(); outlineMenu; Menu { editing } label: { editLabel } }
                    .labelStyle(.iconOnly).padding(.horizontal, 14).padding(.vertical, 8)
            }
            if let problem = document.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.footnote).ink(.orange).padding(10).frame(maxWidth: .infinity)
                    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous)).padding(.horizontal, 8)
            }
            if document.hasConflict {
                VStack(alignment: .leading, spacing: 10) {
                    Label("This file was changed elsewhere while you were typing. Your text isn't saved yet.", systemImage: "arrow.triangle.branch").font(.footnote)
                    HStack(spacing: 10) {
                        Button("Keep Mine", action: document.keepMine).pageButton(isMain: true)
                        Button("Use the Other Version") { isDiscarding = true }.pageButton()
                            .confirmationDialog("Use the other version?", isPresented: $isDiscarding, titleVisibility: .visible) {
                                Button("Discard My Text", role: .destructive, action: document.takeFile)
                            } message: { Text("What you typed since the last save is lost.") }
                    }
                    .buttonBorderShape(.capsule)
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous)).padding(.horizontal, 8)
            }
            CodeEditor(document: document, version: document.version, fontSize: fontSize, issues: issues, completion: workspace.completion, jump: jump,
                       onDefinition: showDefinition, onRename: askForName)
                // The text goes on behind the glass bars.
                .ignoresSafeArea(.container, edges: isPane ? .bottom : .vertical)
        }
        .modifier(EditorBar(title: isPane ? nil : url.lastPathComponent, folder: (workspace.scope.relative(url.resolvingSymlinksInPath()) as NSString).deletingLastPathComponent, workspace: workspace, outline: { outlineMenu }, editing: { editing }))
        .sheet(item: $asked) { asked in DefinitionView(name: asked.name, places: asked.places, workspace: workspace) }
        .alert("Rename \(renamed)", isPresented: $isRenaming) {
            TextField("New name", text: $newName).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Rename", action: rename)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(uses.places) places in \(uses.files) files. Everything with this name changes, even if it belongs to something else. You can undo it from the Edit menu.")
        }
        .alert("No Results", isPresented: .init(get: { note != nil }, set: { if !$0 { note = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(note ?? "") }
        .onAppear { document.onEdit = { [weak workspace] in workspace?.moveIssues(in: url, from: $0, to: $1) } }
        .onDisappear { document.save() }
        .task { await workspace.loadCompletion() }
    }

    private var editLabel: some View { Label("Edit", systemImage: "wand.and.stars") }

    private var outlineMenu: some View {
        Menu {
            let places = outline
            if places.isEmpty { Text("Nothing to jump to") }
            ForEach(places, id: \.line) { place in
                Button(place.text) { jump = Jump(line: place.line, id: UUID()) }
            }
        } label: { Label("Outline", systemImage: "list.bullet.indent") }
    }

    @ViewBuilder private var editing: some View {
        Button { NotificationCenter.default.post(name: CodeTextView.find, object: url) } label: { Label("Find and Replace", systemImage: "magnifyingglass") }
        Button { document.replace(with: CodeTools.indented(document.text, fileExtension: url.pathExtension)) } label: { Label("Tidy Indentation", systemImage: "text.alignleft") }
            .disabled(!Highlighter.canColor(url.pathExtension))
        if renaming != nil { Button(action: undoRenaming) { Label("Undo Renaming Everywhere", systemImage: "arrow.uturn.backward") } }
    }

    // MARK: Names

    @State private var renamed = ""

    private func showDefinition(_ name: String) {
        NotificationCenter.default.post(name: EditorDocument.saveAll, object: nil)
        let folder = workspace.folder
        Task {
            let places = await Task.detached { CodeTools.definitions(of: name, in: folder) }.value
            if places.isEmpty {
                note = "\(name) isn't declared in this project. It may come from Apple's SDK or a package."
            } else if places.count == 1, places[0].path == workspace.scope.relative(url.resolvingSymlinksInPath()) {
                jump = Jump(line: places[0].line, id: UUID())
            } else { asked = Asked(name: name, places: places) }
        }
    }

    private func askForName(_ name: String) {
        NotificationCenter.default.post(name: EditorDocument.saveAll, object: nil)
        let folder = workspace.folder
        Task {
            uses = await Task.detached { CodeTools.uses(of: name, in: folder) }.value
            (renamed, newName, isRenaming) = (name, name, true)
        }
    }

    private func rename() {
        workspace.app.attempt { renaming = try CodeTools.rename(renamed, to: newName, in: workspace.folder) }
        NotificationCenter.default.post(name: EditorDocument.reloadAll, object: nil)
    }

    private func undoRenaming() {
        NotificationCenter.default.post(name: EditorDocument.saveAll, object: nil)
        workspace.app.attempt { try renaming?.undo() }
        renaming = nil
        NotificationCenter.default.post(name: EditorDocument.reloadAll, object: nil)
    }

    /// Types, functions and `MARK` comments, with their lines.
    private var outline: [(line: Int, text: String)] {
        let pattern = #"^\s*(?:// MARK:.*|(?:@\w+\s+|[a-z]+(?:\(set\))?\s+)*(?:class|struct|enum|protocol|extension|actor|func|init)\b.*)"#
        return document.text.components(separatedBy: "\n").enumerated().compactMap { index, line in
            guard line.range(of: pattern, options: .regularExpression) != nil else { return nil }
            return (index + 1, String(line.replacingOccurrences(of: "{", with: "").trimmingCharacters(in: .whitespaces).prefix(60)))
        }
    }
}

/// A title and buttons at the top of the screen, for an editor that has the screen to itself.
private struct EditorBar<Outline: View, Editing: View>: ViewModifier {
    let title: String?, folder: String
    @ObservedObject var workspace: Workspace
    @ViewBuilder let outline: () -> Outline
    @ViewBuilder let editing: () -> Editing

    func body(content: Content) -> some View {
        if let title {
            // The code gets the whole screen, without the tabs.
            buttons(content.modifier(EditorBuildBar(workspace: workspace)).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .subtitle(folder.isEmpty ? workspace.name : folder).toolbar(.hidden, for: .tabBar))
        } else { content }
    }

    /// The Build button gets a piece of glass of its own. iOS 27 has its own place for things that are needed less.
    @ViewBuilder private func buttons<Page: View>(_ page: Page) -> some View {
        #if SDK27
        if #available(iOS 27, *) {
            page.toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { outline() }
                ToolbarSpacer(.fixed, placement: .navigationBarTrailing)
                ToolbarItem(placement: .navigationBarTrailing) { BuildButton(workspace: workspace) }
                ToolbarOverflowMenu { editing() }
            }
        } else { olderButtons(page) }
        #else
        olderButtons(page)
        #endif
    }

    @ViewBuilder private func olderButtons<Page: View>(_ page: Page) -> some View {
        if #available(iOS 26, *) {
            page.toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) { outline(); Menu { editing() } label: { Label("Edit", systemImage: "wand.and.stars") } }
                ToolbarSpacer(.fixed, placement: .navigationBarTrailing)
                ToolbarItem(placement: .navigationBarTrailing) { BuildButton(workspace: workspace) }
            }
        } else {
            page.toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    outline()
                    Menu { editing() } label: { Label("Edit", systemImage: "wand.and.stars") }
                    BuildButton(workspace: workspace)
                }
            }
        }
    }
}

/// How a build goes that was started from the editor, where there are no tabs.
private struct EditorBuildBar: ViewModifier {
    @ObservedObject var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    /// Builds that were already over when the editor opened are old news.
    @State private var isNew = false

    func body(content: Content) -> some View {
        // The bar is always there, even when it is empty, so that the editor stays the same view and keeps its cursor.
        content.bottomBar {
            if isNew, workspace.hasNews {
                FloatingBuildStatus(workspace: workspace) {
                    dismiss()
                    workspace.wantsBuildPage = true
                }
            }
        }
        .onAppear { if workspace.isBuilding { isNew = true } }
        .onChange(of: workspace.isBuilding) { if $0 { isNew = true } }
    }
}

/// The places that declare a name.
private struct DefinitionView: View {
    let name: String, places: [FileScope.Match], workspace: Workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if places.count == 1 { editor(places[0]) } else {
                    List(Array(places.enumerated()), id: \.offset) { _, place in
                        NavigationLink { editor(place) } label: {
                            VStack(alignment: .leading) {
                                Text(place.text).font(.system(.footnote, design: .monospaced)).lineLimit(2)
                                Text("\(place.path), line \(place.line)").font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .navigationTitle(name)
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() } } }
        }
    }

    private func editor(_ place: FileScope.Match) -> some View {
        EditorView(workspace.scope.root.appendingPathComponent(place.path), workspace: workspace, line: place.line)
    }
}

struct BuildButton: View {
    @ObservedObject var workspace: Workspace
    var body: some View {
        if workspace.isBuilding {
            Button(action: workspace.stopBuild) { Label("Stop", systemImage: "stop.fill") }
        } else {
            build.keyboardShortcut("b")
        }
    }

    @ViewBuilder private var build: some View {
        let button = Button(action: workspace.startBuild) { Label("Build", systemImage: "hammer.fill") }
        if #available(iOS 26, *) { button.buttonStyle(.glassProminent) } else { button }
    }
}

struct CodeEditor: UIViewRepresentable {
    let document: EditorDocument, version: Int, fontSize: Double, issues: [Int: Diagnostic], completion: CompletionIndex, jump: EditorView.Jump?
    let onDefinition: (String) -> Void, onRename: (String) -> Void

    func makeUIView(context: Context) -> CodeTextView {
        let view = CodeTextView(fileExtension: document.url.pathExtension)
        view.onChange = { [weak document] in document?.change(to: $0) }
        return view
    }

    func updateUIView(_ view: CodeTextView, context: Context) {
        view.fontSize = fontSize
        view.completion = completion
        view.issues = issues
        (view.onDefinition, view.onRename, view.url) = (onDefinition, onRename, document.url)
        if context.coordinator.version != version {
            context.coordinator.version = version
            view.replaceText(document.text)
        }
        if let jump, context.coordinator.jump != jump {
            context.coordinator.jump = jump
            // The view has no size yet the first time.
            DispatchQueue.main.async { view.show(line: jump.line) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var version = -1, jump: EditorView.Jump? }
}

/// Colours for code that are easy to read on white and on black.
private enum CodeColors {
    static let page = pair(0xFFFFFF, 0x101014), line = pair(0xEEF4FF, 0x1B2233)
    static let keyword = pair(0x9B2393, 0xFF7AB2), type = pair(0x0B4F79, 0x9CE3F5), string = pair(0xC41A16, 0xFF8A7A)
    static let number = pair(0x1C00CF, 0xD9C97C), attribute = pair(0x8A4B00, 0xFFB86B), comment = pair(0x5D6C79, 0x9AA7B4)

    private static func pair(_ light: Int, _ dark: Int) -> UIColor {
        UIColor { look in
            let hex = look.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }
}

/// A text view with line numbers, colours, issue marks and a row of keys above the keyboard.
final class CodeTextView: UITextView, UITextViewDelegate {
    static let find = Notification.Name("XphoneFind")

    var onChange: (String) -> Void = { _ in }
    var onDefinition: (String) -> Void = { _ in }, onRename: (String) -> Void = { _ in }
    var url: URL?
    var completion = CompletionIndex()
    var fontSize = 0.0 { didSet { if fontSize != oldValue { applyFont() } } }
    var issues: [Int: Diagnostic] = [:] {
        didSet {
            guard issues != oldValue else { return }
            gutter.setNeedsDisplay()
            accessibilityCustomRotors = issues.isEmpty ? [] : [issueRotor]
            accessibilityHint = issues.isEmpty ? nil : "Has \(issues.count == 1 ? "1 issue" : "\(issues.count) issues"). Use the rotor to go to them."
        }
    }
    /// VoiceOver can't see the marks beside the lines, so it goes from one to the next with the rotor.
    private lazy var issueRotor = UIAccessibilityCustomRotor(name: "Issues") { [weak self] search in
        guard let self else { return nil }
        let lines = self.issues.keys.sorted(), isNext = search.searchDirection == .next
        let here = search.currentItem.targetRange.map { self.line(at: self.offset(from: self.beginningOfDocument, to: $0.start)) } ?? (isNext ? 0 : Int.max)
        guard let found = isNext ? lines.first(where: { $0 > here }) : lines.last(where: { $0 < here }), let issue = self.issues[found], found <= self.lineStarts.count,
              let start = self.position(from: self.beginningOfDocument, offset: self.lineStarts[found - 1]) else { return nil }
        let last = found < self.lineStarts.count ? self.lineStarts[found] - 1 : (self.text as NSString).length
        let end = self.position(from: self.beginningOfDocument, offset: last) ?? start
        self.show(line: found)
        // The line is read first, and then what is wrong with it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { Live.say((issue.severity == .error ? "Error: " : "Warning: ") + issue.message, isWaiting: true) }
        return UIAccessibilityCustomRotorItemResult(targetElement: self, targetRange: self.textRange(from: start, to: end))
    }

    private let fileExtension: String
    private let gutter = Gutter()
    /// Lies behind the text, on the line where the cursor is.
    private let currentLine = UIView()
    private let suggestions = UIStackView()
    private var lineStarts = [0]
    private var coloring: DispatchWorkItem?
    private var codeFont: UIFont { .monospacedSystemFont(ofSize: fontSize, weight: .regular) }

    init(fileExtension: String) {
        self.fileExtension = fileExtension
        // The older text system, because the line numbers need to know where each line is.
        let storage = NSTextStorage(), manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        manager.allowsNonContiguousLayout = true
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        super.init(frame: .zero, textContainer: container)

        delegate = self
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        keyboardDismissMode = .interactive
        alwaysBounceVertical = true
        isFindInteractionEnabled = true
        backgroundColor = CodeColors.page
        currentLine.backgroundColor = CodeColors.line
        currentLine.isUserInteractionEnabled = false
        insertSubview(currentLine, at: 0)
        gutter.editor = self
        gutter.backgroundColor = .clear
        gutter.isOpaque = false
        gutter.contentMode = .redraw
        gutter.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapGutter)))
        addSubview(gutter)
        inputAccessoryView = makeKeys()
        NotificationCenter.default.addObserver(self, selector: #selector(openFind(_:)), name: Self.find, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func openFind(_ note: Notification) { if window != nil, note.object as? URL == url { findInteraction?.presentFindNavigator(showingReplace: true) } }

    // MARK: Text

    func replaceText(_ new: String) {
        let place = selectedRange
        text = new
        undoManager?.removeAllActions()
        selectedRange = NSRange(location: min(place.location, (new as NSString).length), length: 0)
        textWasChanged()
        color()
    }

    private func applyFont() {
        font = codeFont
        typingAttributes = [.font: codeFont, .foregroundColor: UIColor.label]
        layoutGutter()
        color()
    }

    private func textWasChanged() {
        let content = text as NSString
        var starts = [0], place = 0
        while place < content.length {
            let end = NSMaxRange(content.range(of: "\n", range: NSRange(location: place, length: content.length - place)))
            guard end > place, end <= content.length else { break }
            starts.append(end)
            place = end
        }
        lineStarts = starts
        layoutGutter()
    }

    func textViewDidChange(_ textView: UITextView) {
        textWasChanged()
        onChange(text)
        coloring?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.color() }
        coloring = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        updateSuggestions()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        updateSuggestions()
        showCurrentLine()
    }
    func textViewDidBeginEditing(_ textView: UITextView) { showCurrentLine() }
    func textViewDidEndEditing(_ textView: UITextView) { showCurrentLine() }

    private func showCurrentLine() {
        currentLine.isHidden = !isFirstResponder || selectedRange.length > 0
        guard !currentLine.isHidden, let place = selectedTextRange?.start else { return }
        let caret = caretRect(for: place)
        // Before the text is laid out, the cursor has no place yet.
        guard caret.origin.y.isFinite, caret.height.isFinite else { return currentLine.isHidden = true }
        currentLine.frame = CGRect(x: 0, y: caret.minY, width: max(bounds.width, contentSize.width), height: caret.height)
    }

    /// Adds two commands to the menu that a selected or touched word gets.
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard Highlighter.canColor(fileExtension), let name = CodeTools.word(at: range.location, in: text) else { return nil }
        let own = [
            UIAction(title: "Go to Definition", image: UIImage(systemName: "arrow.turn.down.right")) { [weak self] _ in self?.onDefinition(name) },
            UIAction(title: "Rename Everywhere", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.onRename(name) },
        ]
        return UIMenu(children: own + suggestedActions)
    }

    /// Keeps the indentation on a new line, adds a step after `{`, and takes one away for `}`.
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText new: String) -> Bool {
        let content = text as NSString
        let line = content.lineRange(for: NSRange(location: range.location, length: 0))
        let before = content.substring(with: NSRange(location: line.location, length: range.location - line.location))
        if new == "\n" {
            var indent = String(before.prefix { $0 == " " || $0 == "\t" })
            if let last = before.trimmingCharacters(in: .whitespaces).last, "{([".contains(last) { indent += "    " }
            guard !indent.isEmpty else { return true }
            insertText("\n" + indent)
            return false
        }
        if new == "}", range.length == 0, before.hasSuffix("    "), before.allSatisfy({ $0 == " " }),
           let start = position(from: beginningOfDocument, offset: range.location - 4), let end = position(from: start, offset: 4),
           let step = textRange(from: start, to: end) {
            replace(step, withText: "}")
            textViewDidChange(self)
            return false
        }
        return true
    }

    // MARK: Colours

    private func color() {
        // Very large files stay plain, because colouring them would make typing slow.
        guard textStorage.length > 0, textStorage.length < 400_000 else { return }
        let all = NSRange(location: 0, length: textStorage.length)
        textStorage.beginEditing()
        textStorage.setAttributes([.font: codeFont, .foregroundColor: UIColor.label], range: all)
        for part in Highlighter.parts(of: text, fileExtension: fileExtension) {
            let color: UIColor
            switch part.kind {
            case .comment: color = CodeColors.comment
            case .string: color = CodeColors.string
            case .number: color = CodeColors.number
            case .keyword: color = CodeColors.keyword
            case .attribute: color = CodeColors.attribute
            case .type: color = CodeColors.type
            }
            textStorage.addAttribute(.foregroundColor, value: color, range: part.range)
        }
        textStorage.endEditing()
    }

    // MARK: Line numbers

    private func layoutGutter() {
        let digits = max(2, String(lineStarts.count).count)
        let width = ceil(CGFloat(digits) * fontSize * 0.62) + 16
        if textContainerInset.left != width { textContainerInset = UIEdgeInsets(top: 8, left: width, bottom: 40, right: 4) }
        gutter.frame = CGRect(x: contentOffset.x, y: contentOffset.y, width: width, height: bounds.height)
        gutter.setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutGutter()
        showCurrentLine()
        bringSubviewToFront(gutter)
    }

    /// The line a character is on, counted from 1.
    private func line(at character: Int) -> Int {
        var low = 0, high = lineStarts.count
        while low < high {
            let middle = (low + high) / 2
            if lineStarts[middle] <= character { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private func forEachVisibleLine(_ body: (Int, CGRect) -> Void) {
        let visible = CGRect(x: 0, y: contentOffset.y - textContainerInset.top, width: textContainer.size.width, height: bounds.height)
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: textContainer)
        var found: [(Int, CGRect)] = []
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, range, _ in
            let start = self.layoutManager.characterIndexForGlyph(at: range.location), line = self.line(at: start)
            // A long line continues below. Only its first row gets a number.
            guard self.lineStarts[line - 1] == start else { return }
            found.append((line, rect.offsetBy(dx: 0, dy: self.textContainerInset.top - self.contentOffset.y)))
        }
        found.forEach(body)
        if layoutManager.extraLineFragmentRect.height > 0 {
            body(lineStarts.count, layoutManager.extraLineFragmentRect.offsetBy(dx: 0, dy: textContainerInset.top - contentOffset.y))
        }
    }

    fileprivate func drawGutter() {
        let font = UIFont.monospacedDigitSystemFont(ofSize: fontSize * 0.8, weight: .regular)
        forEachVisibleLine { line, rect in
            let issue = issues[line]
            if let issue {
                (issue.severity == .error ? UIColor.systemRed : .systemYellow).setFill()
                UIBezierPath(roundedRect: CGRect(x: 1, y: rect.minY + 1, width: gutter.bounds.width - 2, height: rect.height - 2), cornerRadius: 4).fill()
            }
            let color: UIColor = issue == nil ? .secondaryLabel : issue?.severity == .error ? .white : .black
            let label = NSAttributedString(string: "\(line)", attributes: [.font: font, .foregroundColor: color]), size = label.size()
            label.draw(at: CGPoint(x: gutter.bounds.width - size.width - 8, y: rect.midY - size.height / 2))
        }
    }

    /// Shows the compiler's message for the tapped line.
    @objc private func tapGutter(_ tap: UITapGestureRecognizer) {
        let height = tap.location(in: gutter).y
        var found: Diagnostic?
        forEachVisibleLine { line, rect in if rect.minY <= height, height < rect.maxY { found = issues[line] } }
        guard let found, var top = window?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let alert = UIAlertController(title: found.severity == .error ? "Error" : "Warning", message: found.message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        top.present(alert, animated: true)
    }

    func show(line: Int) {
        let index = min(max(line, 1), lineStarts.count) - 1, start = lineStarts[index]
        let end = index + 1 < lineStarts.count ? lineStarts[index + 1] - 1 : (text as NSString).length
        selectedRange = NSRange(location: start, length: 0)
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: end))
        let rect = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: max(0, min(start, textStorage.length - 1))), effectiveRange: nil)
        let highest = max(0, contentSize.height - bounds.height)
        // The top bar covers the start of the view.
        setContentOffset(CGPoint(x: 0, y: min(max(-adjustedContentInset.top, rect.midY - bounds.height / 3), highest)), animated: false)
        layoutGutter()
    }

    // MARK: Keys above the keyboard

    private func button(_ title: String?, _ image: String?, _ action: @escaping () -> Void) -> UIButton {
        // The keys lie on one piece of glass, so they need no background of their own.
        var look = Self.hasGlass ? UIButton.Configuration.plain() : .gray()
        look.title = title
        look.image = image.flatMap { UIImage(systemName: $0) }
        look.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        look.baseForegroundColor = .label
        return UIButton(configuration: look, primaryAction: UIAction(title: title ?? "", image: look.image) { _ in action() })
    }

    private static var hasGlass: Bool { if #available(iOS 26, *) { return true } else { return false } }

    private func makeKeys() -> UIView {
        guard #available(iOS 26, *) else {
            let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 320, height: 44), inputViewStyle: .keyboard)
            fill(bar)
            return bar
        }
        // Floats above the keyboard, with the code going on behind it.
        let bar = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 56)), effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        let glass = UIVisualEffectView(effect: effect)
        glass.cornerConfiguration = .capsule()
        glass.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8), glass.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            glass.topAnchor.constraint(equalTo: bar.topAnchor, constant: 4), glass.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8),
        ])
        fill(glass.contentView)
        // Only the keys are cut off at the ends. The glass itself needs its edge light and shadow.
        for keys in glass.contentView.subviews where keys is UIScrollView {
            keys.cornerConfiguration = .capsule()
            keys.clipsToBounds = true
        }
        return bar
    }

    private func fill(_ bar: UIView) {
        let scroll = UIScrollView(), row = UIStackView()
        scroll.showsHorizontalScrollIndicator = false
        row.spacing = 6
        suggestions.spacing = 6
        row.addArrangedSubview(suggestions)
        row.addArrangedSubview(button(nil, "arrow.right.to.line") { [weak self] in self?.insertText("    ") })
        for key in ["{", "}", "(", ")", "[", "]", "\"", "=", ".", ":", "->", "\\", "/", "<", ">", "&", "|", "!", "?", "_", "@", "#", "$"] {
            row.addArrangedSubview(button(key, nil) { [weak self] in self?.insertText(key) })
        }
        let fixed = UIStackView(arrangedSubviews: [
            button(nil, "arrow.uturn.backward") { [weak self] in self?.undoManager?.undo() },
            button(nil, "arrow.uturn.forward") { [weak self] in self?.undoManager?.redo() },
            button(nil, "keyboard.chevron.compact.down") { [weak self] in self?.resignFirstResponder() },
        ])
        fixed.spacing = 6
        for view in [scroll, row, fixed] { view.translatesAutoresizingMaskIntoConstraints = false }
        scroll.addSubview(row)
        bar.addSubview(scroll)
        bar.addSubview(fixed)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 6), scroll.topAnchor.constraint(equalTo: bar.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.bottomAnchor), scroll.trailingAnchor.constraint(equalTo: fixed.leadingAnchor, constant: -6),
            fixed.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -6), fixed.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor), row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor), row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        row.alignment = .center
        suggestions.alignment = .center
        fixed.setContentHuggingPriority(.required, for: .horizontal)
        fixed.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    /// The part of a word in front of the cursor.
    private var typedWord: String {
        guard selectedRange.length == 0 else { return "" }
        let before = (text as NSString).substring(with: NSRange(location: max(0, selectedRange.location - 60), length: min(60, selectedRange.location)))
        return String(before.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" }.reversed())
    }

    private func updateSuggestions() {
        suggestions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard isFirstResponder, Highlighter.canColor(fileExtension) else { return }
        let typed = typedWord
        for name in completion.suggestions(for: typed, limit: 8) {
            let key = button(name, nil) { [weak self] in
                guard let self, let end = self.selectedTextRange?.start, let start = self.position(from: end, offset: -typed.count),
                      let range = self.textRange(from: start, to: end) else { return }
                self.replace(range, withText: name)
                self.textViewDidChange(self)
            }
            key.configuration?.background.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.16)
            key.configuration?.cornerStyle = .capsule
            suggestions.addArrangedSubview(key)
        }
    }

    private final class Gutter: UIView {
        weak var editor: CodeTextView?
        override func draw(_ rect: CGRect) { editor?.drawGutter() }
    }
}
