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
    @State private var busy: String?
    @State private var message = ""
    @State private var newBranch = ""
    @State private var name = ""
    @State private var conflicts: [String]?
    @State private var note: String?
    @State private var isNamingBranch = false
    @State private var isSendingCopy = false

    private var sync: GitHubSync { workspace.sync }

    var body: some View {
        Form {
            if let busy { Section { HStack { ProgressView().padding(.trailing, 6); Text(busy) } } }
            if let note { Section { Text(note).font(.footnote).textSelection(.enabled) } }
            if repository == nil { connect } else { connected }
        }
        .disabled(busy != nil)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: EditorDocument.reloadAll)) { _ in refresh() }
        .task { await loadBranches() }
        .refreshable { await loadBranches() }
        .confirmationDialog("Changed on both sides", isPresented: .init(get: { conflicts != nil }, set: { if !$0 { conflicts = nil } }), titleVisibility: .visible) {
            Button("Keep mine for these files") { pull(.mine) }
            Button("Take GitHub's for these files", role: .destructive) { pull(.theirs) }
            Button("Send mine as a new branch") { newBranch = "xphone/" + stamp; isSendingCopy = true }
        } message: {
            Text((conflicts ?? []).prefix(8).joined(separator: "\n") + "\n\nNothing has been changed yet. A new branch keeps both versions, and Claude can merge them.")
        }
        .alert("New branch", isPresented: $isNamingBranch) {
            TextField("Name", text: $newBranch).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Create") { let branch = newBranch; run("Making the branch") { try await sync.createBranch(branch) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Send as a new branch", isPresented: $isSendingCopy) {
            TextField("Name", text: $newBranch).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Send") {
                let branch = newBranch, text = message.isEmpty ? "Edit on iPhone" : message
                run("Sending") { try await sync.push(message: text, toNewBranch: branch); note = "Your version is on the branch \(branch). Merge the other branch into it here, or ask Claude to." }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var connect: some View {
        Section {
            TextField("owner/name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            Button("Connect") {
                run("Connecting") {
                    try await sync.connect(to: name)
                    note = "Connected. Get the code, then send yours."
                }
            }
            .disabled(name.isEmpty)
            Link("Make an empty repository on GitHub", destination: URL(string: "https://github.com/new")!)
        } header: { Text("Connect to GitHub") } footer: {
            Text("Make the repository with a README, because an empty one has no branch to connect to. Claude Code works on the repository, and Xphone gets the code and builds it here.")
        }
    }

    @ViewBuilder private var connected: some View {
        Section {
            LabeledContent("Repository", value: repository ?? "")
            Picker("Branch", selection: .init(get: { branch }, set: { new in run("Changing to \(new)") { try await sync.switchBranch(to: new) } })) {
                if !branches.contains(where: { $0.name == branch }) { Text(branch).tag(branch) }
                ForEach(branches) { item in
                    Text(item.name + (item.changed.map { ", " + $0.formatted(.relative(presentation: .named)) } ?? "")).tag(item.name)
                }
            }
            Menu("More") {
                Button("New branch") { newBranch = ""; isNamingBranch = true }
                Menu("Merge into this branch") {
                    ForEach(branches.filter { $0.name != branch && $0.name != GitHubSync.reportBranch }) { item in
                        Button(item.name) { run("Merging") { _ = try await sync.merge(item.name) } }
                    }
                }
                if let link = pullRequestPage { Link("Open a pull request", destination: link) }
            }
            NavigationLink("History") { HistoryView(workspace: workspace) }
        }
        Section {
            Button { pull(.ask) } label: { Label(hasNews ? "Get the new code" : "Get code", systemImage: "arrow.down.circle") }
            Button { pull(.ask, thenBuild: true) } label: { Label("Get code and build", systemImage: "hammer") }
            Toggle("Get new code and build by itself", isOn: .init(get: { workspace.followsGitHub }, set: { workspace.followsGitHub = $0 }))
        } header: { Text(hasNews ? "From GitHub: new code is waiting" : "From GitHub") } footer: { Text("By itself works while this project is open, and only when you have no unsent changes.") }
        Section("Your changes") {
            if changes.isEmpty { Text("None").foregroundStyle(.secondary) } else {
                ForEach(changes.added, id: \.self) { row($0, "plus.circle") }
                ForEach(changes.changed, id: \.self) { row($0, "pencil.circle") }
                ForEach(changes.deleted, id: \.self) { row($0, "minus.circle") }
                TextField("What changed", text: $message)
                Button { let text = message; run("Sending") { try await sync.push(message: text); message = "" } } label: { Label("Send to GitHub", systemImage: "arrow.up.circle") }
                    .disabled(message.isEmpty || !app.hasToken)
                if !app.hasToken { Text("Add a GitHub token in Settings first.").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        Section {
            Button(action: askClaude) { Label("Open Claude Code", systemImage: "sparkles") }
            Button(action: workspace.askToReport) { Label("Send the last build's report", systemImage: "paperplane") }.disabled(!workspace.canReport)
        } header: { Text("Claude") } footer: { Text("Ask Claude Code to work on this repository and branch. When it pushes, get the code here.") }
    }

    private func row(_ path: String, _ picture: String) -> some View {
        NavigationLink { ChangeView(workspace: workspace, path: path, isNew: changes.added.contains(path)) } label: {
            Label(path, systemImage: picture).font(.footnote)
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
        (repository, branch) = (sync.repository, sync.branch ?? "")
        changes = (try? sync.status()) ?? .init()
    }

    private func loadBranches() async {
        refresh()
        guard repository != nil else { return }
        branches = (try? await sync.recentBranches().filter { $0.name != GitHubSync.reportBranch }) ?? branches
        hasNews = (try? await sync.hasNews()) ?? false
    }

    private func run(_ title: String, _ work: @escaping () async throws -> Void) {
        (busy, note) = (title, nil)
        NotificationCenter.default.post(name: EditorDocument.saveAll, object: nil)
        Task {
            do { try await work() } catch GitHubSync.SyncError.conflicts(let files) { conflicts = files } catch { note = error.localizedDescription }
            NotificationCenter.default.post(name: EditorDocument.reloadAll, object: nil)
            busy = nil
            await loadBranches()
        }
    }

    private func pull(_ preference: GitHubSync.Preference, thenBuild: Bool = false) {
        run("Getting the code") {
            let new = try await sync.pull(preference)
            note = new.isEmpty ? "You already have the newest code." : "\(new.added.count) new, \(new.changed.count) changed, \(new.deleted.count) deleted."
            if thenBuild { workspace.startBuild() }
        }
    }

    private func askClaude() {
        let request = "Work on the iOS app in \(repository ?? ""), branch \(branch). Xphone builds it on an iPhone with Swift 6.3.2 and the iOS 26.5 SDK. "
            + "Swift macros other than @Observable, @Entry and #Preview don't work there, and neither do storyboards and build scripts. Push your changes to that branch. My task: "
        UIApplication.shared.open(GitHubSync.claudePage(for: request))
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
                                Button { chosen = item } label: { Label("Undo this change", systemImage: "arrow.uturn.backward").font(.caption) }
                                    .glassButton().padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 4)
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
            ToolbarItem(placement: .primaryAction) { Button("Undo all", role: .destructive) { isAsking = true }.disabled(isLoading) }
        }
        .confirmationDialog(isNew ? "Delete this new file?" : "Undo your changes to this file?", isPresented: $isAsking, titleVisibility: .visible) {
            Button(isNew ? "Delete the file" : "Undo the changes", role: .destructive, action: undo)
        } message: { Text(isNew ? "It isn't on GitHub, so it can't be brought back." : "The file goes back to how it was when you last got or sent code. Your changes to it are lost.") }
        .confirmationDialog("Undo this change?", isPresented: .init(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), titleVisibility: .visible, presenting: chosen) { line in
            Button("Undo it", role: .destructive) { undo(line) }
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
                if (try? workspace.sync.status())?.changed.contains(path) == false { dismiss() }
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
        .font(.system(size: 12, design: .monospaced))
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
            .navigationTitle(sent == nil ? "Send this report?" : "Report sent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(sent == nil ? "Cancel" : "Close") { dismiss() }.disabled(isBusy) }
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
            if let repository = sync.repository { LabeledContent("To", value: repository) } else { Text("Connect this project to GitHub first.") }
            if isPublic == true {
                Label("This repository is public. Anyone can read the report and the log.", systemImage: "eye").foregroundStyle(.orange)
            } else if isPublic == nil, sync.repository != nil {
                Label("Xphone couldn't check whether this repository is public.", systemImage: "questionmark.circle").foregroundStyle(.secondary)
            }
            if !app.hasToken { Text("Add a GitHub token in Settings first.") }
            if let problem { Text(problem).foregroundStyle(.red) }
            if isBusy { ProgressView("Sending") }
        } footer: { Text("It goes to the branch \(GitHubSync.reportBranch), and to this branch's open pull request if there is one. Your code isn't changed.") }
        Section("Report, which you can edit") { TextEditor(text: $text).font(.system(size: 12, design: .monospaced)).frame(minHeight: 260) }
        Section {
            Button("Read the log (\(log.count) characters)") { showsLog = true }.disabled(log.isEmpty)
            if !log.isEmpty { Button("Leave the log out", role: .destructive) { log = "" } }
        }
    }

    @ViewBuilder private func done(_ sent: GitHubSync.SentReport) -> some View {
        Section {
            if let number = sent.pullRequest {
                Label("On pull request \(number)", systemImage: "checkmark.circle.fill")
                Text("If Claude is watching that pull request, it can start by itself.").font(.footnote)
            } else { Label("On the branch \(GitHubSync.reportBranch)", systemImage: "checkmark.circle.fill") }
            if let problem = sent.problem { Text(problem).font(.footnote) }
            Link("See it on GitHub", destination: sent.page)
        }
        Section {
            if let text = try? sync.request(for: sent) {
                Button("Ask Claude Code to fix it") { UIApplication.shared.open(GitHubSync.claudePage(for: text)) }
                Button("Copy the message") { UIPasteboard.general.string = text }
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
