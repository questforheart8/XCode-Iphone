import SwiftUI
import XphoneCore

struct GitHubView: View {
    @ObservedObject var workspace: Workspace
    @EnvironmentObject private var app: AppModel
    @State private var repository: String?
    @State private var branch = ""
    @State private var branches: [GitHubSync.Branch] = []
    @State private var changes = GitHubSync.Changes()
    @State private var hasNews = false
    /// Commits on GitHub that this iPhone doesn't have.
    @State private var waiting: [GitHubSync.Version] = []
    @State private var busy: String?
    @State private var message = ""
    @State private var newBranch = ""
    @State private var name = ""
    @State private var conflicts: [String]?
    @State private var note: String?
    @State private var isNamingBranch = false
    @State private var isSendingCopy = false
    /// Nil while it isn't known.
    @State private var isPublic: Bool?
    /// Files that look like keys stay here unless the person says otherwise, each time.
    @State private var sendsSecrets = false
    @State private var merging: String?

    private var sync: GitHubSync { workspace.sync }

    var body: some View {
        Form {
            if let busy { Section { HStack(spacing: 14) { ProgressView(); Text(busy) } } }
            if let note { Section { Label(note, systemImage: "info.circle.fill").font(.subheadline).textSelection(.enabled) } }
            if repository == nil { connect } else { connected }
        }
        .disabled(busy != nil)
        .moves(with: busy)
        .moves(with: changes)
        .moves(with: waiting)
        .navigationTitle("GitHub")
        .navigationBarTitleDisplayMode(.large)
        .subtitle(repository ?? "")
        .modifier(BranchBar(isShown: repository != nil, merging: $merging, branch: branch, merge: merge) { branchMenu })
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: EditorDocument.reloadAll)) { _ in refresh() }
        .task { await loadBranches() }
        .refreshable { await loadBranches() }
        .confirmationDialog("Changed on Both Sides", isPresented: .init(get: { conflicts != nil }, set: { if !$0 { conflicts = nil } }), titleVisibility: .visible) {
            Button("Keep Mine") { pull(.mine) }
            Button("Replace Mine with GitHub's", role: .destructive) { pull(.theirs) }
            Button("Send Mine as a New Branch") { newBranch = "xphone/" + stamp; isSendingCopy = true }
        } message: {
            Text((conflicts ?? []).prefix(8).joined(separator: "\n") + "\n\nNothing has been changed yet. A new branch keeps both versions, and Claude can merge them.")
        }
        .alert("New Branch", isPresented: $isNamingBranch) {
            TextField("Name", text: $newBranch).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Create") { let branch = newBranch; run("Making the branch") { try await sync.createBranch(branch) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Send as a New Branch", isPresented: $isSendingCopy) {
            TextField("Name", text: $newBranch).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Send") {
                let branch = newBranch, text = message.isEmpty ? "Edit on iPhone" : message
                run("Sending") { try await sync.push(message: text, toNewBranch: branch, leavingOut: leftOut); note = "Your version is on the branch \(branch). Merge the other branch into it here, or ask Claude to." }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var connect: some View {
        Section {
            VStack(spacing: 12) {
                IconTile("arrow.triangle.branch", .indigo, side: 72)
                Text("Work on it with Claude").font(.title2.bold()).multilineTextAlignment(.center)
                Text("Claude Code changes the code on GitHub. Xphone gets it and builds it here.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 8).bareRow()
        }
        Section {
            TextField("owner/name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).submitLabel(.done)
            Link("Create a Repository on GitHub", destination: URL(string: "https://github.com/new")!)
        } footer: { Text("Make the repository with a README, because an empty one has no branch to connect to.") }
        Section {
            WideButton("Connect", isMain: true) {
                run("Connecting") {
                    try await sync.connect(to: name)
                    note = "Connected. Get the code, then send yours."
                }
            }
            .disabled(name.isEmpty).bareRow()
        }
    }

    @ViewBuilder private var connected: some View {
        Section {
            VStack(alignment: .leading, spacing: 16) {
                TileRow(title: hasNews ? newsTitle : "Up to Date", detail: "On the branch \(branch)") { IconTile(hasNews ? "arrow.down" : "checkmark", .indigo, side: 46) }
                if hasNews { WideButton("Get and Build", "hammer.fill", isMain: true) { pull(.ask, thenBuild: true) } }
                WideButton(hasNews ? "Only Get the Code" : "Get and Build", hasNews ? nil : "hammer.fill") { pull(.ask, thenBuild: !hasNews) }
            }
            .padding(.vertical, 6)
            Toggle("Get and Build Automatically", isOn: .init(get: { workspace.followsGitHub }, set: { workspace.followsGitHub = $0 }))
        } footer: { Text("This works while this project is open, and only when you have no unsent changes.") }
        Section {
            if changes.isEmpty { Text("Nothing to send").foregroundStyle(.secondary) } else {
                ForEach(changes.added, id: \.self) { row($0, "New", .green) }
                ForEach(changes.changed, id: \.self) { row($0, "Edited", .orange) }
                ForEach(changes.deleted, id: \.self) { row($0, "Deleted", .red) }
                if isPublic == true { Label("This repository is public. Anyone can read what you send.", systemImage: "eye").font(.footnote).ink(.orange) }
                if !changes.secrets.isEmpty {
                    Label(sendsSecrets ? "These look like keys or passwords, and will be sent: \(changes.secrets.joined(separator: ", "))"
                        : "These look like keys or passwords, so they stay on this iPhone: \(changes.secrets.joined(separator: ", "))", systemImage: "key.fill").font(.footnote).ink(.orange)
                    Toggle("Send Them Too", isOn: $sendsSecrets)
                }
                HStack(spacing: 10) {
                    TextField("What did you change?", text: $message).submitLabel(.done)
                    Button { let text = message; run("Sending") { try await sync.push(message: text, leavingOut: leftOut); message = "" } } label: {
                        Image(systemName: "arrow.up").fontWeight(.bold).frame(width: 22, height: 22)
                    }
                    .pageButton(isMain: true).buttonBorderShape(.circle).disabled(message.isEmpty || !app.hasToken || changes.paths.allSatisfy(leftOut.contains)).accessibilityLabel("Send to GitHub")
                }
            }
        } header: { Text("Your Changes") } footer: { if !changes.isEmpty, !app.hasToken { Text("Add a GitHub token in Settings first.") } }
            .headerProminence(.increased)
        if !waiting.isEmpty {
            Section("Not Here Yet") {
                ForEach(waiting.prefix(5)) { version in NavigationLink { VersionView(workspace: workspace, version: version) } label: { VersionRow(version: version, isHere: false) } }
            }
            .headerProminence(.increased)
        }
        Section {
            Button(action: askClaude) { TileRow("Open Claude Code", "With this repository and branch filled in", "sparkles", .orange) }
            Button(action: workspace.askToReport) { TileRow("Send the Last Build Report", workspace.canReport ? nil : "Build the project first", "paperplane.fill", .blue) }.disabled(!workspace.canReport)
        } header: { Text("Claude") } footer: { Text("When Claude pushes its work, get the code here.") }
            .headerProminence(.increased)
        Section { NavigationLink { HistoryView(workspace: workspace) } label: { TileRow("History", nil, "clock.fill", .gray) } }
    }

    private var newsTitle: String {
        guard !waiting.isEmpty else { return "New code is waiting" }
        let count = waiting.count == 1 ? "1 new commit" : "\(waiting.count) new commits", authors = Set(waiting.map(\.author))
        return authors.count == 1 ? count + " from " + (authors.first ?? "") : count
    }

    @ViewBuilder private var branchMenu: some View {
        Picker("Branch", selection: .init(get: { branch }, set: { new in run("Changing to \(new)") { try await sync.switchBranch(to: new) } })) {
            if !branches.contains(where: { $0.name == branch }) { Text(branch).tag(branch) }
            ForEach(branches) { item in
                Text(item.name + (item.changed.map { ", " + $0.formatted(.relative(presentation: .named)) } ?? "")).tag(item.name)
            }
        }
        Button { newBranch = ""; isNamingBranch = true } label: { Label("New Branch", systemImage: "plus") }
        Menu {
            ForEach(branches.filter { $0.name != branch && $0.name != GitHubSync.reportBranch }) { item in
                Button(item.name) { merging = item.name }
            }
        } label: { Label("Merge into This Branch", systemImage: "arrow.triangle.merge") }
        if let link = pullRequestPage { Link(destination: link) { Label("Open a Pull Request", systemImage: "arrow.triangle.pull") } }
    }

    private func row(_ path: String, _ word: String, _ color: Color) -> some View {
        let url = URL(fileURLWithPath: path), look = FileLook(url, isFolder: false), folder = (path as NSString).deletingLastPathComponent
        return NavigationLink { ChangeView(workspace: workspace, path: path, isNew: changes.added.contains(path)) } label: {
            HStack(spacing: 8) {
                TileRow(url.lastPathComponent, folder.isEmpty ? nil : folder, look.symbol, look.color)
                Chip(word, color)
            }
        }
    }

    private var leftOut: Set<String> { sendsSecrets ? [] : Set(changes.secrets) }

    private func merge(_ other: String) {
        run("Merging") {
            let new = try await sync.merge(other)
            note = (new.isEmpty ? ["\(branch) already has everything from \(other)."] : ["\(other) is merged into \(branch)."] + new.notes).joined(separator: "\n")
        }
    }

    private var stamp: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd-HHmm"
        return format.string(from: Date())
    }

    private var pullRequestPage: URL? {
        guard let repository, let part = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "https://github.com/\(repository)/compare/\(part)?expand=1")
    }

    private func refresh() {
        Task { await compare() }
    }

    /// Finding the changes reads files, so it happens away from the screen's thread.
    private func compare() async {
        let sync = sync
        let (name, now, new) = await Task.detached(priority: .userInitiated) { (sync.repository, sync.branch ?? "", (try? sync.status()) ?? .init()) }.value
        (repository, branch, changes) = (name, now, new)
    }

    private func loadBranches() async {
        await compare()
        guard repository != nil else { return }
        isPublic = try? await sync.isPublic()
        branches = (try? await sync.recentBranches().filter { $0.name != GitHubSync.reportBranch }) ?? branches
        hasNews = (try? await sync.hasNews()) ?? false
        guard hasNews, let here = sync.syncedVersion, let all = try? await sync.history() else { return waiting = [] }
        // Without the commit that this iPhone has, the number of new ones isn't known.
        waiting = all.firstIndex { $0.id == here }.map { Array(all[..<$0]) } ?? []
    }

    private func run(_ title: String, _ work: @escaping () async throws -> Void) {
        (busy, note) = (title, nil)
        NotificationCenter.default.post(name: EditorDocument.saveAll, object: nil)
        Task {
            do { try await work() } catch GitHubSync.SyncError.conflicts(let files) { conflicts = files } catch { note = error.localizedDescription }
            NotificationCenter.default.post(name: EditorDocument.reloadAll, object: nil)
            (busy, sendsSecrets) = (nil, false)
            await loadBranches()
        }
    }

    private func pull(_ preference: GitHubSync.Preference, thenBuild: Bool = false) {
        run("Getting the code") {
            let new = try await sync.pull(preference)
            note = ([new.isEmpty ? "You already have the newest code." : "\(new.added.count) new, \(new.changed.count) changed, \(new.deleted.count) deleted."] + new.notes).joined(separator: "\n")
            if thenBuild { workspace.startBuild() }
        }
    }

    private func askClaude() {
        let request = "Work on the iOS app in \(repository ?? ""), branch \(branch). Xphone builds it on an iPhone with Swift 6.3.2 and the iOS 26.5 SDK. "
            + "Swift macros other than @Observable, @Entry and #Preview don't work there, and neither do storyboards and build scripts. Push your changes to that branch. My task: "
        UIApplication.shared.open(GitHubSync.claudePage(for: request))
    }
}

/// The branch and what can be done with it, at the top of the page.
private struct BranchBar<Items: View>: ViewModifier {
    let isShown: Bool
    @Binding var merging: String?
    let branch: String, merge: (String) -> Void
    @ViewBuilder let items: () -> Items
    func body(content: Content) -> some View {
        content.toolbar {
            // The whole item is left out. An empty one would still be a circle of glass.
            if isShown {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu { items() } label: { Label("Branches", systemImage: "arrow.triangle.branch") }
                        .confirmationDialog("Merge \(merging ?? "") into \(branch)?", isPresented: .init(get: { merging != nil }, set: { if !$0 { merging = nil } }), titleVisibility: .visible, presenting: merging) { other in
                            Button("Merge") { merge(other) }
                        } message: { _ in Text("This changes the branch \(branch) on GitHub right away, for everyone who uses it. Then the result comes here.") }
                }
            }
        }
    }
}

/// The changed lines of one file, and a way to undo them.
struct ChangeView: View {
    let workspace: Workspace, path: String, isNew: Bool
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var difference: TextDiff?
    @State private var note: String?
    @State private var isLoading = true
    @State private var isAsking = false
    /// The first line of each change, which gets a button.
    @State private var starts: Set<Int> = []
    @State private var chosen: TextDiff.Line?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if isLoading { ProgressView().frame(maxWidth: .infinity).padding() }
                if let note { Text(note).foregroundStyle(.secondary).padding(.horizontal) }
                if let difference {
                    Text("\(difference.added) added, \(difference.removed) removed").font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                    LazyVStack(alignment: .leading, spacing: 0) { 
                        ForEach(difference.lines) { item in
                            if starts.contains(item.id) {
                                Button { chosen = item } label: { Label("Undo This Change", systemImage: "arrow.uturn.backward").font(.caption) }
                                    .pageButton().buttonBorderShape(.capsule).padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 4)
                            }
                            line(item)
                        }
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { 
                Button { isAsking = true } label: { Label(isNew ? "Delete File" : "Undo All", systemImage: isNew ? "trash" : "arrow.uturn.backward") }.disabled(isLoading)
                    .confirmationDialog(isNew ? "Delete this new file?" : "Undo your changes to this file?", isPresented: $isAsking, titleVisibility: .visible) {
                        Button(isNew ? "Delete File" : "Undo Changes", role: .destructive, action: undo)
                    } message: { Text(isNew ? "It isn't on GitHub, so it can't be brought back." : "The file goes back to how it was when you last got or sent code. Your changes to it are lost.") }
            }
        }
        .confirmationDialog("Undo this change?", isPresented: .init(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), titleVisibility: .visible, presenting: chosen) { line in
            Button("Undo Change", role: .destructive) { undo(line) }
        } message: { _ in Text("These lines go back to how they were when you last got or sent code. Your other changes stay.") }
        .task { await load() }
    }

    private func undo(_ line: TextDiff.Line) {
        guard let difference else { return }
        isLoading = true
        Task {
            do {
                try await workspace.sync.undo(difference.change(of: line), in: path, shown: difference)
                NotificationCenter.default.post(name: EditorDocument.reloadAll, object: nil)
                await load()
                // Without changes the file is no longer in the list.
                let sync = workspace.sync
                if await Task.detached(operation: { (try? sync.status())?.changed.contains(path) == false }).value { dismiss() }
            } catch {
                await load()
                note = error.localizedDescription
            }
        }
    }

    private func line(_ line: TextDiff.Line) -> some View {
        let mark = [.added: "+", .removed: "-", .gap: "⋯"][line.kind] ?? " "
        let color: Color = line.kind == .added ? .green : line.kind == .removed ? .red : .clear
        return HStack(alignment: .top, spacing: 6) {
            Text((line.new ?? line.old).map { "\($0)" } ?? "").foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
            Text(mark).foregroundStyle(.secondary)
            Text(line.text.isEmpty ? " " : line.text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
        .font(.system(.caption, design: .monospaced))
        .padding(.horizontal, 6)
        .background(color.opacity(0.18))
        .accessibilityElement(children: .combine)
        .accessibilityLabel((line.kind == .added ? "Added: " : line.kind == .removed ? "Removed: " : "") + line.text)
    }

    private func load() async {
        // Text that is still being typed counts too.
        NotificationCenter.default.post(name: EditorDocument.saveAll, object: nil)
        do {
            difference = try await workspace.sync.changedLines(path)
            // A new or deleted file can only come back or go as a whole.
            let isThere = FileManager.default.fileExists(atPath: workspace.scope.root.appendingPathComponent(path).path)
            starts = isNew || !isThere || difference?.isOnlyInvisible == true ? [] : difference?.changeStarts ?? []
            note = difference == nil ? "This file isn't text, so its changes can't be shown." : difference?.isOnlyInvisible == true ? "Only line ends or invisible characters changed." : nil
        } catch { note = error.localizedDescription }
        isLoading = false
    }

    private func undo() {
        isLoading = true
        Task {
            do {
                try await workspace.sync.restore(path)
                NotificationCenter.default.post(name: EditorDocument.reloadAll, object: nil)
                dismiss()
            } catch { note = error.localizedDescription }
            isLoading = false
        }
    }
}

/// Shows exactly what will be sent, and sends it only when the person says so.
struct ReportView: View {
    let request: ReportRequest
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var isPublic: Bool?
    @State private var isBusy = false
    @State private var problem: String?
    @State private var sent: GitHubSync.SentReport?
    @State private var showsLog = false
    @State private var text = ""
    @State private var log = ""

    private var sync: GitHubSync { request.workspace.sync }

    var body: some View {
        NavigationStack {
            Form {
                if let sent { done(sent) } else { form }
            }
            .navigationTitle(sent == nil ? "Send Report" : "Report Sent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { CancelButton(sent == nil ? "Cancel" : "Close") { dismiss() }.disabled(isBusy) }
                if sent == nil {
                    ToolbarItem(placement: .confirmationAction) { Button("Send", action: send).disabled(isBusy || sync.repository == nil || !app.hasToken) }
                }
            }
            .interactiveDismissDisabled(isBusy)
            .onAppear { if text.isEmpty { (text, log) = (request.report.text, request.report.log) } }
            .task { isPublic = try? await sync.isPublic() }
            .sheet(isPresented: $showsLog) { TextPage(title: "Log", text: log) }
        }
    }

    @ViewBuilder private var form: some View {
        Section {
            if let repository = sync.repository { TileRow("Report for Claude", repository, "paperplane.fill", .blue) } else { Text("Connect this project to GitHub first.") }
            if isPublic == true {
                Label("This repository is public. Anyone can read the report and the log.", systemImage: "eye").ink(.orange)
            } else if isPublic == nil, sync.repository != nil {
                Label("Xphone couldn't check whether this repository is public.", systemImage: "questionmark.circle").foregroundStyle(.secondary)
            }
            if !app.hasToken { Text("Add a GitHub token in Settings first.") }
            if let problem { Text(problem).ink(.red) }
            if isBusy { ProgressView("Sending") }
        } footer: { Text("It goes to the branch \(GitHubSync.reportBranch), and to this branch's open pull request if there is one. Your code isn't changed.") }
        Section("Report, Which You Can Edit") { TextEditor(text: $text).font(.system(.caption, design: .monospaced)).frame(minHeight: 260) }
        Section {
            Button("Read the log (\(log.count) characters)") { showsLog = true }.disabled(log.isEmpty)
            if !log.isEmpty { Button("Leave Out the Log", role: .destructive) { log = "" } }
        }
    }

    @ViewBuilder private func done(_ sent: GitHubSync.SentReport) -> some View {
        Section {
            if let number = sent.pullRequest {
                TileRow("On pull request \(number)", sync.repository, "checkmark", .green)
                Text("If Claude is watching that pull request, it can start by itself.").font(.footnote)
            } else { TileRow("On the branch \(GitHubSync.reportBranch)", sync.repository, "checkmark", .green) }
            if let problem = sent.problem { Text(problem).font(.footnote) }
            Link("View on GitHub", destination: sent.page)
        }
        Section {
            if let text = try? sync.request(for: sent) {
                Button("Ask Claude Code to Fix It") { UIApplication.shared.open(GitHubSync.claudePage(for: text)) }
                Button("Copy Message") { UIPasteboard.general.string = text }
            }
        } footer: { Text("Opens Claude Code with the message written. You press send there.") }
    }

    private func send() {
        (isBusy, problem) = (true, nil)
        var report = request.report
        (report.text, report.log) = (text, log)
        Task {
            do {
                sent = try await sync.send(report)
                request.finish(true)
            } catch { problem = error.localizedDescription }
            isBusy = false
        }
    }
}
